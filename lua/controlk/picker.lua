-- The Telescope adapter. Everything Telescope-specific lives in this file.

local action_state = require("telescope.actions.state")
local actions = require("telescope.actions")
local conf = require("telescope.config").values
local finders = require("telescope.finders")
local pickers = require("telescope.pickers")
local sorters = require("telescope.sorters")

local cmake = require("controlk.cmake")
local config = require("controlk.config")
local cutie = require("controlk.cutie")
local fullname = require("controlk.fullname")
local parse = require("controlk.parse")
local prefixes = require("controlk.sources.prefixes")
local preview = require("controlk.preview")
local stream = require("controlk.stream")
local util = require("controlk.util")

local M = {}

-- Pseudo source used when no prefix is typed: the default_sources merged.
local DEFAULT = "default"

local function make_entry(item)
  local text = item.text or ""
  local display = ("%-8s %s"):format(item.tag or "", text)
  if item.detail and item.detail ~= "" then
    display = display .. "  " .. item.detail
  end
  return {
    value = item,
    -- On one line: Telescope cannot draw a newline, and its fallback loses rows of a descending
    -- list (an `=` result that vim.inspect spreads over lines).
    display = (display:gsub("[\r\n]", " ")),
    ordinal = item.ordinal or (text .. " " .. (item.detail or "")),
    filename = item.path,
    -- Telescope previews entry.path, then entry.filename, then entry.value. A row with no file
    -- (prefixes, commands, web...) would hand it the item table, which fails in path_expand.
    -- An empty path is what its previewers treat as "nothing to preview". A buffer without a
    -- name gets "[No Name]", as Telescope's own buffer picker does: its previewer then shows
    -- the buffer's lines (master) or nothing (v0.1.9), never an error.
    path = item.path or (item.bufnr ~= nil and "[No Name]" or ""),
    lnum = item.lnum,
    col = item.col,
  }
end

-- A row's preview lines follow its text when there is no preview window, so they are not lost.
local function entry_maker(view)
  return function(item)
    local entry = make_entry(item)
    local picker = view.picker
    if item.preview and picker then
      local win = picker.preview_win
      if not (win and vim.api.nvim_win_is_valid(win)) then
        entry.display = entry.display .. "  " .. table.concat(item.preview, " ")
      end
    end
    return entry
  end
end

-- A row with `preview` lines (an `=` result) shows them in the preview window. Telescope gives
-- every row with no file one shared buffer (their path is ""), so it is written for each: the
-- lines, or nothing, never an earlier row's.
local function lines_in_preview(previewer)
  local base = previewer.preview_fn
  previewer.preview_fn = function(self, entry, status)
    base(self, entry, status)
    local item = entry and entry.value
    local bufnr = self.state and self.state.bufnr
    if
      type(item) == "table"
      and entry.path == ""
      and bufnr
      and vim.api.nvim_buf_is_valid(bufnr)
    then
      vim.bo[bufnr].modifiable = true
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, item.preview or {})
    end
  end
end

-- Items marked passthrough were already filtered by their source (the LSP
-- server, a shell, a URL...), so fuzzy matching must not drop them. They keep
-- the order the source produced.
--
-- The fuzzy sorter is a sorter of its own, with its own state. Telescope only
-- runs the lifecycle (init, start, finish, destroy) of the sorter the picker
-- holds, so pass it on. fzf-native keeps its state in init, and without it
-- every finder call fails.
local function make_sorter(opts)
  local fuzzy = conf.generic_sorter(opts)
  return sorters.Sorter:new({
    init = function()
      fuzzy:_init()
    end,
    start = function(_, prompt)
      fuzzy:_start(prompt)
    end,
    finish = function(_, prompt)
      fuzzy:_finish(prompt)
    end,
    destroy = function()
      fuzzy:_destroy()
    end,
    scoring_function = function(_, prompt, line, entry)
      local item = entry.value
      -- Telescope ranks lower scores first. Pinned rows (prefix suggestions) score below any
      -- fuzzy match, in their own order. In the default view an index reaches a few million
      -- (stream.index), still far below a fuzzy score here.
      if item and item.pinned then
        return (entry.index or 1) * 1e-12
      end
      if item and item.passthrough then
        return entry.index or 1
      end
      return fuzzy:scoring_function(prompt, line, entry)
    end,
  })
