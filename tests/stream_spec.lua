local stream = require("controlk.stream")

-- A deferral the test steps through by hand: `run()` runs what is waiting.
local function manual_defer()
  local queue = {}
  return {
    defer = function(fn)
      table.insert(queue, fn)
    end,
    run = function()
      local fns = queue
      queue = {}
      for _, fn in ipairs(fns) do
        fn()
      end
      return #fns
    end,
  }
end

-- A source whose answers the test gives by hand: `answer(query, items)`.
local function held_source(id)
  local waiting = {}
  return {
    id = id,
    tag = id,
    items = function(query, _, done)
      waiting[query] = done
    end,
    answer = function(query, items)
      local done = waiting[query]
      waiting[query] = nil
      done(items)
    end,
  }
end

local function sync_source(id, items)
  return {
    id = id,
    tag = id,
    items = function(_, _, done)
      done(vim.deepcopy(items))
    end,
  }
end

-- Records what a find hands over: the rows (text and index), batches and completions.
local function recorder(stop_at)
  local rec = { rows = {}, chunks = 0, completed = 0 }
  rec.opts = {
    add = function(item, index)
      table.insert(rec.rows, { text = item.text, index = index })
      return stop_at ~= nil and #rec.rows >= stop_at
    end,
    chunk = function()
      rec.chunks = rec.chunks + 1
    end,
    complete = function()
      rec.completed = rec.completed + 1
    end,
  }
  rec.texts = function()
    return vim.tbl_map(function(r)
      return r.text
    end, rec.rows)
  end
  return rec
end

describe("stream.index", function()
  it("orders rows by their source's rank, then by their place in it", function()
    assert.are.equal(3, stream.index(0, 3))
    assert.are.equal(2e6 + 5, stream.index(2, 5))
    assert.is_true(stream.index(1, 999999) < stream.index(2, 1))
  end)
end)

describe("stream.feed", function()
  it("hands rows over in chunks, waiting between them", function()
    local d = manual_defer()
    local got, finished = {}, nil
    stream.feed({ 1, 2, 3, 4, 5 }, {
      size = 2,
      defer = d.defer,
      live = function()
        return true
      end,
      add = function(item)
        table.insert(got, item)
      end,
      done = function(ok)
        finished = ok
      end,
    })
    assert.are.same({ 1, 2 }, got)
    assert.is_nil(finished)
    d.run()
    assert.are.same({ 1, 2, 3, 4 }, got)
    d.run()
    assert.are.same({ 1, 2, 3, 4, 5 }, got)
    assert.is_true(finished)
    assert.are.equal(0, d.run())
  end)

  it("stops as soon as add reports that the prompt changed", function()
    local d = manual_defer()
    local got, finished = {}, nil
    stream.feed({ 1, 2, 3, 4, 5, 6 }, {
      size = 2,
      defer = d.defer,
      live = function()
        return true
      end,
      add = function(item)
        table.insert(got, item)
        return item == 3
      end,
      done = function(ok)
        finished = ok
      end,
    })
    d.run()
    assert.are.same({ 1, 2, 3 }, got)
    assert.is_false(finished)
    assert.are.equal(0, d.run())
  end)

  it("stops before the next chunk once the find is no longer live", function()
    local d = manual_defer()
    local live, got, finished = true, {}, nil
    stream.feed({ 1, 2, 3 }, {
      size = 2,
      defer = d.defer,
      live = function()
        return live
      end,
      add = function(item)
        table.insert(got, item)
      end,
      done = function(ok)
        finished = ok
      end,
    })
    live = false
    d.run()
    assert.are.same({ 1, 2 }, got)
    assert.is_false(finished)
  end)

  it("finishes at once on an empty list, with no chunk", function()
    local chunks, finished = 0, nil
    stream.feed({}, {
      live = function()
        return true
      end,
      add = function() end,
      chunk = function()
        chunks = chunks + 1
      end,
      done = function(ok)
        finished = ok
      end,
    })
    assert.is_true(finished)
    assert.are.equal(0, chunks)
  end)
end)

