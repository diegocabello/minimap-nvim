-- Starts the minimap without a setup() call. Waits until startup is over (or, loaded
-- later, until the plugin manager is done), so setup() can be called with options first.
if vim.g.loaded_minimap then return end
vim.g.loaded_minimap = true
local function start() require("minimap").setup() end
if vim.v.vim_did_enter == 1 then
  vim.schedule(start)
else
  vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = start })
end
