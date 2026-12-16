-- CMake support without a generator-specific parser: targets and their
-- definition sites come from CMake's File API (codemodel v2), and tests come
-- from `ctest --show-only=json-v1`. Works with Makefiles, Ninja and the rest.

local util = require("controlk.util")

local M = {}

---@param path string
---@return any decoded JSON
local function read_json(path)
  return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
end
M.read_json = read_json

--- Follow a backtrace node (and its parents) to the file and line that defined an entity.
local function backtrace_location(graph, index, source)
  if not graph or not graph.nodes or index == nil then
    return nil, nil
  end
  local file, line
  local node_index = index
  for _ = 1, 64 do
    local node = graph.nodes[node_index + 1]
    if not node then
      break
    end
    line = line or node.line
    if file == nil and node.file ~= nil then
      file = graph.files[node.file + 1]
    end
    if file and line then
      break
    end
    node_index = node.parent
    if node_index == nil then
      break
    end
  end
  if not file then
    return nil, nil
  end
  if file:sub(1, 1) ~= "/" then
    file = source .. "/" .. file
  end
  return file, line
end

---@class controlk.CodeModel
---@field source string
---@field targets { name: string, type: string, path: string|nil, lnum: integer|nil }[]

--- Turn a codemodel-v2 document (plus its per-target files) into a flat target list.
---@param model table decoded codemodel-v2 JSON
---@param reply_dir string directory holding the reply files
---@param read? fun(path: string): any|nil reader, injectable for tests
---@return controlk.CodeModel
function M.parse_codemodel(model, reply_dir, read)
  read = read or read_json
  local source = model.paths and model.paths.source or ""
  local configuration = model.configurations and model.configurations[1] or {}

  local targets = {}
  for _, ref in ipairs(configuration.targets or {}) do
    local ok, target = pcall(read, reply_dir .. "/" .. ref.jsonFile)
    if ok and type(target) == "table" then
      local path, lnum = backtrace_location(target.backtraceGraph, target.backtrace, source)
      table.insert(targets, { name = target.name, type = target.type, path = path, lnum = lnum })
    end
  end
  table.sort(targets, function(a, b)
    return a.name < b.name
  end)
  return { source = source, targets = targets }
end

