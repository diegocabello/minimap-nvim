local M = {}

local get_line = vim.fn.line
local exe = vim.cmd.execute
local api = vim.api

function M.buf_to_minimap(x, y)
  local config = require('minimap.codewindow.config').get()
  local minimap_x = math.floor((x - 1) / config.width_multiplier / 2) + 1
  local minimap_y = math.floor((y - 1) / 4) + 1
  return minimap_x, minimap_y
end

local braille_chars = "⠀⠁⠂⠃⠄⠅⠆⠇⡀⡁⡂⡃⡄⡅⡆⡇⠈⠉⠊⠋⠌⠍⠎⠏⡈⡉⡊⡋⡌⡍⡎⡏"
    ..
    "⠐⠑⠒⠓⠔⠕⠖⠗⡐⡑⡒⡓⡔⡕⡖⡗⠘⠙⠚⠛⠜⠝⠞⠟⡘⡙⡚⡛⡜⡝⡞⡟" ..
    "⠠⠡⠢⠣⠤⠥⠦⠧⡠⡡⡢⡣⡤⡥⡦⡧⠨⠩⠪⠫⠬⠭⠮⠯⡨⡩⡪⡫⡬⡭⡮⡯" ..
    "⠰⠱⠲⠳⠴⠵⠶⠷⡰⡱⡲⡳⡴⡵⡶⡷⠸⠹⠺⠻⠼⠽⠾⠿⡸⡹⡺⡻⡼⡽⡾⡿" ..
    "⢀⢁⢂⢃⢄⢅⢆⢇⣀⣁⣂⣃⣄⣅⣆⣇⢈⢉⢊⢋⢌⢍⢎⢏⣈⣉⣊⣋⣌⣍⣎⣏" ..
    "⢐⢑⢒⢓⢔⢕⢖⢗⣐⣑⣒⣓⣔⣕⣖⣗⢘⢙⢚⢛⢜⢝⢞⢟⣘⣙⣚⣛⣜⣝⣞⣟" ..
    "⢠⢡⢢⢣⢤⢥⢦⢧⣠⣡⣢⣣⣤⣥⣦⣧⢨⢩⢪⢫⢬⢭⢮⢯⣨⣩⣪⣫⣬⣭⣮⣯" ..
    "⢰⢱⢲⢳⢴⢵⢶⢷⣰⣱⣲⣳⣴⣵⣶⣷⢸⢹⢺⢻⢼⢽⢾⢿⣸⣹⣺⣻⣼⣽⣾⣿"

function M.flag_to_char(flag)
  return braille_chars:sub(flag * 3 + 1, (flag + 1) * 3)
end

-- Lines first (0-based) to last, without what is far past the minimap's width.
function M.get_lines(buffer, first, last, config)
  local lines = api.nvim_buf_get_lines(buffer, first, last, false)
  local most = config.minimap_width * config.width_multiplier * 2 * 4 -- 4 bytes to a character at most
  for i, line in ipairs(lines) do
    if #line > most then lines[i] = line:sub(1, most) end
  end
  return lines
end

-- Iterates over the characters of a line that are not white space, up to a column:
-- the byte each starts at, from 1, and the column it is in, from 0.
function M.columns(line, tabstop, limit)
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

function M.get_top_line(window)
  if window then
    return get_line('w0', window)
  end
  return get_line('w0')
end

function M.get_bot_line(window)
  if window then
    return get_line('w$', window)
  end
  return get_line('w$')
end

function M.get_buf_height(buffer)
  return api.nvim_buf_line_count(buffer)
end

function M.scroll_window(window, amount)
  if not api.nvim_win_is_valid(window) then
    return
  end

  api.nvim_win_call(window, function()
    if amount > 0 then
      local botline = M.get_bot_line()
      local buffer = api.nvim_win_get_buf(window)
      local height = M.get_buf_height(buffer)
      if botline >= height then
        return
      end
      local max_move_down = math.min(amount, height - botline)
      exe(string.format("\"normal! %d\\<C-e>\"", max_move_down))
    else
      amount = -amount
      if window == nil then
        return
      end
      local topline = M.get_top_line()
      if topline <= 1 then
        return
      end
      local max_move_up = math.min(amount, topline - 1)
      exe(string.format("\"normal! %d\\<C-y>\"", max_move_up))
    end
  end)
end

return M