end

-- After each batch of rows the default view hands over, the selection goes back to the first
-- row: rows of the last query are gone, and a row that joins may rank first. A selection the user
-- has moved since the query changed stays on its row instead.
---@param view { picker: table|nil, moved: boolean, internal: boolean }
local function after_batch(view)
  local p = view.picker
  if not p or p.closed or not p.manager then
    return
  end
  local entry = p:get_selection()
  local index = view.moved and entry and p.manager:find_entry(entry)
  local row = index and p:get_row(index) or p:get_reset_row()
  if p.manager:get_entry(p:get_index(row)) == entry and p:get_selection_row() == row then
    return -- already there: do not preview the same row again
  end
  view.internal = true
  local ok, err = pcall(p.set_selection, p, row)
  view.internal = false
  if not ok then
    error(err, 0)
  end
end

-- The default view's finder: every default source is asked at once and each one's rows are
-- handed to Telescope as it answers (stream.find), so a slow source holds up neither the others
-- nor the typing. Telescope calls it as a function, and close() when the finder is replaced or
-- the locator closes. Its state outlives a find: :Telescope resume reuses the finder object.
---@param ctx table
---@param view { picker: table|nil, moved: boolean, internal: boolean }
local function default_finder(ctx, view)
  local state = stream.new()
  local make = entry_maker(view)
  local finder = setmetatable({ entry_maker = make }, {
    __call = function(self, ...)
      return self:_find(...)
    end,
  })

  function finder:_find(query, process_result, process_complete)
    local cfg = ctx.config
    view.moved = false
    local pinned, sources
    if query == "" then
      -- An empty prompt lists every prefix, and only prefixes.
      pinned, sources = prefixes.rows(cfg.prefix_map, cfg.source_map), {}
    else
      -- The prefixes the text could still become ("c" gives c, cm, cmo, ct) are pinned above
      -- what the default sources find for it: "c" also lists the files that match. Text with a
      -- space can become no prefix.
      pinned = query:find("%s") and {} or prefixes.matching(query, cfg.prefix_map, cfg.source_map)
      sources = vim.tbl_map(function(id)
        return cfg.source_map[id]
      end, cfg.default_sources)
    end
    stream.find(state, pinned, sources, query, ctx, {
      -- process_result answers true once the prompt has changed: this find is over.
      add = function(item, index)
        local entry = make(item)
        entry.index = index
        return process_result(entry)
      end,
      chunk = function()
        after_batch(view)
      end,
      complete = function()
        -- Asked with no entry, process_result only says whether the prompt has changed. A
        -- completion for an old prompt would end the sorting of the new one.
        if process_result(nil) then
          return
        end
        -- Telescope's own completion puts the selection back on the first row: let it follow
        -- the row the user moved to instead, until that completion has run.
        local p = view.picker
        if view.moved and p and p.selection_strategy == "reset" then
          p.selection_strategy = "follow"
          process_complete()
          vim.schedule(function()
            p.selection_strategy = "reset"
          end)
        else
          process_complete()
        end
      end,
      -- One slow or broken source does not hide the others for long.
      timeout_ms = util.DEFAULT_TIMEOUT_MS,
    })
  end

  function finder:close()
    stream.stop(state)
  end

  return finder
end

---@param id string
---@param ctx table
---@param live controlk.Live
---@param view { picker: table|nil, moved: boolean, internal: boolean }
local function finder_for(id, ctx, live, view)
  if id == DEFAULT then
    return default_finder(ctx, view)
  end
  local source = ctx.config.source_map[id]
  local function items(query, done)
    util.call_source(source, query, ctx, function(rows)
      -- A source that sets a value: label the row of the value it had when it became active.
      local ok, saved = live:saved(source)
      if ok then
        preview.mark_current(rows, saved)
      end
      done(rows)
    end)
  end

  return finders.new_dynamic({
    fn = function(query)
      return util.await(function(done)
        items(query, done)
      end)
    end,
    entry_maker = entry_maker(view),
  })
end

