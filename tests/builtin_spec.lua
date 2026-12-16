local builtin = require("controlk.builtin")

-- vim.uri_from_fname is deprecated in Neovim 0.13, where vim.uri.from_fname replaces it.
local function uri_from_fname(path)
  if vim.uri then
    return vim.uri.from_fname(path)
  end
  return vim.uri_from_fname(path)
end

--- A temporary folder holding `files` (paths relative to it, created empty).
local function tree(files)
  local dir = vim.fn.tempname()
  for _, rel in ipairs(files) do
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({}, path)
  end
  return vim.fs.normalize(vim.fn.resolve(dir))
end

local function new_ctx(root)
  return {
    root = root,
    cache = {},
    origin_buf = vim.api.nvim_get_current_buf(),
    origin_win = vim.api.nvim_get_current_win(),
  }
end

--- The rows a source gives for `query`, waiting for an async answer.
local function rows(source, ctx, query)
  local got
  source.items(query or "", ctx, function(items)
    got = items
  end)
  vim.wait(5000, function()
    return got ~= nil
  end, 10)
  return got
end

local function texts(items)
  local out = vim.tbl_map(function(i)
    return i.text
  end, items)
  table.sort(out)
  return out
end

--- How many times `tbl[name]` is called while `fn` runs. Only the calls `match` accepts count
--- (all of them without it). The original is back when it returns, whatever `fn` did.
local function count_calls(tbl, name, fn, match)
  local original, n = tbl[name], 0
  tbl[name] = function(...)
    if not match or match(...) then
      n = n + 1
    end
    return original(...)
  end
  local ok, err = pcall(fn)
  tbl[name] = original
  assert.is_true(ok, err)
  return n
end

local FIND = { "find", ".", "-type", "f" }

describe("builtin option checking", function()
  it("rejects an unknown option and a wrong type", function()
    local ok, err = pcall(builtin.find_files, { cwdd = 1 })
    assert.is_false(ok)
    assert.is_truthy(err:find("controlk.builtin.find_files: unknown option 'cwdd'", 1, true), err)
    ok, err = pcall(builtin.find_files, { hidden = "y" })
    assert.is_false(ok)
    assert.is_truthy(err:find("controlk.builtin.find_files: hidden must be boolean", 1, true), err)
  end)
end)

describe("builtin.find_files", function()
  it("lists what find_command prints, under cwd", function()
    local dir = tree({ "a.txt", "sub/b.txt" })
    local src = builtin.find_files({ cwd = dir, find_command = FIND })
    local items = rows(src, new_ctx(dir))
    assert.are.same({ "./a.txt", "./sub/b.txt" }, texts(items))
    for _, item in ipairs(items) do
      assert.is_truthy(item.path:find(dir, 1, true) == 1, item.path)
      assert.are.equal(item.path, item.value)
      assert.are.equal(1, vim.fn.filereadable(item.path))
    end
  end)

  it("takes cwd as a function of ctx", function()
    local dir = tree({ "c.txt" })
    local src = builtin.find_files({
      cwd = function(ctx)
        return ctx.root
      end,
      find_command = FIND,
    })
    assert.are.same({ "./c.txt" }, texts(rows(src, new_ctx(dir))))
  end)

  it("builds rg's argv from hidden and no_ignore", function()
    assert.are.same({ "rg", "--files", "--path-separator", "/" }, builtin.find_command({}))
    assert.are.same(
      { "rg", "--files", "--path-separator", "/", "--hidden", "--glob", "!.git", "--no-ignore" },
      builtin.find_command({ hidden = true, no_ignore = true })
    )
  end)

  it("keeps two find_files sources' lists apart", function()
    local one, two = tree({ "one.txt" }), tree({ "two.txt" })
    local ctx = new_ctx(one)
    local a = builtin.find_files({ cwd = one, find_command = FIND })
    local b = builtin.find_files({ cwd = two, find_command = FIND })
    assert.are.same({ "./one.txt" }, texts(rows(a, ctx)))
    assert.are.same({ "./two.txt" }, texts(rows(b, ctx)))
  end)

  it("shows a missing cwd as a hint", function()
    local src = builtin.find_files({ cwd = "/nonexistent/controlk", find_command = FIND })
    local items = rows(src, new_ctx("/tmp"))
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
    assert.is_truthy(items[1].text:find("/nonexistent/controlk", 1, true), items[1].text)
  end)

  it("shows a failing find_command as a hint with its stderr", function()
    local dir = tree({ "a.txt" })
    local src = builtin.find_files({ cwd = dir, find_command = { "ls", "--no-such-flag" } })
    local items = rows(src, new_ctx(dir))
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
    assert.is_truthy(items[1].text:find("no-such-flag", 1, true), items[1].text)
  end)
end)

