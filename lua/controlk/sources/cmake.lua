-- CMake sources: build targets (cm), open a target's definition (cmo), run tests (ct).
-- The three share one build folder per project (cmake.build_dir_for). `-B <dir> [target]` in any
-- of them saves the folder; the first time, a row asks for it in a message box (vim.ui.select).

local cmake = require("controlk.cmake")
local store = require("controlk.cmake_store")
local util = require("controlk.util")

local function type_label(target_type)
  local label = (target_type or "target"):lower():gsub("_", " ")
  return label
end

local function short(path)
  return vim.fn.fnamemodify(path, ":~")
end

-- The prefix of a source, as the configuration maps it, or nil when it has none.
local function prefix_of(ctx, id)
  for prefix, source_id in pairs(ctx.config.prefix_map or {}) do
    if source_id == id then
      return prefix
    end
  end
end

-- Open the locator again on source `id`, with `text` after its prefix: a new session, which reads
-- the build folder afresh. A source with no prefix is not reopened.
local function reopen(ctx, id, text)
  local prefix = prefix_of(ctx, id)
  if not prefix then
    return
  end
  vim.schedule(function()
    require("controlk").open({ prompt = prefix .. " " .. (text or "") })
  end)
end

-- Save `value` as the build folder of `root`, then list source `id` again with `text`.
local function save(ctx, id, root, value, text)
  value = vim.trim(value)
  if #value > 1 then
    value = value:gsub("[/\\]+$", "")
  end
  -- Under the folder Neovim works in, a value relative to the root is kept absolute.
  local key = cmake.store_key(root)
  local stored = value
  if not cmake.same_dir(key, root) then
    stored = store.resolve(store.key(root), value)
  end
  local ok, err = store.set(key, stored)
  if not ok then
    return vim.notify("controlk: " .. err, vim.log.levels.ERROR)
  end
  vim.notify(
    ("controlk: the build folder of %s is %s (saved in %s)"):format(
      short(root),
      value,
      short(store.file())
    ),
    vim.log.levels.INFO
  )
  reopen(ctx, id, text)
end

-- Why a folder typed by hand cannot be an existing build folder of `root`, or nil when it can.
local function not_configured_for(root, dir)
  if not cmake.has_cache(dir) then
    return ('%s has no CMakeCache.txt; "New build folder…" takes a folder to configure'):format(
      short(dir)
    )
  end
  local home = cmake.cache_home(dir)
  if home and not cmake.same_dir(home, root) then
    return ("%s was configured for %s"):format(short(dir), short(home))
  end
end

