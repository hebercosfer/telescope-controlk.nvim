# Stream the default view (T7)

Decided with the owner on 2026-12-09. Their answers: they work in WSL, the files are mostly text
with some images, repositories of about 50k files are plausible, and rows may reorder when the
slowest source answers. A "my call" marks a choice I made that the owner has not seen yet. Research
behind it: the `release-0-3-research` memory note. **Built after T24**, which defines the default
sources and the pinned prefix rows.

## Why

The default view (text with no prefix) asks its sources together and shows rows only when all have
answered: `run_default` calls `util.collect`, and the dynamic finder's function blocks the main loop
in `util.await` (`lua/controlk/picker.lua`, `lua/controlk/util.lua`). Measured on Neovim 0.12.7:
- with an 800 ms source among the default sources, the first row appears at about 800 ms on every
  keystroke; three keys typed 100 ms apart finish their list 1.2 s after the last key, because the
  keystrokes queue behind the blocked loop;
- on 10k files the slowest real source costs 13 ms (`rg --files` 8 ms), so nothing is felt;
- on 100k files each keystroke takes 150 to 360 ms with fzf-native and shows nothing until the end.

After T24 the default view searches the whole tree fuzzily, so the file source is the slow one.

## Behaviour

- **No blocking.** The default view's finder asks every default source at once and returns at
  once. Each source's rows are handed to Telescope (`process_result`) when that source answers, not
  all at the end. Typing is never queued behind a slow source.
- **Order.** Rows keep the order of the sources, not of arrival: an unpinned row's `entry.index` is
  `rank * 1e6 + i` (rank: the source's place in `default_sources`), pinned rows keep `i`, so the
  sorter's pass-through and its tie-breaks follow source order. Pinned rows (the prefix rows)
  stay first.
- **Reordering is allowed** (owner: yes). When a slower source answers, its rows may rank among
  those already shown. The selection must not stay on a row of the previous query: after a batch,
  reset it to the first row (`picker:set_selection(picker:get_reset_row())`), unless the user has
  moved it since the query changed, in which case keep it (my call).
- **Staleness.** Each `_find` takes a generation number; an answer from an older query is dropped,
  and `process_complete` runs only when every source has answered and the generation is current
  (Telescope's sorter would otherwise drop every row after a late completion). The counter must
  survive `:Telescope resume`, which reuses the finder object.
- **Calling sources.** Emit after a source's call returns, so an error raised by `process_result`
  is not reported as that source failing. A source that errors or times out (5 s) gives its hint
  row as its own batch, as today.
- **Prefetch.** The file list (shared by `p` and the fuzzy `f` of T24) starts loading when the
  locator opens, so the first keystroke is warm.
- **Chunks.** A source with many rows hands them over in chunks of about 2000, with
  `vim.defer_fn(fn, 1)` between chunks (`vim.schedule` does not yield here), and stops as soon as
  `process_result` reports the prompt changed. Measured on 100k files: the first screenful at about
  55 to 60 ms warm. The size 2000 is my call.

## Not in this change

Caching the file list across activations (it needs a staleness rule), and any change to what the
sources return. `util.collect` stays for the code that still uses it.

## Tests

- Unit: the generation guard (a stale answer changes nothing), the index rule (source order, pinned
  first), chunking stops on a changed prompt.
- Harness, with a delayed source injected into `default_sources`: fast sources' rows show before
  the delayed one answers; the delayed rows join when it answers; three keys typed while it is
  pending are all processed and the last list is right, with one completion; an answer from an
  older query does not empty the new list; the selection is reset after a batch unless moved.
  A project of 10k files end to end. (A real 10k repository cannot show "before the slowest
  source", since `rg` takes 8 ms, hence the injected source.)

## Risks

- Late rows re-rank earlier ones and the selection can jump: the rule above limits it.
- Telescope's finder internals (`_find`, entry manager, completion callbacks) are not documented:
  the four CI Telescope versions and the harness catch a change.
- Chunk timing on a slow filesystem: if the owner also works under `/mnt/c`, `rg` itself is the
  cost, not the loop, and chunking cannot help that.

## Left to the builder

The names of the new helper (the research suggests `util.stream`, next to `collect`) and of the
finder, and the exact wording of the docs.
