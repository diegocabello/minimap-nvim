# minimap-nvim

A minimap on Neovim's right edge, built on [codewindow.nvim](https://github.com/gorbit99/codewindow.nvim), with:

- **Real columns for it.** An empty split sits under the minimap, so text wraps before the minimap instead of running under it.
- **Line labels.** The border shows the source lines the minimap covers. The editor's first, last and cursor lines are labeled at their rows.
- **Click and drag.** Clicking or dragging on the minimap scrolls the editor. While it does, `vim.g.scrolling` is set, so other plugins can tell that the cursor moved by scrolling.
- **Git changes.** Added, changed and deleted lines are marked on the minimap's right edge as you type, compared with git's index (like `git diff`). On by default.
- **Search matches.** Highlighted on the minimap while the editor highlights them, so `:nohlsearch` clears both.
- **Errors and warnings.** Lines with diagnostics are marked on the minimap's left edge.

## Use

`:Minimap on`, `:Minimap off`, `:Minimap toggle` (or just `:Minimap`). Off stays off until you turn it on again.

## Install

Needs codewindow.nvim, and nvim-treesitter on its `master` branch (codewindow uses a module that `main` no longer has).

```sh
mkdir -p ~/.local/share/nvim/site/pack/plugins/start
cd ~/.local/share/nvim/site/pack/plugins/start
git clone -b master https://github.com/nvim-treesitter/nvim-treesitter
git clone https://github.com/gorbit99/codewindow.nvim
git clone https://github.com/diegocabello/minimap-nvim
```

Then apply the fixes to codewindow.nvim (made against its commit `a8e1750`):

```sh
git -C codewindow.nvim apply ../minimap-nvim/patches/codewindow.patch
```

The minimap works without them, but they:

- color off-screen code and embedded languages (such as `<script>` in HTML) on newer Neovim versions;
- leave a blank row above the minimap only when the tabline is showing.

## Configure

Set `vim.g.minimap` in `init.lua`; the defaults are at the top of `lua/minimap/init.lua`:

```lua
vim.g.minimap = {
  codewindow = { minimap_width = 20 }, -- passed to codewindow.setup
  keybinds = true,                     -- codewindow's <leader>m keys
  label_color = "#ffffff",
  mouse = true,                        -- click/drag to scroll
  git = true,                          -- show git changes; false turns them off
  search = true,                       -- highlight search matches
  diagnostics = true,                  -- show errors and warnings
}
```

The git colors are the highlight groups `MinimapGitAdd`, `MinimapGitChange` and `MinimapGitDelete`, which follow your color scheme's `Added`, `Changed` and `Removed`. Search matches use `MinimapSearch`, which follows `Search`.

## License

MIT. `patches/codewindow.patch` modifies codewindow.nvim, which is MIT licensed, copyright (c) 2024 gorbit99.