-- The message box: the folders found for the project, a path typed by hand, or a new folder.
local function choose(ctx, id, root)
  local entries = {}
  for _, dir in ipairs(cmake.candidates(root)) do
    table.insert(entries, { label = short(dir), value = dir })
  end
  table.insert(entries, { label = "Enter a path…", ask = "existing" })
  table.insert(entries, { label = "New build folder…", ask = "new" })
  vim.ui.select(entries, {
    prompt = "Build folder for " .. short(root),
    kind = "controlk.cmake_build_dir",
    format_item = function(entry)
      return entry.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    if not choice.ask then
      return save(ctx, id, root, choice.value)
    end
    vim.ui.input({
      prompt = (choice.ask == "new" and "New build folder" or "Build folder") .. " for " .. short(
        root
      ) .. ": ",
      default = short(vim.fs.dirname(root)) .. "/",
      completion = "dir",
    }, function(text)
      if not text or vim.trim(text) == "" then
        return
      end
      if choice.ask == "existing" then
        local why = not_configured_for(root, store.resolve(store.key(root), vim.trim(text)))
        if why then
          return vim.notify("controlk: " .. why, vim.log.levels.WARN)
        end
      end
      save(ctx, id, root, text)
    end)
  end)
end

-- Runs cmake in a log split under the locator, which opens again once it succeeds. The File API
-- query goes first, so the model is there when it finishes.
local function configure(state, ctx, id, query)
  cmake.write_query(state.build_dir)
  util.terminal_log(cmake.configure_command(state.root, state.build_dir), state.root, function(code)
    if code ~= 0 then
      local where = short(state.build_dir)
      return vim.notify(
        ("controlk: cmake failed in %s (exit %d): see its log"):format(where, code),
        vim.log.levels.ERROR
      )
    end
    reopen(ctx, id, query)
  end)
end

local function configure_item(state, ctx, id, query)
  return {
    text = "Configure project",
    detail = table.concat(cmake.configure_command(state.root, state.build_dir), " "),
    tag = "cmake",
    passthrough = true,
    run = function()
      configure(state, ctx, id, query)
    end,
  }
end

-- Re-runs cmake in a folder that has a cache but no model, only when asked: cmake rewrites the
-- cache, which another tool (an IDE) may have made.
local function reload_item(state, ctx, id, query)
  return {
    text = ("Reload CMake model (re-runs cmake in %s)"):format(
      cmake.shown(state.build_dir, state.root)
    ),
    tag = "cmake",
    passthrough = true,
    run = function()
      configure(state, ctx, id, query)
    end,
  }
end

-- Opens the message box again: a folder found by itself may not be the one wanted.
local function change_item(state, ctx, id)
  return {
    text = "Choose another build folder…",
    detail = cmake.shown(state.build_dir, state.root),
    tag = "cmake",
    run = function()
      vim.schedule(function()
        choose(ctx, id, state.root)
      end)
    end,
  }
end

--- Items explaining why the model is missing, plus a way to fix it when possible.
local function error_items(state, tag, ctx, id, query)
  local items = { util.hint(state.error, tag) }
  if state.choose then
    table.insert(items, {
      text = "Choose the build folder…",
      detail = short(state.root),
      tag = "cmake",
      pinned = true,
      passthrough = true,
      run = function()
        -- After the locator has closed, so the message box gets the focus.
        vim.schedule(function()
          choose(ctx, id, state.root)
        end)
      end,
    })
  elseif state.reload or (state.configure and state.root) then
    local item = state.reload and reload_item(state, ctx, id, query)
      or configure_item(state, ctx, id, query)
    -- Selected, as "Choose" is: the message row above it would open the help on Enter.
    item.pinned = true
    table.insert(items, item)
    local change = change_item(state, ctx, id)
    change.passthrough = true
    table.insert(items, change)
  end
  return items
end

--- The rows of `-B <dir> [target]`: the folders matching what is typed, and once a folder is
--- typed, a row that saves it.
local function build_folder_items(parts, ctx, id, done)
  local root = ctx.cmake_root
  if not root then
    return done({ util.hint("No CMakeLists.txt above this buffer", "cmake") })
  end
  local items = {}
  if parts.dir ~= "" then
    local dir = store.resolve(store.key(root), parts.dir)
    if parts.done or vim.fn.isdirectory(dir) == 1 then
      local value = #parts.dir > 1 and parts.dir:gsub("[/\\]+$", "") or parts.dir
      local detail = short(dir)
      if not cmake.has_cache(dir) then
        detail = detail .. "  (not configured yet)"
      else
        local home = cmake.cache_home(dir)
        if home and not cmake.same_dir(home, root) then
          detail = detail .. "  (configured for " .. short(home) .. ")"
        end
      end
      table.insert(items, {
        text = ("Use %s as the build folder for %s"):format(value, short(root)),
        detail = detail,
        tag = "cmake",
        pinned = true,
        passthrough = true,
        run = function()
          save(ctx, id, root, value, parts.rest)
        end,
      })
    end
  end
  if parts.done then
    return done(items)
  end
  -- The folder listing of `f`, from the CMake root: Enter and Tab go into a folder. Always the
  -- listing, never `f`'s fuzzy file search, which a bare name gets in a git project.
  local fs_ctx = vim.tbl_extend("force", ctx, { root = root })
  require("controlk.sources.filesystem").browse(parts.dir, fs_ctx, function(rows)
    for _, row in ipairs(rows or {}) do
      if row.is_dir then
        row.query = "-B " .. row.query
        row.complete = nil
        row.tag = "fs"
        table.insert(items, row)
      end
    end
    done(items)
  end)
end

--- Build items from the CMake model, or explain why there is none. A query that starts with
--- `-B` chooses the build folder instead.
local function with_model(id, query, ctx, done, build)
  local parts = cmake.parse_build_query(query)
  if parts then
    return build_folder_items(parts, ctx, id, done)
  end
  cmake.load_model(ctx, function(state)
    if state.error then
      return done(error_items(state, id == "cmake_tests" and "test" or "cmake", ctx, id, query))
    end
    build(state)
  end)
end

return {
  cmake_targets = {
    title = "CMake build targets",
    tag = "build",
    items = function(query, ctx, done)
      with_model("cmake_targets", query, ctx, done, function(state)
        local items = {}
        for _, target in ipairs(state.model.targets) do
          table.insert(items, {
            text = target.name,
            complete = target.name,
            detail = type_label(target.type),
            tag = "build",
            run = function()
              util.terminal(
                { "cmake", "--build", state.build_dir, "--target", target.name },
                state.root
              )
            end,
          })
        end
        table.insert(items, configure_item(state, ctx, "cmake_targets", query))
        table.insert(items, change_item(state, ctx, "cmake_targets"))
        done(items)
      end)
    end,
  },

  cmake_open = {
    title = "CMake target definitions",
    tag = "open",
    items = function(query, ctx, done)
      with_model("cmake_open", query, ctx, done, function(state)
        local items = {}
        for _, target in ipairs(state.model.targets) do
          if target.path then
            table.insert(items, {
              text = target.name,
              complete = target.name,
              detail = ("%s  %s:%d"):format(
                type_label(target.type),
                vim.fn.fnamemodify(target.path, ":~:."),
                target.lnum or 1
              ),
              tag = "open",
              path = target.path,
              lnum = target.lnum,
            })
          end
        end
        done(items)
      end)
    end,
  },

  cmake_tests = {
    title = "CTest tests",
    tag = "test",
    items = function(query, ctx, done)
      with_model("cmake_tests", query, ctx, done, function(state)
        util.memo(ctx, "ctest:" .. state.build_dir, function(finish)
          cmake.list_tests(state.build_dir, function(names, err)
            finish({ names = names, err = err })
          end)
        end, function(result)
          if result.err then
            return done({ util.hint(result.err, "test") })
          end

          local items = {
            {
              text = "Run all tests",
              -- Which build folder the tests come from.
              detail = short(state.build_dir),
              tag = "test",
              passthrough = true,
              run = function()
                util.terminal(
                  { "ctest", "--test-dir", state.build_dir, "--output-on-failure" },
                  state.root
                )
              end,
            },
          }
          for _, name in ipairs(result.names) do
            table.insert(items, {
              text = name,
              complete = name,
              tag = "test",
              run = function()
                util.terminal({
                  "ctest",
                  "--test-dir",
                  state.build_dir,
                  "-R",
                  cmake.exact_test_regex(name),
                  "--output-on-failure",
                }, state.root)
              end,
            })
          end
          done(items)
        end)
      end)
    end,
  },
}
