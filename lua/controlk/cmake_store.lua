-- The build folder chosen for each CMake project, kept outside every project, in
-- ~/.controlk/cmake_build.json: a JSON object from the project folder (the CMake root, its real
-- path) to its build folder, as the user entered it. The file is the user's to edit; controlk
-- reads it afresh before each write and replaces it in one rename, and never overwrites a file
-- it cannot read. No function here raises: a problem is returned as a message naming the file.

local util = require("controlk.util")

local M = {}

--- The home folder: $HOME, or %USERPROFILE% on Windows. Read on each call.
---@return string
function M.home()
  local home
  if vim.fn.has("win32") == 1 then
    home = vim.env.USERPROFILE or vim.env.HOME
  else
    home = vim.env.HOME
  end
  if not home or home == "" then
    home = vim.uv.os_homedir() or ""
  end
  return vim.fs.normalize(home, { expand_env = false })
end

---@return string path the file of the store
function M.file()
  return M.home() .. "/.controlk/cmake_build.json"
end

--- The key of a project: its real path, forward slashes, so a symbolic link or another spelling
--- of the same folder finds the same entry.
---@param root string
---@return string
function M.key(root)
  return vim.fs.normalize(vim.uv.fs_realpath(root) or root, { expand_env = false })
end

--- The folder a value names: `~` is the home folder, and a relative value is relative to the
--- project.
---@param key string the project folder
---@param value string
---@return string
function M.resolve(key, value)
  if value == "~" or value:match("^~[/\\]") then
    value = M.home() .. value:sub(2)
  end
  if not util.is_absolute(value) then
    value = key .. "/" .. value
  end
  -- simplify() removes `dir/..` on every Neovim version, and keeps it when dir is a link.
  return vim.fs.normalize(vim.fn.simplify(value), { expand_env = false })
end

local function problem(file, what)
  return ("%s %s"):format(vim.fn.fnamemodify(file, ":~"), what)
end

--- The whole map. A missing or empty file is an empty map.
---@param file string|nil the store, by default M.file()
---@return table|nil map
---@return string|nil err what is wrong with the file, naming it
function M.read(file)
  file = file or M.file()
  local stat = vim.uv.fs_stat(file)
  if not stat then
    return {}
  end
  if stat.type ~= "file" then
    return nil, problem(file, "is not a file")
  end
  local fd, open_err = io.open(file, "rb")
  if not fd then
    return nil, problem(file, "cannot be read: " .. tostring(open_err))
  end
  local text = fd:read("*a")
  fd:close()
  if not text then
    return nil, problem(file, "cannot be read")
  end
  if text:match("^%s*$") then
    return {}
  end
  local ok, data = pcall(vim.json.decode, text)
  if not ok then
    return nil, problem(file, "is not valid JSON; fix it or delete it")
  end
  if type(data) ~= "table" or data[1] ~= nil then
    return nil, problem(file, "is not a JSON object; fix it or delete it")
  end
  return data
end

--- The saved build folder of a project, resolved.
---@param root string the CMake root
---@param file string|nil
---@return string|nil dir
---@return string|nil err
function M.get(root, file)
  local map, err = M.read(file)
  if not map then
    return nil, err
  end
  local key = M.key(root)
  local value = map[key]
  if type(value) ~= "string" or value == "" then
    return nil
  end
  return M.resolve(key, value)
end

-- A JSON string, slashes as they are (cjson writes "\/" in some Neovim versions).
local function json(value)
  return (vim.json.encode(value):gsub("\\/", "/"))
end

--- The text of the file: one entry per line, sorted, to read and edit by hand.
---@param map table
---@return string[] lines
function M.encode(map)
  local keys = vim.tbl_keys(map)
  table.sort(keys)
  local lines = { "{" }
  for i, key in ipairs(keys) do
    table.insert(lines, ("  %s: %s%s"):format(json(key), json(map[key]), i < #keys and "," or ""))
  end
  table.insert(lines, "}")
  return lines
end

local function write(file, lines)
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  -- A file of our own next to the real one, then one rename: a reader never sees half a file.
  local tmp = ("%s.%d.tmp"):format(file, vim.uv.os_getpid())
  local fd, err = io.open(tmp, "wb")
  if not fd then
    return false, problem(file, "cannot be written: " .. tostring(err))
  end
  fd:write(table.concat(lines, "\n") .. "\n")
  fd:close()
  local ok, rename_err = vim.uv.fs_rename(tmp, file)
  if not ok then
    os.remove(tmp)
    return false, problem(file, "cannot be written: " .. tostring(rename_err))
  end
  return true
end

--- Save the build folder of a project, keeping every other entry.
---@param root string the CMake root
---@param value string the folder as the user entered it
---@param file string|nil
---@return boolean ok
---@return string|nil err
function M.set(root, value, file)
  file = file or M.file()
  local ok, saved, err = pcall(function()
    local map, read_err = M.read(file)
    if not map then
      return false, read_err
    end
    map[M.key(root)] = value
    return write(file, M.encode(map))
  end)
  if not ok then
    return false, problem(file, "cannot be written: " .. tostring(saved))
  end
  return saved, err
end

return M
