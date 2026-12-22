local util = require("controlk.util")

describe("util.memo", function()
  it("runs compute once and shares the value with every caller", function()
    local ctx = { cache = {} }
    local calls = 0
    local compute = function(finish)
      calls = calls + 1
      finish({ "a", "b" })
    end

    local seen = {}
    util.memo(ctx, "key", compute, function(value)
      table.insert(seen, value)
    end)
    util.memo(ctx, "key", compute, function(value)
      table.insert(seen, value)
    end)

    assert.are.equal(1, calls)
    assert.are.equal(2, #seen)
    assert.are.same({ "a", "b" }, seen[2])
  end)

  it("makes callers that arrive while computing wait for the same result", function()
    local ctx = { cache = {} }
    local pending_finish
    local compute = function(finish)
      pending_finish = finish
    end

    local seen = {}
    util.memo(ctx, "slow", compute, function(value)
      table.insert(seen, "first:" .. value)
    end)
    util.memo(ctx, "slow", compute, function(value)
      table.insert(seen, "second:" .. value)
    end)
    assert.are.equal(0, #seen)

    pending_finish("done")
    assert.are.same({ "first:done", "second:done" }, seen)
  end)

  it("keeps different keys apart", function()
    local ctx = { cache = {} }
    local got = {}
    util.memo(ctx, "one", function(finish)
      finish(1)
    end, function(value)
      got.one = value
    end)
    util.memo(ctx, "two", function(finish)
      finish(2)
    end, function(value)
      got.two = value
    end)
    assert.are.same({ one = 1, two = 2 }, got)
  end)

  -- A help-tags file that cannot be read, a command list that fails: the caller reports the
  -- error, and the next keystroke tries again instead of waiting for an answer that never comes.
  it("forgets an entry whose compute raised, so the next call computes again", function()
    local ctx = { cache = {} }
    local calls = 0
    local function compute(finish)
      calls = calls + 1
      if calls == 1 then
        error("boom")
      end
      finish({ "ok" })
    end
    assert.has_error(function()
      util.memo(ctx, "k", compute, function() end)
    end, "boom")
    local got
    util.memo(ctx, "k", compute, function(value)
      got = value
    end)
    assert.are.same({ "ok" }, got)
    assert.are.equal(2, calls)
  end)

  it("keeps a finished entry when a waiter raises", function()
    local ctx = { cache = {} }
    local calls = 0
    local function compute(finish)
      calls = calls + 1
      finish({ "v" })
    end
    assert.has_error(function()
      util.memo(ctx, "k", compute, function()
        error("waiter")
      end)
    end)
    local got
    util.memo(ctx, "k", compute, function(value)
      got = value
    end)
    assert.are.same({ "v" }, got)
    assert.are.equal(1, calls)
  end)
end)

describe("util.buffer_dir and util.project_root", function()
  local cwd, dir, buf

  -- macOS's temp folder is /var, a link to /private/var, and Windows names it two ways too.
  local function real(path)
    return vim.fs.normalize(vim.uv.fs_realpath(path) or path)
  end

  -- Absolute as given (a relative "." would resolve to the cwd and hide it), then the same folder.
  local function assert_folder(expected, got)
    assert.is_true(util.is_absolute(got), got)
    assert.are.equal(expected, real(got))
  end

  before_each(function()
    cwd = vim.fn.getcwd()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir .. "/.git", "p")
    vim.fn.mkdir(dir .. "/src", "p")
    dir = real(dir)
    vim.cmd.cd(dir)
    buf = vim.api.nvim_create_buf(true, true)
  end)

  after_each(function()
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.cmd.cd(cwd)
    vim.fn.delete(dir, "rf")
  end)

  it("gives a file's folder", function()
    vim.api.nvim_buf_set_name(buf, dir .. "/src/a.c")
    assert_folder(dir .. "/src", util.buffer_dir(buf))
    assert_folder(dir, util.project_root(buf))
  end)

  it("gives the cwd for a buffer with no name", function()
    assert_folder(dir, util.buffer_dir(buf))
  end)

  -- :checkhealth runs in a buffer named health://. vim.fs.dirname cut it to "health:/", which
  -- Neovim 0.10 does not make absolute (":/" marks a URL), so the root came out as "."
  -- whenever the cwd was a git project, and no running server matched it.
  for _, name in ipairs({ "health://", "term://~//123:/bin/sh", "oil:///tmp/x/" }) do
    it("gives the cwd, and its absolute project root, for a buffer named " .. name, function()
      vim.api.nvim_buf_set_name(buf, name)
      assert_folder(dir, util.buffer_dir(buf))
      assert_folder(dir, util.project_root(buf))
    end)
  end
end)

describe("util.hint", function()
  it("builds a non-actionable passthrough item", function()
    local item = util.hint("type more", "sym")
    assert.is_true(item.hint)
    assert.is_true(item.passthrough)
    assert.are.equal("sym", item.tag)
  end)
end)

describe("util.help_tag", function()
  it("names the section of a built-in source", function()
    assert.are.equal("controlk-source-lsp_classes", util.help_tag("lsp_classes"))
    assert.are.equal("controlk-source-filesystem", util.help_tag("filesystem"))
  end)

  it("names the default view when no prefix is typed", function()
    assert.are.equal("controlk-default-view", util.help_tag(nil))
  end)

  it("falls back to the list of sources for a source with no section", function()
    assert.are.equal("controlk-sources", util.help_tag("multigrep"))
  end)

  it("has a section for every built-in source", function()
    for id in pairs(require("controlk.sources").by_id) do
      assert.are.equal("controlk-source-" .. id, util.help_tag(id))
    end
  end)
end)

describe("util.is_absolute", function()
  it("knows Unix and Windows absolute paths", function()
    assert.is_true(util.is_absolute("/etc/hosts"))
    assert.is_true(util.is_absolute("C:/Users/me"))
    assert.is_true(util.is_absolute("c:\\Users\\me"))
    assert.is_true(util.is_absolute("\\\\server\\share"))
    assert.is_false(util.is_absolute("src/main.cpp"))
    assert.is_false(util.is_absolute("~/notes"))
    assert.is_false(util.is_absolute("C:relative"))
  end)
end)

describe("util.tag_items", function()
  it("stamps the source id and keeps an item's own", function()
    local items = util.tag_items({ { text = "a" }, { text = "b", source = "other" } }, "t", "mine")
    assert.are.equal("mine", items[1].source)
    assert.are.equal("t", items[1].tag)
    assert.are.equal("other", items[2].source)
  end)

  it("is stamped by call_source with the source's id", function()
    local got
    util.call_source(
      {
        id = "src",
        tag = "t",
        items = function(_, _, done)
          done({ { text = "a" } })
        end,
      },
      "",
      {},
      function(items)
        got = items
      end
    )
    assert.are.equal("src", got[1].source)
  end)
end)

describe("util.call_source", function()
  local notified
  local notify = vim.notify
  before_each(function()
    notified = {}
    vim.notify = function(msg, level)
      table.insert(notified, { msg = msg, level = level })
    end
  end)
  after_each(function()
    vim.notify = notify
  end)

  it("passes a source's items on, tagged", function()
    local got
    local source = {
      id = "good",
      tag = "g",
      items = function(_, _, done)
        done({ { text = "a" } })
      end,
    }
    util.call_source(source, "", {}, function(items)
      got = items
    end)
    assert.are.same({ { text = "a", tag = "g", source = "good" } }, got)
  end)

  it("turns an error into a hint naming the source, and notifies it", function()
    local got
    local source = {
      id = "broken",
      tag = "b",
      items = function()
        error("boom")
      end,
    }
    util.call_source(source, "", {}, function(items)
      got = items
    end)
    assert.are.equal(1, #got)
    assert.is_true(got[1].hint)
    assert.truthy(got[1].text:find("broken", 1, true))
    assert.truthy(got[1].text:find("boom", 1, true))
    assert.are.equal(1, #notified)
    assert.are.equal(vim.log.levels.ERROR, notified[1].level)
    assert.truthy(notified[1].msg:find("broken", 1, true))
  end)

  it("honours only the first answer", function()
    local calls = 0
    local source = {
      id = "twice",
      items = function(_, _, done)
        done({ { text = "first" } })
        done({ { text = "second" } })
      end,
    }
    local got
    util.call_source(source, "", {}, function(items)
      calls = calls + 1
      got = items
    end)
    assert.are.equal(1, calls)
    assert.are.equal("first", got[1].text)
  end)

  it("treats a nil answer as no items", function()
    local got
    local source = {
      id = "nil",
      items = function(_, _, done)
        done(nil)
      end,
    }
    util.call_source(source, "", {}, function(items)
      got = items
    end)
    assert.are.same({}, got)
  end)

  it("gives up on a source that never answers, after the timeout", function()
    local got
    local source = {
      id = "silent",
      items = function() end,
    }
    util.call_source(source, "", {}, function(items)
      got = items
    end, 20)
    assert.is_nil(got)
    vim.wait(500, function()
      return got ~= nil
    end)
    assert.is_true(got[1].hint)
    assert.truthy(got[1].text:find("silent", 1, true))
  end)
end)

describe("util.collect", function()
  local notify = vim.notify
  before_each(function()
    vim.notify = function() end
  end)
  after_each(function()
    vim.notify = notify
  end)

  local function source(id, behaviour)
    return { id = id, tag = id, items = behaviour }
  end

  it("keeps the sources' order, whatever order they answer in", function()
    local later
    local sources = {
      source("slow", function(_, _, done)
        later = done
      end),
      source("fast", function(_, _, done)
        done({ { text = "f" } })
      end),
    }
    local got
    util.collect(sources, "", {}, function(items)
      got = items
    end)
    assert.is_nil(got)
    later({ { text = "s" } })
    assert.are.same({ "s", "f" }, {
      got[1].text,
      got[2].text,
    })
  end)

  it("still lists the others when one source errors, answers twice or never answers", function()
    local sources = {
      source("good", function(_, _, done)
        done({ { text = "ok" } })
      end),
      source("broken", function()
        error("boom")
      end),
      source("twice", function(_, _, done)
        done({ { text = "1" } })
        done({ { text = "2" } })
      end),
      source("silent", function() end),
    }
    local got, calls = nil, 0
    util.collect(sources, "", {}, function(items)
      calls = calls + 1
      got = items
    end, 20)
    vim.wait(500, function()
      return got ~= nil
    end)
    assert.are.equal(1, calls)
    local texts = vim.tbl_map(function(item)
      return item.text
    end, got)
    assert.are.equal("ok", texts[1])
    assert.truthy(texts[2]:find("broken", 1, true))
    assert.are.equal("1", texts[3])
    assert.truthy(texts[4]:find("silent", 1, true))
    assert.are.equal(4, #got)
  end)

  it("answers at once with no sources", function()
    local got
    util.collect({}, "", {}, function(items)
      got = items
    end)
    assert.are.same({}, got)
  end)
end)

describe("util.stream", function()
  local notified
  local notify = vim.notify
  before_each(function()
    notified = {}
    vim.notify = function(msg)
      table.insert(notified, msg)
    end
  end)
  after_each(function()
    vim.notify = notify
  end)

  local function source(id, behaviour)
    return { id = id, tag = id, items = behaviour }
  end

  it("hands each source's items over as it answers, with its place in the list", function()
    local later
    local sources = {
      source("slow", function(_, _, done)
        later = done
      end),
      source("fast", function(_, _, done)
        done({ { text = "f" } })
      end),
    }
    local got = {}
    util.stream(sources, "", {}, function(rank, items)
      table.insert(got, { rank, items[1].text, items[1].source })
    end)
    assert.are.same({ { 2, "f", "fast" } }, got)
    later({ { text = "s" } })
    assert.are.same({ { 2, "f", "fast" }, { 1, "s", "slow" } }, got)
  end)

  it("hands over an answer given during the call only once the call has returned", function()
    local returned = false
    local sources = {
      source("sync", function(_, _, done)
        done({ { text = "a" } })
        returned = true
      end),
    }
    local seen_returned
    util.stream(sources, "", {}, function()
      seen_returned = returned
    end)
    assert.is_true(seen_returned)
  end)

  it("does not report an error raised while handling the items as the source's", function()
    local sources = {
      source("good", function(_, _, done)
        done({ { text = "a" } })
      end),
    }
    local ok = pcall(util.stream, sources, "", {}, function()
      error("in the picker")
    end)
    assert.is_false(ok)
    assert.are.same({}, notified)
  end)

  it("gives an error or a timeout its hint row, as its own answer", function()
    local sources = {
      source("broken", function()
        error("boom")
      end),
      source("silent", function() end),
    }
    local got = {}
    util.stream(sources, "", {}, function(rank, items)
      got[rank] = items[1]
    end, 20)
    vim.wait(500, function()
      return got[2] ~= nil
    end)
    assert.is_true(got[1].hint)
    assert.truthy(got[1].text:find("broken failed: boom", 1, true))
    assert.is_true(got[2].hint)
    assert.truthy(got[2].text:find("silent", 1, true))
  end)

  it("hands an answer from a fast event over on the main loop", function()
    local sources = {
      -- A libuv timer's callback runs in a fast event, as one of vim.system's does.
      source("job", function(_, _, done)
        local timer = vim.uv.new_timer()
        timer:start(1, 0, function()
          timer:close()
          done({ { text = "j" } })
        end)
      end),
    }
    local fast
    util.stream(sources, "", {}, function()
      fast = vim.in_fast_event()
    end)
    vim.wait(5000, function()
      return fast ~= nil
    end)
    assert.is_false(fast)
  end)
end)

describe("util.act", function()
  -- The home directory comes from HOME, and on Windows from USERPROFILE.
  local home_before, profile_before = vim.env.HOME, vim.env.USERPROFILE
  local home
  before_each(function()
    home = vim.fn.tempname()
    vim.fn.mkdir(home, "p")
    vim.env.HOME = home
    vim.env.USERPROFILE = home
    vim.fn.writefile({ "one", "two", "three" }, home .. "/notes.txt")
  end)
  after_each(function()
    vim.env.HOME = home_before
    vim.env.USERPROFILE = profile_before
    vim.fn.delete(home, "rf")
  end)

  -- A file whose name holds `$NAME` is opened as it is named, even when NAME is set.
  it("opens a file whose name holds an environment variable as it is named", function()
    vim.env.CONTROLK_ACT_PROBE = "elsewhere"
    local path = home .. "/$CONTROLK_ACT_PROBE.txt"
    vim.fn.writefile({ "x" }, path)
    util.act({ path = path })
    local name = vim.api.nvim_buf_get_name(0)
    vim.env.CONTROLK_ACT_PROBE = nil
    assert.are.equal("$CONTROLK_ACT_PROBE.txt", vim.fs.basename(name))
  end)

  -- getmarklist() gives a global mark's file as "~/...", for any file under the home directory.
  it("opens a path written from the home directory", function()
    util.act({ path = "~/notes.txt", lnum = 2, col = 1 })
    -- Real paths: on macOS the temporary directory /var/... is a link to /private/var/...
    assert.are.equal(
      vim.uv.fs_realpath(home .. "/notes.txt"),
      vim.uv.fs_realpath(vim.api.nvim_buf_get_name(0))
    )
    assert.are.equal(3, vim.api.nvim_buf_line_count(0))
    assert.are.equal(2, vim.api.nvim_win_get_cursor(0)[1])
  end)
end)

describe("util.terminal_log", function()
  -- Headless Neovim on Windows segfaults at random when a terminal job ends.
  if vim.fn.has("win32") == 1 then
    return
  end

  it("runs the command in a split, the cursor staying put, and reports how it ended", function()
    local origin = vim.api.nvim_get_current_win()
    local code
    util.terminal_log({ "sh", "-c", "echo configured; exit 3" }, vim.fn.getcwd(), function(c)
      code = c
    end)
    assert.are.equal(origin, vim.api.nvim_get_current_win())
    local wins = vim.api.nvim_tabpage_list_wins(0)
    assert.are.equal(2, #wins)
    local log = wins[1] == origin and wins[2] or wins[1]
    assert.is_true(vim.wait(5000, function()
      return code ~= nil
    end, 10))
    assert.are.equal(3, code)
    local text =
      table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(log), 0, -1, false), "\n")
    assert.is_truthy(text:find("configured", 1, true), text)
    vim.api.nvim_win_close(log, true)
  end)
end)
