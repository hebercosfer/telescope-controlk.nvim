local lines = require("controlk.sources.lines")

describe("lines source", function()
  it("pins the jump, so a number goes to its line before any file it matches", function()
    local items
    lines.items("4", { origin_buf = vim.api.nvim_get_current_buf() }, function(result)
      items = result
    end)
    assert.are.equal(1, #items)
    assert.are.equal(4, items[1].lnum)
    assert.is_true(items[1].pinned)
  end)

  it("Tab writes the line, and the column when one was typed", function()
    for _, query in ipairs({ "4", "4:2" }) do
      local items
      lines.items(query, { origin_buf = vim.api.nvim_get_current_buf() }, function(result)
        items = result
      end)
      assert.are.equal(query, items[1].complete)
    end
  end)
end)
