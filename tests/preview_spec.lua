local preview = require("controlk.preview")

-- A source over one value, logging every get and set.
local function fake(opts)
  opts = opts or {}
  local source = {
    id = "fake",
    value = opts.value or "orig",
    log = {},
    enable_preview = opts.enable_preview ~= false,
  }
  source.get = function()
    table.insert(source.log, "get")
    if opts.get_error then
      error("get boom")
    end
    return source.value
  end
  source.set = function(v)
    table.insert(source.log, "set " .. vim.inspect(v))
    if opts.set_error and v == opts.set_error then
      error("set boom")
    end
    source.value = v
  end
  return source
end

local function row(text, extra)
  return vim.tbl_extend("force", { text = text, source = "fake" }, extra or {})
end

describe("preview values", function()
  it("value_of takes value, then text", function()
    assert.are.equal("a", preview.value_of({ text = "a" }))
    assert.are.same({ name = "a" }, preview.value_of({ text = "x", value = { name = "a" } }))
    assert.are.equal(false, preview.value_of({ text = "x", value = false }))
  end)

  it("matches equal values and a table row that is part of the saved table", function()
    assert.is_true(preview.matches("a", "a"))
    assert.is_false(preview.matches("a", "b"))
    assert.is_true(preview.matches({ name = "a" }, { name = "a", background = "dark" }))
    assert.is_false(preview.matches({ name = "b" }, { name = "a", background = "dark" }))
    assert.is_false(preview.matches("a", { name = "a" }))
  end)

  it("mark_current marks a copy and leaves the source's own rows alone", function()
    local cached = { row("a"), row("b") }
    local items = { cached[1], cached[2] }
    preview.mark_current(items, "b")
    assert.are.equal("current", items[2].detail)
    assert.is_nil(cached[2].detail)
    assert.are.equal(cached[1], items[1])
  end)

  it("mark_current marks the matching row and keeps a row's own detail", function()
    local items = { row("a"), row("b"), row("b", { detail = "mine" }) }
    preview.mark_current(items, "b")
    assert.is_nil(items[1].detail)
    assert.are.equal("current", items[2].detail)
    assert.are.equal("mine", items[3].detail)
  end)
end)

