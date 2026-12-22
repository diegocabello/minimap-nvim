-- A minimap on the editor's right edge, from codewindow.nvim, with:
--   * real columns reserved for it (an empty split it covers), so text wraps before it;
--   * labels on its border: the source lines it covers, and the editor's first,
--     last and cursor lines at their rows;
--   * click and drag on it to scroll the editor.
-- vim.g.minimap configures it (before the plugin loads); see M.config.
local M = {}
local api = vim.api

M.config = {
  -- Passed to codewindow.setup.
  codewindow = {
    auto_enable = true,
    minimap_width = 20,
    use_treesitter = true,
    screen_bounds = "lines",
    show_cursor = true,
    use_git = false, -- no git add/delete column on the minimap's right edge
    -- pinned to the editor's right edge, over the filler split
    relative = "editor",
  },
  -- codewindow's own keys (<leader>m...).
  keybinds = true,
  -- The color of the border labels.
  label_color = "#ffffff",
  -- Click and drag on the minimap to scroll the editor.
  mouse = true,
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
  local ok, cw_win = pcall(require, "codewindow.window")
  local mm = ok and cw_win.get_minimap_window() or nil
  local want = mm ~= nil and api.nvim_win_is_valid(mm.window)
  local fw = filler_win()
  if not want then
    if fw then pcall(api.nvim_win_close, fw, true) end
    return
  end
  -- minimap outer width (codewindow pads width by 4, border adds 2); codewindow pins it one
  -- column in from the right edge, which offsets the separator column we don't count
  local width = require("codewindow.config").get().minimap_width + 4 + 2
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
  local ok, cw_win = pcall(require, "codewindow.window")
  if not ok then return end
  local mm = cw_win.get_minimap_window()
  if not mm or not api.nvim_win_is_valid(mm.window) or not api.nvim_win_is_valid(mm.parent_win)
      or not api.nvim_buf_is_valid(mm.buffer) then
    close_labels()
    return
  end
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
  local _, cur_y = require("codewindow.utils").buf_to_minimap(1, cur_line)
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
        width = #text, height = 1, focusable = false, style = "minimal",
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
  pcall(function() require("codewindow.config").get().window_border = border end)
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
-- set, so other plugins (svg-nvim) treat that cursor move as scrolling.

local dragging = false
local drag_top = 1

local function line_at_mouse()
  local ok, cw_win = pcall(require, "codewindow.window")
  if not ok then return nil end
  local mm = cw_win.get_minimap_window()
  if not mm or not api.nvim_win_is_valid(mm.window) or not api.nvim_win_is_valid(mm.parent_win) then
    return nil
  end
  local m = vim.fn.getmousepos()
  local pos = api.nvim_win_get_position(mm.window) -- outer top-left, border included
  local h, w = api.nvim_win_get_height(mm.window), api.nvim_win_get_width(mm.window)
  local row, col = m.screenrow - 1, m.screencol - 1
  if col < pos[2] or col > pos[2] + w + 1 then return nil end
  if not dragging and (row < pos[1] or row > pos[1] + h + 1) then return nil end
  local r = math.max(0, math.min(h - 1, row - pos[1] - 1))
  -- the minimap re-scrolls to follow the editor; hold its top steady while dragging
  local top = dragging and drag_top or vim.fn.line("w0", mm.window)
  return mm, top + r, top
end

local function scroll_to(mm, mm_line)
  local buf = api.nvim_win_get_buf(mm.parent_win)
  local target = math.min((mm_line - 1) * 4 + 1, api.nvim_buf_line_count(buf))
  vim.g.scrolling = true
  api.nvim_win_call(mm.parent_win, function()
    api.nvim_win_set_cursor(0, { target, 0 })
    vim.cmd("normal! zz")
  end)
  -- cleared a little later: CursorMoved fires after scheduled callbacks have run
  vim.defer_fn(function() vim.g.scrolling = nil end, 100)
end

local function mouse(key)
  return function()
    if key == "<LeftMouse>" then dragging = false end
    local mm, line, top = line_at_mouse()
    if key == "<LeftMouse>" then dragging, drag_top = mm ~= nil, top or 1 end
    if not dragging then return key end
    if key == "<LeftRelease>" then dragging = false end
    vim.schedule(function()
      if mm and api.nvim_win_is_valid(mm.parent_win) then
        api.nvim_set_current_win(mm.parent_win)
        scroll_to(mm, line)
      end
    end)
    return ""
  end
end

-- On and off ----------------------------------------------------------------------------
-- Off stays off: codewindow reopens it on entering a buffer while auto_enable is set.

function M.on()
  require("codewindow.config").get().auto_enable = M.config.codewindow.auto_enable or true
  require("codewindow").open_minimap()
  vim.schedule(update)
end
function M.off()
  require("codewindow.config").get().auto_enable = false
  require("codewindow").close_minimap()
  vim.schedule(update)
end
function M.toggle()
  local ok, cw_win = pcall(require, "codewindow.window")
  local mm = ok and cw_win.get_minimap_window() or nil
  if mm and api.nvim_win_is_valid(mm.window) then M.off() else M.on() end
end

-- Setup ------------------------------------------------------------------------------

local ready = false
function M.setup(config)
  M.config = vim.tbl_deep_extend("force", M.config, config or {})
  if ready then return end
  ready = true
  local codewindow = require("codewindow")
  codewindow.setup(M.config.codewindow)
  if M.config.keybinds then codewindow.apply_default_keybinds() end

  local group = api.nvim_create_augroup("Minimap", {})
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = group, callback = callback, pattern = pattern })
  end
  local function highlight() api.nvim_set_hl(0, "CodewindowRangeLabel", { fg = M.config.label_color }) end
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
  on({ "WinScrolled", "WinResized", "VimResized", "BufEnter", "WinEnter", "CursorMoved", "TextChanged", "InsertLeave", "WinClosed" },
    function()
      -- double-schedule so this runs after codewindow's own deferred redraw/recenter
      vim.schedule(function() vim.schedule(update) end)
    end)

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
end

return M
