-- Where the minimap is scrolled to. The box (the part of the file on the editor's screen)
-- goes from the minimap's top to its bottom as the editor goes from the file's start to its
-- end, and the minimap scrolls under it as needed. Clicking puts the box under the mouse
-- without moving the minimap (the anchor); from there it goes to either end just the same.
--
-- All in minimap rows (4 lines each), with fractions.
local M = {}

local api = vim.api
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
function M.place(window)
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
function M.grab(window, row)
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
function M.drag(window, row)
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

return M
