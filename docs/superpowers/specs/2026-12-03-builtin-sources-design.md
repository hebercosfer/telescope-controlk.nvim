# Builtin sources: `require("controlk.builtin")`, like `telescope.builtin`

Asked for by the owner on 2026-12-03. Design for approval.

## Why

A controlk user source is an `items(query, ctx, done)` function. The owner's config has six, and
five repeat plumbing written by hand: files under a folder with `rg --files` (`nc`, `np`), an LSP
request at the cursor (`gd`, `gi`, and their `at_cursor` calls `client:request`, which breaks on
Neovim 0.10), and a colorscheme list with `get`/`set` (`th`). The owner wants controlk to work
like Telescope: a set of builtin functions, each configured by its options, that a user turns
into a prefix the way they map a Telescope builtin to a key. Only a genuinely special source,
like the owner's multigrep, stays hand-written. The docs must make the builtins easy to use.

An earlier idea, reading the rows of Telescope's own builtin pickers by intercepting
`pickers.new`, is dropped: it swaps a Telescope function at run time, ties the feature to
Telescope, and cannot reuse a builtin's Enter action anyway.

## Goals

- `require("controlk.builtin")`: functions named and configured like Telescope's builtins where
  that makes sense. Each takes an options table and returns a source table, the shape `sources`
  takes today, so builtins and hand-written sources mix, and one builtin can be used twice with
  different options (`nc` and `np` are both `find_files`).
- A new source field, `on_select(value, item)`, for every source: called after Enter has acted.
- A help chapter, `controlk-builtin`, with a section per builtin, and a README section.
- The owner's `controlk_sources.lua` rewritten with the builtins, and their colorscheme saved on
  Enter through `on_select` (dotfiles, not committed).

## Non-goals

- Changing the built-in prefixed sources (`p`, `s`, `cm`…) or their prefixes.
- Every Telescope builtin. The first set is below; others (git history, diagnostics, registers,
  quickfix…) come later, one at a time.
- Reading Telescope's builtin pickers (see Why).

## Anti-goals

- A builtin that works on only part of the CI matrix (Neovim 0.10.4, 0.11.7, 0.12.6; Telescope
  v0.1.9, v0.2.0, v0.2.2, master).
- Any builtin requiring `telescope.*`: they are core code, so a Snacks adapter gets them too.
- A typo in an option passing silently.

## Shared options and `on_select`

Every builtin takes `prefix`, `title`, `tag` (each builtin has a default title and tag) and
`on_select`. Its own options are listed with it. Any other key raises an error at the call,
naming the builtin and the key, so it shows at startup.

`on_select(value, item)` is a source field, so hand-written sources may use it too. controlk
calls it on the main loop after Enter has acted on a row of that source: after the row's `run`,
or the source's `set`, or the file opened / the jump made. It is not called for a preview, Esc,
leaving the source, a hint row, or Enter on a row that keeps the locator open (`prompt`,
`query`). `value` is the row's value (`value`, or `text`); each builtin documents what it is for
its rows. An error in `on_select` is notified at ERROR level. Config validation: a function or
nil.

## Two more source fields

