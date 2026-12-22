# controlk: agent context

A Telescope locator modelled on Qt Creator's Locator (Ctrl+K). One picker; a prefix and a space
selects a source. Lua, Neovim 0.10.4+ (CI: 0.10.4, 0.11.7, 0.12.7, stable), telescope.nvim, plenary.nvim.
The repository is github.com/hebercosfer/telescope-controlk.nvim. Open work is in TASKS.md.

## Layout

- `lua/telescope/_extensions/controlk.lua`: extension registration, `:Telescope controlk`.
- `lua/controlk/init.lua`: setup and open facade.
- `lua/controlk/config.lua`: defaults, validation, `prefix_map`. Prefixes live only here.
- `lua/controlk/parse.lua`: pure prompt parser. Longest prefix wins; a space must follow it.
- `lua/controlk/picker.lua`: the only Telescope adapter (dynamic finders, source switching in
  `on_input_filter_cb`, sorter pass-through, select action).
- `lua/controlk/util.lua`: `await` (plenary oneshot), `memo`, `hint`, `terminal`, `terminal_log`,
  `act`, `tag_items`, `stream` (each source's answer as it comes).
- `lua/controlk/cmake.lua`: CMake File API model reader, the project of Neovim's folder
  (`root_for`, `store_key`), the build folder resolver (`build_dir_for`), configure, CTest JSON
  parsing.
- `lua/controlk/cmake_store.lua`: the build folder saved per project, in
  `~/.controlk/cmake_build.json`.
- `lua/controlk/cmdline.lua`: command-line completion (`getcompletion`) and running a command line
  with its output and errors notified; shared by `:` and `lua`.
- `lua/controlk/cutie.lua`: geometry of the cutie style, pure Lua (`picker.lua` applies it).
- `lua/controlk/fullname.lua`: the selected row's file name for the preview's title, and the float
  that shows the whole row (text, detail, path) without a preview, both cut from the left;
  Telescope-free (`picker.lua` puts the name in the title, or says where the float goes).
- `lua/controlk/stream.lua`: the default view streamed, pure Lua: each source's rows handed over
  as it answers, in chunks, for the newest query only (`picker.lua` hands them to Telescope).
- `lua/controlk/preview.lua`: the saved value of a get/set source, pure Lua (`picker.lua` feeds it
  the selection).
- `lua/controlk/builtin.lua`: builtin sources (`find_files`, `lsp_definitions`, `colorscheme`…),
  functions of options that return a source, as `telescope.builtin` returns pickers.
- `lua/controlk/sources/*.lua`: one module per source. `sources/init.lua` is the registry.
- `tests/`: unit tests (plenary busted). `tests/integration/run.lua`: picker harness and fixtures.

## Rules that the design depends on

- The core is Telescope-free. Only `picker.lua` may require `telescope.*`. Keep it that way so a
  Snacks adapter stays possible.
- A source has one contract: `items(query, ctx, done)`. Items are plain tables: `text`, `detail`,
  `tag`, `path`, `lnum`, `col`, `bufnr`, `run`, `passthrough`, `hint`, `prompt`, `query`,
  `complete`, `pinned`, `value`, `preview` (lines for the preview window, for a row with no
  path); controlk sets `source` (the source id). A source must not assume a UI.
- Source fields besides `items`: `prefix`, `title`, `tag`, `on_select(value, item)` (after Enter
  acted), `help` (the tag Enter opens on a hint), `prefetch(ctx)` (a default source starts its slow
  work when the locator opens: `files`, `filesystem`).
- A source that sets a value also gives `get`, `set` and optionally `enable_preview`. `get(ctx)` is
  read once per activation (prefix typed, open, resume) and is the value restored (`set(saved)`)
  on leaving the source, on an empty selection and on any close without Enter; Enter sets the
  row's value (`value` or `text`). `preview.lua` keeps the saved value; `item.source` finds it.
- `query` and `complete` are the text after the prefix: Enter on a row with `query` (a folder in
  `f`) and Tab on a row with `query` or `complete` write it into the input; Tab on a row with
  `prompt` writes that (a prefix row only once something is typed). Tab does nothing on any other
  row.
- `prompt` means picking the item replaces the input with that text instead of acting (the `?`
  list, prefix suggestions). `pinned = true` means the item ranks before every unpinned item, in
  its own order (prefix suggestions).
- `passthrough = true` means the source already filtered the results (LSP server, shell, web,
  eval, filesystem while it browses a path; its fuzzy rows are not). Fuzzy matching must not
  drop them.
- Workspace-symbol sources need at least `lsp.min_query` characters. clangd caps an empty query at
  100 results, mostly from the standard library, so an empty query would mislead.
- Never `:edit` a file that is already open. It reloads the buffer and detaches its LSP clients.
  `util.act` uses `bufadd` and `nvim_set_current_buf` for that reason.
- Callbacks from `vim.system` and LSP handlers can run in a fast-event context. Anything that calls
  `vim.fn` or touches buffers must run on the main loop: wrap it in `vim.schedule`. `util.await`
  already does this.
- Do not patch upstream plugins (telescope, noice, nvim-lspconfig). Work around them in this code
  or report them.

## Commands

Unit tests (run from the repository root):

    nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ { minimal_init = 'tests/minimal_init.lua', sequential = true }"

Integration harness (needs clangd, cmake with Ninja, ctest; see the header of `tests/integration/run.lua`):

    SESSION=lsp    nvim --headless -u NONE --cmd "set rtp+=$PWD,$HOME/.local/share/nvim/lazy/telescope.nvim,$HOME/.local/share/nvim/lazy/plenary.nvim" -c "luafile tests/integration/run.lua"
    SESSION=config (same command)

Both must pass before a commit. The last recorded results: unit 373/373; LSP+CMake 165/165;
config 68/68; 0 deprecations. `make test` and `make test-integration` run the same suites; the second also runs
the deprecation check. Run single specs through the directory runner: `PlenaryBustedFile` ignores
`tests/minimal_init.lua` and loads the user's own config, so the deprecation hook is missing there.

Indentation is 2 spaces. Format Lua with stylua (`.stylua.toml`); `make lint` checks it.

## Commits

- Changes land on `main` by pull request, rebased (no merge commits), once CI is green.

## Other context

- The default key is `<leader>k`, not `<C-k>`: in Neovim, Ctrl+H/J/K/L move between splits.
