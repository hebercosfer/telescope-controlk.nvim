-- Builtin sources, as telescope.builtin has builtin pickers: each function takes an options table
-- and returns a source for the `sources` option, so one builtin can be used under several
-- prefixes with different options. See :h controlk-builtin.
--
--   sources = {
--     nvim_config = require("controlk.builtin").find_files({ prefix = "nc",
--       cwd = vim.fn.stdpath("config") }),
--   }

local files = require("controlk.sources.files")
local util = require("controlk.util")

local M = {}

-- Options every builtin takes, and their types.
local SHARED = { prefix = "string", title = "string", tag = "string", on_select = "function" }

--- Check `opts` against the shared options and `schema` (key -> type name, or a list of type
--- names). An unknown key or a wrong type is an error naming the builtin, raised at the caller's
--- line so it shows where the config calls it.
---@param name string
---@param opts table|nil
---@param schema table<string, string|string[]>
---@return table opts
local function check(name, opts, schema)
  opts = opts or {}
  if type(opts) ~= "table" then
    error(("controlk.builtin.%s: options must be a table"):format(name), 3)
  end
  for key, value in pairs(opts) do
    local want = SHARED[key] or schema[key]
    if want == nil then
      error(("controlk.builtin.%s: unknown option '%s'"):format(name, tostring(key)), 3)
    end
    local types = type(want) == "table" and want or { want }
    if not vim.tbl_contains(types, type(value)) then
      error(
        ("controlk.builtin.%s: %s must be %s"):format(name, key, table.concat(types, " or ")),
        3
      )
    end
  end
  return opts
end

-- Each source made by a builtin caches its list under its own key, so two sources from one
-- builtin (`nc` and `np` are both find_files) never share a list.
local made = 0
local function cache_key(name)
  made = made + 1
  return ("builtin:%s:%d"):format(name, made)
end

--- The source table every builtin returns: the shared options, its help section, its items.
local function source(name, opts, defaults, fields)
  return vim.tbl_extend("force", {
    prefix = opts.prefix,
    title = opts.title or defaults.title,
    tag = opts.tag or defaults.tag,
    help = "controlk-builtin-" .. name,
    on_select = opts.on_select,
  }, fields)
end

--- A path option: `~` expanded and normalized.
local function expand(path)
  return vim.fs.normalize(vim.fn.expand(path))
end

--- Run `cmd` in `cwd`; `done(lines)` with its stdout lines on the main loop, or `done(nil, why)`
--- when it cannot run or exits non-zero (why: the first line of stderr).
local function run_lines(cmd, cwd, done)
  local ok, err = pcall(vim.system, cmd, { cwd = cwd, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local why = vim.split(vim.trim(res.stderr or ""), "\n")[1]
        return done(nil, ("%s failed: %s"):format(cmd[1], why ~= "" and why or res.code))
      end
      local lines = {}
      for line in (res.stdout or ""):gmatch("[^\n]+") do
        table.insert(lines, line)
      end
      done(lines)
    end)
  end)
  if not ok then
    done(nil, ("%s not found (%s)"):format(cmd[1], tostring(err):gsub("^.-: ", "")))
  end
end

--- Rows for paths printed by a command run in `dir`.
local function path_rows(lines, dir)
  local items = {}
  for _, rel in ipairs(lines) do
    local path = vim.fs.normalize(util.is_absolute(rel) and rel or (dir .. "/" .. rel))
    table.insert(items, { text = rel, path = path, value = path })
  end
  return items
end

--- rg's argv for find_files: `--hidden` (without .git) and `--no-ignore` as asked.
---@param opts { hidden: boolean|nil, no_ignore: boolean|nil }
---@return string[]
function M.find_command(opts)
  return files.rg_command({ hidden = opts.hidden, ignored = opts.no_ignore })
end

