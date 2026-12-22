# Changelog

All notable changes to controlk are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html) as RELEASING.md describes: before 1.0,
a feature or a breaking change is a minor version, a fix is a patch.

## [Unreleased]

## [0.3.0] - 2026-12-11

### Added

- The title of the preview window shows the full name of the selected row's file and follows the
  selection, in every style, so two files in the same deep folder can be told apart: a name too
  long for the title is cut from the left, keeping the file's name. Without a preview
  (`cutie.preview = false`, or a layout too narrow for one), the whole row shows in a small floating
  window next to it, when at least 20 columns are free to the right of the list, so a row cut off
  at the list's edge can be read.

- Tab completes the prompt with the selected row, as a shell completes a name, keeping the prefix:
  a folder or a file, a buffer, line, mark, help tag, symbol, CMake target or test name,
  colorscheme or place in a file, a command name in `:`, and the completions of `:` and `lua`. On
  the row that runs what you typed, in `:` and `lua`, Tab completes the best match, as the command
  line does (`: wri` becomes `: write `). A prefix row switches to its prefix, as Enter does, once
  something is typed. Rows with nothing to write do nothing on Tab and on Shift-Tab: the locator
  has a single selection, so Tab no longer toggles one, as Telescope's own does.
- cmake's log, when a row runs it ("Configure project", "Reload CMake model"), shows in a split at
  the bottom, and the locator opens again on the same prefix once it succeeds.
- An `=` result shows in the preview window, over as many lines as it takes, and the row shows the
  expression. A source's row can give the preview its lines, in a `preview` field.
- A CMake build folder per project, for `cm`, `cmo` and `ct`, kept in
  `~/.controlk/cmake_build.json`, outside the project, so a project that builds out of tree works.
  The first time no folder is found, a "Choose the build folder…" row asks with `vim.ui.select`:
  the folders next to the project and under it that CMake configured for it, a path, or a new
  folder. `cm -B <dir> [target]` (also in `cmo` and `ct`) lists folders as you type and saves the
  one typed. A folder found by itself can be changed with "Choose another build folder…", in
  `cm`'s list and wherever there is no model yet; the rows name it from the project (`build/`).
  `:checkhealth controlk` names the build folder and where it comes from, and its
  `compile_commands.json` advice follows that folder. The project stays the one of the folder
  Neovim works in, whatever file you move to, a superbuild's sub-projects included: a build folder
  chosen there names the project from its `CMakeCache.txt`, even below that folder.

### Changed

- On Windows, `p`, `f`, the default view and `find_files` list files with forward slashes, as
  `f`'s folders and Tab already write them, so a typed `lua/util` finds `lua/util.lua`.
- `f` and the default view find files fuzzily across the project, as Telescope's `find_files`
  does: `f wdgt` and `wdgt` find `src/widget.h`. They use `p`'s list, with its `files.hidden` and
  `files.ignored`. A path still browses one folder at a time, as a shell completes one: `.`,
  `..`, text that starts with `./`, `../` or `/` (or a drive letter), text that ends with `/`, and a
  name after the slash of a folder that exists (`src/wid`, `~/notes/x`, `build/CM`). Outside a
  git project, where the root is the current directory, names browse too.
- The default view lists the prefixes the text could become first, pinned, and the files below,
  instead of the prefixes alone: `c` lists `c`, `cm`, `cmo` and `ct`, then the files that match.
- The default view shows each source's rows as soon as that source answers, instead of once
  every source has: a slow source no longer holds up the others, and keys typed meanwhile are
  searched at once instead of waiting their turn. Rows keep the order of `default_sources`, so a
  late row may rank above those shown; the selection then goes back to the first row, unless you
  moved it since you last typed. The project's file list starts loading when the locator opens,
  and long lists are handed over a few thousand rows at a time, so typing stays smooth in a
  project of 50k files.
- The CMake sources never run cmake by themselves. Before, a build folder with no CMake model was
  configured again silently, which rewrote the cache of a folder an IDE had configured and could
  start a rebuild. Now such a folder gets a "Reload CMake model" row, selected, that runs cmake
  when chosen,
  and one with no `CMakeCache.txt` the "Configure project" row, which also asks CMake for the
  model.
- The folder saved for a project wins over `cmake.build_dir`, which stays one string for every
  project; a value that is not a string is reported. A project with no build folder found now
  offers to choose one instead of configuring `build/` under it.
- Before any build folder is found, the CMake project is the top `CMakeLists.txt` inside the git
  project, not the nearest one: from `src/main.cpp`, a `src/CMakeLists.txt` no longer becomes a
  project of its own.
- `require("controlk").open()` takes `prompt`, the text the input starts with.

### Fixed

- A command run from `:` leaves the cursor where the command puts it, as on the command line: the
  report of `: checkhealth`, or the window of `: help`, was left behind, out of sight.
- A long input (a deep path Tab completed) no longer looks empty after you delete part of it: its
  end stays in view, with all that fits before it.
