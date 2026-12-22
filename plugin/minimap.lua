-- vim.g.minimap, set in init.lua, configures it (see lua/minimap/init.lua).
if vim.g.loaded_minimap then return end
vim.g.loaded_minimap = true
require("minimap").setup(vim.g.minimap)
