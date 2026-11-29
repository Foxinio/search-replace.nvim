# search&replace.nvim

Project-wide, occurrence-by-occurrence search and replace with Vim regex and
`:substitute` semantics in Telescope. The preview and edits use the same native
Neovim substitution operation.

## Requirements

- Neovim 0.10+
- [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim)
- [editable-telescope.nvim](https://github.com/foxinio/editable-telescope.nvim),
  with `editable_picker`, strict `args.split`, `args.format` and
  `args.normalize_root`. Opening the picker reports a clear error when
  editable-telescope is missing or too old.
- `rg` for ignore-aware file discovery only (a custom command may replace it)

## Setup

Install `foxinio/editable-telescope.nvim` as a dependency alongside Telescope.
For lazy.nvim, add both to this plugin's `dependencies` list:

```lua
dependencies = {
  "nvim-telescope/telescope.nvim",
  "foxinio/editable-telescope.nvim",
},
```

Both dependencies must be on the runtime path before opening this picker.
The `editable` Telescope extension loads automatically when first used; its
built-in pickers and global configuration are left unchanged.

```lua
require("search_replace").setup({
  search = {
    debounce = 100,
    max_results = 5000, -- picker display only; replace-all still uses every match
    hidden = false,
    ignored = false,
    globs = {},
    args = {}, -- additional file-discovery arguments, e.g. { "-t", "lua" }
    max_filesize = "1M", -- skip larger files (rg --max-filesize); false for no limit
    -- command = { "my-file-lister" }, -- newline-delimited output
  },
  preview = { context = 3 },
  display = { context = 40 }, -- characters shown around a match in the results
  replace = {
    confirm = true, -- ask before replacing all results across files...
    confirm_threshold = 50, -- ...or at least this many occurrences
    write = "unopened", -- or false / true, see below
  },
  mappings = {
    i = {
      replace_current = "<CR>",
      toggle_selection = "<Tab>",
      replace_selected_or_all = "<C-y>",
      undo_last = "<C-z>",
      change_root = "<C-s>", -- insert and normal mode
      edit_search_args = "<C-a>", -- insert and normal mode
    },
    n = {
      replace_current = "<CR>",
      toggle_selection = "<Tab>",
      replace_selected_or_all = "<C-y>",
      undo_last = "<C-z>",
    },
  },
})
```

Open with `:SearchReplace [cwd]`, `require("search_replace").open({ cwd = ... })`,
or after `require("telescope").load_extension("search_replace")`:

```vim
:Telescope search_replace
```

Press `<C-s>` to edit the search root (with directory completion), or `<C-a>`
to edit `rg` file-discovery flags. Both close the picker, open `vim.ui.input`,
and reopen with your search/replacement prompt intact. Canceling preserves the
settings. Changing settings clears selections and discovers files again. The
root and additional flags appear in the title; settings last for this session.

For example, enter `-g '*.lua' -g '!vendor/**' --hidden` to include Lua files,
skip the vendor directory, and include hidden files. Quoting and backslash
escapes group arguments; no shell commands or expansions run.
Ripgrep's precedence rules apply: positive globs can include files normally
excluded by hidden-file or ignore rules.

Supported flags are `-g`/`--glob`, `--iglob`, `--hidden`, `--no-hidden`,
`--no-ignore`, `--ignore`, `-t`/`--type`, `-T`/`--type-not`, `-L`/`--follow`,
`--no-follow`, `--max-depth`, and `--max-filesize`. Long value options also accept
`--option=value`. Inverted globs exclude files or directories. Unsupported flags
and invalid arguments appear in the preview with no search results; press
`<C-a>` to correct them. Content-search flags are unavailable because Neovim,
rather than `rg`, performs matching. Custom discovery commands support root
editing but cannot use the argument editor (clear its input to dismiss the error).

Per-picker search settings override setup defaults without changing other pickers:

```lua
require("search_replace").open({
  cwd = "~/project",
  search = { globs = {}, args = { "-g", "*.lua", "-g", "!vendor/**" } },
})
```

List overrides replace defaults. Additional arguments follow the existing
`hidden`, `ignored`, and `globs` settings; clearing the editor removes only the
additional arguments.

The normally editable prompt uses Vim-style delimiter syntax:

```vim
/pattern/replacement/g
#pattern#replacement#
```

Any single-byte, non-alphanumeric delimiter except `\`, `"`, and `|` works.
Escape a delimiter with `\`; that command-level escape is removed before the
pattern or replacement reaches Vim. The first delimiter starts live search, and
the second starts replacement preview, so `/foo/` is a valid empty replacement.
The closing delimiter is optional unless flags follow it. The only flag is `g`.

Each match, including several matches on one line, is a separate picker entry.
Without `g`, `<CR>` replaces only the current occurrence; with `g`, targeting any
occurrence replaces every match on its line. Before a replacement is typed
(`/pattern`), `<CR>` opens the occurrence instead. `<Tab>` toggles selection.
`<C-y>` replaces selected occurrences, or all current results when nothing is
selected (including results beyond `max_results` that are not displayed).
Replacing all results asks for confirmation when it touches more than one file
or at least `replace.confirm_threshold` occurrences; set `replace.confirm =
false` to skip it. After each replacement a message reports how many
occurrences and files changed, how many files were written,
and any skipped or failed ones.

Where edits go depends on `replace.write`:

- `"unopened"` (default): files without a loaded buffer are edited directly on
  disk. No buffer is created, so no LSP, treesitter or swap-file prompt gets
  involved, and line endings (including CRLF), a missing final newline and file
  permissions are preserved. Open buffers are edited in place and left modified.
- `false`: every file is loaded into a buffer and left unsaved (the previous
  behaviour).
- `true`: like `"unopened"`, and open buffers that had no unsaved changes
  before the replacement are written too. Buffers with unsaved changes are
  never written.

`<C-z>` in the picker, `:SearchReplaceUndo`, or `require("search_replace").undo()`
reverts the last replacement run in every file it changed: disk files get their
exact original bytes back, buffers undo the run's single undo step (and are
written again if the run wrote them). A file or buffer changed again since is
left alone and reported. The last 20 runs can be undone one after another.

Selections survive result refreshes: replacing other occurrences (even on the
same line), partial results arriving during a search, and the full search that
follows a stale match all keep them. Changing the pattern clears them, as do
edits that change how many matches a selected line has or split its file's
lines.

The same keys work in normal mode (`mappings.n`); set a key to `false` to leave
it unmapped. `<C-y>` accepts like in the completion menu, and `<C-r>` is left
alone so `<C-r>"` and Telescope's `<C-r><C-w>` still insert text into the
prompt.

The results title shows progress and totals: `Searching… 120 matches so far`,
then `342 matches in 17 files`, with `(showing 5000)` when the list is capped.
Each result shows up to `display.context` characters around its match, with the
match highlighted, so very long lines stay readable.

## Behavior

- 'ignorecase' and 'smartcase' apply as they do for `/` and `:s`: with both
  set, a pattern containing an uppercase letter matches case-sensitively.
- Matching uses `matchstrpos()` and replacement uses `substitute()` with the
  same Vim pattern. Effective `\zs`/`\ze` ranges, captures, magic/case modifiers,
  UTF-8 byte positions, and zero-width matches therefore retain Vim semantics.
- When `rg` reports errors for some paths (a broken symlink with `-L`, an
  unreadable directory) but still lists the others, those files are searched;
  the skipped paths are shown once in a warning and counted in the results title.
- `rg --files --null` only discovers files. Loaded buffers, including unsaved
  changes, override disk contents for discovered files. Excluded files and new
  files absent from discovery are not searched, even if open in a buffer.
- Bulk operations are planned before editing, reject overlap, validate original
  lines, and apply from later positions to earlier positions. Edits in each
  buffer are joined into one undo block where Neovim permits it.
- Invalid patterns appear in the picker. Stale occurrences are skipped and the
  search refreshes. Search generations cancel and discard obsolete work.
- Binary disk files are ignored. Multiline patterns (literal newlines, `\n` or
  `\_` atoms) are rejected in this release; `[^\n]` is allowed. Replacement `\r` may create lines.

Run domain tests with `make test`, discovery tests with `make integration`,
Telescope UI checks with `make smoke`, or all of them with `make check`.
Dependencies (Telescope, Plenary, editable-telescope) load from lazy.nvim's
plugin directory, or from `DEPS_DIR` (`make deps check DEPS_DIR=.deps` clones
them, as CI does). Set `EDITABLE_TELESCOPE_PATH` to test against a different
editable-telescope checkout, for example:

```sh
EDITABLE_TELESCOPE_PATH=../editable-telescope.nvim make test integration smoke
```

## TODO

- `i` and `I` substitute flags
- Separate search-pattern and replacement histories
- Empty-pattern reuse
- Previous-replacement reuse
- Safe, non-mutating `\=` replacement expressions
- Multiline patterns
- Combined preview for multiple selected entries
