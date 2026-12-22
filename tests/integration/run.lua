-- Integration harness for controlk: drives the real Telescope picker by typing into its prompt.
-- Run from the repository root:
--   SESSION=lsp    nvim --headless -u NONE \
--     --cmd "set rtp+=$PWD,$LAZY/telescope.nvim,$LAZY/plenary.nvim" \
--     -c "luafile tests/integration/run.lua"
--   SESSION=config (same command)
-- FZF=1 also loads telescope-fzf-native, as many configurations do. Put its directory on the
-- runtimepath too: --cmd "set rtp+=$LAZY/telescope-fzf-native.nvim". Without this, the picker's
-- sorter is never tested with a sorter that keeps state.
-- Needs clangd, cmake (with Ninja) and ctest on PATH. Works in a temporary copy of the
-- fixtures (FIXTURES=<dir> reuses one).
-- Fixtures are copied to a temporary directory for every run. They must not sit inside this
-- repository: its .git would become the project root of the samples. Set FIXTURES to
-- reuse a directory.
-- DEPRECATION_REPORT=<file> records deprecated calls made by Neovim or the plugins, for
-- tests/check_deprecations.lua. A deprecated call from controlk's own code fails at once.
dofile(vim.fn.getcwd() .. "/tests/support/deprecations.lua").install(
  vim.fn.getcwd(),
  os.getenv("DEPRECATION_REPORT")
)
local SRC = vim.fn.getcwd() .. "/tests/integration/fixtures"
-- Normalized, and resolved once it exists: macOS keeps temporary files behind a symlink
-- (/var -> /private/var), and Windows paths come with backslashes.
local FIX = vim.fs.normalize(os.getenv("FIXTURES") or vim.fn.tempname())
local SESSION = os.getenv("SESSION") or "lsp"
-- controlk saves CMake build folders in ~/.controlk: a home of its own, so the real one is never
-- read or written. USERPROFILE is the home on Windows.
local HOME = vim.fs.normalize(vim.fn.tempname())
vim.fn.mkdir(HOME, "p")
vim.env.HOME = HOME
vim.env.USERPROFILE = HOME
local actions = require("telescope.actions")
local state = require("telescope.actions.state")
if os.getenv("FZF") == "1" then
  require("telescope").load_extension("fzf")
end

local passed, failed = 0, 0
-- Flushed at once: if Neovim dies, the last line shows how far it got.
local function say(...)
  io.stdout:write(table.concat(vim.tbl_map(tostring, { ... }), " ") .. "\n")
  io.stdout:flush()
end

-- Terminal buffers whose terminal Neovim has closed (TermClose fired).
local term_closed = {}
vim.api.nvim_create_autocmd("TermClose", {
  callback = function(args)
    term_closed[args.buf] = true
  end,
})

-- Wipes the terminal buffers the CMake and shell checks opened, once Neovim has closed their
-- terminals. On Windows, deleting a terminal buffer earlier can kill Neovim: the job may have
-- exited while its output is still being read, which jobwait() does not wait for. A buffer
-- whose terminal stays open is left alone.
-- Each step is logged: if Neovim dies here, the log shows which buffer and which step.
local function wipe_terminals()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "terminal" then
      local name = vim.api.nvim_buf_get_name(buf)
      say(("  terminal %d: waiting for TermClose  %s"):format(buf, name))
      if vim.wait(10000, function()
        return term_closed[buf] == true
      end, 50) then
        say(("  terminal %d: closed, deleting"):format(buf))
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
        say(("  terminal %d: deleted"):format(buf))
      else
        say(("  terminal %d: still open, buffer kept"):format(buf))
      end
    end
  end
end
-- On the Windows runner, headless Neovim segfaults at random while a terminal job ends (exit
-- 139), before the harness touches the buffer. The checks that start terminal jobs (CMake
-- build, ctest, `!`) are skipped there; tests/shell_spec.lua still checks what `!` runs.
local TERMINALS = vim.fn.has("win32") == 0

-- False, and logs each named check as skipped, when terminal jobs cannot run here.
local function terminals_run(...)
  if not TERMINALS then
    for _, name in ipairs({ ... }) do
      say("SKIP " .. name .. "  -- terminal jobs crash headless Neovim on the Windows runner")
    end
  end
  return TERMINALS
end

local function check(name, cond, detail)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
  end
  say((cond and "PASS " or "FAIL ") .. name .. (detail and ("  -- " .. detail) or ""))
end

-- Windows shows some paths with "\\" (LSP and mark details, the full-name title), and the checks
-- are written with "/": on-screen text is compared with "/" on every platform.
local function on_screen(s)
  if type(s) == "string" and vim.fn.has("win32") == 1 then
    return (s:gsub("\\", "/"))
  end
  return s
end

local function rows_of(picker)
  local rows = {}
  for entry in picker.manager:iter() do
    table.insert(rows, { display = on_screen(entry.display), value = entry.value })
  end
  return rows
end

-- `empty`: the query is meant to have no rows, so a stable zero counts as settled too.
local function settle(picker, empty)
  local last, stable = -1, 0
  vim.wait(8000, function()
    local n = 0
    for _ in picker.manager:iter() do
      n = n + 1
    end
    if n == last then
      stable = stable + 1
    else
      stable = 0
    end
    last = n
    -- Zero rows can just mean the async sources have not answered yet (CTest on a slow
    -- runner), so only rows count as settled, unless the caller expects none.
    return stable >= 12 and (n > 0 or empty == true)
  end, 25)
end

-- Whether the current buffer is `path`. Compared normalized: on Windows a buffer Neovim created
-- itself (locations_to_items does, for each file it reads) is named with backslashes, and
-- `:edit` on a file that is already current reloads it, which detaches its language servers.
local function is_current(path)
  return vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == vim.fs.normalize(path)
end

local function open_picker(origin, opts)
  if not is_current(origin) then
    vim.cmd.edit(origin)
  end
  require("controlk").open(opts or {})
  local prompt = vim.api.nvim_get_current_buf()
  local picker = state.get_current_picker(prompt)
  vim.wait(150, function()
    return false
  end, 20)
  return picker, prompt
end

