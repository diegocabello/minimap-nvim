local M = {}

local config = require("minimap.codewindow.config").get()
local utils = require("minimap.codewindow.utils")
local highlighter = require("vim.treesitter.highlighter")

local hl_namespace
local screenbounds_namespace
local cursor_namespace
local colored = {} -- see has_color

local api = vim.api

function M.setup()
  hl_namespace = api.nvim_create_namespace("codewindow.highlight")
  screenbounds_namespace = api.nvim_create_namespace("codewindow.screenbounds")
  cursor_namespace = api.nvim_create_namespace("codewindow.cursor")

  api.nvim_set_hl(0, "CodewindowBackground", { link = "Normal", default = true })
  api.nvim_set_hl(0, "CodewindowBorder", { fg = "#ffffff", default = true })
  api.nvim_set_hl(0, "CodewindowWarn", { link = "DiagnosticSignWarn", default = true })
  api.nvim_set_hl(0, "CodewindowError", { link = "DiagnosticSignError", default = true })
  api.nvim_set_hl(0, "CodewindowUnderline", { underline = true, sp = "#ffffff", default = true })
  api.nvim_set_hl(0, "CodewindowBoundsBackground", { link = "CursorLine", default = true })
  api.nvim_create_autocmd({ "ColorScheme", "Syntax" }, {
    group = api.nvim_create_augroup("MinimapColors", {}),
    callback = function() colored = {} end,
  })
end

-- Removes the marks on minimap rows; writing over the rows alone would keep them.
function M.clear(buffer, first, last)
  for _, ns in ipairs({ hl_namespace, screenbounds_namespace, cursor_namespace }) do
    api.nvim_buf_clear_namespace(buffer, ns, first, last)
  end
end

-- Colors ---------------------------------------------------------------------------
-- Each cell gets the group most of its characters are shown in: by treesitter when it
-- highlights the buffer, embedded languages included, else by :syntax. Worked out in
-- short slices, the rows on the screen first, so the editor never waits for it.

local SLICE = 4 -- ms of work before letting the editor go on
local ROWS = 16 -- minimap rows worked out at a time

-- Whether a group has a color of its own; one without leaves the color under it.
local function has_color(group)
  if colored[group] == nil then
    local id = vim.fn.synIDtrans(api.nvim_get_hl_id_by_name(group))
    colored[group] = vim.fn.synIDattr(id, 'fg') ~= '' or vim.fn.synIDattr(id, 'reverse') == '1'
  end
  return colored[group]
end

