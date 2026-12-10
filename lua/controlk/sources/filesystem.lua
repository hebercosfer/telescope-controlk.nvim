local util = require("controlk.util")

--- Expand a leading `~` or `$HOME`, alone or followed by a slash, and nothing else: vim.fn.expand
--- would also take `$x` and `{a,b}` in a file name for a variable or a list of names.
---@param query string
---@return string
local function expand_home(query)
  local home = vim.uv.os_homedir()
  if home then
    for _, head in ipairs({ "~", "$HOME" }) do
      if query == head or query:sub(1, #head + 1) == head .. "/" then
        return home .. query:sub(#head + 1)
      end
    end
  end
  return query
end

return {
  id = "filesystem",
  title = "Files in file system",
  tag = "fs",
  items = function(query, ctx, done)
    -- A lone "~" or "$HOME" is the home folder, not a name in its parent: list what is inside, and
    -- keep it as typed, so that "f ~" and Tab on a folder gives "f ~/Workspace/".
    if query == "~" or query == "$HOME" then
      query = query .. "/"
    end
    local expanded = expand_home(query)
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
  end,
}