-- The cutie layout: window positions from cutie.geometry, given to Telescope as the picker's
-- get_window_options. A box is 0-based and includes the border; Telescope wants the content's
-- 1-based line and column.
local function cutie_window_options(cfg)
  local wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    table.insert(wins, {
      col = vim.api.nvim_win_get_position(win)[2],
      width = vim.api.nvim_win_get_width(win),
      floating = vim.api.nvim_win_get_config(win).relative ~= "",
    })
  end
  -- Measured once, when the locator opens: its own windows must not count as a sidebar.
  local width = cutie.resolve_width(cfg.cutie.width, wins, vim.o.columns)

  return function(picker)
    local g = cutie.geometry({
      columns = vim.o.columns,
      lines = vim.o.lines,
      cmdheight = vim.o.cmdheight,
      laststatus = vim.o.laststatus,
    }, { width = width, height = cfg.cutie.height, preview = cfg.cutie.preview })
    local initial = require("telescope.pickers.window").get_initial_window_options(picker)
    local function place(win, box)
      win.line, win.col = box.row + 2, box.col + 2
      win.width, win.height = box.width - 2, box.height - 2
      return win
    end
    return {
      prompt = place(initial.prompt, g.prompt),
      results = place(initial.results, g.results),
      preview = picker.previewer and g.preview and place(initial.preview, g.preview) or false,
    }
  end
end

-- Applies the style to the picker options. Telescope's own layout_strategy (or a theme= on the
-- command line, which sets one) wins: it is what Telescope users already type.
---@return table opts
---@return string style
local function apply_style(opts, cfg)
  local style, message = config.check_style(opts.style or cfg.style)
  if opts.style and message then
    -- The config's own warnings were shown by setup; only a per-call style is new here.
    vim.notify("controlk: " .. message, vim.log.levels.WARN)
  end
  opts.style = nil
  if opts.layout_strategy then
    return opts, style
  end
  if cfg.layout_config then
    opts.layout_config =
      vim.tbl_deep_extend("force", vim.deepcopy(cfg.layout_config), opts.layout_config or {})
  end
  local kind = config.STYLES[style]
  if kind == "cutie" then
    opts.sorting_strategy = "descending"
    opts.get_window_options = cutie_window_options(cfg)
  elseif kind == "layout" then
    opts.layout_strategy = style
  elseif kind == "theme" then
    opts = require("telescope.themes")["get_" .. style](opts)
  end
  return opts, style
end

-- Feeds `live` the selected row, and has it restore the saved value when the locator closes. Both
-- hooks wrap the instance, as builtin.colorscheme does. set_selection sees every change of the
-- selected row, so previews work with the preview pane hidden (a previewer would not be asked).
-- close_windows runs on every close (Esc, <C-c>, leaving the prompt window), so no preview
-- outlives the locator. Enter on a row that acts commits first, so nothing is restored.
-- It also notes in `view` that the selection moved, unless the default view moved it itself
-- (after_batch).
---@param picker table the telescope picker instance
---@param live controlk.Live
---@param view { picker: table|nil, moved: boolean, internal: boolean }
local function hook_previews(picker, live, view)
  local set_selection = picker.set_selection
  picker.set_selection = function(self, row)
    if not view.internal then
      view.moved = true
    end
    set_selection(self, row)
    local entry = self:get_selection()
    live:select(entry and entry.value)
  end
  local close_windows = picker.close_windows
  picker.close_windows = function(status)
    -- Restore even when closing fails, then let the failure through.
    local ok, err = pcall(close_windows, status)
    live:restore()
    if not ok then
      error(err, 0)
    end
  end
end

-- The preview's title names the selected row's file in full (T26); a row with no file keeps the
-- previewer's own title. Telescope asks the previewer for its title on every selection and after
-- a resize, and redraws the border when the title changed. plenary would cut a long title from
-- the right, dropping the file's name, so it is cut here, from the left, to the preview's width
-- minus 4. A title option (preview_title)
-- freezes the title, as for any picker. `current` gives the picker on screen: :Telescope resume
-- builds a new one around the same previewer.
---@param previewer table the telescope previewer instance
---@param current fun(): table|nil
local function name_in_title(previewer, current)
  local base = previewer.title
  previewer.title = function(self, entry, dynamic)
    local picker = current()
    local win = picker and picker.preview_win
    if entry and type(entry.value) == "table" and win and vim.api.nvim_win_is_valid(win) then
      local ok, text = pcall(function()
        return fullname.title(entry.value, vim.api.nvim_win_get_width(win) - 4)
      end)
      if ok and text and text ~= "" then
        return text
      end
    end
    return base(self, entry, dynamic)
  end
