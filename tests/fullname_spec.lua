local fullname = require("controlk.fullname")

local cwd = vim.fn.getcwd()

-- The path fullname appends is relative in the platform's own form: "\\" on Windows.
local function slashed(s)
  return (s:gsub("\\", "/"))
end

describe("fullname.text", function()
  it("is the text, then the detail after two spaces", function()
    assert.are.equal("main  run", fullname.text({ text = "main", detail = "run" }))
    assert.are.equal("main", fullname.text({ text = "main", detail = "" }))
    assert.are.equal("main", fullname.text({ text = "main" }))
  end)

  it("adds the relative path, line and column of a row whose text and detail lack it", function()
    local item = { text = "Widget::repaint()", path = cwd .. "/src/widget.cpp", lnum = 7, col = 6 }
    assert.are.equal("Widget::repaint()  src/widget.cpp:7:6", slashed(fullname.text(item)))
    item = { text = "widget.cpp", path = cwd .. "/src/widget.cpp" }
    assert.are.equal("widget.cpp  src/widget.cpp", slashed(fullname.text(item)))
    item = { text = "x", path = cwd .. "/a.lua", lnum = 3 }
    assert.are.equal("x  a.lua:3", fullname.text(item))
  end)

  it("does not repeat a path the text or the detail already holds", function()
    local path = cwd .. "/src/widget.cpp"
    assert.are.equal("src/widget.cpp", fullname.text({ text = "src/widget.cpp", path = path }))
    local location = {
      text = "w.repaint();",
      detail = "src/widget.cpp:7:6",
      path = path,
      lnum = 7,
      col = 6,
    }
    assert.are.equal("w.repaint();  src/widget.cpp:7:6", fullname.text(location))
  end)

  -- On Windows the row may hold "/" where the relative path has "\\", or the other way round.
  it("finds a path the row already holds whatever its separators", function()
    local path = cwd .. "/src/widget.cpp"
    local item = { text = "src\\widget.cpp", path = path }
    assert.are.equal("src\\widget.cpp", fullname.text(item))
    item = { text = "x", detail = "src\\widget.cpp:3", path = path, lnum = 3 }
    assert.are.equal("x  src\\widget.cpp:3", fullname.text(item))
  end)

  it("ignores an empty path", function()
    assert.are.equal("Marks", fullname.text({ text = "Marks", path = "" }))
  end)

  it("turns control characters into spaces", function()
    assert.are.equal("one two  a b", fullname.text({ text = "one\ntwo", detail = "a\tb" }))
  end)

  it("takes a row with no text", function()
    assert.are.equal("", fullname.text({}))
    assert.are.equal("42", fullname.text({ text = 42 }))
  end)
end)

describe("fullname.cut", function()
  it("keeps a name that fits", function()
    assert.are.equal("abc", fullname.cut("abc", 3))
  end)

  it("cuts from the left, keeping the end, with … first", function()
    local cut = fullname.cut("abcdefghij", 5)
    assert.are.equal("…ghij", cut)
    assert.are.equal(5, vim.fn.strdisplaywidth(cut))
  end)

  it("counts display width, not bytes", function()
    local cut = fullname.cut("日本語のファイル名", 7)
    assert.is_true(vim.fn.strdisplaywidth(cut) <= 7)
    assert.are.equal("…", cut:sub(1, #"…"))
    assert.are.equal("名", cut:sub(-#"名"))
  end)

  it("gives nothing for no room", function()
    assert.are.equal("", fullname.cut("abc", 0))
  end)
end)

describe("fullname.build", function()
  it("is the text cut to the width", function()
    local item = { text = "Widget::repaint()", path = cwd .. "/src/widget.cpp", lnum = 7, col = 6 }
    assert.are.equal("…widget.cpp:7:6", fullname.build(item, 15))
  end)
end)

describe("fullname.float_box", function()
  local item = { text = "a long name", detail = "with detail" }

  it("starts at the list's right edge, on the selected row, as wide as the text", function()
    assert.are.same(
      { row = 30, col = 60, width = 24, text = "a long name  with detail" },
      fullname.float_box(200, 30, 60, item)
    )
  end)

  it("cuts a name wider than the room from the left", function()
    local box = fullname.float_box(85, 30, 60, item)
    assert.are.same({ row = 30, col = 60, width = 24 }, {
      row = box.row,
      col = box.col,
      width = box.width,
    })
    box = fullname.float_box(80, 30, 60, { text = string.rep("x", 30) .. "end" })
    assert.are.equal(20, box.width)
    assert.are.equal("…" .. string.rep("x", 16) .. "end", box.text)
  end)

  it("needs at least 20 free columns", function()
    assert.is_nil(fullname.float_box(79, 30, 60, item))
    assert.is_not_nil(fullname.float_box(80, 30, 60, item))
  end)

  it("shows nothing for a row off screen or with no name", function()
    assert.is_nil(fullname.float_box(200, nil, 60, item))
    assert.is_nil(fullname.float_box(200, 30, 60, {}))
  end)
end)

describe("fullname.float", function()
  it("opens one window, moves it, and closes it", function()
    local float = fullname.float()
    local before = #vim.api.nvim_list_wins()
    float:show({ row = 2, col = 5, width = 4, text = "name" }, 70)
    local win = float.win
    assert.is_true(vim.api.nvim_win_is_valid(win))
    local config = vim.api.nvim_win_get_config(win)
    assert.are.equal(false, config.focusable)
    assert.are.equal(70, config.zindex)
    assert.is_true(vim.w[win].controlk_fullname)
    assert.are.same({ "name" }, vim.api.nvim_buf_get_lines(float.buf, 0, -1, false))
    assert.are_not.equal(win, vim.api.nvim_get_current_win())

    float:show({ row = 3, col = 5, width = 2, text = "ab" }, 70)
    assert.are.equal(win, float.win)
    assert.are.same({ 3, 5 }, vim.api.nvim_win_get_position(win))
    assert.are.equal(2, vim.api.nvim_win_get_width(win))
    assert.are.same({ "ab" }, vim.api.nvim_buf_get_lines(float.buf, 0, -1, false))

    float:close()
    assert.is_false(vim.api.nvim_win_is_valid(win))
    assert.are.equal(before, #vim.api.nvim_list_wins())
    float:close() -- twice is harmless
  end)
end)

describe("fullname.title", function()
  it(
    "is the file's full name from the working directory, without the row's text or line",
    function()
      local item = {
        text = "Widget::repaint()",
        detail = "src/widget.cpp:7:6",
        path = cwd .. "/src/widget.cpp",
        lnum = 7,
        col = 6,
      }
      assert.are.equal("src/widget.cpp", slashed(fullname.title(item, 80)))
    end
  )

  it("is nil for a row with no file", function()
    assert.is_nil(fullname.title({ text = "echo hi" }, 80))
    assert.is_nil(fullname.title({ text = "Marks", path = "" }, 80))
  end)

  it("cuts a long name from the left, keeping the file's name", function()
    local item = { text = "x", path = cwd .. "/a/very/deep/folder/widget.cpp" }
    assert.are.equal("…der/widget.cpp", slashed(fullname.title(item, 15)))
  end)
end)
