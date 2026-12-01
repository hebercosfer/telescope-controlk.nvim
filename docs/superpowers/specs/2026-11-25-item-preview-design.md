# Items can preview while selected

Approved by the owner on 2026-11-25. A small change after the 0.1.0 release.

## Why

The owner's `th` source (colorschemes, in their own config) applies a theme only on Enter.
They want it to behave as their `<leader>cl` does, which is Telescope's `builtin.colorscheme`
with `enable_preview = true`: the theme changes as the selection moves, Esc puts the old one
back, and Enter keeps the one selected. controlk has no way for a source to know which row is
selected, so this needs a hook in the item contract. Any source can use it, not only themes.

## The contract

A new optional item field, `preview`: a function, called on the main loop with the item when
that row becomes the selection. It may return an undo function.

- controlk keeps at most one pending undo. Before it previews another row, it calls the pending
  undo, so each `preview` starts from the state the user had before the locator opened.
- The pending undo is called when the selection moves to another row (with or without
  `preview`), when a prefix switches the source, and when the locator closes without Enter
  acting: Esc, `<C-c>`, or any other close.
- **Enter is the final selection, and it can trigger an action.** On Enter, controlk drops the
  pending undo without calling it, closes the locator, then acts on the item as today (`run`,
  or open `path`/`bufnr`). So `run` sees the previewed state and can build on it, such as
  saving the choice. A row with `preview` and no `run` or location just keeps the preview.
- Enter on a row that keeps the picker open (`prompt`, `query`) is not a final selection: the
  rows change, and the undo is called as for any selection change.
- Errors raised by `preview` or by an undo are caught and sent to `vim.notify` at ERROR level,
  once per call; the locator stays open.
- A selection that lands on the same row again does not preview it again, and keeps the pending
  undo. The same row is the same table, or a new table with equal `text`, `path`, `bufnr`, `lnum`,
  `col` and `tag`. Dynamic sources rebuild their rows on every keystroke, and to the user an
  identical rebuilt row is a redraw, not a new selection; comparing tables alone would undo and
  preview the unchanged selected row on each key.

The contract names no Telescope type, so a Snacks adapter can honour it too.

## The Telescope adapter (`picker.lua`)

- Selection changes are taken from the picker's `set_selection`, wrapped on the picker
  instance, not from the previewer. That keeps previews working when the preview pane is hidden
  (cutie with `preview = false`, a layout without one, or a screen too narrow for it).
- The restore on close wraps the instance's `close_windows`, as `builtin.colorscheme` does.
- The bookkeeping (pending undo, same-item check, error handling) is plain Lua in a module of
  its own, so it is unit-tested without Telescope.

## The owner's `th` source (their config, left uncommitted)

```lua
preview = function()
  local before = vim.g.colors_name
  pcall(vim.cmd.colorscheme, name)
  return function() pcall(vim.cmd.colorscheme, before) end
end,
-- The preview pane shows the file you came from, coloured, as <leader>cl does. `path`, not
-- `bufnr`: make_entry gives Telescope "[No Name]" for a bufnr row, which previews nothing.
path = vim.api.nvim_buf_get_name(ctx.origin_buf),
```

`run` stays as it is, and wins over `path` on Enter, so nothing is opened.

## Tests and docs

- Unit: the bookkeeping module (undo order, at most one pending, Enter drops it, close calls
  it, errors notified, same row not previewed twice, even rebuilt).
- Harness: a test source whose rows set a variable in `preview` and restore it in their undo.
  Moving the selection changes it, Esc restores it, Enter keeps it and runs `run` after the
  preview, and switching prefix restores it.
- README (the item fields in "Your own sources"), vimdoc, and a CHANGELOG line under
  Unreleased. CLAUDE.md's list of item fields gains `preview`.

## Approaches

- **A. A `preview` field in controlk (chosen).** The preview happens inside the locator, for any
  source, and the core stays free of Telescope.
- **B. Hand `th` off to Telescope's colorscheme picker.** No controlk change, but it opens a
  second picker instead of previewing in the locator. Not chosen.

## Left to the builder

- Fast typing can preview several rows in a row, each undoing the last. Telescope's own picker
  does the same. Debounce only if the harness shows visible lag.
- Built-in sources get no previews in this change.