local function type_text(picker, prompt, text, empty)
  vim.api.nvim_buf_set_lines(prompt, 0, -1, false, { picker.prompt_prefix .. text })
  settle(picker, empty)
  local rows = rows_of(picker)
  local shown = {}
  for i = 1, math.min(4, #rows) do
    table.insert(shown, vim.trim(rows[i].display))
  end
  say(("  > %-16q %3d rows  %s"):format(text, #rows, table.concat(shown, " | ")))
  return rows
end

local function has_display(rows, needle)
  for _, r in ipairs(rows) do
    if r.display:find(on_screen(needle), 1, true) then
      return true
    end
  end
  return false
end

local function has_tag(rows, tag)
  for _, r in ipairs(rows) do
    if r.value.tag == tag then
      return true
    end
  end
  return false
end

local function only_tag(rows, tag)
  if #rows == 0 then
    return false
  end
  for _, r in ipairs(rows) do
    if r.value.tag ~= tag then
      return false
    end
  end
  return true
end

local function close(prompt)
  actions.close(prompt)
  vim.wait(100, function()
    return false
  end, 20)
end

local function start_clangd(file)
  vim.cmd.edit(file)
  local id = vim.lsp.start({
    name = "clangd",
    cmd = { vim.fn.exepath("clangd"), "--background-index" },
    root_dir = FIX .. "/proj",
  }, { bufnr = vim.api.nvim_get_current_buf() })
  vim.wait(30000, function()
    local c = vim.lsp.get_client_by_id(id)
    return c ~= nil and c.initialized
  end, 50)
  vim.wait(8000, function()
    return false
  end, 100)
end

-- ------------------------------------------------------------------ cutie style
local function cutie_checks()
  say("== cutie")
  vim.cmd.cd(FIX .. "/proj")
  local columns, lines = vim.o.columns, vim.o.lines
  vim.o.columns, vim.o.lines = 200, 50
  local function hidden(win)
    return win ~= nil and vim.api.nvim_win_get_config(win).hide == true
  end
  local function border(b)
    return b and b.winid
  end

  require("controlk").setup({ style = "cutie" })
  local picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  -- An empty prompt lists the prefixes, so cutie shows its list at once (T17).
  local rows = type_text(picker, prompt, "")
  check(
    "an empty cutie prompt shows the list, with the prefixes",
    not hidden(picker.results_win) and has_tag(rows, "c") and not has_tag(rows, "fs"),
    tostring(#rows) .. " rows"
  )
  local pb = vim.api.nvim_win_get_config(border(picker.prompt_border))
  local last = vim.o.lines - vim.o.cmdheight - 2 -- the row above the status line
  check(
    "cutie's prompt is bottom-left, above the status line",
    pb.col == 0 and pb.row + pb.height - 1 == last,
    vim.inspect({ pb.row, pb.col, pb.height, last })
  )
  type_text(picker, prompt, "c W")
  check(
    "typing shows the list and the preview",
    not hidden(picker.results_win) and not hidden(picker.preview_win)
  )
  local rb = vim.api.nvim_win_get_config(border(picker.results_border))
  check("the list is cutie.width wide", rb.width == 60, tostring(rb.width))
  check(
    "the best match is next to the prompt",
    picker.sorting_strategy == "descending",
    picker.sorting_strategy
  )
  -- What is drawn: the list runs upward from the prompt, best first, and the selection
  -- starts on the row next to the prompt.
  type_text(picker, prompt, "? mark")
  local drawn = vim.api.nvim_buf_get_lines(picker.results_bufnr, 0, -1, false)
  local n = #drawn
  local selected = state.get_selected_entry()
  check(
    "cutie draws the best rows bottom up, from the prompt",
    n >= 2
      and drawn[n]:find("Marks", 1, true) ~= nil
      and drawn[n - 1]:find("controlk-source-marks", 1, true) ~= nil,
    vim.inspect({ drawn[n - 1], drawn[n] })
  )
  check(
    "cutie's selection starts on the row next to the prompt",
    selected ~= nil and selected.value.tag == "'" and picker:get_selection_row() == n - 1,
    vim.inspect({ selected and selected.value.tag, picker:get_selection_row(), n })
  )
  close(prompt)

  -- :Telescope resume builds a new picker from the cached one; it must work the same way.
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  type_text(picker, prompt, "c")
  close(prompt)
  require("telescope.builtin").resume()
  vim.wait(300, function()
    return false
  end, 20)
  prompt = vim.api.nvim_get_current_buf()
  picker = state.get_current_picker(prompt)
  if picker then
    local again = type_text(picker, prompt, "")
    check("after resume, an empty prompt lists the prefixes", has_tag(again, "c"))
    local resumed = type_text(picker, prompt, "b ")
    check("after resume, a prefix still switches the source", only_tag(resumed, "buffer"))
    close(prompt)
  else
    check("after resume, an empty prompt lists the prefixes", false, "resume opened nothing")
  end

  require("controlk").setup({ style = "default" })
  vim.cmd.edit(FIX .. "/proj/src/widget.h")
  require("controlk").open({ style = "cutie" })
  vim.wait(150, function()
    return false
  end, 20)
  prompt = vim.api.nvim_get_current_buf()
  picker = state.get_current_picker(prompt)
  check(
    "style=cutie for one call opens cutie",
    picker ~= nil and picker.sorting_strategy == "descending"
  )
  if picker then
    close(prompt)
  end
  require("controlk").setup({})
  vim.o.columns, vim.o.lines = columns, lines
end

-- ------------------------------------------------------------------ full name (T26)
-- Rows of a known shape for the full name checks, in this order (passthrough keeps it).
local LONG = "long-" .. string.rep("a", 60) .. "-end"
local HUGE = "start-" .. string.rep("x", 300) .. "-tail-end"
local function names_source()
  return {
    prefix = "nm",
    title = "Names",
    tag = "name",
    items = function(_, _, done)
      done({
        {
          text = LONG,
          detail = "src/widget.h",
          path = FIX .. "/proj/src/widget.h",
          passthrough = true,
        },
        { text = "second row", passthrough = true },
        -- A file's name longer than the title: deep folders, each shorter than a file name may be.
        {
          text = HUGE,
          path = FIX .. "/proj/" .. string.rep("xxxxxxxxxx/", 30) .. "tail-end.cpp",
          passthrough = true,
        },
        { text = "line one\nline two", passthrough = true },
        {
          text = "widget.cpp",
          path = FIX .. "/proj/src/widget.cpp",
          lnum = 7,
          col = 6,
          passthrough = true,
        },
      })
    end,
  }
end

-- The top line of a border: its title, between border characters.
local function border_top(border)
  if not (border and border.bufnr and vim.api.nvim_buf_is_valid(border.bufnr)) then
    return ""
  end
  return vim.api.nvim_buf_get_lines(border.bufnr, 0, 1, false)[1] or ""
end

local function titled(picker, text)
  return on_screen(border_top(picker.preview_border)):find(" " .. on_screen(text) .. " ", 1, true)
    ~= nil
end

local function next_row(prompt)
  actions.move_selection_next(prompt)
  vim.wait(50, function()
    return false
  end, 10)
end

-- Moves the selection to the row whose text is `text`.
local function select_text(prompt, text)
  for _ = 1, 10 do
    local entry = state.get_selected_entry()
    if entry and entry.value.text == text then
      return true
    end
    next_row(prompt)
  end
  return false
end

-- The window controlk opens for the full name without a preview, if any.
local function name_float()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.w[win].controlk_fullname then
      return win
    end
  end
  return nil
end

local function float_text(win)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)[1]
end

-- The screen row (0-based) of the selected row of the list.
local function selected_screen_row(picker)
  local info = vim.fn.getwininfo(picker.results_win)[1]
  return info.winrow - 1 + picker:get_selection_row() + 1 - info.topline
end

local function fullname_title_checks(style, opts)
  local picker, prompt = open_picker(FIX .. "/proj/src/widget.h", opts)
  local rows = type_text(picker, prompt, "nm ")
  local entry = state.get_selected_entry()
  local wider = entry ~= nil
    and vim.fn.strdisplaywidth(entry.display) > vim.api.nvim_win_get_width(picker.results_win)
  -- The title of a row's file, or the previewer's own for a row with none.
  local function titled_file(item)
    return titled(picker, item.path and vim.fn.fnamemodify(item.path, ":~:.") or "Grep Preview")
  end
  check(
    style .. ": the preview's title is the file's full name, without the row's text",
    #rows == 5
      and wider
      and titled(picker, "src/widget.h")
      and border_top(picker.preview_border):find(LONG, 1, true) == nil,
    border_top(picker.preview_border)
  )
  check(
    style .. ": the prompt's title stays Locator",
    border_top(picker.prompt_border):find(" Locator ", 1, true) ~= nil,
    border_top(picker.prompt_border)
  )
  check(style .. ": with a preview there is no float", name_float() == nil)
  -- In a descending list "next" from the best row cycles to the last one: any other row will do.
  next_row(prompt)
  entry = state.get_selected_entry()
  check(
    style .. ": the title follows move_selection_next",
    entry ~= nil and entry.value.text ~= LONG and titled_file(entry.value),
    border_top(picker.preview_border)
  )
  select_text(prompt, HUGE)
  local cut = on_screen(border_top(picker.preview_border)):match(" (…[x/]+tail%-end%.cpp) ")
  local budget = vim.api.nvim_win_get_width(picker.preview_win) - 4
  check(
    style .. ": a name wider than the title is cut from the left, keeping its end",
    cut ~= nil and vim.fn.strdisplaywidth(cut) == budget,
    ("%s (budget %d)"):format(border_top(picker.preview_border), budget)
  )
  local ok = pcall(select_text, prompt, "line one\nline two")
  check(
    style .. ": a row whose text holds a newline does not raise, in the list or the title",
    ok and has_display(rows, "line one line two") and titled(picker, "Grep Preview"),
    border_top(picker.preview_border)
  )
  select_text(prompt, "widget.cpp")
  check(
    style .. ": a row with a line number shows its file alone",
    titled(picker, "src/widget.cpp"),
    border_top(picker.preview_border)
  )
  type_text(picker, prompt, "c Widget")
  entry = state.get_selected_entry()
  check(
    style .. ": a symbol row shows its file",
    entry ~= nil and entry.value.path ~= nil and titled_file(entry.value),
    border_top(picker.preview_border)
  )
  type_text(picker, prompt, "! echo controlk-title")
  check(
    style .. ": a row with no file (!) keeps the previewer's title",
    titled(picker, "Grep Preview"),
    border_top(picker.preview_border)
  )
  close(prompt)
end

local function fullname_checks()
  say("== full name of the selected row")
  vim.cmd.cd(FIX .. "/proj")
  local columns, lines = vim.o.columns, vim.o.lines
  vim.o.columns, vim.o.lines = 200, 50
  local sources = { names = names_source() }

  -- A preview wide enough for the long row's full name, and a list narrower than that row.
  require("controlk").setup({
    style = "default",
    layout_config = { horizontal = { preview_width = 0.7 } },
    sources = sources,
  })
  fullname_title_checks("default")
  require("controlk").setup({ style = "cutie", sources = sources })
  fullname_title_checks("cutie")
  -- An = result shows in the preview window, the row keeping the expression.
  do
    local picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
    local function preview_text()
      local win = picker.preview_win
      vim.wait(200, function()
        return false
      end, 20)
      return table.concat(
        vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false),
        "\n"
      )
    end
    local rows = type_text(picker, prompt, "= { alpha = 6 * 7 }")
    check(
      "= lists the expression, its result in the preview",
      #rows == 1
        and rows[1].value.text == "{ alpha = 6 * 7 }"
        and preview_text():find("alpha = 42", 1, true) ~= nil,
      vim.inspect({ rows[1] and rows[1].display, preview_text() })
    )
    type_text(picker, prompt, "! echo other-row")
    check(
      "a row with no preview lines shows none of an earlier row's",
      preview_text():find("alpha", 1, true) == nil,
      preview_text()
    )
    close(prompt)
  end

  -- Without a preview: a float on the selected row's line, right of the list.
  require("controlk").setup({ style = "cutie", cutie = { preview = false }, sources = sources })
  local picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  local evaluated = type_text(picker, prompt, "= 6 * 7")
  check(
    "without a preview window, an = result follows its expression",
    has_display(evaluated, "6 * 7  42"),
    vim.inspect(evaluated[1] and evaluated[1].display)
  )
  type_text(picker, prompt, "nm ")
  local float = name_float()
  local config = float and vim.api.nvim_win_get_config(float)
  local pos = float and vim.api.nvim_win_get_position(float)
  check(
    "without a preview, the whole row floats next to the list",
    float ~= nil and float_text(float) == LONG .. "  src/widget.h",
    float and float_text(float)
  )
  check(
    "the float is on the selected row's line, from the list's right edge",
    pos ~= nil and pos[1] == selected_screen_row(picker) and pos[2] == 60,
    vim.inspect({ pos, selected_screen_row(picker) })
  )
  local results_z = vim.api.nvim_win_get_config(picker.results_win).zindex or 50
  check(
    "the float never takes focus and sits above Telescope's windows",
    config ~= nil
      and config.focusable == false
      and config.zindex > results_z
      and vim.api.nvim_get_current_buf() == prompt,
    config and vim.inspect({ config.focusable, config.zindex, results_z })
  )
  local before = pos
  next_row(prompt)
  local entry = state.get_selected_entry()
  float = name_float()
  pos = float and vim.api.nvim_win_get_position(float)
  check(
    "the float follows move_selection_next",
    float ~= nil
      and entry ~= nil
      and entry.value.text ~= LONG
      and float_text(float):find(entry.value.text, 1, true) == 1
      and pos[1] ~= before[1]
      and pos[1] == selected_screen_row(picker)
      and pos[2] == 60,
    float and vim.inspect({ float_text(float), pos, selected_screen_row(picker) })
  )
  vim.o.lines = 40
  vim.cmd.doautocmd("VimResized")
  vim.wait(100, function()
    return false
  end, 20)
  float = name_float()
  pos = float and vim.api.nvim_win_get_position(float)
  check(
    "the float is placed again after a resize",
    float ~= nil and pos[1] == selected_screen_row(picker) and pos[1] < 37,
    vim.inspect({ pos, selected_screen_row(picker) })
  )
  close(prompt)
  check("the float is gone after the locator closes", name_float() == nil)

  -- 79 columns leave 19 free right of a 60-column list.
  vim.o.columns = 79
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  type_text(picker, prompt, "nm ")
  check("with fewer than 20 free columns there is no float", name_float() == nil)
  close(prompt)

  require("controlk").setup({})
  vim.o.columns, vim.o.lines = columns, lines
end

-- ------------------------------------------------------------------ CMake build folder
-- The build folder per project (T25): the message box the first time, `-B <dir>`, the store in
-- ~/.controlk (HOME is a temporary folder here), and no cmake run that was not asked for.
local function build_folder_checks()
  say("== CMake build folder (T25)")
  local two = FIX .. "/cmake_two"
  -- As a user would: Neovim started in the project it works on.
  local start = vim.fn.getcwd()
  vim.cmd.cd(two)
  local store_file = HOME .. "/.controlk/cmake_build.json"
  local function saved()
    if vim.fn.filereadable(store_file) == 0 then
      return {}
    end
    return vim.json.decode(table.concat(vim.fn.readfile(store_file), "\n"))
  end
  local function key(dir)
    return vim.fs.normalize(vim.uv.fs_realpath(dir) or dir)
  end
  local function prompt_text(picker, prompt)
    local line = vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1] or ""
    return line:sub(#picker.prompt_prefix + 1)
  end
  local function row_with(rows, text)
    for _, r in ipairs(rows) do
      if (r.value.text or ""):find(text, 1, true) then
        return r.value
      end
    end
  end
  -- Enter on the first row whose text holds `text`, through Telescope's select action.
  local function enter(prompt, rows, text)
    for _ = 1, #rows do
      local entry = state.get_selected_entry()
      if entry and (entry.value.text or ""):find(text, 1, true) then
        break
      end
      actions.move_selection_next(prompt)
    end
    actions.select_default(prompt)
  end
  -- The locator a row opened again: a new prompt buffer, with its rows.
  local function reopened(old_prompt, timeout)
    local prompt
    vim.wait(timeout or 5000, function()
      local buf = vim.api.nvim_get_current_buf()
      if buf ~= old_prompt and vim.bo[buf].filetype == "TelescopePrompt" then
        prompt = buf
        return true
      end
      return false
    end, 20)
    if not prompt then
      return nil
    end
    local picker = state.get_current_picker(prompt)
    settle(picker)
    return picker, prompt, rows_of(picker)
  end

  local real_select, real_input, real_notify = vim.ui.select, vim.ui.input, vim.notify
  local selects, inputs, notices = {}, {}, {}
  local pick, answer
  vim.ui.select = function(items, opts, on_choice)
    table.insert(selects, { items = items, opts = opts })
    for _, item in ipairs(items) do
      if opts.format_item(item) == pick then
        return on_choice(item, _)
      end
    end
    on_choice(nil, nil)
  end
  vim.ui.input = function(opts, on_confirm)
    table.insert(inputs, opts)
    on_confirm(answer)
  end
  vim.notify = function(message)
    table.insert(notices, message)
  end

  -- The first time: no folder found for cmake_two (its build is next to it).
  local picker, prompt = open_picker(two .. "/src/main.cpp")
  local rows = type_text(picker, prompt, "ct ")
  check(
    "with no build folder, ct offers to choose one",
    row_with(rows, "Choose the build folder") ~= nil
  )
  rows = type_text(picker, prompt, "cm ")
  check(
    "with no build folder, cm offers to choose one, on the first row",
    rows[1] ~= nil
      and rows[1].value.text == "Choose the build folder…"
      and has_display(rows, "No build folder"),
    rows[1] and rows[1].value.text
  )

  -- "Enter a path…" with a folder that was never configured: a warning, nothing saved.
  pick, answer = "Enter a path…", FIX .. "/cmake_two-new"
  enter(prompt, rows, "Choose the build folder")
  vim.wait(500, function()
    return #selects > 0 and #inputs > 0
  end, 20)
  local labels = selects[1] and vim.tbl_map(selects[1].opts.format_item, selects[1].items) or {}
  local short_build = vim.fn.fnamemodify(FIX .. "/cmake_two-build", ":~")
  check(
    "the message box lists the folders configured for the project, a path and a new folder",
    vim.deep_equal(labels, { short_build, "Enter a path…", "New build folder…" }),
    vim.inspect(labels)
  )
  check(
    "the path is typed with folder completion",
    inputs[1] ~= nil and inputs[1].completion == "dir"
  )
  check(
    "a path with no CMakeCache.txt is refused with a warning, and nothing is saved",
    vim.fn.filereadable(store_file) == 0
      and (notices[#notices] or ""):find("no CMakeCache.txt", 1, true) ~= nil,
    notices[#notices]
  )

  -- "New build folder…": saved as typed, and the locator opens again on `cm`.
  picker, prompt = open_picker(two .. "/src/main.cpp")
  rows = type_text(picker, prompt, "cm ")
  pick, answer = "New build folder…", "../cmake_two-new"
  enter(prompt, rows, "Choose the build folder")
  picker, prompt, rows = reopened(prompt)
  check(
    "a new folder is saved as typed",
    saved()[key(two)] == "../cmake_two-new",
    vim.inspect(saved())
  )
  check(
    "the locator opens again on the same prefix",
    picker ~= nil and prompt_text(picker, prompt) == "cm "
  )
  local configure_row = rows and row_with(rows, "Configure project")
  check(
    "a folder with no cache offers Configure project, into that folder",
    configure_row ~= nil and configure_row.detail:find("cmake_two-new", 1, true) ~= nil,
    configure_row and configure_row.detail
  )
  check("nothing ran cmake in the new folder", vim.fn.isdirectory(FIX .. "/cmake_two-new") == 0)

  -- `cm -B`: folder rows while the path is typed, then a row that saves it.
  rows = type_text(picker, prompt, "cm -B ../cmake_two-b")
  check(
    "cm -B lists the folders that match, and Enter goes into one",
    row_with(rows, "cmake_two-build/") ~= nil
      and row_with(rows, "cmake_two-build/").query == "-B ../cmake_two-build/"
  )
  rows = type_text(picker, prompt, "cm -B ../cmake_two-build app")
  check(
    "cm -B <dir> <target> puts the row that saves it first",
    rows[1] ~= nil
      and rows[1].value.text:find("Use ../cmake_two-build as the build folder", 1, true) == 1,
    rows[1] and rows[1].value.text
  )
  local cache = FIX .. "/cmake_two-build/CMakeCache.txt"
  local before = vim.uv.fs_stat(cache).mtime
  enter(prompt, rows, "Use ../cmake_two-build")
  picker, prompt, rows = reopened(prompt)
  check("cm -B saves the folder", saved()[key(two)] == "../cmake_two-build", vim.inspect(saved()))
  check(
    "cm -B opens cm again with the target text kept",
    picker ~= nil and prompt_text(picker, prompt) == "cm app",
    picker and prompt_text(picker, prompt)
  )
  check(
    "a folder with a cache and no model offers Reload CMake model",
    rows ~= nil and row_with(rows, "Reload CMake model") ~= nil
  )
  local selected = require("telescope.actions.state").get_selected_entry()
  check(
    "and selects it, so Enter reloads",
    selected ~= nil and selected.value.text:find("Reload CMake model", 1, true) == 1,
    selected and selected.value.text
  )
  vim.wait(1000, function()
    return false
  end, 50)
  local after = vim.uv.fs_stat(cache).mtime
  check(
    "listing leaves that folder's cache alone",
    before.sec == after.sec
      and before.nsec == after.nsec
      and vim.fn.isdirectory(FIX .. "/cmake_two-build/.cmake/api/v1/reply") == 0
  )

  -- Reload: runs cmake when asked, then lists again. cmake runs in a terminal job, which the
  -- Windows runner cannot do (see TERMINALS). Nothing below reads the reloaded model.
  if
    terminals_run(
      "Reload CMake model shows cmake's log in a split",
      "Reload CMake model configures, then lists the targets, the target text kept"
    )
  then
    if rows then
      enter(prompt, rows, "Reload CMake model")
      -- cmake's log, in a split under the locator.
      local function log_shown()
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local buf = vim.api.nvim_win_get_buf(win)
          if vim.bo[buf].buftype == "terminal" then
            local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
            return text:find("Build files have been written", 1, true) ~= nil
          end
        end
        return false
      end
      check("Reload CMake model shows cmake's log in a split", vim.wait(30000, log_shown, 100))
      picker, prompt, rows = reopened(prompt, 120000)
    end
    configure_row = rows and row_with(rows, "Configure project")
    check(
      "Reload CMake model configures, then lists the targets, the target text kept",
      rows ~= nil
        and prompt_text(picker, prompt) == "cm app"
        and row_with(rows, "app") ~= nil
        and configure_row ~= nil
        and configure_row.detail:find("cmake_two-build", 1, true) ~= nil,
      configure_row and configure_row.detail
    )
  end
  if prompt then
    close(prompt)
  end

  -- An out-of-tree folder for cmake_proj, saved from `ct`: the tests come from it.
  vim.cmd.cd(FIX .. "/cmake_proj")
  picker, prompt = open_picker(FIX .. "/cmake_proj/src/main.cpp")
  rows = type_text(picker, prompt, "ct -B ../cmake_proj-out")
  enter(prompt, rows, "Use ../cmake_proj-out")
  picker, prompt, rows = reopened(prompt)
  local run_all = rows and row_with(rows, "Run all tests")
  check(
    "with a saved out-of-tree folder, ct lists its tests",
    rows ~= nil
      and row_with(rows, "smoke") ~= nil
      and run_all ~= nil
      and run_all.detail:find("cmake_proj-out", 1, true) ~= nil,
    run_all and run_all.detail
  )
  if picker then
    rows = type_text(picker, prompt, "cm ")
    configure_row = row_with(rows, "Configure project")
    check(
      "and cm lists its targets",
      row_with(rows, "corelib") ~= nil
        and configure_row ~= nil
        and configure_row.detail:find("cmake_proj-out", 1, true) ~= nil,
      configure_row and configure_row.detail
    )
    close(prompt)
  end
  local map = saved()
  check(
    "two projects get two folders",
    map[key(two)] == "../cmake_two-build" and map[key(FIX .. "/cmake_proj")] == "../cmake_proj-out",
    vim.inspect(map)
  )

  vim.ui.select, vim.ui.input, vim.notify = real_select, real_input, real_notify

  -- Another project's file, Neovim still in cmake_proj: the build folder stays cmake_proj's.
  picker, prompt = open_picker(two .. "/src/main.cpp")
  rows = type_text(picker, prompt, "cm ")
  configure_row = row_with(rows, "Configure project")
  check(
    "cm keeps the project of the folder Neovim works in",
    configure_row ~= nil and configure_row.detail:find("cmake_proj-out", 1, true) ~= nil,
    configure_row and configure_row.detail
  )
  close(prompt)

  -- :checkhealth names the folder and where it comes from.
  vim.cmd.edit(FIX .. "/cmake_proj/src/main.cpp")
  vim.cmd("checkhealth controlk")
  local health_buf = vim.api.nvim_get_current_buf()
  vim.wait(15000, function()
    return vim.bo[health_buf].filetype == "checkhealth"
  end, 50)
  local report = table.concat(vim.api.nvim_buf_get_lines(health_buf, 0, -1, false), "\n")
  check(
    ":checkhealth names the build folder and that it was saved",
    report:find("CMake build folder [^\n]*cmake_proj%-out[^\n]*saved in [^\n]*cmake_build%.json")
      ~= nil,
    report:match("[^\n]*CMake build folder[^\n]*")
  )
  vim.cmd.bwipeout()
  vim.cmd.cd(start)
end

-- ------------------------------------------------------------------ LSP + CMake
local function lsp_and_cmake()
  vim.cmd("runtime plugin/telescope.lua")
  vim.cmd.cd(FIX .. "/proj")
  start_clangd(FIX .. "/proj/src/widget.h")

  local picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  say("== default and prefixes (LSP origin: widget.h)")
  local rows = type_text(picker, prompt, "")
  check(
    "an empty prompt lists every prefix, and only prefixes",
    has_tag(rows, "c") and has_tag(rows, "?") and not has_tag(rows, "fs")
  )
  rows = type_text(picker, prompt, "sr")
  check(
    "text that is no prefix finds files fuzzily",
    has_tag(rows, "fs") and has_display(rows, "src/widget.h")
  )

  -- Enter on a directory goes into it, through Telescope's real select action, and keeps the
  -- prefix that was typed.
  local function enter_dir(text, dir)
    local found = type_text(picker, prompt, text)
    for _ = 1, #found do
      local entry = state.get_selected_entry()
      if entry and entry.value.text == dir then
        break
      end
      actions.move_selection_next(prompt)
    end
    actions.select_default(prompt)
    settle(picker)
    return vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1] or "", rows_of(picker)
  end
  local entered, inside = enter_dir("./", "src/")
  check(
    "enter on a directory goes into it",
    entered == picker.prompt_prefix .. "./src/" and has_display(inside, "widget.h"),
    vim.inspect(entered)
  )
  entered, inside = enter_dir("f ", "src/")
  check(
    "enter on a directory keeps the f prefix",
    entered == picker.prompt_prefix .. "f src/" and has_display(inside, "widget.h"),
    vim.inspect(entered)
  )
  -- Tab goes through the mapping the locator sets on its prompt. Headless Neovim cannot reach real
  -- insert mode, so this is the normal-mode mapping, which runs the same action.
  local function press(key)
    vim.api.nvim_set_current_win(picker.prompt_win)
    -- An error in the mapping does not reach pcall: feedkeys leaves it in v:errmsg.
    vim.v.errmsg = ""
    pcall(vim.api.nvim_feedkeys, vim.keycode(key), "x", false)
    settle(picker)
    return vim.v.errmsg == "", vim.v.errmsg
  end
  local function input_line()
    return vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1] or ""
  end
  local function select_row(match)
    for _ = 1, #rows_of(picker) do
      local entry = state.get_selected_entry()
      if entry and match(entry.value) then
        break
      end
      actions.move_selection_next(prompt)
    end
  end
  -- Select the row `match` accepts in the current list, then press Tab on it.
  local function tab_row(match, key)
    select_row(match)
    return press(key or "<Tab>")
  end
  -- A key that must do nothing: no error, the input as it was, the selection where it was, and no
  -- multi-selection (Telescope's own Tab and S-Tab toggle one and move on).
  local function does_nothing(key)
    local input, row = input_line(), picker:get_selection_row()
    local ok, err = press(key)
    local moved = picker:get_selection_row() ~= row
    return ok and input_line() == input and #picker:get_multi_selection() == 0 and not moved,
      vim.inspect({
        err = err,
        input = input_line(),
        multi = #picker:get_multi_selection(),
        moved = moved,
      })
  end
  local function is_text(text)
    return function(item)
      return item.text == text
    end
  end

  type_text(picker, prompt, "f ")
  tab_row(is_text("src/"))
  check(
    "tab on a folder puts its path in the input and lists its content",
    input_line() == picker.prompt_prefix .. "f src/" and has_display(rows_of(picker), "widget.h"),
    vim.inspect(input_line())
  )
  tab_row(is_text("widget.h"))
  check(
    "tab on a file puts its name in the input and opens nothing",
    input_line() == picker.prompt_prefix .. "f src/widget.h"
      and vim.api.nvim_buf_is_valid(prompt)
      and state.get_current_picker(prompt) ~= nil,
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "src/")
  tab_row(is_text("widget.cpp"))
  check(
    "tab in the default view keeps the input free of a prefix",
    input_line() == picker.prompt_prefix .. "src/widget.cpp",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, ": write")
  tab_row(is_text("write"))
  check(
    "tab on a command name puts it in the input, with a space",
    input_line() == picker.prompt_prefix .. ": write ",
    vim.inspect(input_line())
  )
  local function is_run(item)
    return item.detail == "run"
  end
  type_text(picker, prompt, ": wri")
  tab_row(is_run)
  check(
    "tab on the run row of : completes the best command, with a space",
    input_line() == picker.prompt_prefix .. ": write ",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "lua vim.ap")
  tab_row(is_run)
  check(
    "tab on the run row of lua completes the best match",
    input_line() == picker.prompt_prefix .. "lua vim.api",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, ": set tabst")
  local wanted
  tab_row(function(item)
    wanted = item.prompt
    return item.prompt ~= nil
  end)
  check(
    "tab on a completion row gives what enter would",
    wanted ~= nil and input_line() == picker.prompt_prefix .. wanted,
    vim.inspect({ input_line(), wanted })
  )
  type_text(picker, prompt, "? ")
  check("tab in ? with nothing typed takes no prefix", does_nothing("<Tab>"))
  type_text(picker, prompt, "")
  check("tab on an empty prompt takes no prefix", does_nothing("<Tab>"))
  type_text(picker, prompt, "? c")
  tab_row(function(item)
    return item.tag == "c"
  end)
  check(
    "tab on a prefix row of ? switches to the prefix, as enter does",
    input_line() == picker.prompt_prefix .. "c ",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "c")
  tab_row(function(item)
    return item.tag == "c" and item.prompt == "c "
  end)
  check(
    "tab on a prefix suggestion with no prefix typed writes the prefix",
    input_line() == picker.prompt_prefix .. "c ",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "c Wid")
  tab_row(function(item)
    return item.complete == "Widget"
  end)
  check(
    "tab on a symbol row writes the name after the prefix",
    input_line() == picker.prompt_prefix .. "c Widget",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "b wid")
  tab_row(is_text("src/widget.h"))
  check(
    "tab on a buffer row writes its name after the prefix",
    on_screen(input_line()) == picker.prompt_prefix .. "b src/widget.h",
    vim.inspect(input_line())
  )
  type_text(picker, prompt, "p wid")
  tab_row(is_text("src/widget.cpp"))
  check(
    "tab on a p row writes the file after the prefix",
    input_line() == picker.prompt_prefix .. "p src/widget.cpp",
    vim.inspect(input_line())
  )
  -- A long input (Tab on a deep path) scrolls sideways. Vim scrolls it back only when the cursor
  -- leaves the left edge, so deleting it left the input looking empty while text remained.
  type_text(picker, prompt, "b " .. string.rep("abcdefghij", 10), true)
  local function scrolled_after(backspaces)
    vim.api.nvim_set_current_win(picker.prompt_win)
    pcall(vim.api.nvim_feedkeys, vim.keycode("A" .. string.rep("<BS>", backspaces)), "x", false)
    settle(picker, true)
    -- wincol() makes a headless Neovim compute the window's scroll, as drawing it would.
    vim.api.nvim_win_call(picker.prompt_win, vim.fn.wincol)
    local view = vim.api.nvim_win_call(picker.prompt_win, vim.fn.winsaveview)
    local width = vim.api.nvim_win_get_width(picker.prompt_win)
    local text = vim.fn.strdisplaywidth(input_line())
    return view.leftcol, math.max(0, text + 1 - width), vim.inspect({ view.leftcol, width, text })
  end
  local got, want, detail = scrolled_after(20)
  check("a long input shows its end, with all that fits before it", got == want, detail)
  local back, _, left = scrolled_after(70)
  check("deleting a long input brings the rest of it back into view", back == 0, left)
  type_text(picker, prompt, "c ")
  check("tab on a hint does nothing", does_nothing("<Tab>"))
  type_text(picker, prompt, "f zzzzqqq/", true)
  check("tab on an empty list does nothing", does_nothing("<Tab>"))
  type_text(picker, prompt, "f ")
  select_row(is_text("src/"))
  check("shift-tab does nothing", does_nothing("<S-Tab>"))
  select_row(is_text("src/"))
  check(
    "tab on a row with nothing to complete does nothing",
    (function()
      -- A search engine row has no `complete`, `query` or `prompt`.
      type_text(picker, prompt, "w qt")
      return does_nothing("<Tab>")
    end)()
  )

  rows = type_text(picker, prompt, "src/wid")
  check(
    "a name after the slash of a folder browses that folder, as a shell does",
    #rows == 2
      and rows[1].value.passthrough == true
      and has_display(rows, "widget.cpp")
      and not has_display(rows, "src/widget.cpp"),
    vim.inspect(vim.tbl_map(function(r)
      return r.value.text
    end, rows))
  )
  rows = type_text(picker, prompt, "wdgt")
  check("a name with no prefix is found fuzzily", has_display(rows, "src/widget.h"))
  rows = type_text(picker, prompt, "f wdgt")
  check("f finds a name fuzzily", only_tag(rows, "fs") and has_display(rows, "src/widget.h"))
  tab_row(is_text("src/widget.h"))
  check(
    "tab on a file f found puts its path from the root in the input",
    input_line() == picker.prompt_prefix .. "f src/widget.h",
    vim.inspect(input_line())
  )
  rows = type_text(picker, prompt, "f ./")
  check(
    "f ./ still browses the project root",
    has_display(rows, "src/") and rows[1] ~= nil and rows[1].value.passthrough == true
  )
  rows = type_text(picker, prompt, "f src/wid")
  check(
    "f src/wid browses src/",
    #rows == 2 and rows[1].value.passthrough == true and has_display(rows, "widget.h")
  )
  rows = type_text(picker, prompt, "f ~/")
  check(
    "f ~/ browses the home folder",
    rows[1] ~= nil and rows[1].value.passthrough == true,
    tostring(#rows) .. " rows"
  )
  -- A file named like a prefix and a space: Tab in the default view must not switch the source.
  do
    local odd = FIX .. "/proj/c notes.txt"
    vim.fn.writefile({ "x" }, odd)
    -- Close the open picker first: on Neovim 0.10 and 0.11, :edit from its prompt buffer fails
    -- with E37 (no write since last change).
    if vim.api.nvim_buf_is_valid(prompt) then
      close(prompt)
    end
    local op, ob = open_picker(FIX .. "/proj/src/widget.h")
    type_text(op, ob, "notes")
    for _ = 1, #rows_of(op) do
      local entry = state.get_selected_entry()
      if entry and entry.value.text == "c notes.txt" then
        break
      end
      actions.move_selection_next(ob)
    end
    vim.api.nvim_set_current_win(op.prompt_win)
    pcall(vim.api.nvim_feedkeys, vim.keycode("<Tab>"), "x", false)
    settle(op)
    local line = vim.api.nvim_buf_get_lines(ob, 0, 1, false)[1] or ""
    check(
      "tab on a file named like a prefix keeps it a file",
      line == op.prompt_prefix .. "./c notes.txt",
      vim.inspect(line)
    )
    close(ob)
    vim.fn.delete(odd)
  end
  -- Outside a git project the root is the cwd, which can be huge: names browse there.
  do
    local cwd = vim.fn.getcwd()
    vim.cmd.cd(FIX .. "/cmake_proj")
    -- Close the open picker first: on Neovim 0.10 and 0.11, :edit from its prompt buffer fails
    -- with E37 (no write since last change).
    if vim.api.nvim_buf_is_valid(prompt) then
      close(prompt)
    end
    local np, nb = open_picker(FIX .. "/cmake_proj/src/main.cpp")
    local named = type_text(np, nb, "lib")
    local browsed = type_text(np, nb, "CMa")
    check(
      "outside a git project a name browses the root instead of searching every file",
      not has_display(named, "src/lib.cpp")
        and browsed[1] ~= nil
        and browsed[1].value.text == "CMakeLists.txt"
        and browsed[1].value.passthrough == true
    )
    close(nb)
    vim.cmd.cd(cwd)
  end
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  rows = type_text(picker, prompt, "4")
  check("default still jumps to a line number", has_display(rows, "Line 4"))
  -- A file whose path holds the number must not come before the jump: a fresh picker, so that the
  -- project's file list is read again with the new file in it.
  do
    local digit = FIX .. "/proj/v4.txt"
    vim.fn.writefile({ "x" }, digit)
    -- Close the open picker first: on Neovim 0.10 and 0.11, :edit from its prompt buffer fails
    -- with E37 (no write since last change).
    if vim.api.nvim_buf_is_valid(prompt) then
      close(prompt)
    end
    local dp, db = open_picker(FIX .. "/proj/src/widget.h")
    local found = type_text(dp, db, "4")
    check(
      "a number jumps to its line before a file whose path holds it",
      found[1] ~= nil and found[1].value.lnum == 4 and has_display(found, "v4.txt"),
      found[1] and found[1].value.text
    )
    close(db)
    vim.fn.delete(digit)
    -- Opening that picker closed the one the checks below use: open it again.
    picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  end

  rows = type_text(picker, prompt, "b ")
  check("o lists only buffers", only_tag(rows, "buffer") and #rows >= 1)

  rows = type_text(picker, prompt, "l 4")
  check("l 4 jumps to line 4", #rows == 1 and has_display(rows, "Line 4"))

  rows = type_text(picker, prompt, "l 7:3")
  check("l 7:3 gives line and column", has_display(rows, "Line 7, column 3"))

  rows = type_text(picker, prompt, "p widget")
  check("p finds files by name", has_display(rows, "widget.h") and has_tag(rows, "file"))

  rows = type_text(picker, prompt, "s Widget")
  check("colon finds workspace symbols", has_display(rows, "Widget") and has_tag(rows, "sym"))

  rows = type_text(picker, prompt, "c Widget")
  check("c lists classes only", only_tag(rows, "class") and has_display(rows, "Widget"))

  rows = type_text(picker, prompt, "m repaint")
  check("m finds the method", has_display(rows, "repaint") and only_tag(rows, "func"))

  rows = type_text(picker, prompt, "c ")
  check("c with an empty query gives a hint", #rows == 1 and rows[1].value.hint == true)

  rows = type_text(picker, prompt, ". width")
  check("dot searches the current document", has_tag(rows, "doc") and has_display(rows, "width"))

  rows = type_text(picker, prompt, "= 2*21")
  check(
    "= evaluates Lua; without a preview window the result follows the expression",
    #rows == 1 and rows[1].value.text == "2*21" and has_display(rows, "2*21  42"),
    vim.inspect(rows[1] and rows[1].display)
  )

  rows = type_text(picker, prompt, "w widget")
  check("w offers the five engines, Direct included", has_tag(rows, "web") and #rows == 5)

  rows = type_text(picker, prompt, ": Telescope")
  check(": finds Ex commands", has_display(rows, "Telescope"))

  rows = type_text(picker, prompt, "? controlk-sources")
  check(
    "? text lists :help's match first",
    has_tag(rows, "help") and rows[1].value.text == "controlk-sources",
    rows[1] and rows[1].value.text
  )
  rows = type_text(picker, prompt, "? bufgetlines")
  check("? finds a tag :help misses, by fuzzy matching", has_display(rows, "nvim_buf_get_lines()"))
  rows = type_text(picker, prompt, "h lua-guide")
  check("h is no prefix any more", not has_tag(rows, "help"))

  rows = type_text(picker, prompt, "? ")
  check("? lists the prefixes", has_tag(rows, "c") and has_display(rows, "Workspace classes"))
  check("? lists itself, as help", has_tag(rows, "?"))

  -- Enter on a prefix goes through Telescope's real select action: the input becomes
  -- "c " and the picker stays open on the classes source.
  for _ = 1, #rows do
    local entry = state.get_selected_entry()
    if entry and entry.value.tag == "c" then
      break
    end
    actions.move_selection_next(prompt)
  end
  actions.select_default(prompt)
  settle(picker)
  local input = vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1] or ""
  check(
    "enter on a prefix puts it in the prompt",
    input == picker.prompt_prefix .. "c " and vim.api.nvim_buf_is_valid(prompt),
    vim.inspect(input)
  )
  rows = rows_of(picker)
  check("the picker then shows that source", #rows == 1 and rows[1].value.hint == true)

  rows = type_text(picker, prompt, "?")
  check("? alone lists the prefixes", has_tag(rows, "c") and has_display(rows, "Workspace classes"))

  rows = type_text(picker, prompt, "c")
  local first = {}
  for i = 1, math.min(4, #rows) do
    first[i] = rows[i].value.tag
  end
  check(
    "c suggests c, cm, cmo, ct first",
    vim.deep_equal(first, { "c", "cm", "cmo", "ct" }),
    table.concat(first, ",")
  )
  check("c lists its prefixes first, then files", has_tag(rows, "fs"))

  rows = type_text(picker, prompt, "cmx")
  check("cmx suggests nothing", not has_tag(rows, "cm") and not has_tag(rows, "cmo"))

  -- Enter on the cm suggestion, through Telescope's real select action.
  rows = type_text(picker, prompt, "c")
  for _ = 1, #rows do
    local entry = state.get_selected_entry()
    if entry and entry.value.tag == "cm" then
      break
    end
    actions.move_selection_next(prompt)
  end
  actions.select_default(prompt)
  settle(picker)
  -- Without a suggestion row, Enter acts on a file and closes the picker.
  local open_now = vim.api.nvim_buf_is_valid(prompt)
  input = open_now and vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1] or "<picker closed>"
  check(
    "enter on a suggestion puts it in the prompt",
    input == picker.prompt_prefix .. "cm ",
    vim.inspect(input)
  )
  if open_now then
    close(prompt)
  end

  -- Rows without a file (prefixes, Ex commands, web) on a screen wide enough for the preview.
  -- Below 120 columns Telescope drops the preview window, so the rest of this harness never
  -- runs the previewer. With no path Telescope used to preview the item table itself.
  local columns = vim.o.columns
  vim.o.columns = 200
  local errors = {}
  local real_notify = vim.notify
  vim.notify = function(msg, level, ...)
    if level == vim.log.levels.ERROR then
      table.insert(errors, msg)
    end
    return real_notify(msg, level, ...)
  end
  vim.v.errmsg = ""
  -- A listed buffer with no name: a buffers row with a bufnr but no path.
  vim.cmd("enew")
  local unnamed = vim.api.nvim_get_current_buf()
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  check("a wide screen shows the preview", picker.previewer ~= nil and picker.preview_win ~= nil)
  for _, text in ipairs({ "? ", ": Telescope", "w widget", "b ", "" }) do
    type_text(picker, prompt, text)
    for _ = 1, 3 do
      local ok, err = pcall(actions.move_selection_next, prompt)
      if not ok then
        table.insert(errors, err)
      end
      vim.wait(100, function()
        return false
      end, 20)
    end
  end
  check(
    "previewing rows without a file raises no error",
    vim.v.errmsg == "" and #errors == 0,
    vim.v.errmsg ~= "" and vim.v.errmsg or errors[1]
  )
  close(prompt)
  pcall(vim.api.nvim_buf_delete, unnamed, { force = true })
  vim.notify = real_notify
  vim.o.columns = columns
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")

  rows = type_text(picker, prompt, "f src/")
  check("f browses directories", has_display(rows, "widget.h"))

  close(prompt)

  -- action: jump to a class through `c`
  picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  rows = type_text(picker, prompt, "c Widget")
  close(prompt)
  local jump_target
  for _, r in ipairs(rows) do
    if r.display:find("Widget", 1, true) then
      jump_target = r.value
      break
    end
  end
  if jump_target then
    require("controlk.util").act(jump_target)
    local name = vim.api.nvim_buf_get_name(0)
    local line = vim.api.nvim_win_get_cursor(0)[1]
    check(
      "enter on a class jumps to its definition",
      name:match("widget%.h$") ~= nil and line == 12,
      ("%s:%d"):format(name, line)
    )
    check(
      "jumping within the open file keeps clangd attached",
      #vim.lsp.get_clients({ bufnr = 0 }) > 0
    )
  else
    check("enter on a class jumps to its definition", false, "no Widget row")
  end

  -- CMake, origin main.cpp in the CMake sample
  say("== LSP from a buffer with no server (origin: proj/notes.txt)")
  -- A text file in the project: clangd does not attach to it, but runs for the project. The
  -- fixture has no .git, so the project root is the current directory.
  vim.cmd.cd(FIX .. "/proj")
  picker, prompt = open_picker(FIX .. "/proj/notes.txt")
  check("clangd is not attached to the text file", #vim.lsp.get_clients({ bufnr = 0 }) == 0)
  rows = type_text(picker, prompt, "c Widget")
  check(
    "c still finds classes through the project's clangd",
    has_tag(rows, "class") and has_display(rows, "Widget")
  )
  rows = type_text(picker, prompt, ". width")
  check("the document's own symbols still need an attached server", rows[1] and rows[1].value.hint)
  close(prompt)

  say("== builtin LSP sources (origin: proj/src/main.cpp)")
  local builtin = require("controlk.builtin")
  require("controlk").setup({
    sources = {
      gd = builtin.lsp_definitions({ prefix = "gd" }),
      gr = builtin.lsp_references({ prefix = "gr" }),
    },
  })
  local main_cpp = FIX .. "/proj/src/main.cpp"
  vim.cmd.edit(main_cpp)
  local project_clangd = vim.lsp.get_clients({ name = "clangd" })[1]
  if project_clangd then
    vim.lsp.buf_attach_client(0, project_clangd.id)
  end
  vim.wait(5000, function()
    return #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/definition" }) > 0
  end, 50)
  -- `ui::Widget w;`: the cursor on Widget.
  vim.api.nvim_win_set_cursor(0, { 6, 8 })
  picker, prompt = open_picker(main_cpp)
  rows = type_text(picker, prompt, "gd ")
  local def_row = rows[1] and rows[1].value
  actions.select_default(prompt)
  vim.wait(300, function()
    return vim.api.nvim_buf_get_name(0):match("widget%.h$") ~= nil
  end, 20)
  check(
    "lsp_definitions lists Widget's definition and Enter jumps there",
    def_row ~= nil
      and not def_row.hint
      and vim.api.nvim_buf_get_name(0):match("widget%.h$") ~= nil
      and vim.api.nvim_get_current_line():find("Widget", 1, true) ~= nil,
    ("%s -> %s:%s"):format(
      def_row and def_row.detail or "no row",
      vim.api.nvim_buf_get_name(0),
      vim.api.nvim_get_current_line()
    )
  )
  -- `w.repaint();`: declared in widget.h, defined in widget.cpp, called here.
  vim.cmd.edit(main_cpp)
  vim.api.nvim_win_set_cursor(0, { 7, 6 })
  picker, prompt = open_picker(main_cpp)
  local all_refs = type_text(picker, prompt, "gr ")
  local cpp_refs = type_text(picker, prompt, "gr widget.cpp")
  local only_cpp = #cpp_refs > 0
  for _, r in ipairs(cpp_refs) do
    only_cpp = only_cpp and (r.value.detail or ""):find("widget.cpp", 1, true) ~= nil
  end
  close(prompt)
  check(
    "lsp_references lists more than one row and narrows when typed",
    #all_refs > 1 and #cpp_refs < #all_refs and only_cpp,
    ("%d rows, %d for widget.cpp"):format(#all_refs, #cpp_refs)
  )
  picker, prompt = open_picker(FIX .. "/proj/notes.txt")
  rows = type_text(picker, prompt, "gd ")
  close(prompt)
  check(
    "an LSP builtin with no server shows the hint",
    rows[1] ~= nil
      and rows[1].value.hint
      and rows[1].value.text:find("textDocument/definition", 1, true) ~= nil,
    rows[1] and rows[1].value.text
  )
  require("controlk").setup({})

  vim.cmd.cd(FIX .. "/cmake_proj")
  say("== CMake (origin: cmake_proj/src/main.cpp)")
  picker, prompt = open_picker(FIX .. "/cmake_proj/src/main.cpp")

  rows = type_text(picker, prompt, "cm ")
  check(
    "cm lists targets",
    has_display(rows, "app") and has_display(rows, "corelib") and has_display(rows, "docs")
  )
  check("cm offers reconfigure", has_display(rows, "Configure project"))
  check(
    "cm offers to choose another build folder",
    has_display(rows, "Choose another build folder")
  )
  local corelib
  for _, r in ipairs(rows) do
    if r.value.text == "corelib" then
      corelib = r.value
    end
  end

  rows = type_text(picker, prompt, "cmo ")
  local app_def
  for _, r in ipairs(rows) do
    if r.value.text == "app" then
      app_def = r.value
    end
  end
  check(
    "cmo lists definition sites",
    app_def ~= nil and app_def.path:match("CMakeLists%.txt$") ~= nil
  )
  check(
    "cmo gives the definition line",
    app_def ~= nil and app_def.lnum == 5,
    app_def and tostring(app_def.lnum)
  )

  rows = type_text(picker, prompt, "ct ")
  check(
    "ct lists tests",
    has_display(rows, "smoke")
      and has_display(rows, "corelib_unit")
      and has_display(rows, "Run all tests")
  )
  local run_all
  for _, r in ipairs(rows) do
    if r.value.text == "Run all tests" then
      run_all = r.value
    end
  end

  -- Tab completes a target's or a test's name after the prefix, as it does a file's in f.
  local function tab_completes(query, text)
    -- The keys Telescope queued as pickers opened ("A", to insert) wait for this in a headless
    -- run: drain them first, so they do not type into the prompt after the query.
    vim.api.nvim_set_current_win(picker.prompt_win)
    pcall(vim.api.nvim_feedkeys, "", "x", false)
    type_text(picker, prompt, query)
    for _ = 1, #rows_of(picker) do
      local entry = state.get_selected_entry()
      if entry and entry.value.text == text then
        break
      end
      actions.move_selection_next(prompt)
    end
    vim.api.nvim_set_current_win(picker.prompt_win)
    pcall(vim.api.nvim_feedkeys, vim.keycode("<Tab>"), "x", false)
    settle(picker)
    local line = vim.api.nvim_buf_get_lines(prompt, 0, 1, false)[1]
    local prefix = query:match("^%S+")
    check(
      ("tab on a %s row writes its name after the prefix"):format(prefix),
      line == picker.prompt_prefix .. prefix .. " " .. text,
      vim.inspect(line)
    )
  end
  tab_completes("cm ", "app")
  tab_completes("cmo ", "app")
  tab_completes("ct ", "smoke")
  close(prompt)

  -- the picker resolves build-ninja here (build-mk is not configured); start from a clean state
  -- libcorelib.a with GCC or Clang, corelib.lib with MSVC.
  local built = FIX
    .. "/cmake_proj/build-ninja/"
    .. (vim.fn.has("win32") == 1 and "corelib.lib" or "libcorelib.a")
  os.remove(built)
  os.remove(FIX .. "/cmake_proj/build-ninja/Testing/Temporary/LastTest.log")

  if
    corelib
    and terminals_run("enter on a target opens a terminal buffer", "enter on a target builds it")
  then
    corelib.run(corelib)
    check("enter on a target opens a terminal buffer", vim.bo.buftype == "terminal", vim.bo.buftype)
    vim.wait(120000, function()
      return vim.fn.filereadable(built) == 1
    end, 200)
    check("enter on a target builds it", vim.fn.filereadable(built) == 1, built)
  end

  if
    run_all
    and terminals_run(
      "enter on Run all tests runs ctest",
      "enter on Run all tests opens a terminal buffer"
    )
  then
    run_all.run(run_all)
    local log = FIX .. "/cmake_proj/build-ninja/Testing/Temporary/LastTest.log"
    vim.wait(120000, function()
      return vim.fn.filereadable(log) == 1
    end, 200)
    check("enter on Run all tests runs ctest", vim.fn.filereadable(log) == 1, log)
    check(
      "enter on Run all tests opens a terminal buffer",
      vim.bo.buftype == "terminal",
      vim.bo.buftype
    )
  end

  -- shell source: "!" runs the command in a terminal buffer
  picker, prompt = open_picker(FIX .. "/cmake_proj/src/main.cpp")
  rows = type_text(picker, prompt, "! echo controlk-probe")
  local shell_row
  for _, r in ipairs(rows) do
    if r.value.tag == "shell" then
      shell_row = r.value
    end
  end
  close(prompt)
  check("! lists the command", shell_row ~= nil)
  if shell_row and terminals_run("! opens a terminal buffer") then
    shell_row.run(shell_row)
    check("! opens a terminal buffer", vim.bo.buftype == "terminal", vim.bo.buftype)
  end
  wipe_terminals()

  build_folder_checks()

  say("== Enter acts (:, ', w, !, =, r)")
  -- Opens the locator, types text, selects the first row with `tag` and presses Enter through
  -- Telescope's real select action.
  local function enter_on(origin, text, tag, row_text)
    local p, b = open_picker(origin)
    local found = type_text(p, b, text)
    for _ = 1, #found do
      local entry = state.get_selected_entry()
      if entry and entry.value.tag == tag and (not row_text or entry.value.text == row_text) then
        break
      end
      actions.move_selection_next(b)
    end
    actions.select_default(b)
    vim.wait(200, function()
      return false
    end, 20)
  end
  local origin = FIX .. "/proj/src/widget.cpp"

  vim.fn.setreg('"', "")
  enter_on(origin, "= 6*7", "lua")
  check(
    "= copies the result to the unnamed register",
    vim.fn.getreg('"') == "42",
    vim.fn.getreg('"')
  )

  local real_open = vim.ui.open
  local opened
  vim.ui.open = function(url)
    opened = url
  end
  enter_on(origin, "w neovim lua", "web", "DuckDuckGo: neovim lua")
  check(
    "w opens the engine's URL with the query encoded",
    opened ~= nil and opened:find("neovim%20lua", 1, true) ~= nil,
    opened
  )
  opened = nil
  enter_on(origin, "w neovim.io/doc", "web", "Direct: neovim.io/doc")
  vim.ui.open = real_open
  check("w Direct opens the typed address", opened == "https://neovim.io/doc", opened)

  local real_feedkeys = vim.api.nvim_feedkeys
  local fed
  vim.api.nvim_feedkeys = function(keys)
    fed = keys
  end
  enter_on(origin, ": Telescope", "cmd", "Telescope")
  vim.api.nvim_feedkeys = real_feedkeys
  check(": puts a listed command on the command line", fed == ":Telescope ", vim.inspect(fed))

  vim.g.controlk_ran = nil
  -- :checkhealth opens its report in a new tab, which must be the one shown.
  enter_on(origin, ": checkhealth controlk", "cmd")
  vim.wait(15000, function()
    return vim.bo.filetype == "checkhealth"
  end, 50)
  check(
    ": checkhealth shows its report",
    vim.bo.filetype == "checkhealth" and vim.fn.tabpagenr() == vim.fn.tabpagenr("$"),
    vim.inspect({ vim.bo.filetype, vim.fn.tabpagenr(), vim.fn.tabpagenr("$") })
  )
  if vim.fn.tabpagenr("$") > 1 then
    vim.cmd.tabclose()
  end

  enter_on(origin, ": let g:controlk_ran = 7", "cmd")
  check(": runs what was typed from its first row", vim.g.controlk_ran == 7, vim.g.controlk_ran)

  -- T18, T19: completion rows fill the prompt; what runs is notified.
  local notify_before = vim.notify
  local notes = {}
  vim.notify = function(message, level)
    table.insert(notes, { message = message, level = level })
  end
  local function prompt_after(text, tag, row_text)
    local p, b = open_picker(origin)
    local found = type_text(p, b, text)
    for _ = 1, #found do
      local entry = state.get_selected_entry()
      if entry and entry.value.tag == tag and entry.value.text == row_text then
        break
      end
      actions.move_selection_next(b)
    end
    actions.select_default(b)
    local line = vim.api.nvim_buf_get_lines(b, 0, 1, false)[1] or ""
    close(b)
    return line:sub(#p.prompt_prefix + 1), found
  end
  local line, found = prompt_after(": set tabst", "cmd", "tabstop")
  check(": set tabst offers tabstop", has_display(found, "tabstop"))
  check("Enter on it completes the prompt", line == ": set tabstop", line)

  enter_on(origin, ": echo 6 * 7", "cmd")
  check(
    ": notifies the output of what it runs",
    notes[#notes] and notes[#notes].message == "42",
    vim.inspect(notes[#notes])
  )

  line, found = prompt_after("lua vim.api.nvim_buf_get_l", "lua", "nvim_buf_get_lines")
  check("lua completes Lua names", has_display(found, "nvim_buf_get_lines"))
  check("Enter on one completes the prompt", line == "lua vim.api.nvim_buf_get_lines", line)

  vim.g.controlk_t = nil
  enter_on(origin, "lua vim.g.controlk_t = 1", "lua")
  check("lua runs a statement", vim.g.controlk_t == 1, vim.g.controlk_t)

  notes = {}
  enter_on(origin, "lua print(6 * 7)", "lua")
  check(
    "lua notifies what print writes",
    #notes == 1 and notes[1].message == "42" and notes[1].level == vim.log.levels.INFO,
    vim.inspect(notes)
  )

  notes = {}
  enter_on(origin, "lua error('boom')", "lua")
  check(
    "lua notifies an error",
    #notes == 1
      and notes[1].message:find("^E5108: [^\n]*boom$") ~= nil
      and notes[1].level == vim.log.levels.ERROR,
    vim.inspect(notes)
  )
  vim.notify = notify_before

  vim.cmd.edit(origin)
  vim.fn.cursor(1, 1)
  -- T21: references by name. The cursor stays on line 1, on no symbol: it plays no part.
  vim.fn.cursor(1, 1)
  -- The harness started clangd for widget.h only; a real config attaches it to every C++ buffer.
  local clangd = vim.lsp.get_clients({ name = "clangd" })[1]
  if clangd then
    vim.lsp.buf_attach_client(0, clangd.id)
    vim.wait(3000, function()
      return #vim.lsp.get_clients({ bufnr = 0, name = "clangd" }) > 0
    end, 50)
  end
  local rp, rb = open_picker(origin)
  local refs = type_text(rp, rb, "r Widget")
  local files = {}
  for _, row in ipairs(refs) do
    if row.value.path then
      files[vim.fs.basename(row.value.path)] = true
    end
  end
  check(
    "r Widget lists the references to Widget, wherever the cursor is",
    only_tag(refs, "ref") and #refs >= 2 and vim.tbl_count(files) >= 2,
    ("%d rows in %s"):format(#refs, table.concat(vim.tbl_keys(files), ", "))
  )
  local none = type_text(rp, rb, "r ")
  check("r alone asks for a name", #none == 1 and none[1].value.hint == true)
  local unknown = type_text(rp, rb, "r NoSuchSymbolAnywhere")
  check(
    "r with an unknown name says so",
    #unknown == 1 and unknown[1].value.text:find("no symbol named", 1, true) ~= nil,
    unknown[1] and unknown[1].value.text
  )
  close(rb)

  -- Mark Z's path holds a Q too, as a leftover shada mark's can. It ties with Q in fuzzy
  -- matching, and Telescope breaks the tie by the shorter line, as mark 0 once won on CI.
  -- The mark the query names must win.
  local quirks = FIX .. "/Q.txt"
  vim.fn.writefile({ "one", "two" }, quirks)
  vim.cmd.edit(quirks)
  vim.api.nvim_buf_set_mark(0, "Z", 2, 0, {})
  vim.cmd.edit(FIX .. "/proj/src/main.cpp")
  vim.api.nvim_buf_set_mark(0, "Q", 2, 0, {})
  vim.cmd.edit(origin)
  enter_on(origin, "' Q", "mark")
  check(
    "b jumps to the mark",
    -- Normalized: on Windows the buffer name has backslashes, FIX forward slashes.
    vim.fs.normalize(vim.api.nvim_buf_get_name(0)) == FIX .. "/proj/src/main.cpp"
      and vim.api.nvim_win_get_cursor(0)[1] == 2,
    vim.api.nvim_buf_get_name(0) .. ":" .. vim.api.nvim_win_get_cursor(0)[1]
  )

  if terminals_run("! through Enter opens a terminal") then
    enter_on(origin, "! echo controlk-enter", "shell")
    check("! through Enter opens a terminal", vim.bo.buftype == "terminal", vim.bo.buftype)
    wipe_terminals()
  end

  cutie_checks()
  fullname_checks()
end

-- ----------------------------------------------------------- config customization
-- A user source that sets a value, for the get/set checks: rows red, green and blue over
-- vim.g[var], none for the query "none".
local function value_source(prefix, var, enable_preview)
  return {
    prefix = prefix,
    title = "Value source " .. prefix,
    tag = prefix,
    enable_preview = enable_preview,
    help = "controlk-get-set",
    -- Every Enter that acted, in order: the on_select checks read it.
    on_select = function(value)
      local seen = vim.g.controlk_selected or {}
      table.insert(seen, prefix .. "=" .. tostring(value))
      vim.g.controlk_selected = seen
    end,
    items = function(query, _, done)
      if query == "none" then
        return done({})
      end
      if query == "boom" then
        error("value source boom")
      end
      if query == "only-bad" then
        return done({ { text = "bad", passthrough = true } })
      end
      local rows = {}
      for _, name in ipairs({ "red", "green", "blue" }) do
        table.insert(rows, { text = name, passthrough = true })
      end
      done(rows)
    end,
    get = function()
      return vim.g[var]
    end,
    set = function(value)
      if value == "bad" then
        error("cannot set bad")
      end
      vim.g[var] = value
    end,
  }
end

local function config_session()
  local notices = {}
  vim.notify = function(message)
    table.insert(notices, message)
  end

  vim.cmd("runtime plugin/telescope.lua")
  vim.cmd.cd(FIX .. "/proj")
  start_clangd(FIX .. "/proj/src/widget.h")

  require("telescope").setup({
    extensions = {
      controlk = {
        prefixes = { lsp_classes = "C", eval = false },
        default_sources = { "files" },
        sources = {
          echo = {
            prefix = "g",
            title = "Echo source",
            tag = "echo",
            items = function(query, ctx, done)
              -- Answers later, as a job would, to exercise the async path.
              vim.defer_fn(function()
                if query == "none" then
                  return done({})
                end
                done({
                  { text = "echo " .. query, detail = ctx.root, passthrough = true },
                  {
                    text = "widget.h",
                    path = FIX .. "/proj/src/widget.h",
                    lnum = 1,
                    passthrough = true,
                  },
                })
              end, 10)
            end,
          },
          pv = value_source("pv", "controlk_pv", true),
          th = require("controlk.builtin").colorscheme({ prefix = "th", enable_preview = true }),
          ftp = require("controlk.builtin").filetypes({ prefix = "ftp", enable_preview = true }),
          km = require("controlk.builtin").keymaps({ prefix = "km" }),
          hl = require("controlk.builtin").highlights({ prefix = "hl" }),
          ff = require("controlk.builtin").find_files({
            prefix = "ff",
            cwd = FIX .. "/proj/src",
            find_command = { "find", ".", "-type", "f" },
          }),
          pw = value_source("pw", "controlk_pw", false),
        },
      },
    },
  })
  require("telescope").load_extension("controlk")
  check(
    "the default keymap maps <leader>k to the locator",
    (vim.fn.maparg("<leader>k", "n", false, true).rhs or ""):find("Telescope controlk", 1, true)
      ~= nil
  )

  say("== customised prefixes")
  local picker, prompt = open_picker(FIX .. "/proj/src/widget.h")
  local rows = type_text(picker, prompt, "widget")
  check("custom default_sources: only files", only_tag(rows, "file") and #rows > 0)
  rows = type_text(picker, prompt, "C Widget")
  check("custom prefix C reaches classes", only_tag(rows, "class") and has_display(rows, "Widget"))
  rows = type_text(picker, prompt, "c Widget")
  check("old prefix c no longer means classes", not has_tag(rows, "class"))
  rows = type_text(picker, prompt, "= 1+1")
  check("eval disabled: no lua rows", not has_tag(rows, "lua"))
  rows = type_text(picker, prompt, "g zzq")
  check(
    "a user source lists its rows under its prefix",
    only_tag(rows, "echo") and has_display(rows, "echo zzq") and #rows == 2
  )
  rows = type_text(picker, prompt, "?")
  check("? lists a user source", has_tag(rows, "g") and has_display(rows, "Echo source"))
  rows = type_text(picker, prompt, "g")
  check("a user prefix is suggested", has_tag(rows, "g") and has_display(rows, "Echo source"))
  close(prompt)

  say("== get and set")
  local pv_origin = FIX .. "/proj/src/widget.h"
  local function selected(p)
    local entry = p:get_selection()
    return entry and entry.value.text
  end
  local function current_of(p)
    for _, r in ipairs(rows_of(p)) do
      if r.value.detail == "current" then
        return r.value.text
      end
    end
  end
  local function pv_reset()
    vim.g.controlk_pv = "green"
    vim.g.controlk_pw = "green"
  end
  local function wait(ms)
    vim.wait(ms, function()
      return false
    end, 20)
  end
  local function move(p)
    actions.move_selection_next(p)
    wait(100)
  end

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  check("the saved value is marked current", current_of(picker) == "green", current_of(picker))
  local first = selected(picker)
  check(
    "the selected row is previewed",
    first ~= nil and vim.g.controlk_pv == first,
    tostring(vim.g.controlk_pv) .. " vs " .. tostring(first)
  )
  move(prompt)
  local second = selected(picker)
  check(
    "moving the selection previews the next row",
    second ~= nil and second ~= first and vim.g.controlk_pv == second,
    ("%s, %s, %s"):format(tostring(first), tostring(second), tostring(vim.g.controlk_pv))
  )
  close(prompt)
  check("Esc restores", vim.g.controlk_pv == "green", tostring(vim.g.controlk_pv))

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  local moved = selected(picker)
  actions.select_default(prompt)
  wait(100)
  check(
    "Enter keeps the selected value",
    moved ~= nil and vim.g.controlk_pv == moved,
    ("%s, %s"):format(tostring(moved), tostring(vim.g.controlk_pv))
  )

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  type_text(picker, prompt, "b ")
  local after_switch = vim.g.controlk_pv
  close(prompt)
  check("switching prefix restores", after_switch == "green", tostring(after_switch))

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  type_text(picker, prompt, "pv")
  local after_delete = vim.g.controlk_pv
  check("deleting the space restores", after_delete == "green", tostring(after_delete))
  -- Changed while the source is not active: coming back must read it again.
  vim.g.controlk_pv = "blue"
  type_text(picker, prompt, "pv ")
  local again = current_of(picker)
  close(prompt)
  check("typing the prefix again reads get again", again == "blue", tostring(again))

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  type_text(picker, prompt, "pv none", true)
  local after_none = vim.g.controlk_pv
  close(prompt)
  check("an empty filter restores", after_none == "green", tostring(after_none))

  pv_reset()
  local pv_win = vim.api.nvim_get_current_win()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  vim.api.nvim_set_current_win(pv_win)
  wait(200)
  local prompts = 0
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.bo[b].filetype == "TelescopePrompt" then
      prompts = prompts + 1
    end
  end
  check(
    "leaving the prompt window restores",
    vim.g.controlk_pv == "green" and prompts == 0,
    ("%s, %d prompt buffers"):format(tostring(vim.g.controlk_pv), prompts)
  )

  pv_reset()
  -- Wide enough that the layout would show a preview pane, so only `previewer = false` hides it.
  local pv_columns = vim.o.columns
  vim.o.columns = 200
  picker, prompt = open_picker(pv_origin, { previewer = false })
  type_text(picker, prompt, "pv ")
  move(prompt)
  local hidden_row = selected(picker)
  local hidden_ok = picker.preview_win == nil
    and hidden_row ~= nil
    and vim.g.controlk_pv == hidden_row
  close(prompt)
  vim.o.columns = pv_columns
  check(
    "previews work with the preview pane hidden",
    hidden_ok and vim.g.controlk_pv == "green",
    ("%s, then %s"):format(tostring(hidden_row), tostring(vim.g.controlk_pv))
  )

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  local applied = selected(picker)
  actions.select_default(prompt)
  wait(100)
  local resume_ok, resume_err = pcall(require("telescope.builtin").resume)
  wait(150)
  prompt = vim.api.nvim_get_current_buf()
  picker = state.get_current_picker(prompt)
  type_text(picker, prompt, "pv ")
  local resumed_current = picker and current_of(picker)
  if picker then
    move(prompt)
    close(prompt)
  end
  check(
    "after Enter and resume, current is the applied value and Esc keeps it",
    resume_ok and applied ~= nil and resumed_current == applied and vim.g.controlk_pv == applied,
    ("%s; applied %s, current %s, then %s"):format(
      tostring(resume_err),
      tostring(applied),
      tostring(resumed_current),
      tostring(vim.g.controlk_pv)
    )
  )

  -- Resume paints Telescope's cached rows, which carry the label of the value saved before the
  -- Enter. With no keystroke after the resume, the label must already be on the applied value.
  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  -- A value other than the saved one, or the stale label would be right by chance.
  if selected(picker) == "green" then
    move(prompt)
  end
  local picked = selected(picker)
  actions.select_default(prompt)
  wait(100)
  resume_ok, resume_err = pcall(require("telescope.builtin").resume)
  prompt = vim.api.nvim_get_current_buf()
  picker = state.get_current_picker(prompt)
  local fresh_current, drawn_current, kept_row
  if picker then
    vim.wait(3000, function()
      return current_of(picker) == picked
    end, 20)
    settle(picker)
    fresh_current = current_of(picker)
    -- What is drawn, not only the rows behind it: the user reads the results window.
    for _, line in ipairs(vim.api.nvim_buf_get_lines(picker.results_bufnr, 0, -1, false)) do
      if line:find("current", 1, true) then
        drawn_current = line
      end
    end
    kept_row = selected(picker)
  end
  check(
    "after Enter and resume, with no keystroke, current is the applied value",
    resume_ok
      and picked ~= nil
      and picked ~= "green"
      and fresh_current == picked
      and drawn_current ~= nil
      and drawn_current:find(picked, 1, true) ~= nil,
    ("%s; applied %s, current %s, drawn %s"):format(
      tostring(resume_err),
      tostring(picked),
      tostring(fresh_current),
      tostring(drawn_current)
    )
  )
  check(
    "after the refresh on resume, the selection stays on the row Enter acted on",
    kept_row == picked and vim.g.controlk_pv == picked,
    ("%s; applied %s, selected %s, set %s"):format(
      tostring(resume_err),
      tostring(picked),
      tostring(kept_row),
      tostring(vim.g.controlk_pv)
    )
  )
  if picker then
    close(prompt)
  end
  check(
    "Esc after the resume keeps the applied value",
    vim.g.controlk_pv == picked,
    tostring(vim.g.controlk_pv)
  )

  pv_reset()
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pw ")
  move(prompt)
  local off_row = selected(picker)
  check(
    "with preview off, moving does not set",
    off_row ~= nil and vim.g.controlk_pw == "green",
    ("%s, %s"):format(tostring(off_row), tostring(vim.g.controlk_pw))
  )
  actions.select_default(prompt)
  wait(100)
  check(
    "with preview off, Enter sets",
    off_row ~= nil and vim.g.controlk_pw == off_row,
    ("%s, %s"):format(tostring(off_row), tostring(vim.g.controlk_pw))
  )

  -- on_select: once per Enter that acted, never for a preview, Esc or leaving the source.
  pv_reset()
  vim.g.controlk_selected = {}
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  type_text(picker, prompt, "b ")
  close(prompt)
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  close(prompt)
  local quiet = vim.inspect(vim.g.controlk_selected)
  check(
    "on_select does not run on Esc, preview or leaving the source",
    #vim.g.controlk_selected == 0,
    quiet
  )
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv ")
  move(prompt)
  local chosen = selected(picker)
  actions.select_default(prompt)
  wait(100)
  local once = vim.deepcopy(vim.g.controlk_selected)
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "pv only-bad")
  actions.select_default(prompt)
  wait(100)
  check(
    "on_select does not run when set fails",
    vim.deep_equal(vim.g.controlk_selected, once),
    vim.inspect(vim.g.controlk_selected)
  )
  vim.g.controlk_selected = once
  check(
    "on_select runs once after Enter, with the value",
    vim.deep_equal(vim.g.controlk_selected, { "pv=" .. tostring(chosen) }),
    vim.inspect(vim.g.controlk_selected)
  )

  say("== builtins")
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "ff main.cpp")
  actions.select_default(prompt)
  wait(150)
  local opened = vim.api.nvim_buf_get_name(0)
  check(
    "find_files on a fixture folder opens a file",
    vim.fs.normalize(opened) == vim.fs.normalize(FIX .. "/proj/src/main.cpp"),
    opened
  )

  vim.cmd.colorscheme("default")
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "th ")
  move(prompt)
  local previewed = vim.g.colors_name
  close(prompt)
  check(
    "colorscheme previews and Esc restores",
    previewed ~= "default" and vim.g.colors_name == "default",
    ("%s, then %s"):format(tostring(previewed), tostring(vim.g.colors_name))
  )

  if not is_current(pv_origin) then
    vim.cmd.edit(pv_origin)
  end
  local origin_buf = vim.api.nvim_get_current_buf()
  local before_ft = vim.bo[origin_buf].filetype
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "ftp ")
  move(prompt)
  local during_ft = vim.bo[origin_buf].filetype
  close(prompt)
  check(
    "filetypes restores the origin buffer's filetype",
    during_ft ~= before_ft and vim.bo[origin_buf].filetype == before_ft,
    ("%s, %s, then %s"):format(before_ft, during_ft, vim.bo[origin_buf].filetype)
  )

  vim.g.ck_map = nil
  vim.keymap.set("n", "<leader>zq", function()
    vim.g.ck_map = 1
  end, { desc = "controlk test map" })
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "km controlk test map")
  -- Each picker Telescope opens queues an "A" to enter insert mode; headless, nothing reads
  -- them, so they pile up ahead of the mapping's keys. Drop them first.
  while vim.fn.getcharstr(0) ~= "" do
  end
  actions.select_default(prompt)
  wait(100)
  -- The mapping's keys are fed as typeahead: run them now.
  vim.api.nvim_feedkeys("", "x", false)
  vim.keymap.del("n", "<leader>zq")
  check("keymaps feeds the selected mapping", vim.g.ck_map == 1, tostring(vim.g.ck_map))

  vim.v.errmsg = ""
  picker, prompt = open_picker(pv_origin)
  type_text(picker, prompt, "hl Normal")
  actions.select_default(prompt)
  wait(100)
  check("highlights runs :highlight", vim.v.errmsg == "", vim.v.errmsg)

  say("== Enter with nothing to act on opens the help")
  -- Types text, presses Enter through Telescope's real action, and returns the help tag under
  -- the cursor, or what is open instead.
  local function help_after(text, empty)
    local p, b = open_picker(FIX .. "/proj/src/widget.h")
    type_text(p, b, text, empty)
    actions.select_default(b)
    vim.wait(300, function()
      return vim.bo.filetype == "help"
    end, 20)
    if vim.bo.filetype ~= "help" then
      local what = vim.bo.filetype
      if vim.api.nvim_buf_is_valid(b) then
        close(b)
      end
      return "<no help: " .. what .. ">"
    end
    local tag = vim.api.nvim_get_current_line():match("%*(controlk[^*]+)%*")
    vim.cmd.helpclose()
    return tag
  end
  local tag = help_after("C zzqqxx", true)
  check("an empty list opens the source's help, by id", tag == "controlk-source-lsp_classes", tag)
  tag = help_after("C ")
  check("Enter on a hint row opens the help too", tag == "controlk-source-lsp_classes", tag)
  tag = help_after("g none", true)
  check("a user source opens the list of sources", tag == "controlk-sources", tag)
  tag = help_after("zzqqxx", true)
  check("an empty default view opens its help", tag == "controlk-default-view", tag)
  tag = help_after("pv boom")
  check("Enter on a hint of a source with help opens that help", tag == "controlk-get-set", tag)

  -- `? text`: the prefixes it names, then their sections of controlk's help, then the tags.
  local hp, hb = open_picker(FIX .. "/proj/src/widget.h")
  local hrows = type_text(hp, hb, "? mark")
  check(
    "? text lists the matching prefix, then its help",
    hrows[1]
      and hrows[1].value.tag == "'"
      and hrows[2]
      and hrows[2].value.text == "controlk-source-marks",
    hrows[2] and hrows[2].value.text
  )
  for _ = 1, #hrows do
    local entry = state.get_selected_entry()
    if entry and entry.value.text == "controlk-source-marks" then
      break
    end
    actions.move_selection_next(hb)
  end
  actions.select_default(hb)
  vim.wait(300, function()
    return vim.bo.filetype == "help"
  end, 20)
  tag = vim.bo.filetype == "help" and vim.api.nvim_get_current_line():match("%*(controlk[^*]+)%*")
  check("Enter on a controlk help row opens that section", tag == "controlk-source-marks", tag)
  if vim.bo.filetype == "help" then
    vim.cmd.helpclose()
  elseif vim.api.nvim_buf_is_valid(hb) then
    close(hb)
  end

  say("== files: hidden")
  vim.fn.writefile({}, FIX .. "/proj/.dotnote")
  local fp, fb = open_picker(FIX .. "/proj/src/widget.h")
  check(
    "p skips hidden files by default",
    not has_display(type_text(fp, fb, "p dotnote"), ".dotnote")
  )
  close(fb)
  require("controlk").setup({ files = { hidden = true } })
  fp, fb = open_picker(FIX .. "/proj/src/widget.h")
  check("files.hidden lists them", has_display(type_text(fp, fb, "p dotnote"), ".dotnote"))
  close(fb)

  say("== a source that misbehaves (T20)")
  notices = {}
  require("controlk").setup({
    default_sources = { "files", "broken" },
    sources = {
      broken = {
        prefix = "zz",
        title = "Broken source",
        tag = "broken",
        items = function()
          error("boom")
        end,
      },
    },
  })
  fp, fb = open_picker(FIX .. "/proj/src/widget.h")
  rows = type_text(fp, fb, "widget")
  check(
    "a source that errors leaves the other default sources listed",
    has_tag(rows, "file") and has_display(rows, "widget.h"),
    tostring(#rows) .. " rows"
  )
  check("and shows a hint naming it", has_display(rows, "broken failed: boom"))
  check(
    "and notifies the error",
    #notices >= 1 and notices[#notices]:find("source broken failed", 1, true) ~= nil,
    notices[#notices]
  )
  close(fb)

  say("== the default view streams (T7)")
  -- A default source that answers only when a check says so, one answer per query: the other
  -- sources' rows must show before it answers, whatever the machine's speed.
  local held, asked = {}, {}
  require("controlk").setup({
    prefixes = { lsp_classes = "C", eval = false },
    default_sources = { "files", "held" },
    sources = {
      held = {
        prefix = "zh",
        title = "Held source",
        tag = "held",
        items = function(query, _, done)
          table.insert(asked, query)
          held[query] = done
        end,
      },
    },
  })
  local function answer(query, extra)
    local done = held[query]
    held[query] = nil
    if done then
      local row = { text = "held " .. query, passthrough = true }
      done({ vim.tbl_extend("force", row, extra or {}) })
    end
  end
  fp, fb = open_picker(FIX .. "/proj/src/widget.h")
  local completions = 0
  fp:register_completion_callback(function()
    completions = completions + 1
  end)
  local function show(text)
    vim.api.nvim_buf_set_lines(fb, 0, -1, false, { fp.prompt_prefix .. text })
  end
  local function wait_rows(cond)
    vim.wait(2000, function()
      return cond(rows_of(fp))
    end, 5)
    return rows_of(fp)
  end
  local function shows(needle)
    return function(r)
      return has_display(r, needle)
    end
  end
  local function first_entry()
    return fp.manager and fp.manager:get_entry(1)
  end

  local started = vim.uv.hrtime()
  show("widget")
  rows = wait_rows(shows("widget.h"))
  local first_ms = (vim.uv.hrtime() - started) / 1e6
  check(
    "the files show before a slow default source answers",
    has_display(rows, "widget.h") and not has_tag(rows, "held") and completions == 0,
    ("%d rows after %.0f ms, %d completions"):format(#rows, first_ms, completions)
  )
  check(
    "the selection is on the first row of the new list, not on a row of the last one",
    fp:get_selection() ~= nil and fp:get_selection() == first_entry(),
    fp:get_selection() and fp:get_selection().display
  )
  answer("widget", { pinned = true })
  rows = wait_rows(shows("held widget"))
  wait(100)
  check(
    "its rows join when it answers, and the list completes once",
    has_display(rows, "held widget") and has_display(rows, "widget.h") and completions == 1,
    ("%d rows, %d completions"):format(#rows, completions)
  )
  check(
    "a row that joins first takes the selection, when the user has not moved it",
    fp:get_selection() ~= nil and fp:get_selection().value.text == "held widget",
    fp:get_selection() and fp:get_selection().display
  )

  asked, completions = {}, 0
  show("m")
  wait(60)
  show("ma")
  wait(60)
  show("mai")
  rows = wait_rows(function(r)
    return #asked == 3 and has_display(r, "main.cpp") and not has_display(r, "widget")
  end)
  check(
    "three keys typed while a source is pending are each searched at once",
    vim.deep_equal(asked, { "m", "ma", "mai" }) and has_display(rows, "main.cpp"),
    table.concat(asked, ",")
  )
  answer("m")
  answer("ma")
  wait(150)
  rows = rows_of(fp)
  check(
    "answers to older queries are dropped and do not empty the new list",
    has_display(rows, "main.cpp") and not has_tag(rows, "held") and completions == 0,
    ("%d rows, %d completions"):format(#rows, completions)
  )
  answer("mai")
  rows = wait_rows(shows("held mai"))
  wait(100)
  check(
    "the newest answer joins, with one completion for the three keys",
    has_display(rows, "held mai") and has_display(rows, "main.cpp") and completions == 1,
    ("%d rows, %d completions"):format(#rows, completions)
  )

  show("widget")
  wait_rows(shows("widget.cpp"))
  actions.move_selection_worse(fb)
  wait(50)
  local moved_to = fp:get_selection()
  answer("widget", { pinned = true })
  wait_rows(shows("held widget"))
  wait(150)
  check(
    "a selection moved while a source is pending stays on its row when that source answers",
    moved_to ~= nil and moved_to ~= first_entry() and fp:get_selection() == moved_to,
    ("moved to %s, now %s"):format(
      moved_to and moved_to.display,
      fp:get_selection() and fp:get_selection().display
    )
  )
  close(fb)
  say(("  first rows after %.0f ms with a default source still pending"):format(first_ms))

  say("== a project of 10k files (T7)")
  local big = FIX .. "/big"
  if vim.fn.isdirectory(big .. "/.git") == 0 then
    for d = 0, 99 do
      local dir = ("%s/d%02d"):format(big, d)
      vim.fn.mkdir(dir, "p")
      for f = 0, 99 do
        vim.fn.writefile({}, ("%s/f%02d%02d.txt"):format(dir, d, f))
      end
    end
    vim.system({ "git", "init", "-q" }, { cwd = big }):wait()
  end
  require("controlk").setup({ prefixes = { lsp_classes = "C", eval = false } })
  fp, fb = open_picker(big .. "/d00/f0000.txt")
  completions = 0
  fp:register_completion_callback(function()
    completions = completions + 1
  end)
  started = vim.uv.hrtime()
  show("f4")
  wait(5)
  show("f42")
  wait(5)
  show("f4217")
  rows = wait_rows(shows("d42/f4217.txt"))
  local big_ms = (vim.uv.hrtime() - started) / 1e6
  vim.wait(5000, function()
    return completions > 0
  end, 10)
  wait(100)
  check(
    "in a project of 10k files a name finds its file, after every file was matched",
    has_display(rows, "d42/f4217.txt") and fp.stats.processed == 10000 and completions == 1,
    ("%.0f ms, %d processed, %d completions"):format(big_ms, fp.stats.processed, completions)
  )
  close(fb)
  say(("  10k files: the file shown %.0f ms after the first key"):format(big_ms))

  require("controlk").setup({
    prefixes = { lsp_classes = "C", eval = false },
    default_sources = { "files" },
  })

  say("== checkhealth")
  vim.cmd("checkhealth controlk")
  -- Neovim 0.13 runs the checks as an async task and fills the buffer as each one finishes;
  -- setting the "checkhealth" filetype is its last step, as it is in 0.10 to 0.12, which
  -- finish before the command returns.
  local health_buf = vim.api.nvim_get_current_buf()
  vim.wait(15000, function()
    return vim.bo[health_buf].filetype == "checkhealth"
  end, 50)
  local report = table.concat(vim.api.nvim_buf_get_lines(health_buf, 0, -1, false), "\n")
  check(
    ":checkhealth controlk runs and reports no error",
    report:find("controlk: Neovim and plugins", 1, true) ~= nil
      and report:find("ERROR", 1, true) == nil,
    report:match("[^\n]*ERROR[^\n]*")
  )
  check(
    "it names the running clangd",
    report:find("clangd answers workspace symbols", 1, true) ~= nil
  )
  vim.cmd.bwipeout()

  say("== loaded before telescope.setup")
  -- lazy.nvim loads controlk as soon as a config requires controlk.builtin, which can be inside
  -- Telescope's own config, before telescope.setup: the extension is then set up with nothing,
  -- and Telescope only stores the config it gets afterwards.
  require("telescope").setup({ extensions = {} })
  require("telescope").load_extension("controlk")
  require("telescope").setup({
    extensions = {
      controlk = {
        keymap = "<leader>j",
        sources = {
          early = {
            prefix = "ea",
            items = function(_, _, done)
              done({ { text = "early row", passthrough = true } })
            end,
          },
        },
      },
    },
  })
  -- The harness runs from -c, before VimEnter; a real start reaches it once plugins are loaded.
  if vim.v.vim_did_enter == 0 then
    vim.api.nvim_exec_autocmds("VimEnter", { modeline = false })
  end
  wait(100)
  check(
    "after an early load, the stored keymap is mapped before any open",
    (vim.fn.maparg("<leader>j", "n", false, true).rhs or ""):find("Telescope controlk", 1, true)
      ~= nil,
    vim.inspect(vim.fn.maparg("<leader>j", "n", false, true).rhs)
  )
  if not is_current(pv_origin) then
    vim.cmd.edit(pv_origin)
  end
  vim.cmd("Telescope controlk")
  prompt = vim.api.nvim_get_current_buf()
  picker = state.get_current_picker(prompt)
  wait(150)
  rows = picker and type_text(picker, prompt, "ea ") or {}
  if picker then
    close(prompt)
  end
  check(
    "a config given to telescope.setup after the extension loaded is used",
    has_display(rows, "early row"),
    tostring(#rows) .. " rows"
  )
  require("controlk").setup({})

  say("== command and validation")
  vim.cmd("Telescope controlk")
  check(
    ":Telescope controlk opens the picker",
    vim.bo.filetype == "TelescopePrompt",
    vim.bo.filetype
  )
  close(vim.api.nvim_get_current_buf())

  notices = {}
  require("controlk").setup({ prefixes = { buffers = "C", lsp_classes = "C" } })
  check(
    "duplicate prefix is reported",
    #notices >= 1 and notices[1]:find("prefix 'C'", 1, true) ~= nil,
    notices[1]
  )

  say("== styles")
  -- Opens the locator with picker options, and returns the picker's layout strategy.
  local function layout_of(opts)
    if not is_current(FIX .. "/proj/src/widget.h") then
      vim.cmd.edit(FIX .. "/proj/src/widget.h")
    end
    require("controlk").open(opts or {})
    local buf = vim.api.nvim_get_current_buf()
    local p = state.get_current_picker(buf)
    local strategy = p and p.layout_strategy
    if p then
      close(buf)
    end
    return strategy
  end
  for _, case in ipairs({
    { "ivy", "bottom_pane" },
    { "vertical", "vertical" },
    { "dropdown", "center" },
    { "flex", "flex" },
  }) do
    require("controlk").setup({ style = case[1] })
    local got = layout_of()
    check(("style %s uses the %s layout"):format(case[1], case[2]), got == case[2], tostring(got))
  end
  require("controlk").setup({ style = "default" })
  local default_layout = require("telescope.config").values.layout_strategy
  check("default keeps Telescope's own layout", layout_of() == default_layout, layout_of())
  check("a per-call style wins over the config", layout_of({ style = "ivy" }) == "bottom_pane")
  check(
    "Telescope's own layout_strategy wins over style",
    layout_of({ style = "ivy", layout_strategy = "vertical" }) == "vertical"
  )
  notices = {}
  require("controlk").setup({ style = "current_buffer" })
  check(
    "a style that does not suit a locator warns",
    #notices >= 1 and notices[1]:find("does not suit a locator", 1, true) ~= nil,
    notices[1]
  )
  require("controlk").setup({})
end

-- Generated at run time (not committed): a compile database for clangd and a configured
-- CMake build directory, so the harness works from a fresh checkout.
local function prepare()
  -- Plugin managers generate doc/tags; Enter on an empty list opens controlk's help.
  vim.cmd.helptags(vim.fn.getcwd() .. "/doc")
  if not os.getenv("FIXTURES") then
    vim.fn.mkdir(FIX, "p")
    -- In Lua, not cp: Windows has none for system(). A build folder left in a fixture (from
    -- trying controlk on it) stays behind: the harness configures its own.
    for name, kind in vim.fs.dir(SRC, { depth = math.huge }) do
      if name:match("^[^/]+/build") then
        kind = "skipped"
      end
      if kind == "directory" then
        vim.fn.mkdir(FIX .. "/" .. name, "p")
      elseif kind == "file" then
        vim.fn.writefile(vim.fn.readfile(SRC .. "/" .. name, "b"), FIX .. "/" .. name, "b")
      end
    end
  end
  FIX = vim.fs.normalize(vim.uv.fs_realpath(FIX) or FIX)
  -- The sample project is a git project, as a real one is: f and the default view find its
  -- files fuzzily only inside one (outside, the root is the cwd and they browse).
  if vim.fn.isdirectory(FIX .. "/proj/.git") == 0 then
    vim.system({ "git", "init", "-q" }, { cwd = FIX .. "/proj" }):wait()
  end
  local proj = FIX .. "/proj"
  local db = {
    {
      directory = proj,
      file = proj .. "/src/main.cpp",
      arguments = { "clang++", "-std=c++17", "-c", "src/main.cpp" },
    },
    {
      directory = proj,
      file = proj .. "/src/widget.cpp",
      arguments = { "clang++", "-std=c++17", "-c", "src/widget.cpp" },
    },
  }
  local f = assert(io.open(proj .. "/compile_commands.json", "w"))
  f:write(vim.json.encode(db))
  f:close()

  -- Configured as an IDE or a shell would: the listing never runs cmake itself (T25), so the
  -- folders that `cm` lists from ask for the File API model first (`query`).
  local function configure(source, build, query)
    if query then
      vim.fn.mkdir(build .. "/.cmake/api/v1/query", "p")
      vim.fn.writefile({}, build .. "/.cmake/api/v1/query/codemodel-v2")
    end
    local res = vim
      .system({ "cmake", "-S", source, "-B", build, "-G", "Ninja" }, { text = true })
      :wait()
    assert(res.code == 0, "cmake configure failed: " .. (res.stderr or ""))
  end
  local cm = FIX .. "/cmake_proj"
  configure(cm, cm .. "/build-ninja", true)
  -- Out of tree: a build folder next to the project, found only once it is saved.
  configure(cm, FIX .. "/cmake_proj-out", true)
  -- A second project, the same sources, built next to it, with no model yet (the Reload row).
  local two = FIX .. "/cmake_two"
  vim.fn.mkdir(two .. "/src", "p")
  for _, name in ipairs({ "CMakeLists.txt", "src/main.cpp", "src/lib.cpp" }) do
    vim.fn.writefile(vim.fn.readfile(cm .. "/" .. name, "b"), two .. "/" .. name, "b")
  end
  configure(two, FIX .. "/cmake_two-build", false)
  -- A folder named like a build folder of cmake_two, but configured for another project.
  vim.fn.mkdir(FIX .. "/build-decoy", "p")
  vim.fn.writefile({ "CMAKE_HOME_DIRECTORY:INTERNAL=" .. cm }, FIX .. "/build-decoy/CMakeCache.txt")
end

prepare()

-- An error inside a session would stop the script, and headless Neovim does not always show
-- the message (the first Windows runs lost it). Print it, count it as a failure, and go on to
-- the result line.
local ok, err = xpcall(SESSION == "lsp" and lsp_and_cmake or config_session, debug.traceback)
if not ok then
  say("ERROR in session " .. SESSION .. ": " .. tostring(err))
  failed = failed + 1
end

say(("RESULT %s: %d passed, %d failed"):format(SESSION, passed, failed))
vim.cmd(failed == 0 and "qa!" or "cquit 1")
