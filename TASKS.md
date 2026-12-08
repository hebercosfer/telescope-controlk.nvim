# controlk: roadmap

Open work, roughly in order of value. Changes go on `feature/` or `bugfix/` branches and land on
`main` by pull request, rebased (no merge commits), once CI is green. What is done is in
`CHANGELOG.md` and in the git history.

## Next

- **T7. Stream the default view.** The default view lists its sources together, once each has
  answered. Show each source's rows as they arrive instead. Acceptance: on a repository with
  about 10k files, the first rows appear before the slowest source has answered, and the
  existing tests pass.
- **T10. Included files.** A source listing the files the current file includes. clangd does not
  return includes from `workspace/symbol`; the options are `textDocument/documentLink` per file,
  or parsing `#include` lines. Write a feasibility note first, then implement the chosen way.
- **T14. Prefix icons.** When a prefix and a space are typed, show a Nerd Font icon for that
  source: a CMake icon for the CMake sources, a class symbol for classes, a globe for web search,
  and one for every other prefix. The icon belongs to the source, as a field next to `tag`, so
  the Telescope adapter and a future Snacks adapter can both draw it, and a user without a Nerd
  Font can turn it off. Acceptance: each default prefix has an icon, the prefix list shows them,
  and turning icons off leaves the text-only rows.
- **T22. Prefix badge in the prompt.** Once a prefix and its space are typed (`c Widget`), show
  the source's tag in its own colour in their place, with the prefix text hidden. Display only:
  the prompt still holds `c Widget`. Deleting back past the space shows the prefix text again.
  noice.nvim does this for the command line by drawing it itself; Telescope's prompt is a buffer,
  so here it is an extmark that conceals `prefix .. " "` (conceallevel 2, concealcursor "i" on
  the prompt window) with inline virtual text (Neovim 0.10+) for the tag. `parse.lua` already
  says whether a prefix and its space match. Pairs with T14: the icon when icons are on, the tag
  otherwise. Telescope-specific, so it lives in `picker.lua`. Acceptance: harness checks that
  `c Widget` shows the badge and still searches classes, that the cursor stays where it was
  typed, and that deleting the space shows `c` again.
- **T23. Builtin sources: the follow-ups from #36's review.** `oldfiles` reads `v:oldfiles`
  and checks each file on disk on every keystroke; compute the list once per activation with
  `util.memo`, as the other builtins do. `colorscheme` re-applies its `ignore_builtins` filter on
  every keystroke; filter once, inside the memoized list. `util.memo` marks an entry ready only
  when `compute` finishes, so a `cwd` function that raises, or a request that fails to send,
  leaves that list empty until the locator is reopened; finish the entry with a hint instead.
  Say plainly in the doc that the `filetypes` preview sets 'filetype', which runs the FileType
  autocommands. Acceptance: unit specs for a raising `cwd` (a hint, then a working list once it
  stops raising) and for `oldfiles` read once per activation; the existing tests pass.
- **T24. Fuzzy file search in `f`, and so in the default view.** `f` lists one directory and
  keeps the entries whose name starts with what was typed (case-insensitive,
  `lua/controlk/sources/filesystem.lua`), so a name has to be typed from its first letter, one
  folder at a time. The owner wants files found as Telescope's `find_files` finds them (their
  `<leader>ff`): fuzzy, across the tree, so `f wdgt` finds `src/widget.h`. Decided by the owner on
  2026-12-08: the default view, text with no prefix, stays `f` under the hood, so it becomes
  fuzzy through the same change. It already is: `default_sources = { "filesystem", "lines" }`
  names the `f` source, and `lines` keeps the jump to a number. Until then
  `default_sources = { "files", "lines" }` gives a fuzzy default from `p`'s source. To settle at
  the brainstorm: `p` already fuzzy-matches the project's files (`rg --files` from the project
  root), so what do `f` and `p` still differ in, or do they merge; fuzzy from which root (the
  project root, as `p`, or Neovim's cwd, as `find_files`); and whether browsing survives for a
  typed path (`src/`, `~/notes/`, `/etc/`), which `find_files` does not do. Acceptance: harness
  checks for a fuzzy hit several folders down with `f` and with no prefix, and for a number still
  jumping to its line.
- **T11. Snacks adapter.** Add `lua/controlk/snacks.lua`. Sources stay unchanged; the adapter
  maps `items(query, ctx, done)` to a Snacks `finder(opts, ctx)`. Acceptance: the prefixes work
  the same way, and the LSP session's counts match the Telescope run.

## After the first release

- **T16. Visual selection into the locator.** In visual mode, `<leader>k` followed by a prefix
  key opens the locator with that prefix and the selected text as the query, the text selected
  in the prompt, so it can be searched as is or typed over. Example: select `Widget`, press
  `<leader>k` then `c`: the prompt reads `c Widget`. Decide how the prefix key is read (one
  `getcharstr()` after the mapping, or a mapping per prefix) and what happens with a multi-line
  selection. Acceptance: harness checks for a one-word selection with `c` and `s`, and the plain
  `<leader>k` in normal mode is unchanged.

## Known limitations

- Right after `:Telescope resume`, the "current" label of a source with `get` and `set` shows
  the value from before the last Enter until the first keystroke. Restoring is right; only the
  label lags, because resume paints Telescope's cached rows.
- clangd returns a class and its constructor as two workspace symbols, and the picker shows
  both. Grouping them is open.
- The file system browser does not create files, which Qt Creator's locator does.
- The picker title is fixed to "Locator".
- Windows: CI does not run the rows that open a terminal (`!`, `cm` builds, `ct` tests). On the
  Windows runner, headless Neovim segfaults at random while a terminal job ends, before
  controlk touches the buffer, so the harness skips those checks there. The command `!` sends is
  still unit-tested. They have not been tried on Windows with a UI yet.
- Telescope bug, not controlk's: when a resize makes the screen too narrow for the preview,
  Telescope raises `pickers.lua:204: attempt to index field 'preview' (a nil value)`, with every
  style, `default` included. It is not patched here; it belongs upstream in telescope.nvim.