describe("builtin.find_files exits", function()
  it("keeps what a failing command printed, with its error as a hint", function()
    local dir = tree({ "a.txt" })
    local cmd = { "sh", "-c", "echo a.txt; echo 'cannot read locked' >&2; exit 2" }
    local items = rows(builtin.find_files({ cwd = dir, find_command = cmd }), new_ctx(dir))
    assert.are.equal(2, #items)
    assert.is_true(items[1].hint)
    assert.is_truthy(items[1].text:find("cannot read locked", 1, true), items[1].text)
    assert.are.equal("a.txt", items[2].text)
  end)

  it("treats a silent exit 1 with no output as an empty list", function()
    local dir = tree({ "ignored.txt" })
    local cmd = { "sh", "-c", "exit 1" }
    assert.are.same({}, rows(builtin.find_files({ cwd = dir, find_command = cmd }), new_ctx(dir)))
  end)
end)

describe("builtin.oldfiles", function()
  local saved
  before_each(function()
    saved = vim.v.oldfiles
  end)
  after_each(function()
    vim.v.oldfiles = saved
  end)

  it("lists existing v:oldfiles, and cwd_only keeps those under the root", function()
    local root, other = tree({ "in.txt" }), tree({ "out.txt" })
    vim.v.oldfiles = { root .. "/in.txt", other .. "/out.txt", root .. "/gone.txt" }
    local all = rows(builtin.oldfiles({}), new_ctx(root))
    assert.are.equal(2, #all)
    local under = rows(builtin.oldfiles({ cwd_only = true }), new_ctx(root))
    assert.are.equal(1, #under)
    assert.are.equal("in.txt", under[1].text)
    assert.are.equal(root .. "/in.txt", under[1].value)
  end)

  it("checks the disk once per activation, however many queries", function()
    local root = tree({ "a.txt", "b.txt" })
    vim.v.oldfiles = { root .. "/a.txt", root .. "/b.txt" }
    local src, ctx = builtin.oldfiles({}), new_ctx(root)
    local checked = count_calls(vim.fn, "filereadable", function()
      assert.are.equal(2, #rows(src, ctx, ""))
      assert.are.equal(2, #rows(src, ctx, "a"))
      assert.are.equal(2, #rows(src, ctx, "ab"))
    end)
    assert.are.equal(2, checked)
  end)

  it("keeps its list for the activation and reads it again for the next", function()
    local root = tree({ "a.txt", "b.txt" })
    vim.v.oldfiles = { root .. "/a.txt" }
    local src, ctx = builtin.oldfiles({}), new_ctx(root)
    assert.are.same({ "a.txt" }, texts(rows(src, ctx)))
    vim.v.oldfiles = { root .. "/a.txt", root .. "/b.txt" }
    assert.are.same({ "a.txt" }, texts(rows(src, ctx, "b")))
    assert.are.same({ "a.txt", "b.txt" }, texts(rows(src, new_ctx(root))))
  end)

  it("keeps the lists of two oldfiles sources apart", function()
    local root, other = tree({ "in.txt" }), tree({ "out.txt" })
    vim.v.oldfiles = { root .. "/in.txt", other .. "/out.txt" }
    local ctx = new_ctx(root)
    assert.are.equal(1, #rows(builtin.oldfiles({ cwd_only = true }), ctx))
    assert.are.equal(2, #rows(builtin.oldfiles({}), ctx))
  end)
end)

describe("builtin sources whose cwd raises", function()
  --- A `cwd` that raises while `state.broken` is set, and gives `dir` after.
  local function flaky_cwd(state, dir)
    return function()
      if state.broken then
        error("no project here")
      end
      return dir
    end
  end

  for _, case in ipairs({
    { name = "find_files", tag = "file", opts = { find_command = FIND }, want = { "./a.txt" } },
    { name = "git_files", tag = "git", opts = {}, want = { "a.txt" }, git = true },
  }) do
    local function make(dir, state)
      local opts = vim.tbl_extend("force", { cwd = flaky_cwd(state, dir) }, case.opts)
      return builtin[case.name](opts)
    end

    local function folder()
      local dir = tree({ "a.txt" })
      if case.git then
        vim.system({ "git", "init", "-q" }, { cwd = dir }):wait()
        vim.system({ "git", "add", "a.txt" }, { cwd = dir }):wait()
      end
      return dir
    end

    it(case.name .. " answers with a hint, then lists once cwd stops raising", function()
      local dir, state = folder(), { broken = true }
      local src, ctx = make(dir, state), new_ctx(dir)
      for _ = 1, 2 do
        local items = rows(src, ctx)
        assert.is_not_nil(items, "no answer: the list stays empty")
        assert.are.equal(1, #items)
        assert.is_true(items[1].hint)
        assert.are.equal(case.tag, items[1].tag)
        assert.are.equal(case.name .. " failed: no project here", items[1].text)
      end
      state.broken = false
      assert.are.same(case.want, texts(rows(src, ctx)))
    end)

    it(case.name .. " lists in the next activation once cwd stops raising", function()
      local dir, state = folder(), { broken = true }
      local src = make(dir, state)
      local items = rows(src, new_ctx(dir))
      assert.is_not_nil(items, "no answer: the list stays empty")
      assert.is_true(items[1].hint)
      state.broken = false
      assert.are.same(case.want, texts(rows(src, new_ctx(dir))))
    end)

    it(case.name .. " does not ask cwd again once it has a list", function()
      local dir, state = folder(), { broken = false }
      local src, ctx = make(dir, state), new_ctx(dir)
      assert.are.same(case.want, texts(rows(src, ctx)))
      state.broken = true
      assert.are.same(case.want, texts(rows(src, ctx, "a")))
    end)
  end

  it("tags the hint with the source's own tag", function()
    local dir, state = tree({ "a.txt" }), { broken = true }
    local src = builtin.find_files({ cwd = flaky_cwd(state, dir), tag = "mine" })
    assert.are.equal("mine", rows(src, new_ctx(dir))[1].tag)
  end)
end)

describe("builtin.git_files", function()
  it("lists tracked files, show_untracked adds the others, outside a repo is a hint", function()
    local dir = tree({ "tracked.txt", "loose.txt" })
    vim.system({ "git", "init", "-q" }, { cwd = dir }):wait()
    vim.system({ "git", "add", "tracked.txt" }, { cwd = dir }):wait()
    assert.are.same({ "tracked.txt" }, texts(rows(builtin.git_files({ cwd = dir }), new_ctx(dir))))
    assert.are.same(
      { "loose.txt", "tracked.txt" },
      texts(rows(builtin.git_files({ cwd = dir, show_untracked = true }), new_ctx(dir)))
    )
    local plain = tree({ "x.txt" })
    local items = rows(builtin.git_files({ cwd = plain }), new_ctx(plain))
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
  end)
end)

describe("builtin file sources", function()
  it("set help and their default tag", function()
    for name, tag in pairs({ find_files = "file", oldfiles = "old", git_files = "git" }) do
      local src = builtin[name]({})
      assert.are.equal("controlk-builtin-" .. name, src.help)
      assert.are.equal(tag, src.tag)
      assert.are.equal("function", type(src.items))
    end
  end)
end)

describe("builtin LSP sources", function()
  local names = {
    lsp_definitions = "def",
    lsp_implementations = "impl",
    lsp_type_definitions = "type",
    lsp_references = "ref",
  }

  it("check their options", function()
    assert.is_true(pcall(builtin.lsp_references, { include_declaration = false }))
    local ok, err = pcall(builtin.lsp_references, { include_declaration = "no" })
    assert.is_false(ok)
    assert.is_truthy(err:find("include_declaration must be boolean", 1, true), err)
    ok, err = pcall(builtin.lsp_definitions, { include_declaration = true })
    assert.is_false(ok)
    assert.is_truthy(err:find("unknown option 'include_declaration'", 1, true), err)
  end)

  it("set help and tag", function()
    for name, tag in pairs(names) do
      local src = builtin[name]({})
      assert.are.equal("controlk-builtin-" .. name, src.help)
      assert.are.equal(tag, src.tag)
    end
  end)

  it("show a hint when no server is attached", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local ctx = new_ctx("/tmp")
    ctx.origin_buf = buf
    local items = rows(builtin.lsp_definitions({}), ctx)
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
    assert.is_truthy(items[1].text:find("textDocument/definition", 1, true), items[1].text)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe("builtin LSP sources when the request fails", function()
  local get_clients, path, can_send, empty
  before_each(function()
    get_clients = vim.lsp.get_clients
    path = tree({ "def.lua" }) .. "/def.lua"
    vim.fn.writefile({ "local function target() end" }, path)
    can_send, empty = false, false
    -- A client whose request cannot be sent until `can_send`, as one that has shut down.
    local client = { name = "fakels", offset_encoding = "utf-16" }
    client.request = function(...)
      local args = { ... }
      -- client:request (0.11 and later) passes the client first, client.request does not.
      if args[1] == client then
        table.remove(args, 1)
      end
      if not can_send then
        return false
      end
      local handler = args[3]
      vim.schedule(function()
        handler(nil, not empty and {
          uri = uri_from_fname(path),
          range = {
            start = { line = 0, character = 15 },
            ["end"] = { line = 0, character = 21 },
          },
        } or nil)
      end)
      return true, 1
    end
    vim.lsp.get_clients = function()
      return { client }
    end
  end)
  after_each(function()
    vim.lsp.get_clients = get_clients
  end)

  it("answers with a hint when the request cannot be sent, and lists once it can", function()
    local src, ctx = builtin.lsp_definitions({}), new_ctx("/tmp")
    for _ = 1, 2 do
      local items = rows(src, ctx)
      assert.is_not_nil(items, "no answer: the list stays empty")
      assert.are.equal(1, #items)
      assert.is_true(items[1].hint)
      assert.are.equal("def", items[1].tag)
      assert.is_truthy(items[1].text:find("textDocument/definition", 1, true), items[1].text)
      assert.is_truthy(items[1].text:find("fakels", 1, true), items[1].text)
    end
    can_send = true
    local items = rows(src, ctx)
    assert.are.equal(1, #items)
    assert.is_nil(items[1].hint)
    -- Tab writes the place, which narrows the list to it.
    assert.are.equal(items[1].detail, items[1].complete)
    -- The server's URI comes back with the platform's separators ("\\" on Windows).
    assert.are.equal(path, vim.fs.normalize(items[1].path))
  end)

  it("answers with a hint when building the request raises, and lists once it works", function()
    local src, ctx = builtin.lsp_references({}), new_ctx("/tmp")
    local win = ctx.origin_win
    ctx.origin_win = 99999
    can_send = true
    local items = rows(src, ctx)
    assert.is_not_nil(items, "no answer: the list stays empty")
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
    assert.is_truthy(items[1].text:find("lsp_references failed:", 1, true), items[1].text)
    ctx.origin_win = win
    items = rows(src, ctx)
    assert.are.equal(1, #items)
    assert.is_nil(items[1].hint)
  end)

  it("keeps the hint of a request that was answered with nothing", function()
    local src, ctx = builtin.lsp_definitions({}), new_ctx("/tmp")
    can_send, empty = true, true
    local items = rows(src, ctx)
    assert.are.equal(1, #items)
    assert.are.equal("nothing found under the cursor", items[1].text)
    empty = false
    assert.are.equal("nothing found under the cursor", rows(src, ctx)[1].text)
  end)
end)

describe("builtin lists", function()
  it("do not hide an error that the caller's own callback raises", function()
    local src = builtin.highlights({})
    local ok, err = pcall(src.items, "", new_ctx("/tmp"), function()
      error("caller broke", 0)
    end)
    assert.is_false(ok)
    assert.are.equal("caller broke", err)
  end)
end)

describe("builtin Vim-list sources", function()
  it("colorscheme get and set restore theme and background", function()
    vim.o.background = "dark"
    vim.cmd.colorscheme("default")
    local src = builtin.colorscheme({})
    local ctx = new_ctx("/tmp")
    local saved = src.get(ctx)
    src.set({ name = "zellner" }, ctx)
    assert.are.equal("zellner", vim.g.colors_name)
    src.set(saved, ctx)
    assert.are.equal("default", vim.g.colors_name)
    assert.are.equal("dark", vim.o.background)
  end)

  it("colorscheme ignore_builtins hides the schemes Neovim ships", function()
    local names = texts(rows(builtin.colorscheme({ ignore_builtins = true }), new_ctx("/tmp")))
    assert.is_false(vim.tbl_contains(names, "default"))
    assert.is_false(vim.tbl_contains(names, "zellner"))
    names = texts(rows(builtin.colorscheme({}), new_ctx("/tmp")))
    assert.is_true(vim.tbl_contains(names, "zellner"))
  end)

  it("colorscheme filters the builtins once per activation, not per keystroke", function()
    local src, ctx = builtin.colorscheme({ ignore_builtins = true }), new_ctx("/tmp")
    local function colors(path)
      return vim.startswith(path, "colors/")
    end
    local first
    local filtering = count_calls(vim.api, "nvim_get_runtime_file", function()
      first = rows(src, ctx)
    end, colors)
    assert.is_true(filtering > 0)
    local later = count_calls(vim.api, "nvim_get_runtime_file", function()
      for _, query in ipairs({ "z", "ze", "zel" }) do
        assert.are.same(texts(first), texts(rows(src, ctx, query)))
      end
    end, colors)
    assert.are.equal(0, later)
  end)

  it("colorscheme passes the name to on_select", function()
    local got
    local src = builtin.colorscheme({
      on_select = function(name)
        got = name
      end,
    })
    src.on_select({ name = "zellner" }, { text = "zellner" })
    assert.are.equal("zellner", got)
  end)

  it("filetypes get and set use the origin buffer", function()
    local buf = vim.api.nvim_create_buf(false, true)
    local ctx = new_ctx("/tmp")
    ctx.origin_buf = buf
    local src = builtin.filetypes({ enable_preview = true })
    assert.is_true(src.enable_preview)
    assert.are.equal("", src.get(ctx))
    src.set("lua", ctx)
    assert.are.equal("lua", vim.bo[buf].filetype)
    assert.are_not.equal("lua", vim.bo.filetype)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("keymaps lists a mapping with its description", function()
    vim.keymap.set("n", "<leader>zq", function() end, { desc = "controlk test map" })
    local items = rows(builtin.keymaps({}), new_ctx("/tmp"))
    local found
    for _, item in ipairs(items) do
      if item.detail == "controlk test map" then
        found = item
      end
    end
    vim.keymap.del("n", "<leader>zq")
    assert.is_not_nil(found)
    assert.are.equal("function", type(found.run))
  end)

  it("highlights lists groups with a run", function()
    local items = rows(builtin.highlights({}), new_ctx("/tmp"))
    assert.is_true(#items > 10)
    assert.are.equal("function", type(items[1].run))
  end)

  it("completion needs run, or get and set", function()
    local ok, err = pcall(builtin.completion, "option", {})
    assert.is_false(ok)
    assert.is_truthy(err:find("needs run, or get and set", 1, true), err)
    assert.is_true(pcall(builtin.completion, "option", { run = function() end }))
    local src = builtin.completion("event", { run = function() end })
    assert.is_true(vim.tbl_contains(texts(rows(src, new_ctx("/tmp"))), "BufEnter"))
    assert.are.equal("Completion: event", src.title)
    assert.are.equal("event", src.tag)
  end)

  it("completion of an unknown kind is a hint", function()
    local src = builtin.completion("no_such_kind", { run = function() end })
    local items = rows(src, new_ctx("/tmp"))
    assert.are.equal(1, #items)
    assert.is_true(items[1].hint)
  end)

  it("each Vim-list builtin sets help and tag", function()
    for name, tag in pairs({
      colorscheme = "theme",
      filetypes = "ft",
      highlights = "hl",
      keymaps = "map",
    }) do
      local src = builtin[name]({})
      assert.are.equal("controlk-builtin-" .. name, src.help)
      assert.are.equal(tag, src.tag)
    end
    assert.are.equal(
      "controlk-builtin-completion",
      builtin.completion("event", { run = function() end }).help
    )
  end)
end)

describe("builtin help", function()
  it("has a section for every builtin", function()
    local names = {
      "find_files",
      "oldfiles",
      "git_files",
      "lsp_definitions",
      "lsp_implementations",
      "lsp_type_definitions",
      "lsp_references",
      "colorscheme",
      "filetypes",
      "highlights",
      "keymaps",
      "completion",
    }
    for _, name in ipairs(names) do
      local tag = "controlk-builtin-" .. name
      assert.is_true(vim.tbl_contains(vim.fn.getcompletion(tag, "help"), tag), tag)
      assert.are.equal("function", type(builtin[name]), name)
    end
    assert.is_true(
      vim.tbl_contains(vim.fn.getcompletion("controlk-builtin", "help"), "controlk-builtin")
    )
  end)
end)

describe("builtin rows and Tab", function()
  local function first(source, query)
    for _, item in ipairs(rows(source, new_ctx(vim.fn.getcwd()), query)) do
      if not item.hint then
        return item
      end
    end
  end

  it("writes the file, the colorscheme, the filetype, the highlight or the completion", function()
    for _, source in ipairs({
      builtin.find_files({}),
      builtin.colorscheme({}),
      builtin.filetypes({}),
      builtin.highlights({}),
      builtin.completion("event", { run = function() end }),
    }) do
      local item = first(source)
      assert.are.equal(item.text, item.complete)
    end
  end)

  it("writes a mapping's keys", function()
    vim.keymap.set("n", "<leader>zz", "<cmd>echo 1<cr>", { desc = "tab test" })
    local item = first(builtin.keymaps({}))
    assert.are.equal(item.value, item.complete)
    vim.keymap.del("n", "<leader>zz")
  end)
end)
