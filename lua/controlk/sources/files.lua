local util = require("controlk.util")

local source = {
  id = "files",
  title = "Files in project",
  tag = "file",
}

--- rg's command for the project files. By default rg skips hidden paths and what .gitignore
--- names; `hidden` and `ignored` add them back. .git itself is never listed.
---@param opts { hidden: boolean, ignored: boolean }|nil
---@return string[]
function source.rg_command(opts)
  opts = opts or {}
  -- "/" on Windows too, where rg would print "\\": git ls-files, f's folders and Tab write "/",
  -- so a typed "lua/util" matches the files.
  local cmd = { "rg", "--files", "--path-separator", "/" }
  if opts.hidden then
    vim.list_extend(cmd, { "--hidden", "--glob", "!.git" })
  end
  if opts.ignored then
    table.insert(cmd, "--no-ignore")
  end
  return cmd
end

--- The project's files, relative to `ctx.root`, listed once per activation: `p` and the fuzzy
--- mode of `f` share the list (one `rg --files`, with `files.hidden` and `files.ignored`).
---@param ctx table
---@param done fun(paths: string[])
function source.list(ctx, done)
  util.memo(ctx, "files", function(finish)
    local cmd
    if vim.fn.executable("rg") == 1 then
      cmd = source.rg_command(ctx.config.files)
    else
      -- Lists tracked dotfiles already; git cannot add ignored files to this list.
      cmd = { "git", "ls-files", "--cached", "--others", "--exclude-standard" }
    end
    vim.system(cmd, { cwd = ctx.root, text = true }, function(res)
      local paths = {}
      if res.code == 0 then
        for line in (res.stdout or ""):gmatch("[^\n]+") do
          table.insert(paths, line)
        end
      end
      finish(paths)
    end)
  end, done)
end

--- Start listing the project's files when the locator opens, so the first keystroke finds them.
---@param ctx table
function source.prefetch(ctx)
  source.list(ctx, function() end)
end

function source.items(_, ctx, done)
  source.list(ctx, function(paths)
    local items = {}
    for _, rel in ipairs(paths) do
      table.insert(items, { text = rel, path = ctx.root .. "/" .. rel, complete = rel })
    end
    done(items)
  end)
end

return source