describe("preview.new", function()
  local notified
  local notify = vim.notify
  before_each(function()
    notified = {}
    vim.notify = function(msg, level)
      table.insert(notified, { msg = msg, level = level })
    end
  end)
  after_each(function()
    vim.notify = notify
  end)

  it("activate reads get once", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:select(row("b"))
    local gets = vim.tbl_filter(function(l)
      return l == "get"
    end, s.log)
    assert.are.equal(1, #gets)
    assert.are.same({ true, "orig" }, { live:saved() })
  end)

  it("select sets the row value when preview is on", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    assert.are.same({ "get", 'set "a"' }, s.log)
  end)

  it("select does not set again for a rebuilt row with the same value", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:select(row("a"))
    assert.are.same({ "get", 'set "a"' }, s.log)
  end)

  it("select(nil) after a preview sets the saved value", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:select(nil)
    assert.are.same({ "get", 'set "a"', 'set "orig"' }, s.log)
    live:select(nil)
    assert.are.equal(3, #s.log)
  end)

  it("restore sets the saved value once, and nothing without a preview", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:restore()
    assert.are.same({ "get" }, s.log)
    live:select(row("a"))
    live:restore()
    live:restore()
    assert.are.same({ "get", 'set "a"', 'set "orig"' }, s.log)
  end)

  it("activating another source restores the previous one first", function()
    local s, t = fake(), fake({ value = "t0" })
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:activate(t)
    assert.are.same({ "get", 'set "a"', 'set "orig"' }, s.log)
    assert.are.same({ "get" }, t.log)
    live:activate(nil)
    assert.is_false((live:saved()))
  end)

  it("activate says whether the same source's saved value changed since the last time", function()
    local s, t = fake(), fake({ value = "t0" })
    local live = preview.new()
    -- The first activation, and another source, have nothing the label could be stale against.
    assert.is_false(live:activate(s))
    assert.is_false(live:activate(t))
    assert.is_false(live:activate(t))
    -- An Enter set a new value while the locator was closed: the old label is stale.
    t.value = "t1"
    assert.is_true(live:activate(t))
    assert.is_false(live:activate(t))
    -- Not a source with get and set: nothing to compare.
    assert.is_false(live:activate(nil))
    assert.is_false(live:activate(s))
  end)

  it("activate counts a get that starts or stops failing as a change", function()
    local failing = false
    local s = fake()
    local get = s.get
    s.get = function(...)
      if failing then
        error("get boom")
      end
      return get(...)
    end
    local live = preview.new()
    live:activate(s)
    failing = true
    assert.is_true(live:activate(s))
    assert.are.equal(1, #notified)
    assert.is_false(live:activate(s))
    failing = false
    assert.is_true(live:activate(s))
  end)

  it("commit keeps the previewed value: restore then sets nothing", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:commit()
    live:restore()
    assert.are.same({ "get", 'set "a"' }, s.log)
  end)

  it("with enable_preview false, select never calls set", function()
    local s = fake({ enable_preview = false })
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:select(nil)
    live:restore()
    assert.are.same({ "get" }, s.log)
    assert.are.same({ true, "orig" }, { live:saved() })
  end)

  it("a failing set is notified and the next select still sets", function()
    local s = fake({ set_error = "bad" })
    local live = preview.new()
    live:activate(s)
    live:select(row("bad"))
    live:select(row("a"))
    assert.are.equal(1, #notified)
    assert.is_truthy(notified[1].msg:find("controlk: fake set failed:", 1, true))
    assert.are.equal(vim.log.levels.ERROR, notified[1].level)
    assert.are.equal('set "a"', s.log[#s.log])
  end)

  it("a failing get is notified and turns off preview for the activation", function()
    local s = fake({ get_error = true })
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:restore()
    assert.are.same({ "get" }, s.log)
    assert.are.equal(1, #notified)
    assert.is_truthy(notified[1].msg:find("controlk: fake get failed:", 1, true))
    assert.is_false((live:saved()))
  end)

  it("a hint row, or a row of another source, counts as no selection", function()
    local s = fake()
    local live = preview.new()
    live:activate(s)
    live:select(row("a"))
    live:select(row("fake failed: boom", { hint = true }))
    assert.are.same({ "get", 'set "a"', 'set "orig"' }, s.log)
    live:select(row("a"))
    live:select(row("b", { source = "other" }))
    assert.are.same({ "get", 'set "a"', 'set "orig"', 'set "a"', 'set "orig"' }, s.log)
  end)

  it("saved answers only for the active source when one is named", function()
    local s, t = fake(), fake({ value = "t0" })
    local live = preview.new()
    live:activate(s)
    assert.are.same({ true, "orig" }, { live:saved(s) })
    assert.is_false((live:saved(t)))
    assert.are.same({ true, "orig" }, { live:saved() })
  end)

  it("get and set receive ctx", function()
    local seen = {}
    local s = {
      id = "fake",
      enable_preview = true,
      get = function(ctx)
        seen.get = ctx
        return "orig"
      end,
      set = function(_, ctx)
        seen.set = ctx
      end,
    }
    local ctx = {}
    local live = preview.new()
    live:activate(s, ctx)
    live:select(row("a"))
    assert.are.equal(ctx, seen.get)
    assert.are.equal(ctx, seen.set)
    seen.set = nil
    preview.apply(s, row("b"), ctx)
    assert.are.equal(ctx, seen.set)
  end)

  it("apply says whether set worked", function()
    local s = fake({ set_error = "bad" })
    assert.is_true(preview.apply(s, row("a")))
    assert.is_false(preview.apply(s, row("bad")))
  end)

  it("selected calls on_select with the row value", function()
    local got
    local s = {
      id = "fake",
      on_select = function(value, item)
        got = { value, item.text }
      end,
    }
    preview.selected(s, row("a", { value = { name = "a" } }))
    assert.are.same({ { name = "a" }, "a" }, got)
    preview.selected({ id = "plain" }, row("b"))
  end)

  it("on_select errors are notified", function()
    preview.selected({
      id = "fake",
      on_select = function()
        error("pick boom")
      end,
    }, row("a"))
    assert.are.equal(1, #notified)
    assert.is_truthy(notified[1].msg:find("controlk: fake on_select failed:", 1, true))
    assert.are.equal(vim.log.levels.ERROR, notified[1].level)
  end)

  it("apply sets the row value and notifies an error", function()
    local s = fake({ set_error = "bad" })
    preview.apply(s, row("a"))
    assert.are.same({ 'set "a"' }, s.log)
    preview.apply(s, row("bad"))
    assert.are.equal(1, #notified)
    assert.is_truthy(notified[1].msg:find("controlk: fake set failed:", 1, true))
  end)
end)
