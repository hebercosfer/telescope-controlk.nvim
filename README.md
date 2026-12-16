# telescope-controlk.nvim

One picker for everything, selected by a prefix, in the style of Qt Creator's Locator (Ctrl+K).
It opens on the list of prefixes. Type a prefix and a space to switch to a source: project files,
symbols, CMake targets, help, commands and more. Type anything else to find files, fuzzily.

https://github.com/user-attachments/assets/1c54ae48-e9be-4e10-a21b-00974c84a1b6

## Requirements

- Neovim 0.10.4 or newer
- [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) and
  [plenary.nvim](https://github.com/nvim-lua/plenary.nvim)

Optional: ripgrep (faster file listing; git is the fallback), a language server for the symbol
sources, and cmake and ctest for the CMake sources. `:checkhealth controlk` tells you what is
missing.

CI tests these pairs on every change:

| Neovim | Telescope |
|---|---|
| 0.10.4 | v0.1.9 |
| 0.11.7 | v0.2.0 |
| 0.12.7 | v0.2.2 |
| stable (the newest release) | master |

### Windows and macOS: reports welcome

controlk is used every day on Linux, and each release is tried by hand there. Every release also
runs the full test suite on Windows (the four pairs above) and on macOS (Neovim 0.12.7 with
Telescope v0.2.2), but nobody has tried controlk by hand on either yet, and on Windows the tests
skip the rows that open a terminal (`!`, `cm` builds and `ct` tests). If you use controlk on
Windows or macOS, a short report of what works and what does not would help a lot: please
[open an issue](https://github.com/hebercosfer/telescope-controlk.nvim/issues). Thank you in
advance to everyone who tries it.

## Install

```lua
{
  "nvim-telescope/telescope.nvim",
  dependencies = { "nvim-lua/plenary.nvim" },
},
{
  "hebercosfer/telescope-controlk.nvim",
  -- The newest release. lazy.nvim skips release candidates here; to try one, pin it with
  -- tag = "v0.3.0-rc.1" instead.
  version = "*",
  dependencies = { "nvim-telescope/telescope.nvim", "nvim-lua/plenary.nvim" },
  config = function()
    require("telescope").load_extension("controlk")
  end,
},
```

The locator is mapped to `<leader>k` in normal mode when the extension loads, using the leader
set at that moment: set `mapleader` before your plugin manager loads plugins, as most
configurations already do. Choose another key with `keymap` in the configuration below, or set
`keymap = false` to map nothing. A key you have mapped yourself is never taken over.

Qt Creator uses Ctrl+K, but in Neovim Ctrl+H/J/K/L move between splits, so the locator takes
`<leader>k`.

## Sources and prefixes

| Prefix | Source | Enter does | Needs |
|---|---|---|---|
| (none) | empty: the prefixes; text: the prefixes it could become, then files as `f` finds them, and a line number, as `l` | puts the prefix in the prompt; open, or enter the directory | |
| `b` | open buffers | open | |
| `p` | files in the project | open | rg or git |
| `l` | line, or `line:column`, in the current buffer | jump | |
| `f` | the project's files, found fuzzily; a path (`./`, `~/`, `src/`) browses folders; Tab completes the name | open, or enter the directory | rg or git |
| `?` | alone, the prefixes in this table; with text, the prefixes it names, their help, then Neovim help tags | puts the prefix in the prompt, or opens the help | |
| `:` | Ex commands; the first row runs what you typed (`: w`, `: 42`), and after a space the list completes the arguments as `<Tab>` does | runs it (output and errors as notifications), or fills the prompt | |
| `'` | marks | jump | |
| `=` | Lua expression; the preview shows the result | copies the result | |
| `lua` | runs Lua, as `:lua`; the list completes it as `<Tab>` does | runs it (output and errors as notifications), or fills the prompt | |
| `!` | shell command | runs in a terminal | |
| `w` | web search engines | opens the URL | |
| `s` | workspace symbols | jump | LSP with `workspace/symbol` |
| `c` | workspace classes, structs, enums | jump | LSP |
| `m` | workspace functions, methods, constructors | jump | LSP |
| `.` | symbols in the current document | jump | LSP with `textDocument/documentSymbol` |
| `r` | references to a symbol, by name: `r Widget` (`ui::Widget` for one in a namespace) | jump | LSP with `workspace/symbol` and `textDocument/references` |
| `cm` | CMake build targets | builds in a terminal | cmake |
| `cmo` | CMake target definitions | jump | cmake |
| `ct` | CTest tests | runs in a terminal | cmake, ctest |

The locator opens on the list of prefixes. A partly typed prefix narrows the list: `c` lists `c`,
`cm`, `cmo` and `ct` first, pinned, and below them the files that match `c`. Enter on a prefix
replaces the prompt with that prefix and a space and switches to its source, so Enter on `c` leaves
`c ` in the prompt, ready for a class name. Text that can become no prefix (`con`, `src/`, `42`)
shows only the default view below.

`?` alone shows the same list. `? text` first lists the prefixes it names (the text is the prefix,
or the source's title holds it: `? cmake` gives `cm` and `cmo`), which switch to that source, then
their sections of controlk's help (`? mark` gives `controlk-source-marks`). Then it searches the
help: first what `:help text` would offer, in Neovim's own order, then every other tag, fuzzy
matched, so `? bufgetlines` still finds `nvim_buf_get_lines()`.

With text and no prefix, the locator finds files as `f` does: fuzzily across the project, as
Telescope's `find_files` does (`wdgt` finds `src/widget.h`), from the project root (the git root of
the current buffer). The prefixes the text could still become come first: `c` lists `c`, `cm`, `cmo`
and `ct`, then the files that match. A path browses one folder at a time instead, as a shell
completes one: `.`, `..`, text that starts with `./`, `../` or `/`, text that ends with `/`, and a
name after the slash of a folder that exists (`src/wid`, `~/notes/x`). Enter on a directory goes
into it, and Tab completes a name. Outside a git project, names browse too. A number jumps to that
line, as `l` does. To search open buffers and every project file instead, as `b` and `p` do, set
`default_sources = { "buffers", "files", "lines" }`.

When nothing matches, or only a hint is shown, Enter opens the help for the source you typed
(`:h controlk-source-<id>`), so you can see what it expects.

Prefixes must be followed by a space: `c Widget` searches classes for `Widget`, while `c` on its own
searches the project. The longest matching prefix wins, so `cm` never triggers `c`.

Symbol sources need at least one character: language servers cap an empty query (clangd returns
100 results, mostly from the standard library), so the picker asks you to type instead.

### Builtin sources

`require("controlk.builtin")` holds sources ready to use, as Telescope's `telescope.builtin` holds
pickers: give each a prefix and its options. One builtin can serve several prefixes.

```lua
local builtin = require("controlk.builtin")
-- in extensions.controlk:
sources = {
  nvim_config = builtin.find_files({ prefix = "nc", cwd = vim.fn.stdpath("config") }),
  nvim_plugins = builtin.find_files({ prefix = "np", cwd = vim.fn.stdpath("data") .. "/lazy" }),
  colorschemes = builtin.colorscheme({ prefix = "th", enable_preview = true }),
  definitions = builtin.lsp_definitions({ prefix = "gd" }),
  implementations = builtin.lsp_implementations({ prefix = "gi" }),
},
```

| Builtin | Lists | Enter |
|---|---|---|
| `find_files` | files under `cwd`, as `find_command` prints them (rg by default) | opens |
| `oldfiles`, `git_files` | recent files; the files git tracks | opens |
| `lsp_definitions`, `lsp_implementations`, `lsp_type_definitions`, `lsp_references` | what the server gives at the cursor | jumps |
| `colorscheme` | colorschemes; `enable_preview` shows each as you move | applies |
| `filetypes` | filetypes; `enable_preview` too | sets the buffer's |
| `highlights`, `keymaps` | highlight groups; normal-mode mappings | shows; runs |
| `completion(kind)` | any Vim completion type, such as `option` | your `run`, or `set` |

Every builtin also takes `title`, `tag` and `on_select(value, item)`, called after Enter acted, for
example to save the colorscheme you picked. `:h controlk-builtin` describes each one.

### Your own sources

The `sources` option adds sources with their own prefix. They show in the `?` list and in prefix
suggestions like the built-ins:

```lua
extensions = {
  controlk = {
    sources = {
      todo = {
        prefix = "td",
        title = "TODO comments",
        items = function(query, ctx, done)
          -- Call done once, now or later, with a list of items.
          done({ { text = "fix the parser", path = ctx.root .. "/parse.lua", lnum = 12 } })
        end,
      },
    },
  },
},
```

An item is a plain table: `text`, and optionally `detail`, `tag`, `path`, `bufnr`, `lnum`, `col`,
`run`, `passthrough` (the source already filtered its rows, so fuzzy matching keeps them all),
`ordinal`, `hint`, `prompt`, `pinned` and `value`. `:h controlk-custom-sources` describes each
field, `ctx` and a live-grep example. Call `done` on the main loop: wrap it in `vim.schedule`
inside a `vim.system` callback.

A source that picks a value for a setting, such as a colorscheme, gives `get` and `set` next to
`items`. With `enable_preview = true`, the selected row's value is set as you move, as Telescope's
`enable_preview` does for its colorscheme picker; Esc or leaving the source puts the old value
back, and Enter keeps the new one. `:h controlk-get-set` has the rules and a colorscheme example.

Symbols come from your language servers' indexes, so `s`, `c` and `m` work with any server that
supports `workspace/symbol`. Many servers index the project in the background when they start, and
until they finish the results are partial; the locator says so while it lasts, and also when a
reply looks cut at the server's result cap (`lsp.result_limit`). Since controlk follows Qt Creator,
a C++ IDE, the help also covers clangd: it needs `compile_commands.json`, which the CMake
"Configure project" item exports. `:h controlk-lsp` explains both.

CMake sources use CMake's File API, so they work with Makefiles, Ninja and other generators. `cm`,
`cmo` and `ct` keep the project of the folder Neovim works in while you move through files (a file
of another project does not switch it; `:cd` does), and share one build folder for it: the one you
saved there, else `cmake.build_dir`, else the first folder under the project with a
`CMakeCache.txt`. The first time none is found, a
"Choose the build folder…" row asks with `vim.ui.select`, offering the folders configured for the
project next to it and under it, a path, or a new folder. `cm -B ../build-app` saves one from the
input. The choice is kept per project in `~/.controlk/cmake_build.json`, outside the project, so
out-of-tree builds work. The locator never runs cmake by itself: a folder with no cache gets
"Configure project", and one configured elsewhere with no CMake model yet gets "Reload CMake
model". "Choose another build folder…" changes a folder found by itself. `:h controlk-cmake` has
the details.

## Styles

`style` chooses how the locator looks. Every Telescope layout and theme is a style, and `cutie`
is controlk's own:

| Style | Fits a locator | Notes |
|---|---|---|
| `default` | yes | Telescope's own default, from your `telescope.setup` (normally `horizontal`) |
| `flex` | yes, suggested | `horizontal` on wide screens, `vertical` on narrow ones |
| `horizontal` | yes | list on the left, preview on the right; no preview under 120 columns |
| `vertical` | yes | preview above the list; for tall or narrow screens |
| `ivy`, `bottom_pane` | yes, suggested | a full-width pane at the bottom of the screen |
| `dropdown`, `center` | yes | a compact box in the middle; the preview is small on small screens |
| `cutie` | yes | after Qt Creator's locator (see below) |
| `cursor` | no | the theme: a 23-column list that opens wherever the cursor is |
| `current_buffer` | no | covers the window you are working in, preview over your code |

The two that do not fit work, with a warning. `layout_config` is passed to Telescope as is for
the Telescope styles. For one call, `:Telescope controlk style=ivy`. Telescope's own `theme=` and
`layout_strategy=` still work, and win over `style`.

In every style, the preview's title shows the full name of the selected row's file, cut from the
left when too long, so the file's name stays. Without a preview, the whole row shows in a small
floating window next to the selected row, over the editor, when there are at least 20 free columns
to the right of the list.

### Cutie

`style = "cutie"` looks like Qt Creator's locator: a small prompt in the bottom-left corner, right
above the status line, with the list above it and the preview to its right. An empty prompt
lists the prefixes. The best match is the row right above the prompt.

```
┌──────────────────────────────────────────────────────────────────────┐
│                       your code, untouched                           │
├────────────────────────────┬─────────────────────────────────────────┤
│ class  Whatever   core     │ widget.h                                │
│ class  Wing                │ 12  class Widget : public QObject {     │
│ class  Widget     ui       │ 13    Q_OBJECT                          │
├────────────────────────────┤ 14  public:                             │
│ > c W                      │ 15    void repaint();                   │
├────────────────────────────┴─────────────────────────────────────────┤
│ status line and command line stay visible                            │
└──────────────────────────────────────────────────────────────────────┘
```

- `cutie.width`: columns of the prompt and the list, 60 by default. `"auto"` matches a sidebar
  split on the left (the leftmost window at column 0, narrower than half the screen), whichever
  plugin draws it; a floating file tree is not a split, so it gives 60.
- `cutie.height`: rows of the list, 15 by default. A short screen gets fewer.
- `cutie.preview`: false turns the preview off. It is also left out when it would be narrower
  than 20 columns. Without it, the whole selected row floats next to the list.

## Health check

`:checkhealth controlk` checks the Neovim version, Telescope and plenary, the tools the sources
use, your options, and, for the current project, whether clangd can find `compile_commands.json`
and which language servers answer workspace symbols. Run it first when a source lists nothing.

## Configuration

Every option is optional. These are the defaults:

```lua
require("telescope").setup({
  extensions = {
    controlk = {
      -- Normal-mode key for the locator. false maps nothing.
      keymap = "<leader>k",
      -- How the locator looks: "default", a Telescope layout or theme, or "cutie".
      style = "default",
      -- Passed to Telescope for the Telescope styles.
      layout_config = nil,
      -- The cutie style. width: columns, or "auto" to match a sidebar split on the left.
      cutie = { width = 60, height = 15, preview = true },
      -- Prefix per source. false removes the prefix.
      prefixes = {
        buffers = "b", files = "p", lines = "l", filesystem = "f", help = "?",
        commands = ":", marks = "'", eval = "=", lua = "lua", shell = "!", web = "w",
        lsp_symbols = "s", lsp_classes = "c", lsp_functions = "m", lsp_document = ".",
        lsp_references = "r",
        cmake_targets = "cm", cmake_open = "cmo", cmake_tests = "ct",
      },
      -- Your own sources, keyed by id: { prefix, title, tag, items }.
      sources = {},
      -- Sources merged when no prefix is typed. { "buffers", "files", "lines" } searches open
      -- buffers and project files instead of browsing.
      default_sources = { "filesystem", "lines" },
      -- Sources removed entirely.
      disabled = {},
      -- `p` also lists hidden (dotfiles) or git-ignored files. ignored needs rg.
      files = { hidden = false, ignored = false },
      lsp = { min_query = 1, result_limit = 100 },
      -- One build folder for every project ("build", or an absolute path); a folder saved per
      -- project wins (`cm -B <dir>`, :h controlk-cmake).
      cmake = { build_dir = nil },
      web = {
        engines = {
          -- The query itself as an address: `w neovim.io` opens https://neovim.io.
          Direct = "%s",
          Google = "https://www.google.com/search?q=%s",
          DuckDuckGo = "https://duckduckgo.com/?q=%s",
          Wikipedia = "https://en.wikipedia.org/w/index.php?search=%s",
          cppreference = "https://en.cppreference.com/index.php?search=%s",
        },
      },
    },
  },
})
```

Examples:

```lua
extensions = {
  controlk = {
    prefixes = { lsp_classes = "C", eval = false },   -- C for classes, no Lua prefix
    default_sources = { "buffers", "files" },          -- fuzzy-search buffers and files, no browsing
    disabled = { "web" },
    web = { engines = { Google = false, Neovim = "https://neovim.io/search/?q=%s" } },
  },
},
```

### Qt Creator's prefixes

The default prefixes follow Vim: `:` for Ex commands as `!` is for the shell, `b` for buffers, `'`
for marks. If your hands know Qt Creator's locator, this gives you its letters back:

```lua
prefixes = {
  buffers = "o", files = "a", commands = "t", marks = "b", web = "r",
  lsp_symbols = ":", lsp_references = false,
},
```

Configuration problems (duplicate or invalid prefixes, unknown source ids) are reported as warnings
when the extension is set up.

## Tests

```sh
nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ { minimal_init = 'tests/minimal_init.lua' }"
```

The parsers (prompt, configuration, CMake model, CTest output, LSP kinds) are covered by unit tests
with real CMake and CTest output as fixtures.

The picker is covered by an integration harness that types into the real Telescope prompt, against
clangd and a sample CMake project. It needs clangd, cmake (Ninja) and ctest:

```sh
SESSION=lsp    nvim --headless -u NONE --cmd "set rtp+=$PWD,$HOME/.local/share/nvim/lazy/telescope.nvim,$HOME/.local/share/nvim/lazy/plenary.nvim" -c "luafile tests/integration/run.lua"
SESSION=config nvim --headless -u NONE --cmd "set rtp+=$PWD,$HOME/.local/share/nvim/lazy/telescope.nvim,$HOME/.local/share/nvim/lazy/plenary.nvim" -c "luafile tests/integration/run.lua"
```

The harness works in a temporary copy of `tests/integration/fixtures`, so build output and clangd's
cache never land in the repository.

## Appendix: ripgrep and a multigrep source

### Installing ripgrep

`p` lists the project's files with ripgrep (`rg`) when it is installed, and with `git ls-files`
otherwise. ripgrep is faster, and the multigrep source below needs it.

| System | Command |
|---|---|
| Debian, Ubuntu | `sudo apt install ripgrep` |
| Fedora | `sudo dnf install ripgrep` |
| Arch | `sudo pacman -S ripgrep` |
| macOS | `brew install ripgrep` |
| Windows | `winget install BurntSushi.ripgrep.MSVC`, or `choco install ripgrep`, or `scoop install ripgrep` |

`rg --version` shows that it is on your `PATH`, and `:checkhealth controlk` reports it too.

### A multigrep source

A live grep as a source of your own (see `:h controlk-custom-sources`): `g pattern  *.lua` searches
for `pattern` in the files that match `*.lua`. Two spaces separate the pattern from the glob, and
the glob is optional. It searches from the project root, and Enter opens the match.

The multigrep idea, a pattern and a glob split on two spaces, comes from TJ DeVries' video
[Advanced telescope.nvim Examples](https://www.youtube.com/watch?v=xdXE1tOT-qg), where it is a
Telescope picker; here it is a controlk source.

```lua
-- The rg run for the previous keystroke, killed when a newer query starts.
local running

require("telescope").setup({
  extensions = {
    controlk = {
      sources = {
        multigrep = {
          prefix = "g",
          title = "Multi grep",
          tag = "grep",
          -- `g pattern  *.lua`: a pattern, two spaces, then a glob for the files to search.
          items = function(query, ctx, done)
            if running then
              running:kill("sigterm")
              running = nil
            end
            local pattern, glob = unpack(vim.split(query, "  ", { plain = true }))
            if pattern == "" then
              return done({})
            end
            local cmd = { "rg", "--vimgrep", "--smart-case", "-e", pattern }
            if glob and glob ~= "" then
              vim.list_extend(cmd, { "-g", glob })
            end
            local handle
            handle = vim.system(cmd, { cwd = ctx.root, text = true }, function(result)
              local list = {}
              -- A killed run belongs to an older query: its rows are not wanted.
              if result.signal == 0 then
                for line in (result.stdout or ""):gmatch("[^\n]+") do
                  local file, lnum, col, text = line:match("^(.-):(%d+):(%d+):(.*)$")
                  if file then
                    table.insert(list, {
                      text = vim.trim(text),
                      detail = file .. ":" .. lnum,
                      path = vim.fs.joinpath(ctx.root, file),
                      lnum = tonumber(lnum),
                      col = tonumber(col),
                      -- rg already filtered them; fuzzy matching must keep every row.
                      passthrough = true,
                    })
                  end
                end
              end
              -- vim.system calls back in a fast event; done must run on the main loop.
              vim.schedule(function()
                if running == handle then
                  running = nil
                end
                done(list)
              end)
            end)
            running = handle
          end,
        },
      },
    },
  },
})
```

## License

MIT, see [LICENSE](LICENSE).
