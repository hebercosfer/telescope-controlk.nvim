-- The default view, streamed: its sources are asked at once and each one's rows are handed over
-- as soon as it answers, so a slow source never holds up the others or the typing. Pure Lua:
-- picker.lua hands the rows to Telescope.

local util = require("controlk.util")

local M = {}

--- How many rows are handed over before the loop is given back for a moment, so that a list of
--- 50k files does not freeze the typing. About the first screenful of a 100k list in 60 ms.
M.CHUNK_SIZE = 2000

--- A row's place in the default view (Telescope's entry.index): by its source's rank first,
--- then by its place in that source's answer, whatever order the sources answer in. Rank 0 is
--- the prefix rows, pinned above everything; the default sources are ranked 1, 2... in the
--- order of `default_sources`.
---@param rank integer
---@param i integer
---@return integer
function M.index(rank, i)
  return rank * 1e6 + i
end

--- Hand `items` over one by one in chunks of `size`, with `defer` between chunks. Stops when
--- `add` returns true (the prompt has changed) or when `live()` is false before a chunk.
--- `chunk()` runs after each chunk that handed rows over; `done(true)` once every item was
--- handed over, `done(false)` when it stopped.
---@class controlk.FeedOpts
---@field add fun(item: table, i: integer): boolean|nil true stops
---@field live fun(): boolean
---@field done fun(finished: boolean)
---@field chunk fun()|nil
---@field size integer|nil default CHUNK_SIZE
---@field defer fun(fn: fun())|nil default vim.defer_fn(fn, 1)

---@param items table[]
---@param opts controlk.FeedOpts
function M.feed(items, opts)
  local size = opts.size or M.CHUNK_SIZE
  -- defer_fn, not vim.schedule: a scheduled callback runs before the keys typed meanwhile.
  local defer = opts.defer or function(fn)
    vim.defer_fn(fn, 1)
  end
  local i = 0
  local function step()
    if not opts.live() then
      return opts.done(false)
    end
    local last = math.min(i + size, #items)
    local first = i + 1
    while i < last do
      i = i + 1
      if opts.add(items[i], i) then
        return opts.done(false)
      end
    end
    if opts.chunk and i >= first then
      opts.chunk()
    end
    if i >= #items then
      return opts.done(true)
    end
    defer(step)
  end
  step()
end

--- The state a finder keeps across its finds: the number of the newest find. It lives as long
--- as the finder object, which `:Telescope resume` reuses, so an answer to a find from before a
--- resume is still known to be old.
---@return { generation: integer }
function M.new()
  return { generation = 0 }
end

--- Make every find started so far old: their answers are dropped (the finder was closed).
---@param state { generation: integer }
function M.stop(state)
  state.generation = state.generation + 1
end

---@class controlk.FindOpts
---@field add fun(item: table, index: integer): boolean|nil true when the prompt has changed
---@field complete fun()
---@field chunk fun()|nil
---@field timeout_ms integer|nil
---@field size integer|nil
---@field defer fun(fn: fun())|nil

--- One find of the default view. `pinned` rows (rank 0) are handed over first, then the rows of
--- each source as it answers, in chunks. `complete()` runs once every row of every source has
--- been handed over, and only for the newest find whose prompt has not changed: answers to an
--- older find are dropped.
---@param state { generation: integer } from M.new
---@param pinned table[]
---@param sources table[]
---@param query string
---@param ctx table
---@param opts controlk.FindOpts
function M.find(state, pinned, sources, query, ctx, opts)
  state.generation = state.generation + 1
  local generation = state.generation
  local stopped = false
  local function live()
    return not stopped and state.generation == generation
  end

  local pending = #sources + 1
  local function finished(all)
    if not all then
      stopped = true
    end
    pending = pending - 1
    if pending == 0 and live() then
      opts.complete()
    end
  end

  local function hand(rank, items)
    if not live() then
      return
    end
    M.feed(items, {
      add = function(item, i)
        return opts.add(item, M.index(rank, i))
      end,
      live = live,
      done = finished,
      chunk = opts.chunk,
      size = opts.size,
      defer = opts.defer,
    })
  end

  hand(0, pinned)
  util.stream(sources, query, ctx, hand, opts.timeout_ms)
end

return M