end

-- Without a preview window (cutie.preview = false, or a layout too narrow for one), the selected
-- row's full name floats on the row's screen line, from the list's right edge, over the editor.
-- It follows the selection, is placed again after a resize (or a preview toggled on or off), and
-- closes with the locator. Wraps the instance, as hook_previews does; every update is guarded, so
-- a bad row never breaks the selection.
---@param picker table the telescope picker instance
local function hook_name_float(picker)
  local float = fullname.float()
  local function valid(win)
    return win ~= nil and vim.api.nvim_win_is_valid(win)
  end
  local function update(self)
    local entry = self:get_selection()
    local list = self.results_win
    if valid(self.preview_win) or not entry or not valid(list) then
      return float:close()
    end
    -- The list's right edge is its border's, when it has one.
    local edge = self.results_border
        and valid(self.results_border.winid)
        and self.results_border.winid
      or list
    local col = vim.api.nvim_win_get_position(edge)[2] + vim.api.nvim_win_get_width(edge)
    local pos = vim.fn.screenpos(list, self:get_selection_row() + 1, 1)
    local box =
      fullname.float_box(vim.o.columns, pos.row > 0 and pos.row - 1 or nil, col, entry.value)
    if not box then
      return float:close()
    end
    -- Above every window of the picker.
    local zindex = 0
    for _, win in ipairs({ list, edge, self.prompt_win }) do
      if valid(win) then
        zindex = math.max(zindex, vim.api.nvim_win_get_config(win).zindex or 50)
      end
    end
    float:show(box, zindex + 1)
  end
  local function guarded(self)
    if not pcall(update, self) then
      pcall(float.close, float)
    end
  end

  local set_selection = picker.set_selection
  picker.set_selection = function(self, row)
    set_selection(self, row)
    guarded(self)
  end
  local full_layout_update = picker.full_layout_update
  picker.full_layout_update = function(self)
    full_layout_update(self)
    guarded(self)
  end
  local close_windows = picker.close_windows
  picker.close_windows = function(status)
    pcall(float.close, float)
    return close_windows(status)
  end
end

-- :Telescope resume paints the rows Telescope cached when the locator closed, and those carry the
-- "current" label of the value saved then. When that value has changed since (an Enter set a new
-- one), run the finder once more as soon as the cached rows are painted. TelescopeResumePost is
-- Telescope's own event for that moment, after it restored the selection row. The selection stays
-- on its row ("row" strategy, as Telescope's delete_selection does) so a previewing source does not
-- flash the first row's value.
---@param picker table the resumed telescope picker instance
local function refresh_after_resume(picker)
  local prompt_buf = picker.prompt_bufnr
  vim.api.nvim_create_autocmd("User", {
    pattern = "TelescopeResumePost",
    callback = function(args)
      if not vim.api.nvim_buf_is_valid(prompt_buf) then
        return true -- the locator closed first; nothing to refresh, drop this autocmd
      end
      if args.buf ~= prompt_buf then
        return false -- another picker was resumed
      end
      local strategy = picker.selection_strategy
      local restored = false
      picker.selection_strategy = "row"
      picker:register_completion_callback(function()
        if not restored then
          restored = true
          picker.selection_strategy = strategy
        end
      end)
      picker:refresh()
      return true
    end,
  })
end

---@param opts table telescope picker options
---@param cfg table resolved controlk configuration
-- The prompt is one line, and a long input (Tab on a deep path) scrolls sideways. Vim scrolls
-- it back only when the cursor leaves the left edge, so deleting such an input left it looking
-- empty while text remained. Its end stays at the window's right edge instead, with all that fits
-- before it. A cursor moved back into the middle is left to Vim.
local function show_input_end(bufnr)
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    return
  end
  vim.api.nvim_win_call(win, function()
    if vim.fn.col(".") < vim.fn.col("$") - 1 then
      return
    end
    local width = vim.fn.strdisplaywidth(vim.api.nvim_get_current_line())
    vim.fn.winrestview({ leftcol = math.max(0, width + 1 - vim.api.nvim_win_get_width(0)) })
  end)
end

local function keep_input_in_view(bufnr, win)
  -- Whatever 'wrap' is set to: wrapped, the one line would show only the last screen row.
  vim.wo[win].wrap = false
  -- on_lines sees every change, typed or set; the cursor moves after it, hence the schedule.
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      vim.schedule(function()
        show_input_end(bufnr)
      end)
    end,
  })
