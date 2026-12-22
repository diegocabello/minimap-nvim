-- A minimap on the editor's right edge, drawn by codewindow.nvim (bundled in codewindow.lua), with:
--   * real columns reserved for it (an empty split it covers), so text wraps before it;
--   * labels on its border: the source lines it covers, and the editor's first,
--     last and cursor lines at their rows;
--   * click and drag on it to scroll the editor;
--   * the lines changed since git's index, down its right edge;
--   * the matches of the last search, while 'hlsearch' shows them.
-- setup() or vim.g.minimap configures it; see M.config.
local M = {}
local api = vim.api

M.config = {
  -- The drawing itself; every option is at the top of codewindow.lua.
  codewindow = {
    auto_enable = true,
    minimap_width = 20,
    use_treesitter = true,
    screen_bounds = "lines",
    show_cursor = true,
    -- pinned to the editor's right edge, over the filler split
    relative = "editor",
  },
  -- codewindow's own keys (<leader>m...).
  keybinds = true,
  -- The color of the border labels.
  label_color = "#ffffff",
  -- Click and drag on the minimap to scroll the editor.
  mouse = true,
  -- Show added, changed and deleted lines on the minimap's right edge.
  git = true,
  -- Highlight search matches on the minimap while the editor highlights them.
  search = true,
  -- Show the lines with errors and warnings on the minimap's left edge (codewindow's use_lsp).
  diagnostics = true,
  -- Draw at most this many KB of a file at once, around the screen, so big files stay fast.
  max_kb = 256,
}

-- The filler -------------------------------------------------------------------
-- An empty far-right split that the minimap float covers, so text wraps before
-- the minimap instead of running under it.

local filler_buf

local function filler_win()
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.w[w].minimap_filler then return w end
  end
end

local function ensure_filler()
  local ok, cw_win = pcall(require, "minimap.codewindow")
  local mm = ok and cw_win.get_minimap_window() or nil
  local want = mm ~= nil and api.nvim_win_is_valid(mm.window)
  local fw = filler_win()
  if not want then
    if fw then pcall(api.nvim_win_close, fw, true) end
    return
  end
  -- minimap outer width (codewindow pads width by 4, border adds 2); codewindow pins it one
  -- column in from the right edge, which offsets the separator column we don't count
  local width = require("minimap.codewindow").get_config().minimap_width + 4 + 2
  if fw then
    if api.nvim_win_get_width(fw) ~= width then api.nvim_win_set_width(fw, width) end
    return
  end
  if not (filler_buf and api.nvim_buf_is_valid(filler_buf)) then
    filler_buf = api.nvim_create_buf(false, true)
    vim.bo[filler_buf].bufhidden = "hide"
  end
  fw = api.nvim_open_win(filler_buf, false, { split = "right", win = -1, width = width })
  vim.w[fw].minimap_filler = true
  local wo = vim.wo[fw]
  wo.number, wo.relativenumber, wo.cursorline, wo.winfixwidth = false, false, false, true
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn = "no", "0", ""
  wo.fillchars = "eob: "
  api.nvim_set_option_value("statusline", " ", { win = fw, scope = "local" })
end

