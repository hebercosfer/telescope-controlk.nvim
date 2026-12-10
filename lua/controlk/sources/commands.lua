local cmdline = require("controlk.cmdline")
local util = require("controlk.util")

--- The row that runs what was typed as an Ex command: `: w`, `: 42`, `: s/a/b/g`. It ranks
--- before the other rows, as `!` runs a shell command. Its output and errors are notified.
local function run_row(query, ctx)
  -- Tab on it completes the best match, as on the command line: after a command and a space,
  -- the argument Tab gives; while the name is typed, that name and a space. A line that starts
  -- with a range or a count ("42") is left alone, since Tab would name a command after it.
  local complete
  if query:find("%s") then
    complete = cmdline.best(query)
  elseif query:match("^%a") then
    local name = cmdline.best(query)
    complete = name and (name .. " ")
  end
  return {
    text = ":" .. query,
    complete = complete,
    detail = "run",
    pinned = true,
    passthrough = true,
    run = function()
      cmdline.run(query, ctx.origin_win)
    end,
  }
end

return {
  id = "commands",
  title = "Ex commands",
  tag = "cmd",
  items = function(query, ctx, done)
    -- With a command and a space, list what <Tab> offers for its arguments (files, options,
    -- a plugin's subcommands) instead of command names.
    if query:find("%S%s") then
      local prefix = cmdline.prefix_of(ctx, "commands", ":")
      local list = { run_row(query, ctx) }
      vim.list_extend(
        list,
        cmdline.completions(query, function(line)
          return prefix .. " " .. line
        end)
      )
      return done(list)
    end
    util.memo(ctx, "commands", function(finish)
      local user = vim.api.nvim_get_commands({})
      local items = {}
      for _, name in ipairs(vim.fn.getcompletion("", "command")) do
        local definition = user[name] and user[name].definition
        table.insert(items, {
          text = name,
          detail = definition,
          -- Tab: the name and a space, so its arguments are listed next.
          complete = name .. " ",
          -- Open the command line with the name filled in, so arguments can follow.
          run = function()
            vim.api.nvim_feedkeys(":" .. name .. " ", "n", false)
          end,
        })
      end
      finish(items)
    end, function(items)
      if query == "" then
        return done(items)
      end
      local list = { run_row(query, ctx) }
      vim.list_extend(list, items)
      done(list)
    end)
  end,
}