--- Files under `cwd` (default: the project root), as `find_command` prints them (default:
--- rg --files). Enter opens the file.
---@param opts table|nil
---@return table source
function M.find_files(opts)
  opts = check("find_files", opts, {
    cwd = { "string", "function" },
    find_command = "table",
    hidden = "boolean",
    no_ignore = "boolean",
  })
  local key = cache_key("find_files")
  local title = type(opts.cwd) == "string" and ("Files in " .. vim.fn.fnamemodify(opts.cwd, ":~"))
    or "Files"
  return source("find_files", opts, { title = title, tag = "file" }, {
    items = function(_, ctx, done)
      util.memo(ctx, key, function(finish)
        local cwd = opts.cwd
        if type(cwd) == "function" then
          cwd = cwd(ctx)
        end
        cwd = expand(cwd or ctx.root)
        local tag = opts.tag or "file"
        if vim.fn.isdirectory(cwd) == 0 then
          return finish({ util.hint(("%s is not a folder"):format(cwd), tag) })
        end
        local cmd = opts.find_command
        if not cmd then
          if vim.fn.executable("rg") == 1 then
            cmd = M.find_command(opts)
          elseif
            vim.system({ "git", "rev-parse", "--is-inside-work-tree" }, { cwd = cwd }):wait().code
            == 0
          then
            cmd = { "git", "ls-files", "--cached", "--others", "--exclude-standard" }
          else
            return finish({ util.hint("rg not found, and not a git work tree", tag) })
          end
        end
        run_lines(cmd, cwd, function(lines, why)
          finish(lines and path_rows(lines, cwd) or { util.hint(why, tag) })
        end)
      end, done)
    end,
  })
end

--- Files from v:oldfiles that still exist; with `cwd_only`, only those under the project root.
---@param opts table|nil
---@return table source
function M.oldfiles(opts)
  opts = check("oldfiles", opts, { cwd_only = "boolean" })
  return source("oldfiles", opts, { title = "Recent files", tag = "old" }, {
    items = function(_, ctx, done)
      local root = expand(ctx.root) .. "/"
      local items = {}
      for _, file in ipairs(vim.v.oldfiles) do
        local path = expand(file)
        local under = path:sub(1, #root) == root
        if vim.fn.filereadable(path) == 1 and (under or not opts.cwd_only) then
          local text = under and path:sub(#root + 1) or vim.fn.fnamemodify(path, ":~")
          table.insert(items, { text = text, path = path, value = path })
        end
      end
      done(items)
    end,
  })
end

--- Files git tracks under `cwd` (default: the project root); `show_untracked` adds the files git
--- does not track and does not ignore.
---@param opts table|nil
---@return table source
function M.git_files(opts)
  opts = check("git_files", opts, { cwd = { "string", "function" }, show_untracked = "boolean" })
  local key = cache_key("git_files")
  return source("git_files", opts, { title = "Git files", tag = "git" }, {
    items = function(_, ctx, done)
      util.memo(ctx, key, function(finish)
        local cwd = opts.cwd
        if type(cwd) == "function" then
          cwd = cwd(ctx)
        end
        cwd = expand(cwd or ctx.root)
        local cmd = { "git", "ls-files", "--cached" }
        if opts.show_untracked then
          vim.list_extend(cmd, { "--others", "--exclude-standard" })
        end
        run_lines(cmd, cwd, function(lines, why)
          finish(lines and path_rows(lines, cwd) or { util.hint(why, opts.tag or "git") })
        end)
      end, done)
    end,
  })
end

--- A builtin for an LSP request at the cursor: `method`, its tag and title, and the extra
--- options it takes.
local function at_cursor(name, method, tag, title, schema, extra)
  M[name] = function(opts)
    opts = check(name, opts, schema or {})
    local key = cache_key(name)
    return source(name, opts, { title = title, tag = tag }, {
      items = function(_, ctx, done)
        util.memo(ctx, key, function(finish)
          require("controlk.sources.lsp").at_cursor(
            ctx,
            method,
            extra and extra(opts),
            opts.tag or tag,
            vim.schedule_wrap(finish)
          )
        end, done)
      end,
    })
  end
end

at_cursor(
  "lsp_definitions",
  "textDocument/definition",
  "def",
  "Definitions of the symbol under the cursor"
)
at_cursor(
  "lsp_implementations",
  "textDocument/implementation",
  "impl",
  "Implementations of the symbol under the cursor"
)
at_cursor(
  "lsp_type_definitions",
  "textDocument/typeDefinition",
  "type",
  "Type of the symbol under the cursor"
)
at_cursor(
  "lsp_references",
  "textDocument/references",
  "ref",
  "References to the symbol under the cursor",
  { include_declaration = "boolean" },
  function(opts)
    return { context = { includeDeclaration = opts.include_declaration ~= false } }
  end
)

return M
