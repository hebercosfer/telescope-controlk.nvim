local buffers = require("controlk.sources.buffers")

describe("buffers source", function()
  it("Tab writes a named buffer's name; an unnamed one has nothing to write", function()
    local file = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "x" }, file)
    vim.cmd.edit(file)
    vim.cmd.enew()
    local items
    buffers.items("", { origin_buf = vim.api.nvim_get_current_buf() }, function(result)
      items = result
    end)
    local named, unnamed = 0, 0
    for _, item in ipairs(items) do
      if item.text == "[No Name]" then
        assert.is_nil(item.complete)
        unnamed = unnamed + 1
      else
        assert.are.equal(item.text, item.complete)
        named = named + 1
      end
    end
    assert.is_true(named >= 1 and unnamed >= 1)
    vim.fn.delete(file)
  end)
end)