- **`get(ctx)` and `set(value, ctx)`** receive the locator's `ctx` (`origin_buf`, `origin_win`,
  `root`…) as an extra argument. While the locator is open the current buffer is the prompt, so a
  source that reads or sets something of the buffer it was opened from (`filetypes`) needs it.
  Backward compatible: sources written for `get()`/`set(value)` ignore the argument.
  `preview.lua` gets `ctx` when a source becomes active and passes it on; `controlk-get-set` and
  its tests say so. *(Controller's call, from the builder check.)*
- **`help`**: a help tag. Enter on a hint row of the source, or on its empty list, opens it
  instead of `controlk-source-<id>`. Every builtin sets its own section
  (`controlk-builtin-find_files`…), so two `find_files` sources share it; a hand-written source
  may set one too. Public, validated as a string, documented with the other source fields.
  *(Controller's call.)*

## The builtins

Rows are fuzzy matched by what is typed after the prefix unless a builtin says otherwise. Every
list is built once per locator session and reused while the prompt changes. Problems show as a
hint row naming the source and the problem; Enter on a hint opens that builtin's help section,
as for any source.

### Files

- **`find_files(opts)`**: files under `cwd`. Options: `cwd` (path or `function(ctx)`, `~`
  expanded; default the project root), `find_command` (argv list printing one path per line;
  default `rg --files`, with `--hidden --glob !.git` when `hidden`, `--no-ignore` when
  `no_ignore`), `hidden`, `no_ignore`. Without rg and without `find_command`: `git ls-files
  --cached --others --exclude-standard` in a git work tree, else a hint "rg not found". Rows:
  `text` the path as printed, `path` joined to `cwd`. Value: the absolute path. Enter opens.
  Default title "Files in <cwd>" (with `~`), tag `file`.
- **`oldfiles(opts)`**: `v:oldfiles` that still exist. Option `cwd_only` (default false): only
  files under the project root. Rows: `text` the path relative to the root when under it, else
  with `~`. Value: the absolute path. Enter opens. Tag `old`.
- **`git_files(opts)`**: `git ls-files` in `cwd` (default the project root). Option
  `show_untracked` (default false) adds `--others --exclude-standard`. Hint outside a git work
  tree. Value: the absolute path. Enter opens. Tag `git`.

### LSP at the cursor

`lsp_definitions`, `lsp_implementations`, `lsp_type_definitions`, `lsp_references(opts)`: the
locations an LSP request returns at the cursor of the window the locator was opened from.
`lsp_references` takes `include_declaration` (default true). Rows: `text` the line's text,
`detail` `file:line:col`, `path`, `lnum`, `col`; not passthrough, so typing narrows the list,
and an empty prompt keeps the servers' order. Value: `"path:line:col"`. Enter jumps. Hints: no
attached client supports the method; nothing found. They must reuse `sources/lsp.lua`'s request
plumbing (`client_request`, position parameters with each client's encoding), which works on
Neovim 0.10 and 0.11+. Tags `def`, `impl`, `type`, `ref`.

### Vim lists

- **`colorscheme(opts)`**: the colorschemes `:colorscheme` completes. Options:
  `enable_preview` (default false), `ignore_builtins` (default false: hide the schemes shipped
  in `$VIMRUNTIME/colors`, as Telescope's option does). Built on `get`/`set`
  (`:h controlk-get-set`): the theme and 'background' are saved when the source becomes active,
  previews leave 'background' to the theme, and a restore puts both back. The row of the active
  theme is labelled "current". Enter applies the theme. Value given to `on_select`: the theme's
  name (a string). Tag `theme`.
- **`filetypes(opts)`**: the filetypes `:setfiletype` completes. Option `enable_preview`
  (default false): set the origin buffer's filetype as the selection moves. Built on
  `get`/`set` over the origin buffer's 'filetype'. Enter sets it. Value: the filetype. Tag `ft`.
- **`highlights(opts)`**: the highlight groups `:highlight` completes. Enter runs
  `:highlight <name>` in the origin window, showing its definition, as Telescope's does. Value:
  the group's name. Tag `hl`.
- **`keymaps(opts)`**: the normal-mode mappings, global and for the origin buffer, as
  `nvim_get_keymap`/`nvim_buf_get_keymap` list them. Normal mode only in this version: feeding an
  insert- or visual-mode lhs from normal mode would run the wrong mapping, so there is no
  `modes` option yet. *(Controller's call.)* Rows: `text` the lhs,
  `detail` the description, else the rhs. Enter closes the locator and feeds the lhs in the
  origin window with remapping, as Telescope's does. Value: the lhs. Tag `map`.
- **`completion(kind, opts)`**: any other completion type of `getcompletion()` whose candidates
  are all listed for an empty pattern (`option`, `command`, `event`, `augroup`, `compiler`…).
  The list is `getcompletion("", kind)`, built once and fuzzy matched; types that complete
  level by level (`runtime`, `file`, `dir`) only give their first level, and the docs say so
  and do not use them as examples. `kind` must be a string; an error from `getcompletion` (an
  unknown type, `tag` without a tags file) shows as a hint row. Requires `run(value, item)`, or
  `get` and `set` (then `enable_preview` works); without either it raises an error. Value: the
  candidate. Default title "Completion: <kind>", tag the kind. *(Controller's call.)*

## How it fits in

- Module: `lua/controlk/builtin.lua` (one function per builtin; shared option checking), with
  helpers it needs moved out of `sources/files.lua` and `sources/lsp.lua` rather than copied.
- Config: `on_select` and `help` kept and validated on user sources, like `get`/`set`.
- Picker: Enter's acting branch calls the row's source's `on_select` after acting. For a file
  or a jump, after `util.act`; for `set`, after `preview.apply`.
- The source table a builtin returns is validated by the same code as a hand-written source.

## The owner's config (dotfiles, not committed)

```lua
local builtin = require("controlk.builtin")
-- in extensions.controlk.sources:
nvim_config  = builtin.find_files({ prefix = "nc", title = "Neovim config files", tag = "config",
  cwd = vim.fn.stdpath("config") }),
nvim_plugins = builtin.find_files({ prefix = "np", title = "Neovim plugin files (lazy)",
  tag = "plugin", cwd = vim.fn.stdpath("data") .. "/lazy" }),
colorschemes = builtin.colorscheme({ prefix = "th", enable_preview = true,
  on_select = function(name) require("util.persist_colorscheme").save(name) end }),
lsp_definitions     = builtin.lsp_definitions({ prefix = "gd" }),
lsp_implementations = builtin.lsp_implementations({ prefix = "gi" }),
multigrep = require("util.multigrep").source,
```

`persist_colorscheme.lua` gains `save(name)` (theme and 'background' to the state file now);
its exit hook stays for themes chosen elsewhere (`:colorscheme`, `<leader>cl`).
`controlk_sources.lua` keeps only what the builtins do not cover, or goes away; the lazy spec
follows the feature branch while it is open.

## Docs

- vimdoc: chapter `controlk-builtin` after `controlk-custom-sources`: how a builtin becomes a
  prefix, the shared options and `on_select`, then a section per builtin
  (`controlk-builtin-find_files`, …): purpose, options table with defaults, what a row is, its
  value, what Enter does, an example. `controlk-custom-sources` opens with one line pointing to
  the builtins first. `on_select` added to the source fields there.
- README: "Builtin sources", the owner's config above as the example (multigrep shown as the
  hand-written one), before "Your own sources".
- CHANGELOG Unreleased: Added lines for `controlk.builtin` and `on_select`; the colorscheme line
  names `builtin.colorscheme`.
- CLAUDE.md: a layout line for `builtin.lua`; the source fields gain `on_select` and `help`;
  `get(ctx)`/`set(value, ctx)`.

## Tests

- Unit: option checking (unknown key, wrong types) for every builtin; `find_files` with a test
  `find_command` in a temporary folder, `cwd` as a function, `hidden`/`no_ignore` building rg's
  argv, the missing-command and failing-command hints; `oldfiles` with a stubbed `v:oldfiles`
  and `cwd_only`; `git_files` in a temporary repository and outside one; `colorscheme`'s
  `get`/`set` restoring theme and background, `ignore_builtins`; `filetypes`' get/set on a
  scratch buffer; `completion` requiring `run` or `get`/`set`; `on_select` validation in config.
- Harness, config session: `on_select` is called once after Enter, with the row's value, for a
  `set` source and for a file row, and not on Esc, preview, leaving the source or a hint;
  `find_files` with `cwd` on a fixture folder opens a file; `colorscheme` previews and restores;
  `filetypes` previews and restores; `keymaps` feeds a test mapping; `highlights` runs.
- Harness, LSP session: `lsp_definitions` at a known symbol jumps to it; `lsp_references` lists
  more than one row and narrows when typed; a method no client supports shows the hint.

## Approaches

- **A. Builtin functions with options, like `telescope.builtin` (chosen).** Familiar to
  Telescope users, reusable with different options, Telescope-free.
- **B. Makers** (`make.files`, `make.lsp`, `make.completion`): the same plumbing under generic
  names; the owner preferred builtins named like Telescope's.
- **C. Reading Telescope's builtin pickers** (`make.telescope_picker`): works on the CI's
  Telescope versions (spiked), but swaps `pickers.new` at run time, is Telescope-only, and
  cannot reuse the builtin's Enter action. Dropped.

## Left to the builder

- Internal helper names, and how `files.lua`/`lsp.lua` share code with `builtin.lua`.
- Exact hint texts, as long as each names the source and the problem.
- Default titles beyond those given.
