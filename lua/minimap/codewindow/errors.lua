local M = {}

local utils = require 'minimap.codewindow.utils'

local severity = vim.diagnostic.severity

-- The error and warning columns of the minimap rows for lines first (0-based) to last,
-- by row from 1. Rows without either are left out.
function M.get_lsp_errors(buffer, first, last)
  local rows = {}
  for _, d in ipairs(vim.diagnostic.get(buffer, { severity = { min = severity.WARN } })) do
    if d.lnum >= first and d.lnum < last then
      local row = math.floor((d.lnum - first) / 4) + 1
      rows[row] = rows[row] or { 0, 0 }
      local column = d.severity == severity.ERROR and 1 or 2
      rows[row][column] = bit.bor(rows[row][column], bit.lshift(1, (d.lnum - first) % 4))
    end
  end
  for row, flags in pairs(rows) do rows[row] = utils.flag_to_char(flags[1]) .. utils.flag_to_char(flags[2]) end
  return rows
end

return M