describe("stream.find", function()
  local ctx = { cache = {} }

  it("hands each source's rows over as it answers, and completes once all have", function()
    local slow = held_source("slow")
    local rec = recorder()
    local state = stream.new()
    stream.find(state, {}, { slow, sync_source("fast", { { text = "f1" } }) }, "q", ctx, rec.opts)
    assert.are.same({ "f1" }, rec.texts())
    assert.are.equal(0, rec.completed)
    slow.answer("q", { { text = "s1" } })
    assert.are.same({ "f1", "s1" }, rec.texts())
    assert.are.equal(1, rec.completed)
  end)

  it("indexes rows by source order, the pinned rows first", function()
    local slow = held_source("slow")
    local rec = recorder()
    stream.find(
      stream.new(),
      { { text = "p1", pinned = true }, { text = "p2", pinned = true } },
      { slow, sync_source("fast", { { text = "f1" }, { text = "f2" } }) },
      "q",
      ctx,
      rec.opts
    )
    slow.answer("q", { { text = "s1" } })
    local index = {}
    for _, r in ipairs(rec.rows) do
      index[r.text] = r.index
    end
    assert.are.same({ p1 = 1, p2 = 2, s1 = 1e6 + 1, f1 = 2e6 + 1, f2 = 2e6 + 2 }, index)
  end)

  it("drops the answers of an older find, and completes only the newest", function()
    local slow = held_source("slow")
    local state = stream.new()
    local old, new = recorder(), recorder()
    stream.find(state, {}, { slow }, "a", ctx, old.opts)
    stream.find(state, {}, { slow }, "ab", ctx, new.opts)
    slow.answer("a", { { text = "stale" } })
    assert.are.same({}, old.rows)
    assert.are.same({}, new.rows)
    assert.are.equal(0, old.completed + new.completed)
    slow.answer("ab", { { text = "fresh" } })
    assert.are.same({ "fresh" }, new.texts())
    assert.are.equal(1, new.completed)
    assert.are.equal(0, old.completed)
  end)

  it("hands nothing over and does not complete after stop (the finder closed)", function()
    local slow = held_source("slow")
    local state = stream.new()
    local rec = recorder()
    stream.find(state, {}, { slow }, "a", ctx, rec.opts)
    stream.stop(state)
    slow.answer("a", { { text = "late" } })
    assert.are.same({}, rec.rows)
    assert.are.equal(0, rec.completed)
  end)

  it("does not complete a find whose prompt changed while it handed rows over", function()
    local rec = recorder(2)
    stream.find(
      stream.new(),
      {},
      { sync_source("fast", { { text = "1" }, { text = "2" }, { text = "3" } }) },
      "q",
      ctx,
      rec.opts
    )
    assert.are.same({ "1", "2" }, rec.texts())
    assert.are.equal(0, rec.completed)
  end)

  it("hands large lists over in chunks and completes after the last one", function()
    local d = manual_defer()
    local items = {}
    for i = 1, 5 do
      items[i] = { text = tostring(i) }
    end
    local rec = recorder()
    rec.opts.size = 2
    rec.opts.defer = d.defer
    stream.find(stream.new(), {}, { sync_source("many", items) }, "q", ctx, rec.opts)
    assert.are.same({ "1", "2" }, rec.texts())
    assert.are.equal(1, rec.chunks)
    assert.are.equal(0, rec.completed)
    d.run()
    d.run()
    assert.are.equal(5, #rec.rows)
    assert.are.equal(3, rec.chunks)
    assert.are.equal(1, rec.completed)
  end)

  it("completes at once with only pinned rows (the empty prompt)", function()
    local rec = recorder()
    stream.find(stream.new(), { { text = "p" } }, {}, "", ctx, rec.opts)
    assert.are.same({ "p" }, rec.texts())
    assert.are.equal(1, rec.completed)
  end)
end)
