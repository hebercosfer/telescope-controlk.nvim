local preview = require("controlk.preview")

describe("preview", function()
  local log
  local notified
  local notify = vim.notify

  -- A row whose preview logs itself and returns an undo that logs too.
  local function row(name)
    return {
      text = name,
      preview = function(item)
        table.insert(log, "preview " .. item.text)
        return function()
          table.insert(log, "undo " .. item.text)
        end
      end,
    }
  end

  before_each(function()
    log = {}
    notified = {}
    vim.notify = function(msg, level)
      table.insert(notified, { msg = msg, level = level })
    end
  end)
  after_each(function()
    vim.notify = notify
  end)

  it("previews the selected row", function()
    local p = preview.new()
    p:select(row("a"))
    assert.are.same({ "preview a" }, log)
  end)

  it("undoes the last preview before the next", function()
    local p = preview.new()
    p:select(row("a"))
    p:select(row("b"))
    assert.are.same({ "preview a", "undo a", "preview b" }, log)
  end)

  it("does not preview the same item twice", function()
    local p = preview.new()
    local a = row("a")
    p:select(a)
    p:select(a)
    assert.are.same({ "preview a" }, log)
  end)

  it("does not preview again a rebuilt row with the same keys", function()
    local p = preview.new()
    local function rebuilt()
      local r = row("a")
      r.path, r.bufnr, r.lnum, r.col, r.tag = "/x/a.lua", 4, 3, 1, "file"
      return r
    end
    local first, second = rebuilt(), rebuilt()
    p:select(first)
    p:select(second)
    assert.are.same({ "preview a" }, log)
    assert.are.equal(second, p.item)
    p:clear()
    assert.are.same({ "preview a", "undo a" }, log)
  end)

  it("previews a rebuilt row that differs only in lnum", function()
    local p = preview.new()
    local first, second = row("a"), row("a")
    first.lnum, second.lnum = 3, 4
    p:select(first)
    p:select(second)
    assert.are.same({ "preview a", "undo a", "preview a" }, log)
  end)

  it("previews a rebuilt row that differs in any one key", function()
    local base = { text = "a", path = "/x", bufnr = 4, lnum = 3, col = 1, tag = "file" }
    local other = { text = "b", path = "/y", bufnr = 5, lnum = 4, col = 2, tag = "buffer" }
    for key, value in pairs(other) do
      log = {}
      local p = preview.new()
      local first, second = row("a"), row("a")
      for k, v in pairs(base) do
        first[k], second[k] = v, v
      end
      second[key] = value
      p:select(first)
      p:select(second)
      assert.are.same({ "preview a", "undo a", "preview " .. second.text }, log, key)
    end
  end)

  it("undoes a preview at once when it selected another row while it ran", function()
    local p = preview.new()
    local outer = {
      text = "outer",
      preview = function()
        table.insert(log, "preview outer")
        p:select(row("inner"))
        return function()
          table.insert(log, "undo outer")
        end
      end,
    }
    p:select(outer)
    assert.are.same({ "preview outer", "preview inner", "undo outer" }, log)
    p:clear()
    assert.are.same({ "preview outer", "preview inner", "undo outer", "undo inner" }, log)
  end)

  it("undoes when a row without preview, or nothing, is selected", function()
    local p = preview.new()
    p:select(row("a"))
    p:select({ text = "plain" })
    p:select(nil)
    assert.are.same({ "preview a", "undo a" }, log)
  end)

  it("clear undoes once", function()
    local p = preview.new()
    p:select(row("a"))
    p:clear()
    p:clear()
    assert.are.same({ "preview a", "undo a" }, log)
  end)

  it("commit keeps the preview", function()
    local p = preview.new()
    p:select(row("a"))
    p:commit()
    p:clear()
    assert.are.same({ "preview a" }, log)
  end)

  it("re-previews an item selected again after a clear", function()
    local p = preview.new()
    local a = row("a")
    p:select(a)
    p:clear()
    p:select(a)
    assert.are.same({ "preview a", "undo a", "preview a" }, log)
  end)

  it("accepts a preview that returns nothing", function()
    local p = preview.new()
    local quiet = {
      text = "quiet",
      preview = function(item)
        table.insert(log, "preview " .. item.text)
      end,
    }
    p:select(quiet)
    p:clear()
    assert.are.same({ "preview quiet" }, log)
    assert.are.equal(0, #notified)
  end)

  it("notifies a preview error and keeps nothing pending", function()
    local p = preview.new()
    local bad = {
      text = "bad",
      preview = function()
        error("boom")
      end,
    }
    p:select(bad)
    p:select(row("a"))
    assert.are.equal(1, #notified)
    assert.truthy(notified[1].msg:find("controlk: preview failed:", 1, true))
    assert.truthy(notified[1].msg:find("boom", 1, true))
    assert.are.equal(vim.log.levels.ERROR, notified[1].level)
    assert.are.same({ "preview a" }, log)
  end)

  it("notifies an undo error and forgets it", function()
    local p = preview.new()
    local fragile = {
      text = "fragile",
      preview = function()
        return function()
          error("oops")
        end
      end,
    }
    p:select(fragile)
    p:clear()
    p:clear()
    assert.are.equal(1, #notified)
    assert.truthy(notified[1].msg:find("controlk: undo of preview failed:", 1, true))
    assert.truthy(notified[1].msg:find("oops", 1, true))
    assert.are.equal(vim.log.levels.ERROR, notified[1].level)
  end)
end)
