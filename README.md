# minimap-nvim

A minimap on Neovim's right edge, built on [codewindow.nvim](https://github.com/gorbit99/codewindow.nvim), with:

- **Real columns for it.** An empty split sits under the minimap, so text wraps before the minimap instead of running under it.
- **Line labels.** The border shows the source lines the minimap covers. The editor's first, last and cursor lines are labeled at their rows.
- **Click and drag.** Clicking or dragging on the minimap scrolls the editor. While it does, `vim.g.scrolling` is set, so plugins that care whether the cursor moved by scrolling ([svg-nvim](../svg-nvim)) can tell.

## Use

`:Minimap on`, `:Minimap off`, `:Minimap toggle` (or just `:Minimap`). Off stays off until you turn it on again.

## Install

Needs codewindow.nvim (and nvim-treesitter for colors).

```
ln -s ~/mystuff/Coding/minimap-nvim ~/.local/share/nvim/site/pack/plugins/start/minimap-nvim
```

## Configure

Set `vim.g.minimap` in `init.lua`; the defaults are at the top of `lua/minimap/init.lua`:

```lua
vim.g.minimap = {
  codewindow = { minimap_width = 20 }, -- passed to codewindow.setup
  keybinds = true,                     -- codewindow's <leader>m keys
  label_color = "#ffffff",
  mouse = true,                        -- click/drag to scroll
}
```
