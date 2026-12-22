-- Draws the source on the minimap, 4 lines to a row. A big file is drawn in part: up to
-- config.max_kb of text around the screen, and again around the new place once the
-- screen nears its edge (M.follow), so its size does not matter. The other rows are blank.
local M = {}

M.on_drawn = nil -- called after each drawing, which moves marks others have put on the minimap

local minimap_hl = require('minimap.codewindow.highlight')
local minimap_err = require('minimap.codewindow.errors')
local utils = require('minimap.codewindow.utils')

local api = vim.api

-- The part of the file to draw, as 0-based lines: first, and one past the last.
local function choose_region(buffer, window, config)
  local total = api.nvim_buf_line_count(buffer)
  local bytes = api.nvim_buf_get_offset(buffer, total)
  local budget = config.max_kb * 1024
  if bytes <= budget then return 0, total end

  local top, bottom = utils.get_top_line(window.parent_win), utils.get_bot_line(window.parent_win)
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
local function draw_row(lines, from, config, tabstop)
  local cells = {}
  for i = 1, config.minimap_width do cells[i] = 0 end
  local limit = config.minimap_width * 2
  for dy = 0, 3 do
    local line = lines[from + dy]
    if not line then break end
    for _, col in utils.columns(line, tabstop, limit * config.width_multiplier) do
      local x = math.floor(col / config.width_multiplier)
      local cell = math.floor(x / 2) + 1
      cells[cell] = bit.bor(cells[cell], bit.lshift(x % 2 == 0 and 1 or 16, dy))
    end
  end
  for i = 1, #cells do cells[i] = utils.flag_to_char(cells[i]) end
  return table.concat(cells)
end

function M.update_minimap(buffer, window)
  if not api.nvim_buf_is_valid(buffer or -1) or not api.nvim_win_is_valid(window.parent_win)
      or api.nvim_win_get_buf(window.parent_win) ~= buffer then
    return
  end
  local config = require('minimap.codewindow.config').get()
  local blank = utils.flag_to_char(0)
  local blank_row = blank:rep(config.minimap_width + 4)
  local minimap, old = window.buffer, window.region
  local first, last = choose_region(buffer, window, config)
  local rows = math.max(math.ceil(api.nvim_buf_line_count(buffer) / 4), 1)

  api.nvim_set_option_value('modifiable', true, { buf = minimap })
  local function blank_rows(from, to, count)
    local text = {}
    for i = 1, count do text[i] = blank_row end
    if to ~= from then minimap_hl.clear(minimap, from, to) end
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
  local lines = utils.get_lines(buffer, first, last, config)
  local errors = config.use_lsp and minimap_err.get_lsp_errors(buffer, first, last) or {}
  local first_row, count = first / 4, math.ceil((last - first) / 4)
  local current = api.nvim_buf_get_lines(minimap, first_row, first_row + count, false)
  -- Only the rows that changed are written, so the others keep their colors until new ones are ready.
  local changed, from = {}, nil
  for i = 1, count + 1 do
    local row
    if i <= count then
      row = (errors[i] or blank:rep(2)) .. draw_row(lines, (i - 1) * 4 + 1, config, tabstop) .. blank:rep(2)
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

  minimap_hl.color(window, lines)
  minimap_hl.display_cursor(window)
  minimap_hl.display_screen_bounds(window)
  if M.on_drawn then M.on_drawn() end
end

-- Draws another part of a big file when the screen nears the edge of the one drawn.
function M.follow(window)
  if not window or not window.region or not api.nvim_win_is_valid(window.parent_win)
      or not api.nvim_win_is_valid(window.window) then
    return
  end
  local buffer, region = api.nvim_win_get_buf(window.parent_win), window.region
  local room = api.nvim_win_get_height(window.window) * 4
  local top, bottom = utils.get_top_line(window.parent_win), utils.get_bot_line(window.parent_win)
  if region.buffer ~= buffer
      or (region.first > 0 and top - room < region.first)
      or (region.last < api.nvim_buf_line_count(buffer) and bottom + room > region.last) then
    M.update_minimap(buffer, window)
  end
end

return M
