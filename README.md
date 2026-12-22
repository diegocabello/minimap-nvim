# minimap-nvim

![minimap-nvim: syntax colors, line numbers, click and drag, git changes, errors and search matches on the minimap](assets/minimap.gif)

A minimap on Neovim's right edge. One plugin, no dependencies. It is built on [codewindow.nvim](https://github.com/gorbit99/codewindow.nvim) by gorbit99, which is bundled, and adds:

- **Real columns for it.** An empty split sits under the minimap, so text wraps before the minimap instead of running under it.
- **Line labels.** The border shows the source lines the minimap covers. The editor's first, last and cursor lines are labeled at their rows.
- **Click and drag.** Clicking or dragging on the minimap scrolls the editor, and the box that shows your screen stays under the mouse. While it does, `vim.g.scrolling` is set, so other plugins can tell that the cursor moved by scrolling.
- **Git changes.** Added, changed and deleted lines are marked on the minimap's right edge as you type, compared with git's index (like `git diff`). On by default.
- **Search matches.** Highlighted on the minimap while the editor highlights them, so `:nohlsearch` clears both.
- **Errors and warnings.** Lines with diagnostics are marked on the minimap's left edge.
- **Fast in big files.** It draws only the part of a big file around you, and works out colors in the background, a few milliseconds at a time.

## Use

`:Minimap on`, `:Minimap off`, `:Minimap toggle` (or just `:Minimap`). Off stays off until you turn it on again.

## Install

Needs Neovim 0.10 or newer; tested on 0.12.1 and a 0.14 development build.

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ "diegocabello/minimap-nvim", opts = {} }
```

With `vim.pack` (Neovim 0.12 or newer), in `init.lua`:

```lua
vim.pack.add({ "https://github.com/diegocabello/minimap-nvim" })
```

By hand:

```sh
git clone https://github.com/diegocabello/minimap-nvim ~/.local/share/nvim/site/pack/plugins/start/minimap-nvim
```

It starts by itself; `setup()` is only needed to change options.

The minimap is colored like the text: by treesitter where its highlighting is on, embedded languages included, and by Vim's `:syntax` elsewhere. Git changes are not shown in files over 1 MB.

## Configure

Pass options as lazy.nvim's `opts`, or call `setup()` in `init.lua`. The defaults are at the top of `lua/minimap/init.lua`:

```lua
require("minimap").setup({
  codewindow = { minimap_width = 20 }, -- see lua/minimap/codewindow/config.lua
  keybinds = true,                     -- <leader>mo/mc/mm open, close, toggle; mf focus
  label_color = "#ffffff",
  mouse = true,                        -- click/drag to scroll
  git = true,                          -- show git changes; false turns them off
  search = true,                       -- highlight search matches
  diagnostics = true,                  -- show errors and warnings
  max_kb = 256,                        -- draw at most this much of a file at once
})
```

Or set `vim.g.minimap` to the same table.

The git colors are the highlight groups `MinimapGitAdd`, `MinimapGitChange` and `MinimapGitDelete`, which follow your color scheme's `Added`, `Changed` and `Removed`. Search matches use `MinimapSearch`, which follows `Search`.

## License

MIT. The bundled codewindow.nvim is MIT licensed too, copyright (c) 2024 gorbit99: see `lua/minimap/codewindow/LICENSE`.
