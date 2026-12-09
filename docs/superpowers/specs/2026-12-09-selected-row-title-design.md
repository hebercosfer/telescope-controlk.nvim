# The full name of the selected row, in the preview's title (T26)

Decided with the owner on 2026-12-09, in conversation: "we can always have it on the title of the
grep preview". A "my call" marks a choice I made that the owner has not seen yet. Research behind
it: the `release-0-3-research` memory note.

## Why

A row longer than the list is wide is clipped without a mark (`make_entry` in
`lua/controlk/picker.lua` builds `tag  text  detail`, and the list window has `wrap = false`). With
cutie's 60-column list about 47 characters of text show, so two files in the same deep folder look
identical: the end of the path, which tells them apart, is the part that is cut. The owner always
has a preview window on screen.

## Behaviour

- **Where.** The title of the preview window (the border above the previewer) shows the selected
  row's full name and follows the selection on every move. It also does for a row with no file
  (`!`, `w`, commands): the pane stays empty and the title names the row.
- **"Locator" is never touched.** There is no text on the prompt box.
- **Without a preview window** (`cutie.preview = false`, or a default layout too narrow for one),
  the same text shows in a small floating window on the selected row's screen line, starting at the
  list window's right edge and running out over the editor (the owner's idea; decided: the whole
  name, not only the part the list clips). It follows the selection, closes with the locator and is
  placed again after a resize. It needs room: with fewer than 20 free columns to the right of the
  list it shows nothing (my call), and a name wider than the room is cut from the left, as above.
  It never takes focus, and sits above Telescope's windows.
- **The text.** The row's `text`, then its `detail` after two spaces, as the list shows them without
  the tag. If the row has a `path` and neither of them already holds the project-relative path, add
  `  path:lnum:col` (lnum and col when the row has them; the path as `fnamemodify(path, ":~:.")`).
  So a file row from `p` shows its path, an `f` row its name and path, a symbol
  `Widget::repaint()  src/widget.cpp:7:6`, and an LSP location its own `detail` once, not twice.
- **Too long.** A name wider than the title is cut from the left, keeping the end, with `…` first,
  by display width. The budget is the preview window's width minus 4 (Telescope's own, since plenary
  cuts a title from the right and would drop the end).
- **Safe.** Control characters (a newline throws inside plenary's border, a tab misaligns it) become
  a space. The update is wrapped in `pcall`, so a bad row can never break the selection.

## How (the builder's choice, with the constraint)

Use Telescope's public paths only. Two ways were found in the research: override the previewer
instance's `title(entry, dynamic)` method, which Telescope calls on every selection and applies
through `change_title` only when the result differs; or call `picker.preview_border:change_title`
from the `picker.set_selection` wrapper (`picker.lua`, around line 208), which already sees every
move. Whichever is used must be checked on all four CI pairs (Telescope v0.1.9, v0.2.0, v0.2.2 and
master): the previewer's title method and `dynamic_preview_title` differ between versions, and a
`preview_title` option freezes the title.

Build the preview title first and the float second, as separate commits (my call).

**The float.** `nvim_open_win` relative to the editor, `style = "minimal"`, `focusable = false`,
`noautocmd`, a `zindex` above Telescope's; created on the first selection and reused after; closed
when the picker closes. Its place comes from the list window's position and width and the selected
row (`picker:get_selection_row()`); in cutie, `lua/controlk/cutie.lua` already knows the boxes.
The highlight is `NormalFloat` (my call).

## Not in this change

Anything on the prompt box's border, and a configurable "Locator" (T32, independent of this).

## Tests (harness)

In the default and cutie styles: a row wider than the list shows its full text in the preview
border's title; the title follows `move_selection_next`; a name wider than the title is cut from the
left, starts with `…` and keeps its end; a symbol or `f` row shows `path:lnum:col`; a row with no
file (`!`) shows its text; a row whose text holds a newline does not raise.

Without a preview (`cutie.preview = false`): the float exists, on the selected row's screen line,
starts at the list's right edge and holds the full text; it follows `move_selection_next`; it is
gone after the locator closes; with fewer than 20 free columns it is not opened; with a preview
there is no float.

## Risks

- The float is a window of our own: its life (close, `:Telescope resume`), its place after a
  resize and in each layout, and being above Telescope's windows all need a check by hand as well
  as the harness.

- Titles are Telescope and plenary internals beyond `change_title`; a Telescope update can change
  them. The CI matrix and the harness check catch it.
- After a resize, the text cut for the old width stays until the next move.
- Row text differs per source, and T24 will change what the default view lists.

## Left to the builder

The helper's name and place (a pure function that builds the text from an item and a width is
easy to unit-test), and the exact wording of the docs.