--- Read the latest codemodel-v2 reply of a configured build directory.
---@param build_dir string
---@return table|nil model nil when the project was never configured with the query file
function M.read_model(build_dir)
  local reply = build_dir .. "/.cmake/api/v1/reply"
  local indexes = vim.fn.glob(reply .. "/index-*.json", false, true)
  if #indexes == 0 then
    return nil
  end
  table.sort(indexes)

  local ok, index = pcall(read_json, indexes[#indexes])
  local entry = ok and index.reply and index.reply["codemodel-v2"]
  if not entry then
    return nil
  end
  local ok_model, model = pcall(read_json, reply .. "/" .. entry.jsonFile)
  if not ok_model then
    return nil
  end
  return M.parse_codemodel(model, reply)
end

-- The build folder of `root` from its own entry, cmake.build_dir or the search; defined below.
local build_dir_for

--- Nearest directory at or above `dir` that holds a CMakeLists.txt. Prefers the
--- nearest one that has a build folder: saved for it, or configured (see build_dir_for).
---@param dir string
---@param cfg table|nil the resolved configuration
---@return string|nil
function M.find_root(dir, cfg)
  local roots = {}
  for _, file in
    ipairs(
      vim.fs.find("CMakeLists.txt", { upward = true, path = dir, limit = math.huge, type = "file" })
    )
  do
    table.insert(roots, vim.fs.dirname(file))
  end
  for _, root in ipairs(roots) do
    -- Only the entry of this root counts here: the start folder's choice is for one project.
    local ok, build_dir, from = pcall(build_dir_for, root, cfg)
    if ok and build_dir and (from == "store" or M.has_cache(build_dir)) then
      return root
    end
  end
  -- No build folder yet (one outside the project is not searched for): the top CMakeLists.txt
  -- inside the git project, which CMake is configured from; a subfolder's is part of it.
  local top = vim.fs.root(dir, { ".git" })
  top = top and vim.fs.normalize(top)
  local pick = roots[1]
  for _, root in ipairs(roots) do
    local r = vim.fs.normalize(root)
    if not top or r == top or vim.startswith(r, top .. "/") then
      pick = root
    end
  end
  return pick
end

-- The names of the directories in `dir` (symbolic links to directories included).
local function subdirs(dir)
  local names = {}
  local handle = vim.uv.fs_scandir(dir)
  while handle do
    local name, kind = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if kind == "link" then
      local stat = vim.uv.fs_stat(dir .. "/" .. name)
      kind = stat and stat.type
    end
    if kind == "directory" then
      table.insert(names, name)
    end
  end
  return names
end

---@param root string
---@return string[] directories holding a CMakeCache.txt, sorted
function M.build_dirs(root)
  -- Listed with fs_scandir, not glob(): on Windows, with Neovim 0.10 and 0.11, glob() finds
  -- nothing under a root such as C:\Users\RUNNER~1\... (backslashes, an 8.3 name).
  local found = {}
  local function add(dir)
    if vim.uv.fs_stat(dir .. "/CMakeCache.txt") then
      table.insert(found, dir)
    end
  end
  for _, name in ipairs(subdirs(root)) do
    -- build*, build/*, cmake-build-*
    if name:find("^build") or name:find("^cmake%-build%-") then
      add(root .. "/" .. name)
    end
    if name == "build" then
      for _, sub in ipairs(subdirs(root .. "/build")) do
        add(root .. "/build/" .. sub)
      end
    end
  end
  table.sort(found)
  return found
end

---@param dir string
---@return boolean whether `dir` holds a CMakeCache.txt
function M.has_cache(dir)
  return vim.uv.fs_stat(dir .. "/CMakeCache.txt") ~= nil
end

--- The source folder a build folder was configured for: CMAKE_HOME_DIRECTORY in its cache.
---@param dir string
---@return string|nil
function M.cache_home(dir)
  local fd = io.open(dir .. "/CMakeCache.txt", "rb")
  if not fd then
    return nil
  end
  local home
  for line in fd:lines() do
    home = line:match("^CMAKE_HOME_DIRECTORY:[^=]*=(.*)$")
    if home then
      break
    end
  end
  fd:close()
  return home and vim.trim(home) or nil
end

--- Whether two paths name the same folder: real paths, forward slashes.
---@param a string
---@param b string
---@return boolean
function M.same_dir(a, b)
  local function real(path)
    return vim.fs.normalize(vim.uv.fs_realpath(path) or path, { expand_env = false })
  end
  return real(a) == real(b)
end

---@param root string
---@param configured string|nil cfg.cmake.build_dir
---@return string|nil
function M.resolve_build_dir(root, configured)
  if configured then
    local dir = require("controlk.util").is_absolute(configured) and configured
      or (root .. "/" .. configured)
    return vim.fs.normalize(dir)
  end
  return M.build_dirs(root)[1]
end

function build_dir_for(root, cfg)
  local saved, err = require("controlk.cmake_store").get(root)
  if err then
    return nil, nil, err
  end
  if saved then
    return saved, "store"
  end
  local configured = cfg and cfg.cmake and cfg.cmake.build_dir
  if type(configured) == "string" and configured ~= "" then
    return M.resolve_build_dir(root, configured), "config"
  end
  local found = M.build_dirs(root)[1]
  if found then
    return found, "found"
  end
end

local function normalized(path)
  return vim.fs.normalize(vim.uv.fs_realpath(path) or path, { expand_env = false })
end

--- The folder Neovim works in: the global working directory, which `:cd` moves (`:lcd` and
--- `:tcd` do not).
---@return string
function M.start_folder()
  return normalized(vim.fn.getcwd(-1, -1))
end

-- A project's folder: a git checkout, or a CMakeLists.txt in it or above. Never the home folder,
-- which would bind every project opened from it to one choice.
local function is_project(folder)
  if M.same_dir(folder, require("controlk.cmake_store").home()) then
    return false
  end
  return vim.uv.fs_stat(folder .. "/.git") ~= nil
    or #vim.fs.find("CMakeLists.txt", { upward = true, path = folder, type = "file" }) > 0
end

local function holds(folder, path)
  return M.same_dir(folder, path) or vim.startswith(normalized(path), normalized(folder) .. "/")
end

--- Where a build folder chosen for `root` is saved: under the folder Neovim works in when that
--- is a project's and holds `root` (or is inside it), so every buffer of the session uses it;
--- else under `root`.
---@param root string the CMake root
---@return string
function M.store_key(root)
  local start = M.start_folder()
  if is_project(start) and (holds(start, root) or holds(root, start)) then
    return start
  end
  return root
end

-- The build folder saved for the folder Neovim works in.
local function start_choice()
  local start = M.start_folder()
  if not is_project(start) then
    return nil
  end
  return require("controlk.cmake_store").get(start)
end

--- The CMake project of a locator opened in a buffer in `dir`: the one the folder Neovim works
--- in names (its chosen build folder's cache, else a CMakeLists.txt from there), so moving
--- through files keeps it; else the one found from `dir`.
---@param dir string the buffer's folder
---@param cfg table the configuration
---@return string|nil root
function M.root_for(dir, cfg)
  local saved = start_choice()
  local home = saved and M.cache_home(saved)
  if home and vim.uv.fs_stat(home .. "/CMakeLists.txt") then
    return normalized(home)
  end
  local start = M.start_folder()
  return (is_project(start) and M.find_root(start, cfg)) or M.find_root(dir, cfg)
end

--- The build folder of a CMake project, and where it comes from: the folder saved for the
--- project ("store"), `cmake.build_dir` ("config"), or the first configured folder under the
--- project ("found"). Never raises: a problem (an unreadable store) is the third value.
---@param root string the CMake root
---@param cfg table|nil the resolved configuration
---@return string|nil dir
---@return "store"|"config"|"found"|nil from
---@return string|nil err
function M.build_dir_for(root, cfg)
  -- The choice for the folder Neovim works in, when it is for this project.
  local saved = start_choice()
  if saved then
    local home = M.cache_home(saved)
    if (home and M.same_dir(home, root)) or (not home and M.store_key(root) ~= root) then
      return saved, "store"
    end
  end
  local ok, dir, from, err = pcall(build_dir_for, root, cfg)
  if not ok then
    return nil, nil, tostring(dir)
  end
  return dir, from, err
end

--- The folders the message box offers for a project: next to it (`../build*`,
--- `../build-<name>-*`, `../<name>-build*`) and under it (the search of build_dirs), keeping
--- those whose CMakeCache.txt was made for this project.
---@param root string
---@return string[] sorted
function M.candidates(root)
  local parent = vim.fs.dirname(root)
  local name = vim.fs.basename(root)
  local found = {}
  for _, sub in ipairs(subdirs(parent)) do
    if sub:find("^build") or sub:sub(1, #name + 6) == name .. "-build" then
      local dir = parent .. "/" .. sub
      if M.has_cache(dir) then
        table.insert(found, dir)
      end
    end
  end
  vim.list_extend(found, M.build_dirs(root))
  local kept, seen = {}, {}
  for _, dir in ipairs(found) do
    local home = M.cache_home(dir)
    if not seen[dir] and home and M.same_dir(home, root) then
      seen[dir] = true
      table.insert(kept, dir)
    end
  end
  table.sort(kept)
  return kept
end

--- Split a query that starts with `-B`: `-B <dir> [target text]`. `done` tells whether the
--- folder is followed by a space, so it is typed in full.
---@param query string
---@return { dir: string, done: boolean, rest: string }|nil nil for any other query
function M.parse_build_query(query)
  if query ~= "-B" and not query:find("^%-B%s") then
    return nil
  end
  local after = query:sub(3):gsub("^%s+", "")
  local dir, space, rest = after:match("^(%S*)(%s*)(.*)$")
  return { dir = dir, done = dir ~= "" and space ~= "", rest = vim.trim(rest) }
end

--- The configure command. It also writes compile_commands.json, which clangd needs to index the
--- whole project; without it the workspace symbol sources only see the files that are open.
---@param root string
---@param build_dir string
---@return string[]
function M.configure_command(root, build_dir)
  return { "cmake", "-S", root, "-B", build_dir, "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON" }
end

--- Ask CMake for the File API code model: the next configure of `build_dir` writes it.
---@param build_dir string
function M.write_query(build_dir)
  local query = build_dir .. "/.cmake/api/v1/query"
  vim.fn.mkdir(query, "p")
  vim.fn.writefile({}, query .. "/codemodel-v2")
end

--- Run the configure command after writing the File API query, then call done(ok, stderr).
function M.configure(root, build_dir, done)
  M.write_query(build_dir)
  vim.system(M.configure_command(root, build_dir), { text = true }, function(res)
    -- Runs in a fast event, but the caller reads the model with vim.fn: hop back to the main loop.
    vim.schedule(function()
      done(res.code == 0, res.stderr)
    end)
  end)
end

--- Load the CMake model for the session. Never runs cmake: a folder with a cache and no model
--- gets `reload` (a row re-runs cmake when asked), one with no cache `configure`, and a project
--- with no build folder `choose`.
--- A folder as the CMake rows name it: from the project when inside it ("build/") or beside it
--- ("../build-debug/"), else with "~", so the list's narrow window shows what matters.
---@param dir string
---@param root string the CMake root
---@return string
function M.shown(dir, root)
  local d = vim.fs.normalize(dir, { expand_env = false })
  local r = vim.fs.normalize(root, { expand_env = false })
  local parent = vim.fs.dirname(r)
  if vim.startswith(d, r .. "/") then
    return d:sub(#r + 2) .. "/"
  elseif vim.startswith(d, parent .. "/") then
    return "../" .. d:sub(#parent + 2) .. "/"
  end
  return vim.fn.fnamemodify(d, ":~") .. "/"
end

--- Calls done(state) where state is { model, build_dir, root } or { error, ... }.
---@param ctx table
---@param done fun(state: table)
function M.load_model(ctx, done)
  util.memo(ctx, "cmake_model", function(finish)
    local root = ctx.cmake_root
    if not root then
      return finish({ error = "No CMakeLists.txt above this buffer" })
    end
    if vim.fn.executable("cmake") ~= 1 then
      return finish({ error = "cmake is not installed or not on PATH", root = root })
    end

    local build_dir, _, err = M.build_dir_for(root, ctx.config)
    if err then
      return finish({ error = err, root = root })
    end
    if not build_dir then
      return finish({
        error = "No build folder for " .. vim.fn.fnamemodify(root, ":~"),
        root = root,
        choose = true,
      })
    end

    local ok, model = pcall(M.read_model, build_dir)
    if ok and model then
      return finish({ model = model, build_dir = build_dir, root = root })
    end
    local where = M.shown(build_dir, root)
    if M.has_cache(build_dir) then
      return finish({
        error = where .. " has no CMake model yet",
        root = root,
        build_dir = build_dir,
        reload = true,
      })
    end
    finish({
      error = where .. " is not configured",
      root = root,
      build_dir = build_dir,
      configure = true,
    })
  end, done)
end

--- Test names from the output of `ctest --show-only=json-v1`.
---@param text string
---@return string[]|nil names
---@return string|nil err
function M.parse_tests(text)
  local ok, data = pcall(vim.json.decode, text or "")
  if not ok or type(data) ~= "table" then
    return nil, "could not parse ctest output"
  end
  local names = {}
  for _, test in ipairs(data.tests or {}) do
    table.insert(names, test.name)
  end
  return names
end

--- List CTest tests of a build directory.
---@param build_dir string
---@param done fun(names: string[]|nil, err: string|nil)
function M.list_tests(build_dir, done)
  vim.system(
    { "ctest", "--test-dir", build_dir, "--show-only=json-v1" },
    { text = true },
    function(res)
      if res.code ~= 0 then
        return done(nil, vim.trim(res.stderr or "ctest failed"))
      end
      done(M.parse_tests(res.stdout))
    end
  )
end

--- Escape a test name for ctest's -R regular expression, anchored to the whole name.
---@param name string
---@return string
function M.exact_test_regex(name)
  return "^" .. name:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "\\%1") .. "$"
end

return M
