-- codewindow.nvim (https://github.com/gorbit99/codewindow.nvim, commit a8e1750), changed for
-- this plugin and put in one file. Its license:
--
-- MIT License
--
-- Copyright (c) 2024 gorbit99
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
local M = {}

local api = vim.api
local highlighter = require("vim.treesitter.highlighter")

M.on_drawn = nil -- called after each drawing, which moves marks others have put on the minimap

local window = nil -- the minimap while it is open: { buffer, window, parent_win, focused, region }

local config = {
  active_in_terminals = false,
  auto_enable = false,
  exclude_filetypes = { "help" },
  max_lines = nil,
  max_minimap_height = nil,
  max_kb = 256, -- draw at most this much of the file at once, around the screen
  minimap_width = 20,
  use_lsp = true,
  use_treesitter = true,
  width_multiplier = 4,
  z_index = 1,
  show_cursor = true,
  screen_bounds = "lines",
  window_border = "single",
  relative = "win",
  events = { "TextChanged", "TextChangedI", "InsertLeave", "DiagnosticChanged", "FileWritePost" },
}

function M.get_config()
  return config
end

-- Text and cells --------------------------------------------------------------------

function M.buf_to_minimap(x, y)
  local minimap_x = math.floor((x - 1) / config.width_multiplier / 2) + 1
  local minimap_y = math.floor((y - 1) / 4) + 1
  return minimap_x, minimap_y
end

-- A minimap cell's character from its dots: 1, 2, 4 and 8 for the left ones, top to bottom,
-- and 16 to 128 for the right ones. (Braille's own order puts the bottom two last.)
local BRAILLE = {}
for flag = 0, 255 do
  local dots = 0
  for i, dot in ipairs({ 0x01, 0x02, 0x04, 0x40, 0x08, 0x10, 0x20, 0x80 }) do
    if bit.band(flag, bit.lshift(1, i - 1)) ~= 0 then dots = dots + dot end
  end
  BRAILLE[flag] = vim.fn.nr2char(0x2800 + dots)
end

-- Lines first (0-based) to last, without what is far past the minimap's width.
function M.get_lines(buffer, first, last)
  local lines = api.nvim_buf_get_lines(buffer, first, last, false)
  local most = config.minimap_width * config.width_multiplier * 2 * 4 -- 4 bytes to a character at most
  for i, line in ipairs(lines) do
    if #line > most then lines[i] = line:sub(1, most) end
  end
  return lines
end

-- Iterates over the characters of a line that are not white space, up to a column:
-- the byte each starts at, from 1, and the column it is in, from 0.
local function columns(line, tabstop, limit)
  local byte, col, size = 0, 0, #line
  return function()
    while byte < size and col < limit do
      byte = byte + 1
      local c = line:byte(byte)
      if c == 9 then
        col = col + tabstop - col % tabstop
      elseif c < 0x80 or c >= 0xC0 then -- not the rest of a UTF-8 character
        col = col + 1
        if c > 32 then return byte, col - 1 end
      end
    end
  end
end

-- The column of a byte, both as above; limit if it is past it.
function M.column(line, byte, tabstop, limit)
  local col = 0
  for i = 1, math.min(byte - 1, #line) do
    local c = line:byte(i)
    if c == 9 then col = col + tabstop - col % tabstop elseif c < 0x80 or c >= 0xC0 then col = col + 1 end
    if col >= limit then return limit end
  end
  return col
end

-- Where the minimap is scrolled to --------------------------------------------------
-- The box (the part of the file on the editor's screen)
-- goes from the minimap's top to its bottom as the editor goes from the file's start to its
-- end, and the minimap scrolls under it as needed. Clicking puts the box under the mouse
-- without moving the minimap (the anchor); from there it goes to either end just the same.
--
-- All in minimap rows (4 lines each), with fractions.

local hold -- while the mouse holds the box: { row, part }, the mouse's row and how far down the box it is, 0 to 1
local anchor -- { buffer, box, first }: the box is at row `box` when the editor's first row is `first`

local function measure(window)
  local parent = window.parent_win
  local top, bottom = vim.fn.line('w0', parent), vim.fn.line('w$', parent)
  local total = api.nvim_buf_line_count(api.nvim_win_get_buf(parent)) / 4
  local height = api.nvim_win_get_height(window.window)
  local size = math.min((bottom - top + 1) / 4, height)
  local last_first = math.max(total - size, 0)
  return {
    height = height, total = math.ceil(total), size = size, first = (top - 1) / 4,
    last_first = last_first, last_box = math.min(height - size, last_first),
  }
end

-- From x to y through (0, 0), the anchor and (x_end, y_end).
local function along(x, x_anchor, y_anchor, x_end, y_end)
  x = math.max(0, math.min(x, x_end))
  if not x_anchor or x_anchor <= 0 or x_anchor >= x_end then return x_end > 0 and x * y_end / x_end or 0 end
  if x <= x_anchor then return x * y_anchor / x_anchor end
  return y_anchor + (x - x_anchor) * (y_end - y_anchor) / (x_end - x_anchor)
end

local function current_anchor(window, m)
  if anchor and (anchor.buffer ~= api.nvim_win_get_buf(window.parent_win)
      or anchor.first >= m.last_first or anchor.box >= m.last_box) then
    anchor = nil
  end
  return anchor or {}
end

-- The minimap's first row, from 0, and the box's row in its window.
local function layout(window)
  local m = measure(window)
  local a = current_anchor(window, m)
  local box = along(m.first, a.first, a.box, m.last_first, m.last_box)
  -- the box's height changes with the lines that wrap: while held it stays under the mouse
  if hold then box = math.max(0, math.min(hold.row - hold.part * m.size, m.last_box)) end
  local top = math.max(0, math.min(math.floor(m.first - box + 0.5), m.total - m.height))
  if hold then anchor = { buffer = api.nvim_win_get_buf(window.parent_win), box = m.first - top, first = m.first } end
  return top, m.first - top, m
end

-- Scrolls the minimap to where it belongs.
local function place(window)
  if not api.nvim_win_is_valid(window.window) or not api.nvim_win_is_valid(window.parent_win) then return end
  local top, box, m = layout(window)
  local rows = api.nvim_buf_line_count(window.buffer)
  local center = math.max(1, math.min(math.floor(top + box + m.size / 2) + 1, rows))
  api.nvim_win_call(window.window, function()
    vim.fn.winrestview({ topline = top + 1, lnum = center, col = 0 })
  end)
end

-- The mouse went down on row `row` (from 0) of the minimap. Returns the editor's first line
-- to show, or nil to stay.
function M.grab(row)
  hold = nil
  local top, box, m = layout(window)
  row = row + 0.5
  if row >= box and row <= box + m.size then
    hold = { row = row, part = (row - box) / m.size }
    return nil
  end
  -- not right at the top or bottom of the minimap while there is more of the file that way
  local least = top > 0 and 1 or 0
  local most = m.last_box - (top + m.height < m.total and 1 or 0)
  box = math.max(least, math.min(row - m.size / 2, most))
  local first = math.min(top + box, m.last_first)
  anchor = { buffer = api.nvim_win_get_buf(window.parent_win), box = box, first = first }
  -- (past the end of a short file the box cannot get to the mouse; it is held by its edge)
  hold = { row = row, part = math.min(math.max((row - box) / m.size, 0), 1) }
  return math.floor(first * 4 + 0.5) + 1
end

-- The mouse, still down, is on row `row`. Returns the editor's first line to show.
function M.drag(row)
  hold.row = row + 0.5
  local m = measure(window)
  local a = current_anchor(window, m)
  return math.floor(along(hold.row - hold.part * m.size, a.box, a.first, m.last_box, m.last_first) * 4 + 0.5) + 1
end

-- The mouse went up. The editor may still have to scroll to where it left the box.
function M.release()
  local released = hold
  vim.defer_fn(function() if hold == released then hold = nil end end, 100)
end

-- Highlights ------------------------------------------------------------------------

local hl_namespace
local screenbounds_namespace
local cursor_namespace
local colored = {} -- see has_color

local function setup_highlights()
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
local function clear_rows(buffer, first, last)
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
      for byte in columns(line, tabstop, limit) do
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
    for byte, col in columns(line, tabstop, width * cell_width) do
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
local function color_region(window, lines, parsed)
  local region, minimap = window.region, window.buffer
  local buffer = region.buffer
  local count = api.nvim_buf_line_count(buffer)
  local job = {}
  window.color_job = job
  local function stopped()
    return window.color_job ~= job or not api.nvim_buf_is_valid(minimap) or not api.nvim_buf_is_valid(buffer)
      or not api.nvim_win_is_valid(window.parent_win) or api.nvim_win_get_buf(window.parent_win) ~= buffer
      or api.nvim_buf_line_count(buffer) ~= count -- changes inside lines are left to the next drawing
  end

  local parser, syntax
  local active = config.use_treesitter and highlighter.active[buffer]
  if active then
    parser = active.tree
    local range = { region.first, region.last }
    if not parsed and not parser:is_valid(false, range) then
      if vim.fn.has('nvim-0.11') == 1 then
        parser:parse(range, function(err)
          if not err then vim.schedule(function() if not stopped() then color_region(window, lines, true) end end) end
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
  local top = math.floor(vim.fn.line('w0', window.window) - 1)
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

local function display_screen_bounds(window)
  if screenbounds_namespace == nil then
    return
  end
  api.nvim_buf_clear_namespace(window.buffer, screenbounds_namespace, 0, -1)

  local topline = vim.fn.line('w0', window.parent_win)
  local botline = vim.fn.line('w$', window.parent_win)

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

  place(window)
end

local function display_cursor(window)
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
  local column = M.column(M.get_lines(buffer, cursor[1] - 1, cursor[1])[1] or '', cursor[2] + 1,
    vim.bo[buffer].tabstop, limit)
  local minimap_x, minimap_y = M.buf_to_minimap(math.min(column, limit - 1) + 1, cursor[1])

  minimap_x = minimap_x + 2 - 1
  minimap_y = minimap_y - 1

  if api.nvim_buf_is_valid(window.buffer) then
    api.nvim_buf_add_highlight(window.buffer, cursor_namespace, "Cursor", minimap_y, minimap_x * 3, minimap_x * 3 + 3)
  end
end

-- Drawing ---------------------------------------------------------------------------
-- Draws the source on the minimap, 4 lines to a row. A big file is drawn in part: up to
-- config.max_kb of text around the screen, and again around the new place once the
-- screen nears its edge (follow), so its size does not matter. The other rows are blank.

local severity = vim.diagnostic.severity

-- The error and warning columns of the minimap rows for lines first (0-based) to last,
-- by row from 1. Rows without either are left out.
local function get_lsp_errors(buffer, first, last)
  local rows = {}
  for _, d in ipairs(vim.diagnostic.get(buffer, { severity = { min = severity.WARN } })) do
    if d.lnum >= first and d.lnum < last then
      local row = math.floor((d.lnum - first) / 4) + 1
      rows[row] = rows[row] or { 0, 0 }
      local column = d.severity == severity.ERROR and 1 or 2
      rows[row][column] = bit.bor(rows[row][column], bit.lshift(1, (d.lnum - first) % 4))
    end
  end
  for row, flags in pairs(rows) do rows[row] = BRAILLE[flags[1]] .. BRAILLE[flags[2]] end
  return rows
end

-- The part of the file to draw, as 0-based lines: first, and one past the last.
local function choose_region(buffer, window)
  local total = api.nvim_buf_line_count(buffer)
  local bytes = api.nvim_buf_get_offset(buffer, total)
  local budget = config.max_kb * 1024
  if bytes <= budget then return 0, total end

  local top, bottom = vim.fn.line('w0', window.parent_win), vim.fn.line('w$', window.parent_win)
  local middle = api.nvim_buf_get_offset(buffer, math.floor((top + bottom) / 2) - 1)
  local first, last
  api.nvim_buf_call(buffer, function()
    first = vim.fn.byte2line(math.max(middle - budget / 2, 1))
    last = vim.fn.byte2line(math.min(middle + budget / 2, bytes))
  end)
  -- never less than what the minimap shows, and some room to scroll (lines can be very long)
  local room = api.nvim_win_get_height(window.window) * 4 * 2
  first = math.max(math.min(first, top - room) - 1, 0)
  if last < 1 then last = total end
  last = math.min(math.max(last, bottom + room), total)
  return first - first % 4, last
end

-- The minimap row for up to 4 lines.
local function draw_row(lines, from, tabstop)
  local cells = {}
  for i = 1, config.minimap_width do cells[i] = 0 end
  local limit = config.minimap_width * 2
  for dy = 0, 3 do
    local line = lines[from + dy]
    if not line then break end
    for _, col in columns(line, tabstop, limit * config.width_multiplier) do
      local x = math.floor(col / config.width_multiplier)
      local cell = math.floor(x / 2) + 1
      cells[cell] = bit.bor(cells[cell], bit.lshift(x % 2 == 0 and 1 or 16, dy))
    end
  end
  for i = 1, #cells do cells[i] = BRAILLE[cells[i]] end
  return table.concat(cells)
end

local function update_minimap(buffer, window)
  if not api.nvim_buf_is_valid(buffer or -1) or not api.nvim_win_is_valid(window.parent_win)
      or api.nvim_win_get_buf(window.parent_win) ~= buffer then
    return
  end
  local blank = BRAILLE[0]
  local blank_row = blank:rep(config.minimap_width + 4)
  local minimap, old = window.buffer, window.region
  local first, last = choose_region(buffer, window)
  local rows = math.max(math.ceil(api.nvim_buf_line_count(buffer) / 4), 1)

  api.nvim_set_option_value('modifiable', true, { buf = minimap })
  local function blank_rows(from, to, count)
    local text = {}
    for i = 1, count do text[i] = blank_row end
    if to ~= from then clear_rows(minimap, from, to) end
    api.nvim_buf_set_lines(minimap, from, to, false, text)
  end
  if not old or old.buffer ~= buffer then
    blank_rows(0, -1, rows)
  else
    local have = api.nvim_buf_line_count(minimap)
    if have < rows then blank_rows(have, have, rows - have) elseif have > rows then blank_rows(rows, have, 0) end
    -- what the last region had and this one has not
    local old_first, old_last = math.min(old.first / 4, rows), math.min(math.ceil(old.last / 4), rows)
    local new_first, new_last = first / 4, math.ceil(last / 4)
    local before, after = math.min(old_last, new_first), math.max(old_first, new_last)
    if old_first < before then blank_rows(old_first, before, before - old_first) end
    if after < old_last then blank_rows(after, old_last, old_last - after) end
  end
  window.region = { buffer = buffer, first = first, last = last }

  local tabstop = vim.bo[buffer].tabstop
  local lines = M.get_lines(buffer, first, last)
  local errors = config.use_lsp and get_lsp_errors(buffer, first, last) or {}
  local first_row, count = first / 4, math.ceil((last - first) / 4)
  local current = api.nvim_buf_get_lines(minimap, first_row, first_row + count, false)
  -- Only the rows that changed are written, so the others keep their colors until new ones are ready.
  local changed, from = {}, nil
  for i = 1, count + 1 do
    local row
    if i <= count then
      row = (errors[i] or blank:rep(2)) .. draw_row(lines, (i - 1) * 4 + 1, tabstop) .. blank:rep(2)
    end
    if row and row ~= current[i] then
      from = from or i
      changed[#changed + 1] = row
    elseif from then
      api.nvim_buf_set_lines(minimap, first_row + from - 1, first_row + i - 1, false, changed)
      changed, from = {}, nil
    end
  end
  api.nvim_set_option_value('modifiable', false, { buf = minimap })

  color_region(window, lines)
  display_cursor(window)
  display_screen_bounds(window)
  if M.on_drawn then M.on_drawn() end
end

-- Draws another part of a big file when the screen nears the edge of the one drawn.
local function follow(window)
  if not window or not window.region or not api.nvim_win_is_valid(window.parent_win)
      or not api.nvim_win_is_valid(window.window) then
    return
  end
  local buffer, region = api.nvim_win_get_buf(window.parent_win), window.region
  local room = api.nvim_win_get_height(window.window) * 4
  local top, bottom = vim.fn.line('w0', window.parent_win), vim.fn.line('w$', window.parent_win)
  if region.buffer ~= buffer
      or (region.first > 0 and top - room < region.first)
      or (region.last < api.nvim_buf_line_count(buffer) and bottom + room > region.last) then
    update_minimap(buffer, window)
  end
end

-- The window ------------------------------------------------------------------------

local defer = vim.schedule

local function show_screen_bounds()
  if pcall(display_screen_bounds, window) then return end
  defer(function()
    if not window then return end
    update_minimap(api.nvim_win_get_buf(window.parent_win), window)
    display_screen_bounds(window)
  end)
end

function M.toggle_focus()
  if not window then return end
  window.focused = not window.focused
  api.nvim_set_current_win(window.focused and window.window or window.parent_win)
end

-- Scrolls the editor by lines, when the cursor moves on the focused minimap.
local function scroll_parent_window(amount)
  api.nvim_win_call(window.parent_win, function()
    local top, bottom, total = vim.fn.line('w0'), vim.fn.line('w$'), vim.fn.line('$')
    if amount > 0 and bottom < total then
      vim.cmd.execute(('"normal! %d\\<C-e>"'):format(math.min(amount, total - bottom)))
    elseif amount < 0 and top > 1 then
      vim.cmd.execute(('"normal! %d\\<C-y>"'):format(math.min(-amount, top - 1)))
    end
  end)
  place(window)
  show_screen_bounds()
end

local augroup
local pending -- timer for an update

function M.close_minimap()
  if not window then return end
  if api.nvim_buf_is_valid(window.buffer) then
    api.nvim_buf_delete(window.buffer, { force = true });
  end
  if augroup then
    api.nvim_clear_autocmds({ group = augroup })
  end
  window = nil
end

-- The row the minimap starts at and its height: those of the empty split it covers, which is as
-- high as the screen, however the editor is split; before there is one, what it will get.
local function screen_column()
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.w[w].minimap_filler then
      local info = vim.fn.getwininfo(w)[1]
      return info.winrow - 1, info.height + info.winbar
    end
  end
  local tabline = vim.o.showtabline == 2 or (vim.o.showtabline == 1 and vim.fn.tabpagenr('$') > 1)
  local row = tabline and 1 or 0
  return row, vim.o.lines - row - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
end

local function get_window_config(current_window)
  local relative = config.relative
  local is_relative = config.relative == "win"
  local win = is_relative and current_window or nil
  local col = is_relative and api.nvim_win_get_width(current_window) or vim.o.columns - 1
  local row, minimap_height = 0, nil
  if is_relative then
    -- the editor's height, with its winbar if it has one
    minimap_height = vim.fn.winheight(current_window) + vim.fn.getwininfo(current_window)[1].winbar
  else
    row, minimap_height = screen_column()
  end
  if config.max_minimap_height then
    minimap_height = math.min(minimap_height, config.max_minimap_height)
  end

  return {
    relative = relative,
    win = win,
    anchor = "NE",
    width = config.minimap_width + 4,
    height = math.max(minimap_height - 2, 1),
    row = row,
    col = col,
    focusable = false,
    zindex = config.z_index,
    style = 'minimal',
    border = config.window_border,
  }
end

local function setup_minimap_autocmds(parent_buf, on_switch_window, on_cursor_move)
  augroup = api.nvim_create_augroup('CodewindowAugroup', {})

  if not api.nvim_buf_is_valid(parent_buf or -1) then return end
  api.nvim_create_autocmd({ 'WinScrolled' }, {
    buffer = parent_buf,
    callback = function()
      defer(function()
        if not window then return end
        follow(window)
        place(window)
        show_screen_bounds()
        if api.nvim_win_is_valid(window.window) then
          api.nvim_win_set_config(window.window, get_window_config(window.parent_win))
        end
      end)
    end,
    group = augroup,
  })
  api.nvim_create_autocmd(config.events, {
    buffer = parent_buf,
    callback = function()
      -- a few times a second while changes come in, not for every key
      if pending then return end
      pending = vim.defer_fn(function()
        pending = nil
        if window and api.nvim_win_is_valid(window.parent_win) then
          update_minimap(api.nvim_win_get_buf(window.parent_win), window)
        end
      end, 80)
    end,
    group = augroup,
  })

  if not api.nvim_buf_is_valid(window.buffer or -1) then return end
  api.nvim_create_autocmd({ 'BufWinLeave' }, {
    buffer = window.buffer,
    callback = function()
      defer(function()
        if not window then
          return
        end
        local new_buffer = api.nvim_get_current_buf()
        if api.nvim_win_is_valid(window.window) then
          api.nvim_win_set_buf(window.window, window.buffer)
        end
        if api.nvim_win_is_valid(window.parent_win) then
          api.nvim_win_set_buf(window.parent_win, new_buffer)
        end
        M.toggle_focus()
      end)
    end,
    group = augroup,
  })
  api.nvim_create_autocmd({ 'WinClosed' }, {
    buffer = window.buffer,
    callback = function()
      if window == nil then
        return
      end
      M.close_minimap()
    end
  })
  api.nvim_create_autocmd({ 'WinEnter', 'BufEnter' }, {
    callback = function(args)
      if args.buf == window.buffer then
        return
      end
      on_switch_window()
    end,
    group = augroup
  })

  api.nvim_create_autocmd({ 'VimLeavePre', 'SessionLoadPost' }, {
    callback = function()
      if window then
        M.close_minimap()
      end
    end
  })

  -- only render when `show_cursor` is on
  if config.show_cursor then
    api.nvim_create_autocmd({ 'CursorMoved' }, {
      buffer = window.buffer,
      callback = function()
        local topline = vim.fn.line('w0', window.parent_win)
        local botline = vim.fn.line('w$', window.parent_win)
        local center = math.floor((topline + botline) / 2 / 4)
        local row = api.nvim_win_get_cursor(window.window)[1] - 1
        local diff = row - center
        scroll_parent_window(diff * 4)
      end,
      group = augroup,
    })
    api.nvim_create_autocmd({ 'CursorMoved' }, {
      callback = function()
        on_cursor_move()
      end,
      group = augroup
    })
  end
end

local function should_ignore(current_window)

  local win_info = vim.fn.getwininfo(current_window)
  if not config.active_in_terminals and win_info[1].terminal == 1 then
    return true
  end

  if vim.bo.buftype ~= '' then
    return true
  end
  local filetype = vim.bo.filetype
  for _, v in ipairs(config.exclude_filetypes) do
    if v == filetype then
      return true
    end
  end
  return false
end

local function create_window(buffer, on_switch_window, on_cursor_move)
  local current_window = api.nvim_get_current_win()

  if should_ignore(current_window) then
    if window == nil then
      return nil
    else
      if api.nvim_win_is_valid(window.parent_win)
        and api.nvim_win_is_valid(window.window)
      then
        api.nvim_win_set_config(window.window, get_window_config(window.parent_win))
        return nil
      else
        M.close_minimap()
      end
    end
  end

  if window and api.nvim_get_current_buf() == window.buffer then
    return nil
  end

  local window_height = vim.fn.winheight(current_window)
  if window_height <= 2 then
    return nil
  end

  if window then
    if api.nvim_win_is_valid(window.window) then
      api.nvim_win_set_config(window.window, get_window_config(current_window))
    end

    window.parent_win = current_window
    window.focused = false
  else
    local minimap_buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(minimap_buf, 'CodeWindow')
    api.nvim_set_option_value("filetype", "Codewindow", { buf = minimap_buf })

    local minimap_win = api.nvim_open_win(minimap_buf, false, get_window_config(current_window))

    api.nvim_win_set_option(minimap_win, 'winhl',
      'Normal:CodewindowBackground,FloatBorder:CodewindowBorder')

    window = {
      buffer = minimap_buf,
      window = minimap_win,
      parent_win = api.nvim_get_current_win(),
      focused = false,
    }
  end

  if augroup then
    api.nvim_clear_autocmds({ group = augroup })
  end
  setup_minimap_autocmds(buffer, on_switch_window, on_cursor_move)

  return window
end

function M.get_minimap_window()
  return window
end

-- Opening it ------------------------------------------------------------------------

function M.open_minimap()
  local current_buffer = api.nvim_get_current_buf()
  local opened = create_window(current_buffer, function()
    defer(M.open_minimap)
  end, function()
    defer(function()
      if window then display_cursor(window) end
    end)
  end)

  if opened then update_minimap(current_buffer, opened) end
end

function M.toggle_minimap()
  if window then
    M.close_minimap()
  else
    M.open_minimap()
  end
end

function M.apply_default_keybinds()
  vim.keymap.set('n', '<leader>mo', M.open_minimap, { desc = 'Open minimap' })
  vim.keymap.set('n', '<leader>mf', M.toggle_focus, { desc = 'Toggle minimap focus' })
  vim.keymap.set('n', '<leader>mc', M.close_minimap, { desc = 'Close minimap' })
  vim.keymap.set('n', '<leader>mm', M.toggle_minimap, { desc = 'Toggle minimap' })
end

function M.setup(options)
  for k, v in pairs(options or {}) do config[k] = v end
  setup_highlights()

  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter' }, {
    group = api.nvim_create_augroup('MinimapOpen', {}),
    callback = function()
      local filetype = vim.bo.filetype
      local should_open = false
      if type(config.auto_enable) == 'boolean' then
        should_open = config.auto_enable
      else
        for _, v in ipairs(config.auto_enable) do
          if v == filetype then
            should_open = true
          end
        end
      end

      if config.max_lines then
        if api.nvim_buf_line_count(api.nvim_get_current_buf()) > config.max_lines then
          should_open = false
        end
      end

      if vim.bo.buftype == 'terminal' and not config.active_in_terminals then
        return
      end

      if should_open then
        defer(M.open_minimap)
      end
    end
  })
end

return M
