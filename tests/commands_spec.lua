local commands = require("controlk.sources.commands")

local function list(query)
  local items
  commands.items(query, { cache = {}, origin_win = vim.api.nvim_get_current_win() }, function(r)
    items = r
  end)
  return items
end

describe("commands source", function()
  it("lists the commands with no run row for an empty query", function()
    local items = list("")
    assert.is_true(#items > 100)
    assert.is_nil(items[1].pinned)
  end)

  it("gives a command name its complete text", function()
    local found
    for _, item in ipairs(list("")) do
      if item.text == "write" then
        found = item
      end
    end
    assert.is_not_nil(found)
    assert.are.equal("write ", found.complete)
  end)

  it("gives the run row the command name Tab would complete, with a space", function()
    assert.are.equal("write ", list("wri")[1].complete)
  end)

  it("gives the run row the argument Tab would complete", function()
    assert.are.equal("set tabstop", list("set tabst")[1].complete)
  end)

  it("gives the run row no complete text when Tab offers nothing", function()
    assert.is_nil(list("let g:controlk_probe = 42")[1].complete)
    assert.is_nil(list("zzqq")[1].complete)
    -- After a line number Tab would name a command ("42!"): the jump stays as typed.
    assert.is_nil(list("42")[1].complete)
  end)

  it("puts a row that runs the typed command first", function()
    local items = list("let g:controlk_probe = 42")
    assert.are.equal(":let g:controlk_probe = 42", items[1].text)
    assert.is_true(items[1].pinned)
    items[1].run(items[1])
    assert.are.equal(42, vim.g.controlk_probe)
  end)

  it("reports an Ex error instead of raising it", function()
    local seen
    local real = vim.notify
    vim.notify = function(message)
      seen = message
    end
    local row = list("NoSuchCommandAtAll")[1]
    row.run(row)
    vim.notify = real
    assert.matches("E492", seen)
  end)
end)

describe("commands source with arguments", function()
  local function list_with(query)
    local items
    commands.items(query, {
      cache = {},
      origin_win = vim.api.nvim_get_current_win(),
      config = { prefix_map = { [":"] = "commands" } },
    }, function(r)
      items = r
    end)
    return items
  end

  it("completes the arguments as <Tab> would, after the run row", function()
    local items = list_with("set tabst")
    assert.are.equal(":set tabst", items[1].text)
    assert.are.equal("tabstop", items[2].text)
    assert.are.equal(": set tabstop", items[2].prompt)
    assert.are.equal(2, #items)
  end)

  it("notifies the output of the command it runs", function()
    local seen
    local real = vim.notify
    vim.notify = function(message)
      seen = message
    end
    local row = list_with("echo 6 * 7")[1]
    row.run(row)
    vim.notify = real
    assert.are.equal("42", seen)
  end)
end)