-- Git changes --------------------------------------------------------------------
-- The buffer, unsaved edits included, against the file in git's index (what `git
-- diff` compares with). Each minimap row is 4 lines, one braille dot each: added and
-- changed lines in the first column right of the text, deletions in the second.

local git_ns = api.nvim_create_namespace("MinimapGit")
local git_base = {} -- buffer -> the file's text in the index
local git_drawn -- what the marks on the minimap were drawn from
local GIT_MAX_KB = 1024 -- bigger files are not compared
local DOTS = { 0x01, 0x02, 0x04, 0x40 } -- the left dots of a braille cell, top to bottom

local function git_draw(mm)
  local buf = api.nvim_win_get_buf(mm.parent_win)
  local base = git_base[buf]
  local tick, mm_tick = api.nvim_buf_get_changedtick(buf), api.nvim_buf_get_changedtick(mm.buffer)
  local d = git_drawn
  if d and d.buf == buf and d.base == base and d.tick == tick and d.mm == mm.buffer and d.mm_tick == mm_tick then
    return
  end
  git_drawn = { buf = buf, base = base, tick = tick, mm = mm.buffer, mm_tick = mm_tick }
  api.nvim_buf_clear_namespace(mm.buffer, git_ns, 0, -1)
  if not base or api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > GIT_MAX_KB * 1024 then return end

  local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
  local rows = {} -- minimap row -> { dots, highlight } for each column
  local function mark(line, col, hl)
    local row = math.floor((line - 1) / 4)
    rows[row] = rows[row] or {}
    local cell = rows[row][col] or { 0, hl }
    cell[1] = bit.bor(cell[1], DOTS[(line - 1) % 4 + 1])
    if hl == "MinimapGitChange" then cell[2] = hl end
    rows[row][col] = cell
  end
  local diff = vim.text and vim.text.diff or vim.diff
  for _, hunk in ipairs(diff(base, text, { result_type = "indices" })) do
    local _, removed, first, added = unpack(hunk)
    if added == 0 then
      mark(math.max(first, 1), 2, "MinimapGitDelete")
    else
      local hl = removed == 0 and "MinimapGitAdd" or "MinimapGitChange"
      for line = first, first + added - 1 do mark(line, 1, hl) end
    end
  end

  local last = api.nvim_buf_line_count(mm.buffer) - 1
  local text_end = 2 + require("minimap.codewindow").get_config().minimap_width
  for row, cells in pairs(rows) do
    for col, cell in pairs(cells) do
      if row <= last then
        api.nvim_buf_set_extmark(mm.buffer, git_ns, row, 0, {
          virt_text = { { vim.fn.nr2char(0x2800 + cell[1]), cell[2] } },
          virt_text_win_col = text_end + col - 1,
        })
      end
    end
  end
end

-- Reads the buffer's file from the index, then calls done.
local function git_read(buf, done)
  if vim.bo[buf].buftype ~= "" or vim.fn.executable("git") == 0 then return end
  if api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > GIT_MAX_KB * 1024 then return end
  local path = vim.uv.fs_realpath(api.nvim_buf_get_name(buf))
  if not path then return end
  vim.system({ "git", "show", ":./" .. vim.fs.basename(path) }, { cwd = vim.fs.dirname(path) }, function(out)
    vim.schedule(function()
      if not api.nvim_buf_is_valid(buf) then return end
      local base = out.code == 0 and out.stdout or nil -- nil: not in a repository, or untracked
      if base and vim.bo[buf].fileformat == "dos" then base = base:gsub("\r\n", "\n") end
      if base and base:sub(-1) ~= "\n" then base = base .. "\n" end
      git_base[buf] = base
      done()
    end)
  end)
end

-- Search matches -----------------------------------------------------------------

local search_ns = api.nvim_create_namespace("MinimapSearch")
local search_drawn -- what the marks on the minimap were drawn from
local MAX_MATCHES = 10000

-- The pattern the editor highlights now, or nil. match() has no 'smartcase', so it is applied here.
local function search_pattern()
  local pattern = vim.fn.getreg("/")
  if not vim.o.hlsearch or vim.v.hlsearch == 0 or pattern == "" then return nil end
  if vim.o.ignorecase and vim.o.smartcase and pattern:gsub("\\.", ""):find("%u") then pattern = "\\C" .. pattern end
  return pattern
end

local function search_draw(mm)
  local buf, region = api.nvim_win_get_buf(mm.parent_win), mm.region
  if not region or region.buffer ~= buf then return end
  local pattern = search_pattern()
  local key = { buf, api.nvim_buf_get_changedtick(buf), mm.buffer, api.nvim_buf_get_changedtick(mm.buffer),
    pattern or false, vim.o.ignorecase, region.first, region.last }
  if vim.deep_equal(key, search_drawn) then return end
  search_drawn = key
  api.nvim_buf_clear_namespace(mm.buffer, search_ns, 0, -1)
  if not pattern then return end

  local config = require("minimap.codewindow").get_config()
  local utils = require("minimap.codewindow")
  local cell_width = config.width_multiplier * 2 -- characters of the source in one minimap cell
  local limit, tabstop = config.minimap_width * cell_width, vim.bo[buf].tabstop
  local last_row = api.nvim_buf_line_count(mm.buffer) - 1
  local total = math.min(region.last, api.nvim_buf_line_count(buf))
  local seen, count = {}, 0
  local lines = utils.get_lines(buf, region.first, total)
  for from = region.first + 1, total, 1000 do
    local ok, matches = pcall(vim.fn.matchbufline, buf, pattern, from, math.min(from + 999, total))
    if not ok then return end
    for _, m in ipairs(matches) do
      count = count + 1
      if count > MAX_MATCHES then return end
      local row = math.floor((m.lnum - 1) / 4)
      local col = utils.column(lines[m.lnum - region.first] or "", m.byteidx + 1, tabstop, limit)
      -- a match past the minimap's width is shown in its last cell
      local first = math.min(math.floor(col / cell_width), config.minimap_width - 1)
      local last = math.min(math.floor((col + math.max(#m.text, 1) - 1) / cell_width), config.minimap_width - 1)
      local id = row .. ":" .. first .. ":" .. last
      if row <= last_row and not seen[id] then
        seen[id] = true
        -- two cells of diagnostics come first; every cell is a 3-byte braille character
        api.nvim_buf_set_extmark(mm.buffer, search_ns, row, (first + 2) * 3, {
          end_col = (last + 3) * 3, hl_group = "MinimapSearch", priority = 5000,
        })
      end
    end
  end
end

-- Labels -------------------------------------------------------------------------
-- The minimap's border shows the source-line range it covers (top-left = first
-- line, bottom-left = last line; each minimap row is 4 lines), and small floats on
-- its left border show the editor's first, last and cursor lines at their rows.

local frame_ns = api.nvim_create_namespace("CodewindowFrameLabels")
local label_floats = {}

local function close_labels()
  for i, lf in pairs(label_floats) do
    if lf.win and api.nvim_win_is_valid(lf.win) then pcall(api.nvim_win_close, lf.win, true) end
    if lf.buf and api.nvim_buf_is_valid(lf.buf) then pcall(api.nvim_buf_delete, lf.buf, { force = true }) end
    label_floats[i] = nil
  end
end

local function update()
  ensure_filler()
  local ok, cw_win = pcall(require, "minimap.codewindow")
  if not ok then return end
  local mm = cw_win.get_minimap_window()
  if not mm or not api.nvim_win_is_valid(mm.window) or not api.nvim_win_is_valid(mm.parent_win)
      or not api.nvim_buf_is_valid(mm.buffer) then
    close_labels()
    return
  end
  if M.config.git then git_draw(mm) end
  if M.config.search then search_draw(mm) end
  local total = api.nvim_buf_line_count(api.nvim_win_get_buf(mm.parent_win))

  -- Viewport labels: editor's first/last visible line, drawn on the minimap's
  -- screen-bounds lines (same row math as codewindow's display_screen_bounds).
  local topline = vim.fn.line("w0", mm.parent_win)
  local botline = vim.fn.line("w$", mm.parent_win)
  local mm_lines = api.nvim_buf_line_count(mm.buffer)
  local top_y = math.floor(topline / 4)
  local top_row = math.max(top_y - 1, 0)
  local bot_row = math.min(top_y + math.ceil((botline - topline) / 4), mm_lines - 1)
  -- Each label is a tiny float laid over the minimap's left border at that row,
  -- so the number starts at the far left edge and the bounds line picks up after it.
  local mm_w0 = vim.fn.line("w0", mm.window)
  local mm_height = api.nvim_win_get_height(mm.window)
  local zindex = (api.nvim_win_get_config(mm.window).zindex or 1) + 1
  -- Cursor label: the cursor's buffer line, on the minimap row that holds the cursor
  -- (same mapping codewindow uses to draw its minimap cursor).
  local cur_line = api.nvim_win_get_cursor(mm.parent_win)[1]
  local _, cur_y = require("minimap.codewindow").buf_to_minimap(1, cur_line)
  local cur_row = math.min(cur_y - 1, mm_lines - 1)
  for i, m in ipairs({ { top_row, topline }, { bot_row, botline }, { cur_row, cur_line } }) do
    local text = m[2] .. " "
    local screen_row = m[1] + 1 - mm_w0
    local lf = label_floats[i]
    if screen_row < 0 or screen_row >= mm_height then
      if lf and api.nvim_win_is_valid(lf.win) then api.nvim_win_hide(lf.win) end
    else
      if not lf or not api.nvim_buf_is_valid(lf.buf) then
        lf = { buf = api.nvim_create_buf(false, true) }
        label_floats[i] = lf
      end
      api.nvim_buf_set_lines(lf.buf, 0, -1, false, { text })
      api.nvim_buf_clear_namespace(lf.buf, frame_ns, 0, -1)
      api.nvim_buf_set_extmark(lf.buf, frame_ns, 0, 0, { end_col = #text, hl_group = "CodewindowRangeLabel" })
      local cfg = {
        relative = "win", win = mm.window, row = screen_row, col = -1,
        width = #text, height = 1, focusable = false, style = "minimal", border = "none", -- whatever 'winborder' is
        zindex = zindex + (i == 3 and 1 or 0), noautocmd = true,
      }
      if lf.win and api.nvim_win_is_valid(lf.win) then
        cfg.noautocmd = nil
        api.nvim_win_set_config(lf.win, cfg)
      else
        lf.win = api.nvim_open_win(lf.buf, false, cfg)
        vim.wo[lf.win].winhl = "Normal:CodewindowBackground"
      end
    end
  end

  -- Corner labels: source-line range the minimap itself covers (4 lines per row).
  -- The first digit replaces the corner glyph; the rest goes in the title/footer.
  local mm_top = vim.fn.line("w0", mm.window)
  local mm_bot = vim.fn.line("w$", mm.window)
  local first = tostring((mm_top - 1) * 4 + 1)
  local last = tostring(math.min(mm_bot * 4, total))
  local hl = "CodewindowRangeLabel"
  local border = {
    { first:sub(1, 1), hl }, "─", "┐", "│", "┘", "─", { last:sub(1, 1), hl }, "│",
  }
  -- codewindow re-applies config.window_border on every scroll; keep it in sync
  pcall(function() require("minimap.codewindow").get_config().window_border = border end)
  local title = first:sub(2) .. " "
  local footer = last:sub(2) .. " "

  local cur = api.nvim_win_get_config(mm.window)
  local function txt(v) return type(v) == "table" and v[1] and v[1][1] or v end
  local cur_border = type(cur.border) == "table" and cur.border or {}
  if txt(cur.title) == title and txt(cur.footer) == footer
      and txt({ cur_border[1] }) == first:sub(1, 1) and txt({ cur_border[7] }) == last:sub(1, 1) then
    return
  end
  pcall(api.nvim_win_set_config, mm.window, {
    border = border,
    title = { { title, hl } },
    title_pos = "left",
    footer = { { footer, hl } },
    footer_pos = "left",
  })
end

-- Click and drag -------------------------------------------------------------------
-- The minimap float has mouse=false, so clicks fall through to the editor; they are
-- caught by screen position instead. While it moves the editor, vim.g.scrolling is
-- set, so other plugins can treat that cursor move as scrolling.

local held = false -- dragging

-- The minimap, and the row of it (from 0) the mouse is on; nil if it is not on it, unless dragging.
local function row_at_mouse()
  local ok, cw_win = pcall(require, "minimap.codewindow")
  if not ok then return nil end
  local mm = cw_win.get_minimap_window()
  if not mm or not api.nvim_win_is_valid(mm.window) or not api.nvim_win_is_valid(mm.parent_win) then
    return nil
  end
  local m = vim.fn.getmousepos()
  local pos = api.nvim_win_get_position(mm.window) -- outer top-left, border included
  local h, w = api.nvim_win_get_height(mm.window), api.nvim_win_get_width(mm.window)
  local row, col = m.screenrow - 1, m.screencol - 1
  if not held and (col < pos[2] or col > pos[2] + w + 1 or row < pos[1] or row > pos[1] + h + 1) then return nil end
  return mm, math.max(0, math.min(h - 1, row - pos[1] - 1))
end

-- Shows the editor from a line on, with its cursor in the middle.
local function scroll_to(mm, first)
  vim.g.scrolling = true
  api.nvim_win_call(mm.parent_win, function()
    local half = math.floor((vim.fn.line("w$") - vim.fn.line("w0")) / 2)
    vim.fn.winrestview({ topline = first, lnum = math.min(first + half, vim.fn.line("$")), col = 0, leftcol = 0 })
  end)
  -- cleared a little later: CursorMoved fires after scheduled callbacks have run
  vim.defer_fn(function() vim.g.scrolling = nil end, 100)
end

local function mouse(key)
  return function()
    if key == "<LeftMouse>" then held = false end
    local mm, row = row_at_mouse()
    if not held and (key ~= "<LeftMouse>" or not mm) then return key end
    if not mm then
      held = false
      return ""
    end
    local place = require("minimap.codewindow")
    local first
    if key == "<LeftMouse>" then
      held, first = true, place.grab(row)
    else
      first = place.drag(row)
      if key == "<LeftRelease>" then
        held = false
        place.release()
      end
    end
    vim.schedule(function()
      if not api.nvim_win_is_valid(mm.parent_win) then return end
      api.nvim_set_current_win(mm.parent_win)
      if first then scroll_to(mm, first) end
    end)
    return ""
  end
end

-- On and off ----------------------------------------------------------------------------
-- Off stays off: codewindow reopens it on entering a buffer while auto_enable is set.

function M.on()
  require("minimap.codewindow").get_config().auto_enable = M.config.codewindow.auto_enable or true
  require("minimap.codewindow").open_minimap()
  vim.schedule(update)
end
function M.off()
  require("minimap.codewindow").get_config().auto_enable = false
  require("minimap.codewindow").close_minimap()
  vim.schedule(update)
end
function M.toggle()
  local ok, cw_win = pcall(require, "minimap.codewindow")
  local mm = ok and cw_win.get_minimap_window() or nil
  if mm and api.nvim_win_is_valid(mm.window) then M.off() else M.on() end
end

-- Setup ------------------------------------------------------------------------------

-- Runs once, from the plugin manager or init.lua, or else by itself (plugin/minimap.lua).
local ready = false
function M.setup(config)
  if ready then return end
  ready = true
  M.config = vim.tbl_deep_extend("force", M.config, vim.g.minimap or {}, config or {})
  local codewindow = require("minimap.codewindow")
  if M.config.codewindow.use_lsp == nil then M.config.codewindow.use_lsp = M.config.diagnostics end
  if M.config.codewindow.max_kb == nil then M.config.codewindow.max_kb = M.config.max_kb end
  codewindow.on_drawn = function() vim.schedule(update) end
  codewindow.setup(M.config.codewindow)
  if M.config.keybinds then codewindow.apply_default_keybinds() end

  local group = api.nvim_create_augroup("Minimap", {})
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = group, callback = callback, pattern = pattern })
  end
  local function highlight()
    api.nvim_set_hl(0, "CodewindowRangeLabel", { fg = M.config.label_color })
    api.nvim_set_hl(0, "MinimapGitAdd", { link = "Added", default = true })
    api.nvim_set_hl(0, "MinimapGitChange", { link = "Changed", default = true })
    api.nvim_set_hl(0, "MinimapGitDelete", { link = "Removed", default = true })
    api.nvim_set_hl(0, "MinimapSearch", { link = "Search", default = true })
  end
  highlight()
  on("ColorScheme", highlight)

  on("WinEnter", function()
    if not vim.w.minimap_filler then return end
    -- never park the cursor in the filler; hop back to the previous window
    vim.schedule(function()
      if not vim.w.minimap_filler then return end
      vim.cmd("wincmd p")
      if vim.w.minimap_filler then vim.cmd("wincmd h") end
    end)
  end)
  on("QuitPre", function()
    -- quitting the last real window: drop the filler so nvim actually exits
    local real = 0
    for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
      if api.nvim_win_get_config(w).relative == "" and not vim.w[w].minimap_filler then real = real + 1 end
    end
    local fw = filler_win()
    if real <= 1 and fw then pcall(api.nvim_win_close, fw, true) end
  end)
  on({ "WinScrolled", "WinResized", "VimResized", "BufEnter", "WinEnter", "CursorMoved", "TextChanged", "TextChangedI", "InsertLeave",
    "WinClosed", "CmdlineLeave", "DiagnosticChanged" },
    function()
      -- double-schedule so this runs after codewindow's own deferred redraw/recenter
      vim.schedule(function() vim.schedule(update) end)
    end)

  if M.config.git then
    local function read(event) git_read(event.buf, update) end
    on({ "BufEnter", "BufWritePost" }, read)
    -- the index can change outside the buffer: from a shell, or by staging in gitsigns
    on("FocusGained", function() git_read(api.nvim_get_current_buf(), update) end)
    on("User", function() git_read(api.nvim_get_current_buf(), update) end, "GitSignsChanged")
    on("BufWipeout", function(event) git_base[event.buf] = nil end)
  end

  -- :Minimap on|off|toggle
  api.nvim_create_user_command("Minimap", function(o)
    local action = ({ on = M.on, off = M.off, toggle = M.toggle, [""] = M.toggle })[o.args]
    if not action then return vim.notify(":Minimap on, off or toggle", vim.log.levels.ERROR) end
    action()
  end, { nargs = "?", complete = function() return { "on", "off", "toggle" } end })

  if M.config.mouse then
    for _, key in ipairs({ "<LeftMouse>", "<LeftDrag>", "<LeftRelease>" }) do
      vim.keymap.set({ "n", "v", "i" }, key, mouse(key), { expr = true, desc = "Minimap click/drag scroll" })
    end
  end

  -- set up after startup: the first buffer has been entered already
  if vim.v.vim_did_enter == 1 then
    for _, name in ipairs({ "MinimapOpen", "Minimap" }) do
      api.nvim_exec_autocmds("BufEnter", { group = name, buffer = api.nvim_get_current_buf() })
    end
  end
end

return M
