local store = require("controlk.cmake_store")

-- Every spec runs with HOME (and USERPROFILE) in a temporary folder, so the real
-- ~/.controlk is never read or written.
local home, saved_home, saved_profile

local function realpath(path)
  return vim.fs.normalize(vim.uv.fs_realpath(path) or path)
end

local function project(name)
  local dir = home .. "/" .. name
  vim.fn.mkdir(dir, "p")
  return realpath(dir)
end

describe("cmake_store", function()
  before_each(function()
    saved_home, saved_profile = vim.env.HOME, vim.env.USERPROFILE
    home = realpath(vim.fn.tempname())
    vim.fn.mkdir(home, "p")
    home = realpath(home)
    vim.env.HOME = home
    vim.env.USERPROFILE = home
  end)

  after_each(function()
    vim.env.HOME = saved_home
    vim.env.USERPROFILE = saved_profile
    vim.fn.delete(home, "rf")
  end)

  it("keeps its file in ~/.controlk", function()
    assert.are.equal(home .. "/.controlk/cmake_build.json", store.file())
  end)

  it("gives nothing, and no error, when the file does not exist", function()
    local dir, err = store.get(project("proj"))
    assert.is_nil(dir)
    assert.is_nil(err)
  end)

  it("saves a folder and reads it back, creating ~/.controlk", function()
    local root = project("proj")
    assert.is_true(store.set(root, "/abs/proj-build"))
    assert.are.equal(1, vim.fn.isdirectory(home .. "/.controlk"))
    assert.are.equal("/abs/proj-build", store.get(root))
  end)

  it("keeps the value as entered and resolves a relative one from the project", function()
    local root = project("proj")
    store.set(root, "../proj-build")
    local map = vim.json.decode(table.concat(vim.fn.readfile(store.file()), "\n"))
    assert.are.equal("../proj-build", map[root])
    assert.are.equal(home .. "/proj-build", store.get(root))
  end)

  it("expands ~ in a value to the home folder", function()
    local root = project("proj")
    store.set(root, "~/builds/proj")
    assert.are.equal(home .. "/builds/proj", store.get(root))
  end)

  it("keys a project by its real path, so a symbolic link finds the same entry", function()
    local root = project("proj")
    local link = home .. "/link"
    -- dir: Windows makes a file link otherwise, which does not lead into the folder.
    assert(vim.uv.fs_symlink(root, link, { dir = true }))
    store.set(link, "/abs/b")
    assert.are.equal("/abs/b", store.get(root))
    local map = vim.json.decode(table.concat(vim.fn.readfile(store.file()), "\n"))
    assert.are.same({ [root] = "/abs/b" }, map)
  end)

  it("keeps the other projects' entries when it saves one", function()
    local a, b = project("a"), project("b")
    store.set(a, "/abs/a-build")
    store.set(b, "/abs/b-build")
    store.set(a, "/abs/a-other")
    assert.are.equal("/abs/a-other", store.get(a))
    assert.are.equal("/abs/b-build", store.get(b))
  end)

  it("reads the file afresh before each write, so another Neovim's entry is kept", function()
    local a, b = project("a"), project("b")
    store.set(a, "/abs/a-build")
    -- Another Neovim adds an entry behind our back.
    local map = vim.json.decode(table.concat(vim.fn.readfile(store.file()), "\n"))
    map[b] = "/abs/b-build"
    vim.fn.writefile({ vim.json.encode(map) }, store.file())
    store.set(a, "/abs/a-again")
    assert.are.equal("/abs/b-build", store.get(b))
  end)

  it("writes plain slashes, one entry per line, sorted", function()
    local a, b = project("a"), project("b")
    store.set(b, "/abs/b")
    store.set(a, "/abs/a")
    assert.are.same({
      "{",
      ('  "%s": "/abs/a",'):format(a),
      ('  "%s": "/abs/b"'):format(b),
      "}",
    }, vim.fn.readfile(store.file()))
  end)

  it("writes through a temporary file and a rename, and leaves no temporary file", function()
    local root = project("proj")
    local renamed = {}
    local rename = vim.uv.fs_rename
    vim.uv.fs_rename = function(from, to)
      table.insert(renamed, { from, to })
      return rename(from, to)
    end
    local ok = store.set(root, "/abs/b")
    vim.uv.fs_rename = rename
    assert.is_true(ok)
    assert.are.equal(1, #renamed)
    assert.are.equal(store.file(), renamed[1][2])
    assert.are_not.equal(store.file(), renamed[1][1])
    assert.are.same({ "cmake_build.json" }, vim.fn.readdir(home .. "/.controlk"))
  end)

  it("names the file and the problem for invalid JSON, and never overwrites it", function()
    local root = project("proj")
    vim.fn.mkdir(home .. "/.controlk", "p")
    vim.fn.writefile({ "{ not json" }, store.file())
    local dir, err = store.get(root)
    assert.is_nil(dir)
    assert.is_truthy(err:find("cmake_build.json", 1, true))
    assert.is_truthy(err:find("not valid JSON", 1, true))
    local ok, write_err = store.set(root, "/abs/b")
    assert.is_false(ok)
    assert.is_truthy(write_err:find("not valid JSON", 1, true))
    assert.are.same({ "{ not json" }, vim.fn.readfile(store.file()))
  end)

  it("names a file that is JSON but not an object", function()
    vim.fn.mkdir(home .. "/.controlk", "p")
    vim.fn.writefile({ '["a"]' }, store.file())
    local _, err = store.get(project("proj"))
    assert.is_truthy(err:find("not a JSON object", 1, true))
  end)

  it("reports an unreadable file and leaves it alone", function()
    -- A folder where the file should be cannot be read as a file, on every system.
    vim.fn.mkdir(store.file(), "p")
    local root = project("proj")
    local dir, err = store.get(root)
    assert.is_nil(dir)
    assert.is_truthy(err:find("cmake_build.json", 1, true))
    local ok = store.set(root, "/abs/b")
    assert.is_false(ok)
    assert.are.equal(1, vim.fn.isdirectory(store.file()))
  end)

  it("takes an empty file for an empty map", function()
    vim.fn.mkdir(home .. "/.controlk", "p")
    vim.fn.writefile({}, store.file())
    local root = project("proj")
    local dir, err = store.get(root)
    assert.is_nil(dir)
    assert.is_nil(err)
    assert.is_true(store.set(root, "/abs/b"))
    assert.are.equal("/abs/b", store.get(root))
  end)

  it("ignores an entry that is not a string", function()
    local root = project("proj")
    vim.fn.mkdir(home .. "/.controlk", "p")
    vim.fn.writefile({ vim.json.encode({ [root] = 3 }) }, store.file())
    local dir, err = store.get(root)
    assert.is_nil(dir)
    assert.is_nil(err)
  end)
end)
