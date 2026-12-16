local cmake = require("controlk.cmake")

local fixtures = vim.fn.getcwd() .. "/tests/fixtures"

local function targets_by_name(model)
  local by_name = {}
  for _, target in ipairs(model.targets) do
    by_name[target.name] = target
  end
  return by_name
end

describe("cmake.read_model", function()
  it("lists every target with its type and definition site", function()
    local model = cmake.read_model(fixtures .. "/build")
    assert.is_truthy(model)
    assert.are.equal(3, #model.targets)

    local by_name = targets_by_name(model)
    assert.are.equal("EXECUTABLE", by_name.app.type)
    assert.are.equal("STATIC_LIBRARY", by_name.corelib.type)
    assert.are.equal("UTILITY", by_name.docs.type)

    assert.are.equal(5, by_name.app.lnum)
    assert.are.equal(4, by_name.corelib.lnum)
    assert.are.equal(8, by_name.docs.lnum)
    assert.is_truthy(by_name.app.path:match("/CMakeLists%.txt$"))
  end)

  it("returns nil when the build directory has no File API reply", function()
    assert.is_nil(cmake.read_model(fixtures .. "/no-such-build"))
  end)

  it("sorts targets by name", function()
    local model = cmake.read_model(fixtures .. "/build")
    assert.are.same(
      { "app", "corelib", "docs" },
      { model.targets[1].name, model.targets[2].name, model.targets[3].name }
    )
  end)
end)

describe("cmake.parse_codemodel", function()
  it("follows parent nodes to find a file that is only set on an ancestor", function()
    local reply = "/reply"
    local model = {
      paths = { source = "/src" },
      configurations = { { targets = { { jsonFile = "t.json" } } } },
    }
    local target = {
      name = "lib",
      type = "STATIC_LIBRARY",
      backtrace = 1,
      backtraceGraph = {
        files = { "sub/CMakeLists.txt" },
        nodes = {
          { file = 0 },
          { command = 0, line = 12, parent = 0 },
        },
      },
    }
    local parsed = cmake.parse_codemodel(model, reply, function(path)
      assert.are.equal("/reply/t.json", path)
      return target
    end)

    assert.are.equal("/src/sub/CMakeLists.txt", parsed.targets[1].path)
    assert.are.equal(12, parsed.targets[1].lnum)
  end)

  it("skips targets whose files cannot be read", function()
    local model = {
      paths = { source = "/src" },
      configurations = {
        { targets = { { jsonFile = "missing.json" }, { jsonFile = "ok.json" } } },
      },
    }
    local parsed = cmake.parse_codemodel(model, "/reply", function(path)
      if path:match("missing") then
        error("no such file")
      end
      return { name = "ok", type = "UTILITY" }
    end)
    assert.are.equal(1, #parsed.targets)
    assert.are.equal("ok", parsed.targets[1].name)
    assert.is_nil(parsed.targets[1].path)
  end)
end)

describe("cmake.parse_tests", function()
  it("reads test names from ctest's JSON output", function()
    local text = table.concat(vim.fn.readfile(fixtures .. "/ctest.json"), "\n")
    assert.are.same({ "smoke", "corelib_unit" }, cmake.parse_tests(text))
  end)

  it("reports invalid output instead of failing", function()
    local names, err = cmake.parse_tests("not json")
    assert.is_nil(names)
    assert.is_truthy(err)
  end)
end)

describe("cmake.exact_test_regex", function()
  it("anchors plain names", function()
    assert.are.equal("^smoke$", cmake.exact_test_regex("smoke"))
  end)

  it("escapes regex metacharacters", function()
    assert.are.equal("^a\\.b\\(1\\)\\+$", cmake.exact_test_regex("a.b(1)+"))
  end)
end)

describe("cmake.configure_command", function()
  it("exports compile_commands.json for clangd", function()
    local cmd = require("controlk.cmake").configure_command("/p", "/p/build")
    assert.are.same(
      { "cmake", "-S", "/p", "-B", "/p/build", "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON" },
      cmd
    )
  end)
end)

-- The build folder: the store, the resolver, the candidates of the message box and `-B`. HOME
-- (and USERPROFILE) point at a temporary folder, so the real ~/.controlk is never touched.
describe("cmake build folder", function()
  local store = require("controlk.cmake_store")
  local home, saved_home, saved_profile

  local function realpath(path)
    return vim.fs.normalize(vim.uv.fs_realpath(path) or path)
  end

  before_each(function()
    saved_home, saved_profile = vim.env.HOME, vim.env.USERPROFILE
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    home = realpath(dir)
    vim.env.HOME = home
    vim.env.USERPROFILE = home
  end)

  after_each(function()
    vim.env.HOME = saved_home
    vim.env.USERPROFILE = saved_profile
    vim.fn.delete(home, "rf")
  end)

  local function folder(path)
    vim.fn.mkdir(home .. "/" .. path, "p")
    return realpath(home .. "/" .. path)
  end

  -- A project: a folder with a CMakeLists.txt.
  local function project(path)
    local dir = folder(path)
    vim.fn.writefile({ "project(x)" }, dir .. "/CMakeLists.txt")
    return dir
  end

  -- A configured build folder: a CMakeCache.txt naming the source folder it was made for.
  local function configured(path, source)
    local dir = folder(path)
    vim.fn.writefile({
      "# This is the CMakeCache file.",
      "CMAKE_GENERATOR:INTERNAL=Ninja",
      "CMAKE_HOME_DIRECTORY:INTERNAL=" .. source,
    }, dir .. "/CMakeCache.txt")
    return dir
  end

  local function cfg(build_dir)
    return { cmake = { build_dir = build_dir } }
  end

  describe("build_dir_for", function()
    it("takes the saved folder first, then cmake.build_dir, then the search", function()
      local root = project("proj")
      configured("proj/build", root)
      assert.are.same({ root .. "/build", "found" }, { cmake.build_dir_for(root, cfg(nil)) })
      assert.are.same({ root .. "/out", "config" }, { cmake.build_dir_for(root, cfg("out")) })
      store.set(root, "../proj-build")
      assert.are.same({ home .. "/proj-build", "store" }, { cmake.build_dir_for(root, cfg("out")) })
    end)

    it("gives nothing when no folder is saved, set or found", function()
      local root = project("proj")
      local dir, from, err = cmake.build_dir_for(root, cfg(nil))
      assert.is_nil(dir)
      assert.is_nil(from)
      assert.is_nil(err)
    end)

    it("gives the store's problem instead of raising", function()
      local root = project("proj")
      configured("proj/build", root)
      vim.fn.mkdir(home .. "/.controlk", "p")
      vim.fn.writefile({ "{" }, store.file())
      local dir, _, err = cmake.build_dir_for(root, cfg(nil))
      assert.is_nil(dir)
      assert.is_truthy(err:find("cmake_build.json", 1, true))
    end)
  end)

  describe("find_root", function()
    it("prefers the project whose build folder is saved", function()
      local outer = project("outer")
      local inner = project("outer/sub")
      configured("outer/build", outer)
      assert.are.equal(outer, cmake.find_root(inner, cfg(nil)))
      store.set(inner, "../../sub-build")
      assert.are.equal(inner, cmake.find_root(inner, cfg(nil)))
    end)

    -- A build folder outside the project is not found by the search, so before one is saved no
    -- root has a build folder: the project is then its top CMakeLists.txt, the one CMake is
    -- configured from, not src/'s, and not one above the git project.
    it("with no build folder yet, is the top CMakeLists.txt inside the git project", function()
      project("ws")
      local app = project("ws/app")
      vim.fn.mkdir(app .. "/.git", "p")
      local src = project("ws/app/src")
      assert.are.equal(app, cmake.find_root(src, cfg(nil)))
      assert.are.equal(app, cmake.find_root(app, cfg(nil)))
    end)
  end)

  describe("cache_home", function()
    it("reads CMAKE_HOME_DIRECTORY from the cache", function()
      local root = project("proj")
      local dir = configured("proj-build", root)
      assert.are.equal(root, cmake.cache_home(dir))
      assert.is_nil(cmake.cache_home(folder("empty")))
    end)
  end)

  describe("candidates", function()
    it("lists folders next to and inside the project that were configured for it", function()
      local root = project("ws/app")
      local other = project("ws/other")
      local expected = {
        configured("ws/build-app-Debug", root),
        configured("ws/app-build", root),
        configured("ws/app/build", root),
        configured("ws/app/cmake-build-release", root),
      }
      configured("ws/build-other", other) -- configured for another project
      folder("ws/build-empty") -- no cache
      configured("ws/unrelated", root) -- not a build folder name
      table.sort(expected)
      assert.are.same(expected, cmake.candidates(root))
    end)
  end)

  describe("parse_build_query", function()
    it("is nil for a query that does not start with -B", function()
      assert.is_nil(cmake.parse_build_query("widget"))
      assert.is_nil(cmake.parse_build_query(""))
      assert.is_nil(cmake.parse_build_query("-Bx"))
    end)

    it("splits -B, the folder and the target text", function()
      assert.are.same({ dir = "", done = false, rest = "" }, cmake.parse_build_query("-B"))
      assert.are.same({ dir = "", done = false, rest = "" }, cmake.parse_build_query("-B "))
      assert.are.same(
        { dir = "../bu", done = false, rest = "" },
        cmake.parse_build_query("-B ../bu")
      )
      assert.are.same(
        { dir = "../build", done = true, rest = "" },
        cmake.parse_build_query("-B ../build ")
      )
      assert.are.same(
        { dir = "../build", done = true, rest = "widget main" },
        cmake.parse_build_query("-B  ../build  widget main")
      )
    end)
  end)

  describe("load_model", function()
    local system, executable

    before_each(function()
      system, executable = vim.system, vim.fn.executable
      vim.fn.executable = function()
        return 1
      end
    end)

    after_each(function()
      vim.system, vim.fn.executable = system, executable
    end)

    local function load(root, build_dir)
      local ran = {}
      vim.system = function(cmd)
        table.insert(ran, cmd)
        error("load_model must not run anything")
      end
      local result
      cmake.load_model({ cmake_root = root, config = cfg(build_dir), cache = {} }, function(state)
        result = state
      end)
      return result, ran
    end

    it("asks for a build folder when none is found", function()
      local root = project("proj")
      local state, ran = load(root)
      assert.is_true(state.choose)
      assert.are.same({}, ran)
    end)

    it("never runs cmake on a folder that has a cache, and offers to reload", function()
      local root = project("proj")
      local dir = configured("proj/build", root)
      local cache = dir .. "/CMakeCache.txt"
      local before = vim.fn.readfile(cache)
      local state, ran = load(root)
      assert.is_true(state.reload)
      assert.are.equal(dir, state.build_dir)
      assert.are.same({}, ran)
      assert.are.same(before, vim.fn.readfile(cache))
    end)

    it("offers to configure a folder with no cache", function()
      local root = project("proj")
      local state, ran = load(root, "out")
      assert.is_true(state.configure)
      assert.are.equal(root .. "/out", state.build_dir)
      assert.are.same({}, ran)
    end)

    it("gives the store's problem as the error", function()
      local root = project("proj")
      vim.fn.mkdir(home .. "/.controlk", "p")
      vim.fn.writefile({ "nope" }, store.file())
      local state = load(root)
      assert.is_truthy(state.error:find("cmake_build.json", 1, true))
    end)
  end)
end)

describe("cm -B", function()
  local root

  before_each(function()
    root = vim.fs.normalize(vim.uv.fs_realpath(vim.fn.tempname()) or vim.fn.tempname())
    vim.fn.mkdir(root .. "/build-x", "p")
    vim.fn.mkdir(root .. "/src", "p")
    vim.fn.writefile({ "project(p)" }, root .. "/CMakeLists.txt")
    vim.fn.writefile({}, root .. "/build.sh")
    vim.system({ "git", "init", "-q" }, { cwd = root }):wait()
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  -- In a git project `f` finds a bare name fuzzily, among files; `-B` wants folders, so it
  -- always lists the folder, as `f` does for a path.
  it("lists the folders that start with a bare name, in a git project too", function()
    local items
    local ctx = {
      root = root,
      cmake_root = root,
      cache = {},
      config = { files = { hidden = false, ignored = false } },
    }
    require("controlk.sources.cmake").cmake_targets.items("-B bu", ctx, function(result)
      items = result
    end)
    vim.wait(5000, function()
      return items ~= nil
    end, 10)
    local queries = vim.tbl_map(function(item)
      return item.query or item.text
    end, items)
    assert.are.same({ "-B build-x/" }, queries)
  end)
end)

describe("cm before the model is loaded", function()
  local root

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/build", "p")
    vim.fn.writefile({ "project(p)" }, root .. "/CMakeLists.txt")
    root = vim.fs.normalize(vim.uv.fs_realpath(root))
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  local function rows()
    local items
    local ctx = {
      root = root,
      cmake_root = root,
      cache = {},
      config = { cmake = { build_dir = "build" } },
    }
    require("controlk.sources.cmake").cmake_targets.items("", ctx, function(result)
      items = result
    end)
    vim.wait(5000, function()
      return items ~= nil
    end, 10)
    return items
  end

  -- A pinned row is the one selected: Enter must act, not open the help of the message row. The
  -- folder is named from the project, so the list's narrow window shows it, and a folder found
  -- by itself can be changed.
  local function assert_action(items, message, action)
    assert.are.equal(3, #items)
    assert.is_true(items[1].hint)
    assert.are.equal(message, items[1].text)
    assert.are.equal(1, items[2].text:find(action, 1, true), items[2].text)
    assert.is_true(items[2].pinned)
    assert.are.equal("Choose another build folder…", items[3].text)
    assert.is_not_nil(items[3].run)
    assert.is_not_true(items[3].pinned)
  end

  it("selects Reload CMake model for a folder with a cache and no model", function()
    vim.fn.writefile({ "# cache" }, root .. "/build/CMakeCache.txt")
    local items = rows()
    assert_action(items, "build/ has no CMake model yet", "Reload CMake model")
    assert.are.equal("Reload CMake model (re-runs cmake in build/)", items[2].text)
  end)

  it("selects Configure project for a folder with no cache", function()
    assert_action(rows(), "build/ is not configured", "Configure project")
  end)
end)

describe("the project of the folder Neovim works in", function()
  local store = require("controlk.cmake_store")
  local base, cwd, saved_home, saved_profile

  local function folder(path)
    vim.fn.mkdir(base .. "/" .. path, "p")
    return vim.fs.normalize(vim.uv.fs_realpath(base .. "/" .. path))
  end
  local function project(path)
    local dir = folder(path)
    vim.fn.writefile({ "project(x)" }, dir .. "/CMakeLists.txt")
    return dir
  end
  local function configured(path, source)
    local dir = folder(path)
    vim.fn.writefile({ "CMAKE_HOME_DIRECTORY:INTERNAL=" .. source }, dir .. "/CMakeCache.txt")
    return dir
  end

  before_each(function()
    cwd, saved_home, saved_profile = vim.fn.getcwd(), vim.env.HOME, vim.env.USERPROFILE
    base = vim.fn.tempname()
    vim.fn.mkdir(base, "p")
    base = vim.fs.normalize(vim.uv.fs_realpath(base))
    vim.env.HOME = folder("home")
    vim.env.USERPROFILE = vim.env.HOME
  end)

  after_each(function()
    vim.cmd.cd(cwd)
    vim.env.HOME, vim.env.USERPROFILE = saved_home, saved_profile
    vim.fn.delete(base, "rf")
  end)

  it("is kept in a sub-project's files, a repository of its own", function()
    folder("app/.git")
    local app = project("app")
    folder("app/ext/lib/.git")
    local lib = project("app/ext/lib")
    vim.cmd.cd(app)
    assert.are.equal(app, cmake.root_for(lib, {}))
    assert.are.equal(app, cmake.store_key(app))
  end)

  -- A superbuild: Neovim in the repository, the CMake project below it.
  it("is the one of the chosen build folder's cache, from above the project", function()
    folder("super/.git")
    local top = folder("super")
    local src = project("super/superbuild")
    local lib = project("super/deps/lib")
    local build = configured("super-build", src)
    vim.cmd.cd(top)
    store.set(top, build)
    assert.are.equal(src, cmake.root_for(lib, {}))
    local dir, from = cmake.build_dir_for(src, {})
    assert.are.equal(build, dir)
    assert.are.equal("store", from)
    assert.are.equal(top, cmake.store_key(src))
  end)

  it("is the buffer's when the folder Neovim works in has none", function()
    folder("notes/.git")
    local other = project("other")
    vim.cmd.cd(folder("notes"))
    assert.are.equal(other, cmake.root_for(other, {}))
    assert.are.equal(other, cmake.store_key(other))
  end)

  it("never takes the home folder for a project", function()
    folder("home/.git")
    local app = project("home/app")
    vim.cmd.cd(vim.env.HOME)
    assert.are.equal(app, cmake.store_key(app))
    local build = configured("app-build", app)
    store.set(vim.env.HOME, build)
    assert.is_nil(cmake.build_dir_for(app, {}))
  end)

  it("saves -B's folder under the start folder, absolute when it is not the root", function()
    folder("super/.git")
    local top = folder("super")
    local src = project("super/superbuild")
    folder("super/build-x")
    vim.cmd.cd(top)
    local items
    local ctx = {
      root = src,
      cmake_root = src,
      cache = {},
      config = { prefix_map = {}, files = { hidden = false, ignored = false } },
    }
    require("controlk.sources.cmake").cmake_targets.items("-B ../build-x ", ctx, function(result)
      items = result
    end)
    local notify = vim.notify
    vim.notify = function() end
    items[1].run(items[1])
    vim.notify = notify
    local map = vim.json.decode(table.concat(vim.fn.readfile(store.file()), "\n"))
    assert.are.same({ [top] = top .. "/build-x" }, map)
  end)
end)
