local filesystem = require("controlk.sources.filesystem")

local root

-- The rows for `query`, waited for: fuzzy mode lists the project's files asynchronously.
local function list(query, files)
  local items
  local ctx = {
    root = root,
    cache = {},
    config = { files = files or { hidden = false, ignored = false } },
  }
  filesystem.items(query, ctx, function(result)
    items = result
  end)
  vim.wait(5000, function()
    return items ~= nil
  end, 10)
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
    local items = list("./re")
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
    -- Typed with "\\" on Windows, the folder's query is written with "/", as f does there.
    assert.are.equal(vim.fs.normalize(root) .. "/lua/", find(list(root .. "/"), "lua/").query)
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
    local names = { "$x.lua", "{a,b}.lua", "a b.lua", "[id].lua", "100%.lua", "#x.lua" }
    if vim.fn.has("win32") == 0 then
      table.insert(names, "*y.lua")
    end
    for _, name in ipairs(names) do
      vim.fn.writefile({}, root .. "/lua/" .. name)
    end
    local items = list("lua/")
    for _, name in ipairs(names) do
      assert.are.equal("lua/" .. name, find(items, name).complete, name)
    end
    -- expand() would turn "$x" into nothing, and every file in lua/ would match.
    local typed = list("./lua/$x")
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

  it("browses for a path and finds fuzzily for a name", function()
    local browse = { "", ".", "..", "./", "../x", "~", "~/x", "$HOME/x", "/etc", "C:/x", "src/" }
    for _, query in ipairs(browse) do
      assert.are.equal("browse", filesystem.mode(query, root), query)
    end
    for _, query in ipairs({ "wdgt", ".hid", "README", "nothere/x", "$HOMEx" }) do
      assert.are.equal("fuzzy", filesystem.mode(query, root), query)
    end
  end)

  it("browses a name typed after the slash of a folder that exists, as a shell does", function()
    assert.are.equal("browse", filesystem.mode("lua/in", root))
    assert.are.equal("browse", filesystem.mode("lua/controlk/x", root))
    if vim.fn.has("win32") == 1 then
      -- Windows paths typed with backslashes browse too.
      assert.are.equal("browse", filesystem.mode("lua\\in", root))
      assert.are.equal("browse", filesystem.mode(".\\lua\\", root))
    end
    assert.are.same(
      { "init.lua" },
      vim.tbl_map(function(item)
        return item.text
      end, list("lua/in"))
    )
  end)

  it("expands a leading $NAME that is set, and leaves the rest of the name alone", function()
    vim.env.CONTROLK_FS_PROBE = root
    local ok, items = pcall(list, "$CONTROLK_FS_PROBE/")
    local mode = filesystem.mode("$CONTROLK_FS_PROBE/x", root)
    vim.env.CONTROLK_FS_PROBE = nil
    assert.is_true(ok, items)
    assert.is_not_nil(find(items, "README.md"))
    assert.are.equal("browse", mode)
  end)

  it("finds the project's files for a name, with their path from the root", function()
    vim.fn.mkdir(root .. "/.git", "p")
    local items = list("ini")
    local init = find(items, "lua/init.lua")
    assert.is_not_nil(init)
    assert.are.equal("lua/init.lua", init.complete)
    assert.are.equal(root .. "/lua/init.lua", init.path)
    assert.is_nil(init.passthrough)
    assert.is_nil(find(items, ".hidden"))
  end)

  it("finds hidden files too when files.hidden is set", function()
    vim.fn.mkdir(root .. "/.git", "p")
    assert.is_not_nil(find(list("hid", { hidden = true, ignored = false }), ".hidden"))
  end)

  it("browses for a name outside a git project, as rg over a whole folder would be slow", function()
    local items = list("REA")
    assert.are.equal(1, #items)
    assert.are.equal("README.md", items[1].text)
    assert.is_true(items[1].passthrough)
  end)

  it("builds the fuzzy rows once per activation", function()
    vim.fn.mkdir(root .. "/.git", "p")
    local ctx =
      { root = root, cache = {}, config = { files = { hidden = false, ignored = false } } }
    local first, second
    filesystem.items("ini", ctx, function(items)
      first = items
    end)
    vim.wait(5000, function()
      return first ~= nil
    end, 10)
    filesystem.items("init", ctx, function(items)
      second = items
    end)
    vim.wait(5000, function()
      return second ~= nil
    end, 10)
    assert.is_true(rawequal(first, second))
  end)

  it("prefetches the fuzzy rows in a git project, so the first name finds them ready", function()
    vim.fn.mkdir(root .. "/.git", "p")
    local ctx =
      { root = root, cache = {}, config = { files = { hidden = false, ignored = false } } }
    filesystem.prefetch(ctx)
    vim.wait(5000, function()
      return ctx.cache["filesystem:fuzzy"] ~= nil and ctx.cache["filesystem:fuzzy"].ready
    end, 10)
    local got
    filesystem.items("ini", ctx, function(items)
      got = items
    end)
    -- Ready: the rows come back during the call.
    assert.is_not_nil(got)
    assert.is_not_nil(find(got, "lua/init.lua"))
  end)

  it("prefetches nothing outside a git project, where names browse", function()
    local ctx =
      { root = root, cache = {}, config = { files = { hidden = false, ignored = false } } }
    filesystem.prefetch(ctx)
    assert.are.same({}, ctx.cache)
  end)

  it("lists the root for a lone dot, keeping ./ in what it lists", function()
    local items = list(".")
    assert.is_not_nil(find(items, "README.md"))
    assert.are.equal("./lua/", find(items, "lua/").query)
  end)

  it("lists nothing, without an error, for a directory that does not exist", function()
    vim.v.errmsg = ""
    assert.are.same({}, list("nothere/"))
    assert.are.equal("", vim.v.errmsg)
  end)
end)
