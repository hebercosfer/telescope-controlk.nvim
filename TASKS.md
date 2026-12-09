# controlk: roadmap

Open work, in the order to do it. Changes go on `feature/` or `bugfix/` branches and land on
`main` by pull request, rebased (no merge commits), once CI is green. What is done is in
`CHANGELOG.md` and in the git history.

**The rule:** the next release, 0.3, takes only the Must and Should items below, in this order.
Work the list from the top. A new item that is a must or a should goes in at its place in the
order; anything else goes to the end of the Backlog. Where an item says "decide with" another, do
both designs in one brainstorm.

## 0.3, must do

- **T24. Fuzzy file search in `f` and in the default view, with the prefixes still shown.** `f`
  lists one directory and keeps the entries whose name starts with what was typed
  (case-insensitive, `lua/controlk/sources/filesystem.lua`), so a name has to be typed from its
  first letter, one folder at a time. The owner wants files found as Telescope's `find_files`
  finds them (their `<leader>ff`): fuzzy, across the tree, so `f wdgt` finds `src/widget.h`. The
  default view, text with no prefix, should find files the same way, but it is not simply `f`: it
  also keeps the prefix information, as `? text` lists the prefixes it names before the help
  (the owner, 2026-12-08, correcting this task's first version). Today the default view has two
  layers (`run_default` in `lua/controlk/picker.lua`): while the text could still become a
  prefix it shows only prefix suggestions (`c` gives `c`, `cm`, `cmo`, `ct`, and no files), and an
  empty prompt lists every prefix; only text that can become no prefix reaches
  `default_sources = { "filesystem", "lines" }`. With fuzzy search that hides every file whose
  name starts with `c`, `m`, `p`, and so on. Until then `default_sources = { "files", "lines" }`
  gives a fuzzy default from `p`'s source, with the prefix layer as it is. To settle at the
  brainstorm: how the prefixes show next to the files (the lean: the prefix rows the text names,
  pinned above the file results, as in `? text`); what `f` and `p` still differ in, or whether
  they merge; fuzzy from which root (the project root, as `p`, or Neovim's cwd, as
  `find_files`); and whether browsing survives for a typed path (`src/`, `~/notes/`, `/etc/`),
  which `find_files` does not do. Acceptance: harness checks for a fuzzy hit several folders down
  with `f` and with no prefix, for the matching prefixes listed above the files in the default
  view, and for a number still jumping to its line.

- **T25. CMake build folder, per project, for `cm`, `cmo` and `ct`.** `cmake.build_dir` is one
  string for every project (absolute, or relative to the CMake root; `lua/controlk/cmake.lua`).
  Without it, controlk looks only under the project root: `build*`, `cmake-build-*` and
  `build/*`, the first with a `CMakeCache.txt`. A project that builds outside its tree, as the
  owner's do, gets no `cm`, `cmo` or `ct`. `ct` takes its folder from the same place as `cm`
  (`state.build_dir` after `load_model`, then `ctest --test-dir`), so one setting covers the
  three; the owner wants it configurable for ctest too, and per project, not only in the global
  config. To settle at the brainstorm: a function `build_dir(ctx)`, as `find_files` takes for
  `cwd`; a per-project file, or CMake's own presets (`binaryDir` in `CMakePresets.json` or
  `CMakeUserPresets.json`); or asking once and remembering the folder per project root. Two
  places read the search by itself and must follow the setting: `find_root` picks the CMake root
  by the build folders under it, and `:checkhealth` looks for `compile_commands.json` only under
  the root. Acceptance: harness checks that `cm` lists targets and `ct` lists tests for a build
  folder outside the project, set the new way, and that two projects get two folders.

- **T23. Builtin sources: the follow-ups from #36's review.** `oldfiles` reads `v:oldfiles`
  and checks each file on disk on every keystroke; compute the list once per activation with
  `util.memo`, as the other builtins do. `colorscheme` re-applies its `ignore_builtins` filter on
  every keystroke; filter once, inside the memoized list. `util.memo` marks an entry ready only
  when `compute` finishes, so a `cwd` function that raises, or a request that fails to send,
  leaves that list empty until the locator is reopened; finish the entry with a hint instead.
  Say plainly in the doc that the `filetypes` preview sets 'filetype', which runs the FileType
  autocommands. Acceptance: unit specs for a raising `cwd` (a hint, then a working list once it
  stops raising) and for `oldfiles` read once per activation; the existing tests pass.

