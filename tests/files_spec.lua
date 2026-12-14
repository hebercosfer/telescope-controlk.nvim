local files = require("controlk.sources.files")

describe("files source rg command", function()
  it("lists what rg lists by default", function()
    assert.are.same({ "rg", "--files", "--path-separator", "/" }, files.rg_command(nil))
    assert.are.same(
      { "rg", "--files", "--path-separator", "/" },
      files.rg_command({ hidden = false, ignored = false })
    )
  end)

  it("adds hidden paths, never .git itself", function()
    assert.are.same(
      { "rg", "--files", "--path-separator", "/", "--hidden", "--glob", "!.git" },
      files.rg_command({ hidden = true })
    )
  end)

  it("adds ignored files", function()
    assert.are.same(
      { "rg", "--files", "--path-separator", "/", "--no-ignore" },
      files.rg_command({ ignored = true })
    )
  end)
end)

describe("files.list", function()
  local function new_ctx(root)
    return { root = root, cache = {}, config = { files = { hidden = false, ignored = false } } }
  end
  -- The list as given, with "/" separators on every platform, waited for and sorted (a copy: the
  -- cached list is shared).
  local function list(ctx)
    local got
    files.list(ctx, function(paths)
      got = paths
    end)
    vim.wait(5000, function()
      return got ~= nil
    end, 10)
    local copy = vim.list_extend({}, got or {})
    table.sort(copy)
    return copy
  end

  it("lists the project's files once per activation", function()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/sub", "p")
    vim.fn.writefile({}, root .. "/a.txt")
    vim.fn.writefile({}, root .. "/sub/b.txt")
    local ctx = new_ctx(root)
    assert.are.same({ "a.txt", "sub/b.txt" }, list(ctx))
    vim.fn.delete(root .. "/a.txt")
    assert.are.same({ "a.txt", "sub/b.txt" }, list(ctx))
    assert.are.same({ "sub/b.txt" }, list(new_ctx(root)))
    vim.fn.delete(root, "rf")
  end)

  it("starts listing on prefetch, so the source's first call finds the list", function()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.fn.writefile({}, root .. "/a.txt")
    local ctx = new_ctx(root)
    files.prefetch(ctx)
    vim.wait(5000, function()
      return ctx.cache.files ~= nil and ctx.cache.files.ready
    end, 10)
    local got
    files.items("", ctx, function(items)
      got = items
    end)
    assert.are.equal(1, got and #got)
    vim.fn.delete(root, "rf")
  end)
end)