end

function M.open(opts, cfg)
  -- The text the input starts with (a source reopens the locator on its prefix).
  if opts.prompt then
    opts.default_text = opts.default_text or opts.prompt
    opts.prompt = nil
  end
  opts = apply_style(opts, cfg)
  local origin_buf = vim.api.nvim_get_current_buf()
  local ctx = {
    config = cfg,
    origin_buf = origin_buf,
    origin_win = vim.api.nvim_get_current_win(),
    root = util.project_root(origin_buf),
    cmake_root = cmake.root_for(util.buffer_dir(origin_buf), cfg),
    cache = {},
  }
  -- A default source may start its slow work now (the project's file list), so the first
  -- keystroke finds it ready.
  for _, id in ipairs(cfg.default_sources) do
    local source = cfg.source_map[id]
    if source and source.prefetch then
      source.prefetch(ctx)
    end
  end

  -- The saved value of the active source, when it sets a value (`get` and `set`).
  local live = preview.new()
  -- The picker instance the default view hands its rows to (a resume makes a new one), and
  -- whether the user moved the selection since the query changed.
  local view = { picker = nil, moved = false, internal = false }
  local function source_of(id)
    return id ~= DEFAULT and cfg.source_map[id] or nil
  end

  local current = DEFAULT
  local function on_input(prompt)
    local id, query = parse.parse(prompt, cfg.prefix_map)
    id = id or DEFAULT
    local result = { prompt = query }
    if id ~= current then
      current = id
      -- Leaving a source restores its value; entering one reads `get` again.
      live:activate(source_of(id), ctx)
      result.updated_finder = finder_for(id, ctx, live, view)
    end
    return result
  end

  -- What is typed: the source, the query and the prefix (nil without one). Read from the buffer:
  -- action_state.get_current_line() holds the prompt after on_input_filter_cb, without the prefix.
  local function typed(prompt_bufnr)
    local p = action_state.get_current_picker(prompt_bufnr)
    local line = vim.api.nvim_buf_get_lines(prompt_bufnr, 0, 1, false)[1] or ""
    return parse.parse(line:sub(#p.prompt_prefix + 1), cfg.prefix_map)
  end

  -- A row of the ? list or a prefix suggestion: its prompt switches source, with nothing after.
  local function switches_source(prompt)
    local id, query = parse.parse(prompt, cfg.prefix_map)
    return id ~= nil and query == ""
  end

  -- Replace the text after the prefix with `text`, keeping the prefix as typed: "f lua/" becomes
  -- "f lua/controlk/". Enter on a folder and Tab both write the input this way.
  local function set_query(prompt_bufnr, text)
    local p = action_state.get_current_picker(prompt_bufnr)
    local _, _, prefix = typed(prompt_bufnr)
    -- With no prefix typed, a name that reads as one ("c notes.txt") would switch the source:
    -- "./" keeps it a path from the project root.
    if not prefix and parse.parse(text, cfg.prefix_map) then
      text = "./" .. text
    end
    p:set_prompt((prefix and (prefix .. " ") or "") .. text)
  end

  -- Tab completes the input with the selected row, as a shell completes a name. The locator has a
  -- single selection, so Tab does not toggle one, as Telescope's own Tab does. A row with a
  -- `prompt` rewrites the whole input (a prefix row switches to its prefix, as Enter does, unless
  -- nothing is typed: the first row is then no choice); one with `complete` (or `query`, a folder)
  -- rewrites the text after the prefix; a hint, or a row with neither, leaves the input alone.
  local function complete(prompt_bufnr)
    local entry = action_state.get_selected_entry()
    local item = entry and entry.value
    if not item or item.hint then
      return
    end
    if item.prompt then
      local _, query = typed(prompt_bufnr)
      if not (query == "" and switches_source(item.prompt)) then
        action_state.get_current_picker(prompt_bufnr):set_prompt(item.prompt)
      end
    elseif item.complete or item.query then
      set_query(prompt_bufnr, item.complete or item.query)
    end
  end

  -- The picker on screen, set on open and on :Telescope resume.
  local shown
  local previewer = conf.grep_previewer(opts)
  lines_in_preview(previewer)
  name_in_title(previewer, function()
    return shown
  end)

  local picker = pickers.new(opts, {
    prompt_title = "Locator",
    finder = finder_for(DEFAULT, ctx, live, view),
    sorter = make_sorter(opts),
    previewer = previewer,
    on_input_filter_cb = on_input,
    attach_mappings = function(bufnr, map)
      -- Here, not after pickers.new: :Telescope resume builds a new instance from this one and
      -- runs attach_mappings again, but copies none of the wrapped methods.
      local instance = action_state.get_current_picker(bufnr)
      view.picker = instance
      hook_previews(instance, live, view)
      hook_name_float(instance)
      shown = instance
      keep_input_in_view(bufnr, instance.prompt_win)
      -- On open and on :Telescope resume: read the active source's value afresh. After an Enter
      -- that set one, that is the value to mark and to go back to.
      local stale = live:activate(source_of(current), ctx)
      -- is_cached: Telescope is about to paint its cached rows, whose label is now out of date.
      local cache = instance.cache_picker
      if stale and type(cache) == "table" and cache.is_cached == true then
        refresh_after_resume(instance)
      end
      actions.select_default:replace(function(prompt_bufnr)
        local entry = action_state.get_selected_entry()
        -- Nothing to act on: an empty list, or a hint ("type at least 1 character", a Lua
        -- error). Enter opens the help of the source the prompt selects, so the user learns
        -- what it expects.
        if not entry or entry.value.hint then
          local line = vim.api.nvim_buf_get_lines(prompt_bufnr, 0, 1, false)[1] or ""
          local p = action_state.get_current_picker(prompt_bufnr)
          local id = parse.parse(line:sub(#p.prompt_prefix + 1), cfg.prefix_map)
          actions.close(prompt_bufnr)
          -- A source may name its own section (`help`): a builtin, used under any id.
          local source = id and cfg.source_map[id]
          vim.cmd.help(source and source.help or util.help_tag(id))
          return
        end
        -- An item with a prompt (the ? list) rewrites the input and keeps the picker open.
        -- on_input_filter_cb then switches to the source that prompt selects.
        if entry and entry.value.prompt then
          action_state.get_current_picker(prompt_bufnr):set_prompt(entry.value.prompt)
          return
        end
        -- An item with a query (a directory in f) replaces the text after the prefix, so the
        -- same source lists the new query: "f lua/" becomes "f lua/controlk/".
        if entry and entry.value.query then
          set_query(prompt_bufnr, entry.value.query)
          return
        end
        -- Enter on a row that acts is final: nothing is restored. A row's own `run` wins; a row
        -- of a source that sets a value gets that value set.
        live:commit()
        actions.close(prompt_bufnr)
        local item = entry.value
        local source = item.source and cfg.source_map[item.source]
        local acted = true
        if not item.run and source and source.set then
          acted = preview.apply(source, item, ctx)
        else
          util.act(item)
        end
        -- Only after Enter really acted: a `set` that failed was notified, and is not a choice.
        if acted then
          preview.selected(source, item)
        end
      end)
      -- Tab completes; Shift-Tab has nothing to undo, so it does nothing (Telescope's own toggles
      -- a selection and moves).
      map({ "i", "n" }, "<Tab>", complete)
      map({ "i", "n" }, "<S-Tab>", actions.nop)
      return true
    end,
  })
  -- :Telescope resume rebuilds the picker from this one, but reads on_input_filter_cb while
  -- Telescope keeps it as _on_input_filter_cb. Without the public key a resumed locator
  -- would stop switching sources when a prefix is typed.
  picker.on_input_filter_cb = on_input
  picker:find()
end

return M