- **T26. Show the full name of the selected row.** A row longer than the list is wide is cut off
  (`make_entry` in `lua/controlk/picker.lua` builds `tag  text  detail`, and the list window
  clips it), so a long nested path or symbol name cannot be read, and with cutie's 60-column
  list that happens often. Decided with the owner on 2026-12-09: the full name is always the
  title of the preview window, following the selection; "Locator" is not touched. Without a
  preview, the whole name shows in a floating window on the selected row, running out of the
  list's right edge over the editor (the owner's idea, option A). Design:
  `docs/superpowers/specs/2026-12-09-selected-row-title-design.md`. Acceptance: harness checks
  that a row wider than the list shows its full name in the preview's title, that it follows the
  selection, and that it does so in the default and cutie styles.

## 0.3, should do

- **T27. Tab completes the input with the selected row.** In the file browser (`f`, and the
  default view where it browses), Tab should bring the selected row's value into the input, as a
  shell completes a name: with a folder selected, the input becomes that path with its slash and
  the list shows what is inside; with a file selected, the input holds its name and nothing
  opens. The owner wants this for browsing without fuzzy matching. It is what Enter does on a
  folder today (`item.query`, `lua/controlk/picker.lua`), without the opening of files. Today
  Tab is Telescope's default, which toggles the multi-selection and moves on; controlk uses no
  multi-selection and sets no Tab mapping, so nothing is lost by taking it. Two paths already
  write to the input and Tab can reuse both: a row with `prompt` (the `?` list, prefix
  suggestions) replaces the whole input, and a row with `query` (a folder in `f`) replaces the
  text after the prefix. To settle at the brainstorm: which sources get it (`f` and the default
  view for sure; `:` and `lua`, whose rows are already what `<Tab>` offers on the command line;
  the `?` rows; none for symbols and the like); what Tab does on a row with nothing to complete
  (nothing, or move on as today's Tab does) and what `<S-Tab>` does; and how it works once files
  are found fuzzily (T24), where a file's path from the project root is the natural value.
  Acceptance: harness checks that Tab with a folder selected puts `src/` in the input and lists
  its content, that with a file selected it puts the name in without opening it, and that Enter
  still acts as before.

- **T7. Stream the default view.** The default view lists its sources together, once each has
  answered. Show each source's rows as they arrive instead. Acceptance: on a repository with
  about 10k files, the first rows appear before the slowest source has answered, and the
  existing tests pass.

- **T28. Refresh the "current" label after `:Telescope resume`.** Right after resume, a source with
  `get` and `set` shows the value from before the last Enter until the first keystroke, because
  resume paints Telescope's cached rows. Restoring is right; only the label lags. Refresh the rows
  once on resume. Acceptance: a harness check that, after resume, the label shows the current value
  with no keystroke.

- **T29. Try `!`, `cm` and `ct` by hand on Windows, with a UI.** CI skips the rows that open a
  terminal on Windows, because headless Neovim segfaults at random while a terminal job ends, and
  `!` did not work there until a fix just before 0.1.0 (cmd.exe has no `-c`). Nobody has run them in
  a real Windows Neovim. A check, not code: run them, write down what works and what breaks (in this
  file or the CHANGELOG), and fix what breaks. Acceptance: the result is written down, and every
  failure has a fix or a task.

## Backlog, in order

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

- **T14. Prefix icons.** When a prefix and a space are typed, show a Nerd Font icon for that
  source: a CMake icon for the CMake sources, a class symbol for classes, a globe for web search,
  and one for every other prefix. The icon belongs to the source, as a field next to `tag`, so
  the Telescope adapter and a future Snacks adapter can both draw it, and a user without a Nerd
  Font can turn it off. Acceptance: each default prefix has an icon, the prefix list shows them,
  and turning icons off leaves the text-only rows.

- **T10. Included files.** A source listing the files the current file includes. clangd does not
  return includes from `workspace/symbol`; the options are `textDocument/documentLink` per file,
  or parsing `#include` lines. Write a feasibility note first, then implement the chosen way.

- **T30. Show a class and its constructor as one row.** clangd returns both as workspace symbols,
  and `c` lists both. Group them: the class row once, with its constructors folded into it or listed
  under it. Acceptance: `c Widget` lists a class once, and its constructors stay findable.

- **T16. Visual selection into the locator.** In visual mode, `<leader>k` followed by a prefix
  key opens the locator with that prefix and the selected text as the query, the text selected
  in the prompt, so it can be searched as is or typed over. Example: select `Widget`, press
  `<leader>k` then `c`: the prompt reads `c Widget`. Decide how the prefix key is read (one
  `getcharstr()` after the mapping, or a mapping per prefix) and what happens with a multi-line
  selection. Acceptance: harness checks for a one-word selection with `c` and `s`, and the plain
  `<leader>k` in normal mode is unchanged.

- **T31. Create files from the file browser.** Qt Creator's locator offers to create a file when the
  typed name does not exist. In `f`, offer a "Create file" row for a name that matches nothing
  (decide whether a name ending in a slash creates a folder); Enter creates it and opens it.
  Acceptance: a harness check that a new name creates and opens the file, and that an existing name
  still opens it. Settle it together with T24, which changes what `f` lists.

- **T32. A configurable picker title.** The title is fixed to "Locator" (`prompt_title` in
  `lua/controlk/picker.lua`). Add a `title` option, and let an empty string hide it. T26 may put
  text on the same border, so decide them together. Acceptance: a harness check that the option
  reaches the prompt box's border, and that the default is unchanged.

- **T11. Snacks adapter.** Add `lua/controlk/snacks.lua`. Sources stay unchanged; the adapter
  maps `items(query, ctx, done)` to a Snacks `finder(opts, ctx)`. Acceptance: the prefixes work
  the same way, and the LSP session's counts match the Telescope run.

- **T33. Report the narrow-screen crash to telescope.nvim.** When a resize makes the screen too
  narrow for the preview, Telescope raises `pickers.lua:204: attempt to index field 'preview' (a nil
  value)`, with every style. A search of its issues on 2026-12-08 found no report. Write a minimal
  repro and file the issue. It posts publicly under the owner's account, so ask first. Acceptance:
  the issue exists, and the limitation below links to it.

- **T34. Skip the gate on a final tag.** `publish` already requires a green release candidate on the
  same commit, yet the final tag re-runs the whole gate. In 0.2.0 that run was blocked three times
  by macOS legs that GitHub cancelled before any step ran. Skip `gate` on a final tag whose
  candidate passed, and keep it for candidate and dry-run tags; `publish`'s `needs` must tolerate
  the skipped gate. Update RELEASING.md and the version-matrix design. It changes the release
  process the owner approved, so ask first. Acceptance: a dry run named like a final tag shows the
  gate skipped and publishes nothing, and a real final tag still refuses a commit with no green
  candidate.

- **T35. Command output in the preview, and Enter stays in the locator.** Today a row that runs a
  command closes the locator and opens a terminal split (`util.terminal`: `!`, `cm` builds, `ct`
  tests), or notifies its output (`:` and `lua` run rows, by the earlier decision that output and
  errors go to `vim.notify`, never the list). The owner wants Enter on such a row to run the command
  without leaving the locator, with its output, the log, shown in the preview pane as it arrives; on
  a file or an LSP row Enter jumps to the file, as today. Not for 0.3. To settle at the brainstorm:
  how output streams into the preview (a scratch buffer in Telescope's previewer, fed by
  `vim.system` or a terminal job, with colours); which rows count as commands (`!`, `:`, `lua`,
  `cm`, `ct`; `=` and `w`?); how a long build is stopped, or left running when the locator closes;
  what Esc and a second Enter do; how the exit status shows; and how it meets T26, whose title could
  name the command. Acceptance: harness checks that Enter on a `!` row keeps the locator open and
  shows the output in the preview, that a failing command shows its error and exit code, and that
  Enter on a file row still jumps.

## Known limitations

- Right after `:Telescope resume`, the "current" label of a source with `get` and `set` shows
  the value from before the last Enter until the first keystroke. Restoring is right; only the
  label lags, because resume paints Telescope's cached rows. Planned: T28.
- clangd returns a class and its constructor as two workspace symbols, and the picker shows
  both. Grouping them is planned: T30.
- The file system browser does not create files, which Qt Creator's locator does. Planned: T31.
- The picker title is fixed to "Locator". Planned: T32.
- Windows: CI does not run the rows that open a terminal (`!`, `cm` builds, `ct` tests). On the
  Windows runner, headless Neovim segfaults at random while a terminal job ends, before
  controlk touches the buffer, so the harness skips those checks there. The command `!` sends is
  still unit-tested. They have not been tried on Windows with a UI yet (T29).
- Telescope bug, not controlk's: when a resize makes the screen too narrow for the preview,
  Telescope raises `pickers.lua:204: attempt to index field 'preview' (a nil value)`, with every
  style, `default` included. It is not patched here; it belongs upstream in telescope.nvim
  (reporting it is T33).
