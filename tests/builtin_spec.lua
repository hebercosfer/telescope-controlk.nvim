local builtin = require("controlk.builtin")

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
    assert.are.same({ "rg", "--files" }, builtin.find_command({}))
    assert.are.same(
      { "rg", "--files", "--hidden", "--glob", "!.git", "--no-ignore" },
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
    vim.cmd.helptags(vim.fn.getcwd() .. "/doc")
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