-- Every tree of a parser, the ones embedded in others after them, always in the same order.
local function each_tree(parser, visit)
  local trees = {}
  for _, tree in pairs(parser:trees()) do trees[#trees + 1] = tree end
  table.sort(trees, function(a, b)
    local _, _, a_byte = a:root():start()
    local _, _, b_byte = b:root():start()
    return a_byte < b_byte
  end)
  for _, tree in ipairs(trees) do visit(tree, parser:lang()) end
  local children = parser:children()
  local languages = vim.tbl_keys(children)
  table.sort(languages)
  for _, language in ipairs(languages) do each_tree(children[language], visit) end
end

-- groups[line][byte]: what lines first (0-based) to last are shown in, lines[1] being line `from`.
local function treesitter_groups(buffer, parser, lines, from, first, last)
  local groups = {}
  for row = first, last - 1 do groups[row] = {} end
  each_tree(parser, function(tree, language)
    local query = vim.treesitter.query.get(language, 'highlights')
    local root = tree:root()
    local root_first, _, root_last = root:range()
    if not query or root_last < first or root_first >= last then return end
    -- later captures go over earlier ones, as in the editor
    for id, node in query:iter_captures(root, buffer, first, last) do
      local name = query.captures[id]
      local group = '@' .. name .. '.' .. language
      if name:sub(1, 1) ~= '_' and has_color(group) then
        local start_row, start_col, end_row, end_col = node:range()
        for row = math.max(start_row, first), math.min(end_row, last - 1) do
          local line, line_groups = lines[row - from + 1] or '', groups[row]
          for byte = (row == start_row and start_col or 0) + 1, math.min(row == end_row and end_col or #line, #line) do
            line_groups[byte] = group
          end
        end
      end
    end
  end)
  return groups
end

local function syntax_groups(window, lines, from, first, last, tabstop)
  local groups = {}
  local limit = config.minimap_width * config.width_multiplier * 2
  api.nvim_win_call(window.parent_win, function()
    for row = first, last - 1 do
      local line, line_groups, previous, group = lines[row - from + 1] or '', {}, -1, nil
      for byte in utils.columns(line, tabstop, limit) do
        -- one lookup for each run of word characters, and one for each other character
        if byte ~= previous + 1 or not (line:find('^[%w_][%w_]', previous)) then
          local name = vim.fn.synIDattr(vim.fn.synID(row + 1, byte, 1), 'name')
          group = name ~= '' and has_color(name) and name or nil
        end
        line_groups[byte], previous = group, byte
      end
      groups[row] = line_groups
    end
  end)
  return groups
end

local function color_row(minimap, row, lines, from, groups, tabstop)
  local width, cell_width = config.minimap_width, config.width_multiplier * 2
  local counts, order = {}, {}
  for y = row * 4, row * 4 + 3 do
    local line, line_groups = lines[y - from + 1], groups[y]
    if not line or not line_groups then break end
    for byte, col in utils.columns(line, tabstop, width * cell_width) do
      local group = line_groups[byte]
      if group then
        local cell = math.floor(col / cell_width) + 1
        if not counts[cell] then counts[cell], order[cell] = {}, {} end
        if not counts[cell][group] then
          counts[cell][group] = 0
          table.insert(order[cell], group)
        end
        counts[cell][group] = counts[cell][group] + 1
      end
    end
  end
  api.nvim_buf_clear_namespace(minimap, hl_namespace, row, row + 1)
  local start, current
  for cell = 1, width + 1 do
    local best
    -- of groups with as many characters, the one that comes first in the text
    for _, group in ipairs(order[cell] or {}) do
      if not best or counts[cell][group] > counts[cell][best] then best = group end
    end
    if best ~= current then
      if current then
        -- two cells of diagnostics come first; every cell is a 3-byte braille character
        api.nvim_buf_set_extmark(minimap, hl_namespace, row, (start + 1) * 3, {
          end_col = (cell + 1) * 3, hl_group = current, priority = 4000,
        })
      end
      start, current = cell, best
    end
  end
  for column, group in ipairs({ 'CodewindowError', 'CodewindowWarn' }) do
    api.nvim_buf_set_extmark(minimap, hl_namespace, row, (column - 1) * 3, { end_col = column * 3, hl_group = group })
  end
end

-- Colors the region drawn, whose lines are given. A later call stops an earlier one.
function M.color(window, lines, parsed)
  local region, minimap = window.region, window.buffer
  local buffer = region.buffer
  local tick = api.nvim_buf_get_changedtick(buffer)
  local job = {}
  window.color_job = job
  local function stopped()
    return window.color_job ~= job or not api.nvim_buf_is_valid(minimap) or not api.nvim_buf_is_valid(buffer)
      or not api.nvim_win_is_valid(window.parent_win) or api.nvim_win_get_buf(window.parent_win) ~= buffer
      or api.nvim_buf_get_changedtick(buffer) ~= tick
  end

  local parser, syntax
  local active = config.use_treesitter and highlighter.active[buffer]
  if active then
    parser = active.tree
    local range = { region.first, region.last }
    if not parsed and not parser:is_valid(false, range) then
      if vim.fn.has('nvim-0.11') == 1 then
        parser:parse(range, function(err)
          if not err then vim.schedule(function() if not stopped() then M.color(window, lines, true) end end) end
        end)
        return
      end
      pcall(parser.parse, parser, range)
    end
  else
    syntax = vim.g.syntax_on and vim.b[buffer].current_syntax
  end

  local tabstop = vim.bo[buffer].tabstop
  local first_row, last_row = region.first / 4, math.ceil(region.last / 4) - 1
  local top = math.floor(utils.get_top_line(window.window) - 1)
  local start = first_row + math.floor(math.max(math.min(top, last_row) - first_row, 0) / ROWS) * ROWS
  local work = coroutine.create(function()
    local since = vim.uv.hrtime()
    for pass = 1, 2 do -- from the screen to the end, then what is before it
      for row = pass == 1 and start or first_row, pass == 1 and last_row or start - 1, ROWS do
        local first, last = row * 4, math.min((row + ROWS) * 4, region.last)
        local groups = {}
        if parser then
          groups = treesitter_groups(buffer, parser, lines, region.first, first, last)
        elseif syntax then
          groups = syntax_groups(window, lines, region.first, first, last, tabstop)
        end
        for r = row, math.min(row + ROWS - 1, last_row) do
          color_row(minimap, r, lines, region.first, groups, tabstop)
        end
        if vim.uv.hrtime() - since > SLICE * 1e6 then
          coroutine.yield()
          since = vim.uv.hrtime()
        end
      end
    end
  end)
  local function step()
    if stopped() then return end
    local ok, err = coroutine.resume(work)
    if not ok then return vim.notify('minimap: ' .. err, vim.log.levels.DEBUG) end
    if coroutine.status(work) ~= 'dead' then vim.defer_fn(step, 1) end
  end
  step()
end

function M.display_screen_bounds(window)
  if screenbounds_namespace == nil then
    return
  end
  api.nvim_buf_clear_namespace(window.buffer, screenbounds_namespace, 0, -1)

  local topline = utils.get_top_line(window.parent_win)
  local botline = utils.get_bot_line(window.parent_win)

  local difference = math.ceil((botline - topline) / 4) + 1

  local top_y = math.floor(topline / 4)

  if top_y > 0 and config.screen_bounds == "lines" then
    api.nvim_buf_add_highlight(
      window.buffer,
      screenbounds_namespace,
      "CodewindowUnderline",
      top_y - 1,
      6,
      6 + config.minimap_width * 3
    )
  end

  local bot_y = top_y + difference - 1
  local buf_height = api.nvim_buf_line_count(window.buffer)

  if bot_y > buf_height - 1 then
    bot_y = buf_height - 1
  end

  if bot_y < 0 then
    return
  end

  if config.screen_bounds == "lines" then
    api.nvim_buf_add_highlight(
      window.buffer,
      screenbounds_namespace,
      "CodewindowUnderline",
      bot_y,
      6,
      6 + config.minimap_width * 3
    )
  end

  if config.screen_bounds == "background" then
    for y = top_y, bot_y do
      api.nvim_buf_add_highlight(
        window.buffer,
        screenbounds_namespace,
        "CodewindowBoundsBackground",
        y,
        6,
        6 + config.minimap_width * 3
      )
    end
  end

  local center = math.floor((top_y + bot_y) / 2) + 1
  if api.nvim_win_is_valid(window.window) then
    api.nvim_win_set_cursor(window.window, { center, 0 })
  end
end

function M.display_cursor(window)
  if not config.show_cursor then
    return
  end

  if api.nvim_buf_is_valid(window.buffer) then
    api.nvim_buf_clear_namespace(window.buffer, cursor_namespace, 0, -1)
  end
  if not api.nvim_win_is_valid(window.parent_win) then
    return
  end
  local cursor = api.nvim_win_get_cursor(window.parent_win)

  local buffer = api.nvim_win_get_buf(window.parent_win)
  local limit = config.minimap_width * config.width_multiplier * 2
  local column = utils.column(utils.get_lines(buffer, cursor[1] - 1, cursor[1], config)[1] or '', cursor[2] + 1,
    vim.bo[buffer].tabstop, limit)
  local minimap_x, minimap_y = utils.buf_to_minimap(math.min(column, limit - 1) + 1, cursor[1])

  minimap_x = minimap_x + 2 - 1
  minimap_y = minimap_y - 1

  if api.nvim_buf_is_valid(window.buffer) then
    api.nvim_buf_add_highlight(window.buffer, cursor_namespace, "Cursor", minimap_y, minimap_x * 3, minimap_x * 3 + 3)
  end
end

return M
