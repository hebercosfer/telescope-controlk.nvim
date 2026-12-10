local filesystem = require("controlk.sources.filesystem")

local root

local function list(query)
  local items
  filesystem.items(query, { root = root }, function(result)
    items = result
  end)
  return items
end

local function find(items, text)
  for _, item in ipairs(items) do
    if item.text == text then
      return item
    end
  end
end

describe("filesystem source", function()
  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/lua/controlk", "p")
    vim.fn.writefile({}, root .. "/README.md")
    vim.fn.writefile({}, root .. "/.hidden")
    vim.fn.writefile({}, root .. "/lua/init.lua")
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  it("lists the root with directories first, hidden entries included", function()
    local texts = vim.tbl_map(function(item)
      return item.text
    end, list(""))
    assert.are.same({ "lua/", ".hidden", "README.md" }, texts)
  end)

  it("narrows by the start of the name, ignoring case", function()
    local items = list("re")
    assert.are.equal(1, #items)
    -- The source normalizes paths: forward slashes on Windows too.
    assert.are.equal(vim.fs.normalize(root .. "/README.md"), items[1].path)
  end)

  it("gives a directory the query that enters it, keeping what was typed", function()
    assert.are.equal("lua/", find(list(""), "lua/").query)
    assert.are.equal("lua/controlk/", find(list("lua/"), "controlk/").query)
    assert.is_nil(find(list("lua/"), "init.lua").query)
  end)

  it("keeps an absolute path absolute", function()
    assert.are.equal(root .. "/lua/", find(list(root .. "/"), "lua/").query)
  end)

  it("gives a file its complete text and a folder its query", function()
    local items = list("")
    assert.are.equal("README.md", find(items, "README.md").complete)
    assert.is_nil(find(items, "lua/").complete)
    assert.are.equal("lua/", find(items, "lua/").query)
  end)

  it("keeps the typed folder in complete", function()
    assert.are.equal("lua/init.lua", find(list("lua/"), "init.lua").complete)
  end)

  it("takes names with $, braces, spaces and brackets literally", function()
    local names = { "$x.lua", "{a,b}.lua", "a b.lua", "[id].lua" }
    for _, name in ipairs(names) do
      vim.fn.writefile({}, root .. "/lua/" .. name)
    end
    local items = list("lua/")
    for _, name in ipairs(names) do
      assert.are.equal("lua/" .. name, find(items, name).complete, name)
    end
    -- expand() would turn "$x" into nothing, and every file in lua/ would match.
    local typed = list("lua/$x")
    assert.are.equal(1, #typed)
    assert.are.equal("$x.lua", typed[1].text)
  end)

  it("expands a leading ~", function()
    -- Windows reads the home folder from USERPROFILE.
    local home, profile = vim.env.HOME, vim.env.USERPROFILE
    vim.env.HOME, vim.env.USERPROFILE = root, root
    local ok, items = pcall(list, "~/")
    vim.env.HOME, vim.env.USERPROFILE = home, profile
    assert.is_true(ok, items)
    assert.is_not_nil(find(items, "README.md"))
  end)

  it("lists the home folder for a lone ~, keeping ~/ in what it lists", function()
    local home, profile = vim.env.HOME, vim.env.USERPROFILE
    vim.env.HOME, vim.env.USERPROFILE = root, root
    local ok, items = pcall(list, "~")
    vim.env.HOME, vim.env.USERPROFILE = home, profile
    assert.is_true(ok, items)
    assert.is_not_nil(find(items, "README.md"))
    assert.are.equal("~/lua/", find(items, "lua/").query)
    assert.are.equal("~/README.md", find(items, "README.md").complete)
  end)

  it("lists nothing, without an error, for a directory that does not exist", function()
    vim.v.errmsg = ""
    assert.are.same({}, list("nothere/"))
    assert.are.equal("", vim.v.errmsg)
  end)
end)
