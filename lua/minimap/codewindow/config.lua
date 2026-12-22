local M = {}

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

function M.get()
  return config
end

function M.setup(new_config)
  if new_config == nil then
    return config
  end
  for k, v in pairs(new_config) do
    config[k] = v
  end
  return config
end

return M
