local files = require("controlk.sources.files")
local util = require("controlk.util")

local is_windows = vim.fn.has("win32") == 1

--- On Windows a typed path may use "\": the rules below and the rows speak "/".
---@param query string
---@return string
local function separators(query)
  return is_windows and (query:gsub("\\", "/")) or query
end

--- Expand the head of a path, and nothing else: "~", "~user", or "$NAME" when NAME is set, alone or
--- followed by a slash. vim.fn.expand on the whole text would also take "$x" and "{a,b}" in a file
--- name for a variable or a list of names.
---@param query string
---@return string
local function expand_head(query)
  local head, rest = query:match("^([^/]+)(.*)$")
  if not head then
    return query
  end
  if head == "~" then
    local home = vim.uv.os_homedir()
    return home and (home .. rest) or query
  end
  if head:match("^~[%w_.%-]+$") then
    local dir = vim.fn.expand(head)
    return dir ~= head and (dir .. rest) or query
  end
  local name = head:match("^%$([%a_][%w_]*)$")
  if name and vim.env[name] then
    return vim.env[name] .. rest
  end
  return query
end

--- Whether `root` is inside a git project. Outside one, the root is the cwd, which can be a home
--- folder or /usr: listing every file under it would take long, so names browse there.
---@param root string
---@return boolean
local function in_project(root)
  return vim.fs.root(root, { ".git" }) ~= nil
end

local M = {
  id = "filesystem",
  title = "Files in file system",
  tag = "fs",
}

--- "browse" when the text is a path: empty, "." or "..", starting with "./" or "../", absolute,
--- ending with a slash, or a name after the slash of a folder that exists ("src/wid", "~/notes/x",
--- "$VIMRUNTIME/colors/x"), as a shell completes a path. "fuzzy" for anything else: a name, or part
--- of one, found anywhere in the project.
---@param query string
---@param root string|nil the project root; without it, only the forms above that need no folder
---@return "browse"|"fuzzy"
function M.mode(query, root)
  query = separators(query)
  if query == "" or query == "." or query == ".." or query:sub(-1) == "/" then
    return "browse"
  end
  if query == "~" or query == "$HOME" or util.is_absolute(query) then
    return "browse"
  end
  if query:sub(1, 2) == "./" or query:sub(1, 3) == "../" then
    return "browse"
  end
  local dir = query:match("^(.*)/")
  if dir then
    local expanded = expand_head(dir)
    local path = util.is_absolute(expanded) and expanded or (root and (root .. "/" .. expanded))
    if path and vim.fn.isdirectory(path) == 1 then
      return "browse"
    end
  end
  return "fuzzy"
end

--- The project's files, as `p` lists them (the same cached list), for the sorter to match: the
--- path from the project root is the text, and what Tab puts in the input.
local function fuzzy(ctx, done)
  -- Built once per activation, like the list itself: every keystroke ranks the same rows.
  util.memo(ctx, "filesystem:fuzzy", function(finish)
    files.list(ctx, function(paths)
      local items = {}
      for _, rel in ipairs(paths) do
        rel = rel:gsub("\\", "/")
        table.insert(items, { text = rel, path = ctx.root .. "/" .. rel, complete = rel })
      end
      finish(items)
    end)
  end, done)
end

--- Start listing the project's files when the locator opens, so the first name typed finds them.
--- Only in a git project: outside one, names browse.
---@param ctx table
function M.prefetch(ctx)
  if in_project(ctx.root) then
    fuzzy(ctx, function() end)
  end
end

--- List one folder: the entries of the typed path's folder whose name starts with what follows
--- its last slash, folders first. `f` does this for a path; `cm -B` always does, for folders.
function M.browse(query, ctx, done)
  query = separators(query)
  -- A lone "~", "$HOME", "." or ".." is a folder, not a name in its parent: list what is inside,
  -- and keep it as typed, so that "f ~" and Tab on a folder gives "f ~/Workspace/".
  if query == "~" or query == "$HOME" or query == "." or query == ".." then
    query = query .. "/"
  end
  -- "./" names the project root itself: left out of the path, kept in what was typed.
  local expanded = expand_head((query:gsub("^%./", "")))
  local path = util.is_absolute(expanded) and expanded or (ctx.root .. "/" .. expanded)

  local dir, base
  if path:sub(-1) == "/" then
    dir, base = path, ""
  else
    dir, base = vim.fs.dirname(path), vim.fs.basename(path)
  end

  local items = {}
  if vim.fn.isdirectory(dir) == 0 then
    -- A path typed halfway ("lua/contr/") names no directory yet: nothing to list.
    return done(items)
  end
  -- What was typed up to the last slash ("lua/", "~/src/", "/etc/"), kept as typed so that
  -- entering a directory extends the query the user wrote.
  local typed_dir = query:match("^(.*/)") or ""
  for _, name in ipairs(vim.fn.readdir(dir)) do
    if base == "" or name:sub(1, #base):lower() == base:lower() then
      local full = vim.fs.joinpath(dir, name)
      local is_dir = vim.fn.isdirectory(full) == 1
      table.insert(items, {
        text = name .. (is_dir and "/" or ""),
        path = full,
        passthrough = true,
        is_dir = is_dir,
        -- Enter on a directory goes into it instead of opening it.
        query = is_dir and (typed_dir .. name .. "/") or nil,
        -- Tab puts the name in the input: a file's, as typed (a folder's is its query).
        complete = (not is_dir) and (typed_dir .. name) or nil,
      })
    end
  end

  table.sort(items, function(a, b)
    if a.is_dir ~= b.is_dir then
      return a.is_dir
    end
    return a.text < b.text
  end)
  done(items)
end

function M.items(query, ctx, done)
  if M.mode(separators(query), ctx.root) == "fuzzy" and in_project(ctx.root) then
    return fuzzy(ctx, done)
  end
  M.browse(query, ctx, done)
end

return M