- The workspace symbol sources (`s`, `c`, `m`) and `r <name>` answer when a language server has shut
  down and takes no request; they waited for it, with an empty list. A cached list whose building
  raised (`?`'s help tags, `:`'s commands, `p`'s files, the CMake model) is built again on the next
  key, instead of staying empty until the locator is reopened.
- `:checkhealth controlk` names `s`, not `:` (the commands), among the sources that need a
  language server.
- A row whose text holds a newline (an `=` result that `vim.inspect` spreads over lines) is drawn
  on one line. Telescope cannot draw a newline, and its fallback lost rows of a descending list.
- On Neovim 0.10, `:checkhealth controlk` run from a git project no longer misses the running
  language server: a buffer named by a URI (`health://`, `term://`, `oil://`) now counts as being
  in the cwd, where its project root came out as `.` before.
- A folder or file name with `$` or `{}` in it is taken as typed in `f` (`pages/$x` is no longer
  turned into `pages/`), and Enter opens that file, not the one an environment variable of the same
  name points to. Only a leading `~`, `~user` or `$NAME` (when set) is expanded, `f ~` lists the
  home folder, and Tab in the default view writes a name that reads as a prefix (`c notes.txt`) as
  `./c notes.txt`.

- A builtin source no longer shows an empty list for the rest of the session after it fails. A
  `cwd` function that raises, or a language server request that cannot be sent (the server has
  shut down), now gives a hint with the reason, and the next keystroke asks again, so the list
  comes back once the cause is gone.
- `oldfiles` reads `v:oldfiles` and checks the files on the disk once each time the locator is
  opened, not on every keystroke, and `colorscheme` with `ignore_builtins` filters its list once
  too, so typing in both is faster.
- `:Telescope resume` on a source with `get` and `set` shows the "current" label on the value an
  Enter set, at once. Before, the label stayed on the earlier value until the first keystroke,
  because Telescope paints the rows it cached; they are now refreshed once, with the selection
  kept on its row.

### Compatibility

The release gate tests these pairs on Linux and Windows, and the third one on macOS:

- Neovim 0.10.4 and Telescope v0.1.9
- Neovim 0.11.7 and Telescope v0.2.0
- Neovim 0.12.7 and Telescope v0.2.2
- Neovim stable (the newest release, 0.13.0 today) and Telescope master

## [0.2.0] - 2026-12-07

### Added

- Builtin sources, `require("controlk.builtin")`, as `telescope.builtin` has pickers:
  `find_files`, `oldfiles`, `git_files`, `lsp_definitions`, `lsp_implementations`,
  `lsp_type_definitions`, `lsp_references`, `colorscheme`, `filetypes`, `highlights`, `keymaps`
  and `completion`. Each takes options and returns a source for `sources`.
- Sources that set a value (`get`, `set`, `enable_preview`): the selected row's value is shown
  as you move, Esc or leaving the source restores it, and Enter keeps it.
  `builtin.colorscheme({ enable_preview = true })` previews each theme.
- `on_select(value, item)` on a source runs after Enter acted on one of its rows; `help` names
  the help section Enter opens on its hints. `get` and `set` receive the locator's `ctx`.

### Fixed

- A controlk config given to `telescope.setup()` is used even when controlk was loaded first (as
  lazy.nvim does when a config requires `controlk.builtin` inside Telescope's own config): it is
  taken when startup ends, so the `keymap` option and `:checkhealth` have it too.

### Compatibility

The release gate tests these pairs on Linux, macOS and Windows:

- Neovim 0.10.4 and Telescope v0.1.9
- Neovim 0.11.7 and Telescope v0.2.0
- Neovim 0.12.7 and Telescope v0.2.2
- Neovim stable (the newest release, 0.12.7 today) and Telescope master

## [0.1.0] - 2026-11-24

### Added

- One Telescope picker, `:Telescope controlk`, that switches source by prefix: open buffers `b`,
  project files `p`, file system `f`, line `l`, help `?`, Ex commands `:`, marks `'`, Lua value
  `=`, run Lua `lua`, shell `!`, web search `w`, workspace symbols `s`, classes `c`, functions
  `m`, document symbols `.`, references to a symbol by name `r`, CMake targets `cm`, target
  definitions `cmo` and CTest tests `ct`.
- With text and no prefix, the locator browses the file system; Enter on a directory goes into it.
- The locator opens on the list of prefixes and shows only prefixes until a space is typed.
  `?` alone shows the list too. `? text` lists the prefixes it names and their sections of
  controlk's help first, then searches help, `:help`'s own matches first, then fuzzy.
- `:` runs what you typed as an Ex command from its first row, as `!` does for the shell. After
  a command and a space, the list completes its arguments as `<Tab>` does (`: set tabst`).
- `lua` runs Lua as `:lua` does, and completes it as `<Tab>` does. `=` still shows a value.
- What `:` and `lua` run reports its output and errors with `vim.notify`.
- Enter on an empty list, or on a hint, opens the help section of that source.
- User-defined sources with their own prefix (`sources`), with the item contract in
  `:h controlk-custom-sources`. A source that raises an error, calls back twice or never calls
  back cannot break the locator: it shows as a hint, and the default view lists the others.
- Styles: any Telescope layout or theme, and `cutie`, after Qt Creator's locator (bottom left,
  60 columns by default).
- The `Direct` web engine opens the typed address itself.
- `files = { hidden, ignored }` lets `p` list dotfiles and git-ignored files.
- Workspace symbols are asked from the project's language servers even from a buffer they are
  not attached to, and hints say when results may be incomplete: a server still indexing, a reply
  at `lsp.result_limit`, or no server running yet.
- `:checkhealth controlk`, including where clangd finds `compile_commands.json`.
- The CMake "Configure project" item exports `compile_commands.json`.
- Warnings for unknown options and invalid values.

### Compatibility

The release gate tests these pairs on Linux, macOS and Windows:

- Neovim 0.10.4 and Telescope v0.1.9
- Neovim 0.10.4 and Telescope v0.2.0
- Neovim 0.11.7 and Telescope v0.2.2
- Neovim 0.12.6 and Telescope master (`1e1bab7`)
