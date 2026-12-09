# CMake build folder, per project (T25)

Decided with the owner on 2026-12-09, in conversation. A "my call" marks a choice I made that the
owner has not seen yet. Research behind it: the `release-0-3-research` memory note.

## Why

The owner's projects build out of tree, so `cm` (targets), `cmo` (target definitions) and `ct`
(CTest tests) find nothing: they look only under the project root. The build folder is personal to
each developer, so it must not live in the project or in the repository, and it is chosen
explicitly per project, not generated from a naming rule (Qt Creator's `build-<name>-<kit>-<config>`).
`ct` uses the same folder as `cm` (`state.build_dir`, then `ctest --test-dir`), so one setting
covers all three.

## Behaviour

**1. The store.** `~/.controlk/cmake_build.json`: a JSON map from project folder to build folder.
```json
{ "/home/you/Workspace/proj": "/home/you/Workspace/proj-build" }
```
- Key: the CMake root, the folder `cmake.find_root` returns (the nearest `CMakeLists.txt` above the
  buffer, preferring one with a build folder), absolute, symlinks resolved (`fs_realpath`), forward
  slashes, so `/mnt/c` and symlinked paths do not make duplicates.
- Value: a string, as the user entered it. A relative value resolves from the key; `~` expands.
- The home folder is `$HOME`, or `%USERPROFILE%` on Windows. The folder is created when needed.
- Read fresh before each write; written atomically (a temp file, then a rename), so two Neovims do
  not lose each other's entries. A file that is unreadable or not valid JSON gives a hint row naming
  the file and the problem, and is never overwritten.

**2. Which folder is used.** One resolver, `cmake.build_dir_for(root, cfg)`, used by `find_root`,
`load_model` and the health check. In this order:
1. the project's entry in the store;
2. `cmake.build_dir` in the config, which stays a string (my call: no function option);
3. the search under the root as today (`build*`, `cmake-build-*`, `build/*`, the first with a
   `CMakeCache.txt`).

**3. First time: the message box.** When the resolver finds nothing, `cm`, `cmo` and `ct` show a
hint and a pinned row "Choose the build folder…". Enter closes the locator and opens `vim.ui.select`
(the owner has telescope-ui-select) with:
- the folders found next to and inside the project: `<root>/../build*`, `<root>/../build-<name>-*`,
  `<root>/../<name>-build*`, and what step 3 above finds, keeping only those whose
  `CMakeCache.txt` has `CMAKE_HOME_DIRECTORY` equal to the root;
- "Enter a path…": `vim.ui.input` with `completion = "dir"`;
- "New build folder…": the same input, no cache required.

The choice is saved to the store, and the locator is opened again on the same prefix (my call). A
folder with no `CMakeCache.txt` then shows the existing "Configure project" row, which runs
`cmake -S <root> -B <dir> -DCMAKE_EXPORT_COMPILE_COMMANDS=ON` in a terminal: creating a new build
folder needs no other mechanism.

**4. `cm -B <dir> [target]`.** Also for `cmo` and `ct`. When the query starts with `-B `:
- folder rows list the directories matching the path typed after it (the listing `f` uses for a
  path, folders only), whose Tab and Enter put `-B <path>/` in the input (Tab: T27);
- once a folder is typed, the first row, pinned, reads "Use <dir> as the build folder for <root>".
  Enter saves it to the store and rewrites the input to the prefix and the target text that
  followed (`cm widget`), so the targets are listed with the filter kept;
- it saves; it is not a one-time override. A folder name with a space is entered through the
  message box (the query is split on spaces). A CMake target cannot start with `-`, so nothing
  conflicts.

**5. Never re-run cmake on a folder that already has a cache** (the owner's decision, A). Today
`load_model` runs `cmake -S -B` silently when the folder has no File API reply, which rewrites the
cache of a tree configured by an IDE and can trigger a rebuild. After this change:
- a folder with a `CMakeCache.txt` but no model: a hint and a row "Reload CMake model (re-runs cmake
  in <dir>)". Enter writes the File API query file and runs the configure (`cmake.configure`), then
  lists again; a failure is notified;
- a folder without a `CMakeCache.txt`: the existing "Configure project" row, as in step 3;
- no listing ever runs cmake by itself. This changes in-tree builds too.

**6. Health.** `:checkhealth controlk` names the build folder in use and where it came from ("saved
in ~/.controlk/cmake_build.json", "cmake.build_dir", "found under the project"), and its
`compile_commands.json` hint follows the resolved folder.

## Not in this change

CMake presets (`binaryDir`), a function form of `cmake.build_dir`, a command to forget an entry (edit
the file), sharing the file between machines, cleaning entries of deleted projects.

## Tests

- Unit: the store (round trip, relative and `~` values, an unreadable and an invalid file left
  alone, an atomic write); the resolver's order; the candidate check by `CMAKE_HOME_DIRECTORY`; the
  `-B` query split.
- Harness (`HOME` and `USERPROFILE` set to a temp folder, so the real `~/.controlk` is never
  touched; `vim.ui.select` and `vim.ui.input` stubbed): with a saved out-of-tree folder `cm` lists
  targets and `ct` lists tests; `cm -B <dir>` saves and lists; two projects get two folders; a folder
  with a cache and no model shows the Reload row and does not touch the cache (its mtime is the
  same); a folder with no cache shows "Configure project"; the health check names the source.

## Risks

- `vim.ui.select` is a Telescope picker with telescope-ui-select, opened right after the locator
  closes; other UIs (dressing, noice, the built-in) differ. Test with the built-in one in the
  harness and check telescope-ui-select by hand.
- Path normalization: symlinks, `/mnt/c` under WSL, Windows 8.3 names (`RUNNER~1`).
- A project moved or deleted leaves an unused entry: harmless.

## Left to the builder

Names of helpers, the exact wording of rows and hints, and the file's module name (suggested:
`lua/controlk/cmake_store.lua`).
