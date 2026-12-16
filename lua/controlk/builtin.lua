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

--- The cached list of one source of builtin `name`, as util.memo keeps it for the picker session,
--- but one that always answers. Call `list(ctx, compute, done)`, where `compute(finish)` makes
--- the rows as util.memo's does. util.memo passes a raise from `compute` (a `cwd` function,
--- building a request) on to its caller; here it finishes with a hint naming the error instead,
--- so the builtin's list shows why it is empty. `finish(rows,
--- true)` hands the rows over without keeping them, for a result that is a failure and may not be
--- one next time (a request that could not be sent): the next call computes the list again, so
--- it works once the cause is gone. A failure that raised is not kept for the same reason.
---@param name string
---@param tag string the tag of the hint rows
---@return fun(ctx: table, compute: fun(finish: function), done: fun(items: table[]))
local function cached_list(name, tag)
  made = made + 1
  local key = ("builtin:%s:%d"):format(name, made)
  return function(ctx, compute, done)
    util.memo(ctx, key, function(finish)
      local settled = false
      local function settle(items, retry)
        if settled then
          return
        end
        settled = true
        finish(items)
        if retry then
          ctx.cache[key] = nil
        end
      end
      local ok, err = pcall(compute, settle)
      if not ok then
        -- Raised by a waiter that `finish` called, not by `compute`: not ours to hide.
        if settled then
          error(err, 0)
        end
        local message = tostring(err):gsub("^.-:%d+: ", "")
        settle({ util.hint(("%s failed: %s"):format(name, message), tag) }, true)
      end
    end, done)
  end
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

--- Run `cmd` in `cwd`; `done(lines, why)` on the main loop with its stdout lines, and `why` when
--- it exits non-zero (the first line of stderr). A command that cannot run gives `done(nil, why)`.
--- What a failing command printed is kept: rg lists every readable file and exits 2 when one
--- folder is unreadable. A silent exit 1 with no output is no files (rg in an empty folder).
local function run_lines(cmd, cwd, done)
  local ok, err = pcall(vim.system, cmd, { cwd = cwd, text = true }, function(res)
    vim.schedule(function()
      local lines = {}
      for line in (res.stdout or ""):gmatch("[^\n]+") do
        table.insert(lines, line)
      end
      local stderr = vim.trim(res.stderr or "")
      if res.code == 0 or (res.code == 1 and #lines == 0 and stderr == "") then
        return done(lines)
      end
      local why = vim.split(stderr, "\n")[1]
      done(lines, ("%s failed: %s"):format(cmd[1], why ~= "" and why or res.code))
    end)
  end)
  if not ok then
    done(nil, ("%s not found (%s)"):format(cmd[1], tostring(err):gsub("^.-: ", "")))
  end
end

--- Rows for paths printed by a command run in `dir`, after a hint when it failed (`why`).
local function path_rows(lines, dir, why, tag)
  local items = why and { util.hint(why, tag) } or {}
  for _, rel in ipairs(lines) do
    local path = vim.fs.normalize(util.is_absolute(rel) and rel or (dir .. "/" .. rel))
    table.insert(items, { text = rel, complete = rel, path = path, value = path })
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
  local tag = opts.tag or "file"
  local list = cached_list("find_files", tag)
  local title = type(opts.cwd) == "string" and ("Files in " .. vim.fn.fnamemodify(opts.cwd, ":~"))
    or "Files"
  return source("find_files", opts, { title = title, tag = "file" }, {
    items = function(_, ctx, done)
      list(ctx, function(finish)
        local cwd = opts.cwd
        if type(cwd) == "function" then
          cwd = cwd(ctx)
        end
        cwd = expand(cwd or ctx.root)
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
          finish(lines and path_rows(lines, cwd, why, tag) or { util.hint(why, tag) })
        end)
      end, done)
    end,
  })
end

--- Files from v:oldfiles that still exist; with `cwd_only`, only those under the project root.
--- Read once per activation, as every file is checked on the disk.
---@param opts table|nil
---@return table source
function M.oldfiles(opts)
  opts = check("oldfiles", opts, { cwd_only = "boolean" })
  local list = cached_list("oldfiles", opts.tag or "old")
  return source("oldfiles", opts, { title = "Recent files", tag = "old" }, {
    items = function(_, ctx, done)
      list(ctx, function(finish)
        local root = expand(ctx.root) .. "/"
        local items = {}
        for _, file in ipairs(vim.v.oldfiles) do
          local path = expand(file)
          local under = path:sub(1, #root) == root
          if vim.fn.filereadable(path) == 1 and (under or not opts.cwd_only) then
            local text = under and path:sub(#root + 1) or vim.fn.fnamemodify(path, ":~")
            table.insert(items, { text = text, complete = text, path = path, value = path })
          end
        end
        finish(items)
      end, done)
    end,
  })
end

--- Files git tracks under `cwd` (default: the project root); `show_untracked` adds the files git
--- does not track and does not ignore.
---@param opts table|nil
---@return table source
function M.git_files(opts)
  opts = check("git_files", opts, { cwd = { "string", "function" }, show_untracked = "boolean" })
  local tag = opts.tag or "git"
  local list = cached_list("git_files", tag)
  return source("git_files", opts, { title = "Git files", tag = "git" }, {
    items = function(_, ctx, done)
      list(ctx, function(finish)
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
          -- Outside a work tree git prints nothing and fails: the hint alone.
          finish(#(lines or {}) > 0 and path_rows(lines, cwd, why, tag) or { util.hint(why, tag) })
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
    local list = cached_list(name, opts.tag or tag)
    return source(name, opts, { title = title, tag = tag }, {
      items = function(_, ctx, done)
        list(ctx, function(finish)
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

--- Rows for every candidate of a Vim completion type, or a hint when it cannot complete.
local function completion_rows(kind, tag, row)
  local ok, names = pcall(vim.fn.getcompletion, "", kind)
  if not ok then
    return { util.hint(("cannot complete %s: %s"):format(kind, tostring(names)), tag) }
  end
  local items = {}
  for _, name in ipairs(names) do
    table.insert(items, row(name))
  end
  return items
end

--- Whether every file of colorscheme `name` comes with Neovim ($VIMRUNTIME/colors).
local function shipped(name)
  local runtime = vim.fs.normalize(vim.env.VIMRUNTIME or "")
  local found = vim.api.nvim_get_runtime_file("colors/" .. name .. ".*", true)
  if #found == 0 then
    return false
  end
  for _, file in ipairs(found) do
    if vim.fs.normalize(file):sub(1, #runtime) ~= runtime then
      return false
    end
  end
  return true
end

--- The colorschemes `:colorscheme` completes. With `enable_preview`, each one shows as the
--- selection moves; Esc puts the theme and 'background' back. `on_select` gets the name.
---@param opts table|nil
---@return table source
function M.colorscheme(opts)
  opts = check("colorscheme", opts, { enable_preview = "boolean", ignore_builtins = "boolean" })
  local tag = opts.tag or "theme"
  local list = cached_list("colorscheme", tag)
  return source("colorscheme", opts, { title = "Colorschemes", tag = "theme" }, {
    enable_preview = opts.enable_preview == true,
    items = function(_, ctx, done)
      list(ctx, function(finish)
        local items = completion_rows("color", tag, function(name)
          return { text = name, complete = name, value = { name = name } }
        end)
        -- Once, with the list: `shipped` looks in the runtime path for every name.
        if opts.ignore_builtins then
          items = vim.tbl_filter(function(item)
            return item.hint or not shipped(item.text)
          end, items)
        end
        finish(items)
      end, done)
    end,
    -- The theme and 'background'. A row's value has no background, so a preview leaves it to
    -- the theme; the saved value puts it back.
    get = function()
      return { name = vim.g.colors_name or "default", background = vim.o.background }
    end,
    set = function(value)
      vim.cmd.colorscheme(value.name)
      if value.background then
        vim.o.background = value.background
      end
    end,
    on_select = opts.on_select and function(value, item)
      opts.on_select(value.name, item)
    end,
  })
end

--- The filetypes `:setfiletype` completes. Enter sets the filetype of the buffer the locator was
--- opened from; with `enable_preview`, it is set as the selection moves.
---@param opts table|nil
---@return table source
function M.filetypes(opts)
  opts = check("filetypes", opts, { enable_preview = "boolean" })
  local tag = opts.tag or "ft"
  local list = cached_list("filetypes", tag)
  return source("filetypes", opts, { title = "Filetypes", tag = "ft" }, {
    enable_preview = opts.enable_preview == true,
    items = function(_, ctx, done)
      list(ctx, function(finish)
        finish(completion_rows("filetype", tag, function(name)
          return { text = name, complete = name }
        end))
      end, done)
    end,
    get = function(ctx)
      return vim.bo[ctx.origin_buf].filetype
    end,
    set = function(value, ctx)
      vim.bo[ctx.origin_buf].filetype = value
    end,
  })
end

--- The highlight groups. Enter shows a group's definition (`:highlight <name>`).
---@param opts table|nil
---@return table source
function M.highlights(opts)
  opts = check("highlights", opts, {})
  local tag = opts.tag or "hl"
  local list = cached_list("highlights", tag)
  return source("highlights", opts, { title = "Highlight groups", tag = "hl" }, {
    items = function(_, ctx, done)
      list(ctx, function(finish)
        finish(completion_rows("highlight", tag, function(name)
          return {
            text = name,
            complete = name,
            run = function()
              vim.cmd.highlight(name)
            end,
          }
        end))
      end, done)
    end,
  })
end

--- The normal-mode mappings, global and of the buffer the locator was opened from. Enter runs
--- the mapping: its keys are fed, remapped, after the locator has closed.
---@param opts table|nil
---@return table source
function M.keymaps(opts)
  opts = check("keymaps", opts, {})
  local list = cached_list("keymaps", opts.tag or "map")
  return source("keymaps", opts, { title = "Normal-mode mappings", tag = "map" }, {
    items = function(_, ctx, done)
      list(ctx, function(finish)
        local maps = vim.api.nvim_get_keymap("n")
        if vim.api.nvim_buf_is_valid(ctx.origin_buf) then
          vim.list_extend(maps, vim.api.nvim_buf_get_keymap(ctx.origin_buf, "n"))
        end
        local items = {}
        for _, map in ipairs(maps) do
          local lhs = map.lhs
          table.insert(items, {
            text = lhs,
            complete = lhs,
            detail = map.desc or map.rhs or "",
            value = lhs,
            -- As typed ("t"), as Telescope's keymaps picker feeds them: they run once the
            -- locator has closed and Neovim is back in normal mode.
            run = function()
              local keys = vim.api.nvim_replace_termcodes(lhs, true, false, true)
              vim.api.nvim_feedkeys(keys, "t", true)
            end,
          })
        end
        finish(items)
      end, done)
    end,
  })
end

--- Any Vim completion type whose candidates are all listed for an empty pattern (`option`,
--- `command`, `event`…). Needs `run(value, item)`, or `get` and `set`.
---@param kind string
---@param opts table|nil
---@return table source
function M.completion(kind, opts)
  if type(kind) ~= "string" then
    error("controlk.builtin.completion: kind must be a string", 2)
  end
  opts = check("completion", opts, {
    run = "function",
    get = "function",
    set = "function",
    enable_preview = "boolean",
  })
  if not opts.run and not (opts.get and opts.set) then
    error("controlk.builtin.completion: needs run, or get and set", 2)
  end
  local tag = opts.tag or kind
  local list = cached_list("completion", tag)
  return source("completion", opts, { title = "Completion: " .. kind, tag = kind }, {
    enable_preview = opts.enable_preview == true,
    get = opts.get,
    set = opts.set,
    items = function(_, ctx, done)
      list(ctx, function(finish)
        finish(completion_rows(kind, tag, function(name)
          return {
            text = name,
            complete = name,
            run = opts.run and function(item)
              opts.run(name, item)
            end,
          }
        end))
      end, done)
    end,
  })
end

return M
