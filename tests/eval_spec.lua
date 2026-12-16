local eval = require("controlk.sources.eval")

local function row(query)
  local items
  eval.items(query, {}, function(result)
    items = result
  end)
  assert.are.equal(1, #items)
  return items[1]
end

describe("eval source", function()
  it("lists the expression, with its result as the preview's lines", function()
    local item = row("{ a = 1, b = 2 }")
    assert.are.equal("{ a = 1, b = 2 }", item.text)
    assert.are.same(vim.split(vim.inspect({ a = 1, b = 2 }), "\n"), item.preview)
    assert.are.same({ "42" }, row("6*7").preview)
    assert.are.same({ "a", "b" }, row("'a\\nb'").preview)
  end)

  it("copies the result on Enter", function()
    local item = row("6*7")
    local notify = vim.notify
    vim.notify = function() end
    item.run(item)
    vim.notify = notify
    assert.are.equal("42", vim.fn.getreg('"'))
  end)

  it("shows a whole error in the preview", function()
    local item = row("1 +")
    assert.is_true(item.hint)
    assert.are.same(vim.split(item.text, "\n"), item.preview)
  end)
end)
