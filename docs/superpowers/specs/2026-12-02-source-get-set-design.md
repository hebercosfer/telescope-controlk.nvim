# Sources that set a value: `get`, `set` and `enable_preview`

Approved by the owner on 2026-12-02. Replaces the item-level `preview` of
`2026-11-25-item-preview-design.md`, merged in #32 but not in a release yet.

## Why

#32 put the preview on each row: a `preview` closure returning an undo. The owner's `th`
colorscheme source then needed about 40 lines of bookkeeping (a row cache, the theme from before
the locator opened, a shared restore, an update on Enter for `:Telescope resume`). The owner
wants a source to read like a Telescope picker, with `enable_preview` as an option next to
`items`, the way `pickers.colorscheme = { enable_preview = true }` works for `<leader>cl`.

Preview, restore and Enter all do one thing for such a source: put a value in place. So the
source says how to read the setting and how to set it, and controlk does the rest.

## The contract

Three optional source fields, next to `prefix`, `title`, `tag` and `items`:

- `get()`: returns the setting's current value. Any Lua value.
- `set(value)`: puts `value` in place. Called with a row's value, or with what `get()` returned.
- `enable_preview`: `true` applies the selected row's value while it is selected. Default
  `false`, as in Telescope: without it, `set` runs on Enter only.

A row's value is `item.value`, or `item.text` when it has none. A source with `get` and `set`:

- **Becomes active** (its prefix typed, the locator opened on it, `:Telescope resume`): controlk
  calls `get()` once and keeps the result as the **saved value** of this activation.
- **Rows:** the row whose value matches the saved value gets `detail = "current"`, unless the
  source set a `detail` of its own. Match: equal, or, when both are tables, every field the row's
  value has is equal in the saved value. A row names part of a setting (`{ name = "zellner" }`)
  and the saved value can hold more of it (`{ name = …, background = … }`).
- **Selection moves** (preview on): `set(row value)`. The same row selected again, a redraw, or a
  rebuilt row with the same value, does not call `set` again.
- **No row selected** (the filter matches nothing; preview on, something previewed):
  `set(saved value)`.
- **Leaves** (another prefix typed, or text deleted back past the prefix's space) **or closes
  without Enter** (Esc, `<C-c>`, leaving the prompt): `set(saved value)` once, if a preview
  applied anything. Typing the prefix again starts a new activation: `get()` is read again, and
  since leaving restored first, it reads the real setting.
- **Enter on a row:** `set(row value)` after the locator closes, whether or not it was
  previewed, and nothing is restored. A row's own `run` still wins over the source's `set`.
- Errors from `get` or `set` are caught and sent to `vim.notify` at ERROR level; the locator
  stays open. A failed `get` disables preview and the `current` mark for that activation.

Restore by value, not by undo: the saved value is what the user had before this activation, so
there is no undo chain to keep in order, and the re-entrancy cases parked after #32 go away.

Rows of a `get`/`set` source must be told apart from other rows: `util.tag_items` stamps
`item.source` with the source id, as it stamps `tag`, so the adapter finds the source of a row
in the default view too.

## Removed

The item field `preview` and its undo, from #32: `lua/controlk/preview.lua` is rewritten for the
saved value, the README/vimdoc/CHANGELOG/CLAUDE.md text is replaced, and the harness `pv` source
becomes a `get`/`set` source. Not in a release, so nobody depends on it.

## The Telescope adapter

The hooks from #32 stay where they are: the picker instance's `set_selection` and
`close_windows`, installed from `attach_mappings`; the source switch in `on_input`; Enter's
branch that closes and acts. They now feed the saved-value bookkeeping instead of the undo.

## The owner's `th` source (dotfiles, uncommitted)

```lua
M.colorschemes = {
  prefix = "th", title = "Colorschemes (themes)", tag = "theme",
  enable_preview = true,
  items = function(_, _, done)
    local rows = {}
    for _, name in ipairs(vim.fn.getcompletion("", "color")) do
      rows[#rows + 1] = { text = name, value = { name = name } }
    end
    done(rows)
  end,
  -- The theme and 'background', as <leader>cl restores both. A row's value has no background,
  -- so a preview leaves it to the theme; the saved value puts it back.
  get = function()
    return { name = vim.g.colors_name or "default", background = vim.o.background }
  end,
  set = function(v)
    vim.cmd.colorscheme(v.name)
    if v.background then
      vim.o.background = v.background
    end
  end,
}
```

The vimdoc example is the same source.

## Tests and docs

- Unit: the bookkeeping module (activation reads `get` once, `set` on move, same value not set
  twice, `set(saved)` on no selection, on leave and on close, Enter sets and restores nothing,
  errors notified, a failed `get`).
- Harness, config session: a `get`/`set` test source with `enable_preview` on and off. Moving,
  Esc, Enter, a prefix switch and back (text deleted past the space, then retyped), an empty
  filter, leaving the prompt window, `:Telescope resume` after Enter, a hidden preview pane.
- README ("Your own sources"), vimdoc (fields, rules, a colorscheme example), CHANGELOG under
  Unreleased (replacing #32's line), CLAUDE.md's item fields and rules.

## Approaches

- **A. `get`/`set` on the source (chosen).** Sources that pick a value for a setting (themes,
  filetype, `background`, spell language) need two one-line functions. Not for previews that are
  not "set a value" (previewing a jump); a general hook can come back if a second kind needs it.
- **B. Source-level `preview`, `restore`, `run`.** Picker-shaped, but every source repeats the
  same three "apply a value" functions and keeps its own before-state. Not chosen.
- **C. Keep #32's item-level `preview` and undo.** Works, but every source rebuilds the
  bookkeeping the `th` source needed. Not chosen.

## Left to the builder

- Whether `set` on Enter runs before or after `run`-less rows close: after the locator closes,
  as `util.act` runs `run` today.
