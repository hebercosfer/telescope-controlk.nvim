# Tab completes the input, then fuzzy `f` and the default view (T27, T24)

Approved by the owner on 2026-12-09 ("your suggestions are good, you are good to go with that",
about the lean for `f`). The owner said they miss Tab completion more than fuzzy finding, so T27
comes first and is its own change; T24 follows and builds on it. A "my call" marks a choice I made
that the owner has not seen yet.

## Why

- **Tab.** Browsing with `f` needs what a shell gives: Tab brings the selected name into the input,
  so the path can be built one step at a time. Today Tab is Telescope's default (toggle a
  multi-selection and move on), which controlk does not use.
- **Fuzzy.** `f` makes you type a name from its first letter, one folder at a time. The owner wants
  files found as their `<leader>ff` finds them (fuzzy, across the project), while `f` still works
  outside the project. The default view keeps showing the prefix helper, mixed with the files.

## Part 1, T27: Tab completes the input

**Behaviour.** In the prompt, in insert and normal mode, Tab acts on the selected row:
- a row with `prompt` (the `?` list, prefix suggestions): the whole input becomes that text, as on
  Enter;
- a row with `complete`, or with `query`: the input becomes the prefix, a space, and that text, as
  Enter does for a folder today;
- any other row (a hint, a symbol, a run row): nothing happens. My call: Tab does nothing, and
  `<S-Tab>` does nothing too, so the old toggle-and-move is gone for both keys.

**New item field `complete`:** the text that goes after the prefix. Folders keep `query`.

| Row | Tab puts in the input |
|---|---|
| `f` and default view, a folder | its `query`, `typed_dir .. name .. "/"` (exists) |
| `f` and default view, a file | `complete = typed_dir .. name`, no slash; nothing opens |
| `:` command name | `complete = name .. " "`, so its arguments are listed next |
| `:` and `lua` completion rows, `?` prefix rows, prefix suggestions | their `prompt`, as Enter |
| anything else (symbols, buffers, marks, `l`, `p`, web, shell, hints, get/set sources, help tags) | nothing |

**Also in this change.**
- `filesystem.lua` runs `vim.fn.expand(query)`, which mangles names with `$x` or `{a,b}` (a file
  `pages/$x` becomes `pages/`). Expand only a leading `~` (and `$HOME`). It matters more once Tab
  reaches files.
- Factor the `query` branch of the select action in `lua/controlk/picker.lua` into one helper,
  `set_query`, used by Enter and Tab.
- controlk's Tab wins over a user's own Tab mapping inside the locator (attach_mappings runs
  first). Say so in the help.
- Document `complete` (and the missing `query`) in the item table of `doc/controlk.txt` and in the
  field list of `CLAUDE.md`.

**Tests.** Unit: `complete` on filesystem files and on command names; the expand fix. Harness (the
config session; real insert mode cannot be driven headless, so call the mapped action, or feed keys
in normal mode): `f ` then Tab on `src/` gives `f src/` and lists its content; Tab on a file gives
`f src/widget.h` and opens nothing; `: ` Tab on a command name gives `: name `; Tab on a `?` prefix
row gives the prefix; Tab on a hint changes nothing; Enter behaves as before.

## Part 2, T24: fuzzy `f`, and the default view

**The `filesystem` source (`f`, and the default view) has two modes,** chosen by the text after the
prefix:
- **Browse**, as today: the text is empty, or starts with `/`, `~`, `./` or `../`, or ends with `/`.
  It lists that folder, keeps the names that start with the typed part, Enter goes into a folder,
  Tab completes (part 1).
- **Fuzzy:** any other text. It searches the project's files from `ctx.root`, fuzzily, as
  `find_files` does. It uses the same list as `p` (the `files` source's cached list, so one
  `rg --files` serves both). Rows are not passthrough, so the sorter ranks them; `text` is the
  path relative to the project; `complete` is that path (Tab gives `f src/widget.h`).

`p` is unchanged, hidden and ignored switches included. `f` in the project finds what `p` finds;
`f` leaves the project when you type a path. Root: `ctx.root`, the buffer's project root, as `p`
(my call, not Neovim's cwd).

**The default view (text with no prefix):**
- An empty prompt lists the prefixes, as today.
- Text that could become a prefix: the prefix rows it names are pinned above (as `? text` does),
  and no longer replace the files. Then come the `default_sources` rows.
- Then the `default_sources`, `{ "filesystem", "lines" }` by default: fuzzy files or a browsed
  folder, and a line jump for a number. So the content is `f`, which shares `p`'s list, the prefix
  helper rows and `lines`, mixed. A user's own `default_sources` keeps working, with the prefix
  rows above.

**Docs and tracking:** the README's `f` row and its default-view paragraph, `doc/controlk.txt`,
`CHANGELOG.md` (Unreleased); remove T24 and T27 from `TASKS.md`.

**Tests (harness):** `f wdgt` finds `src/widget.h`, and so does `wdgt` with no prefix; `f src/` and
`f ~/` browse; `c` lists `c`, `cm`, `cmo`, `ct` pinned above fuzzy files that contain a `c`; a
number still jumps to its line; an empty prompt lists the prefixes; Tab on a fuzzy row completes the
relative path.

## Approaches

- **Chosen (the owner's pick, option A):** `f` is fuzzy over the project plus path browsing outside
  it; `p` stays. They agree inside the project and differ in reach.
- `f` from Neovim's cwd and `p` from the project root: they would differ only when the two folders
  differ. Not chosen.
- One behaviour under two keys (`p` an alias of `f`): simplest, but drops `p`'s own role. Not chosen.

## Not in this design

`p` stays as it is. Streaming the default view is T7, after this. Creating files from the browser
is T31. A fuzzy `f` outside the project is not offered: out there, `f` browses.

## Risks

- With pinned prefix rows on top, Enter on the first row switches source when you wanted a file
  whose name starts with a prefix letter (`m`, `c`, `p`). It is today's behaviour for those
  letters, with files now listed below.
- Fuzzy mode lists a large project's files on the first keystroke (measured: `rg --files` 8 ms
  for 10k files; slower on slow filesystems, which is T7's case).
- Insert-mode Tab cannot be driven headless: the harness calls the action, and real insert mode
  needs a manual check.

## Left to the builder

Names of helpers, and the exact wording of the docs.
