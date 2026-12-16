-- The full name of the selected row. The preview's title shows its file's name; without a
-- preview, a small floating window next to the list shows the whole row, which is clipped there
-- without a mark when longer than the list. Telescope-free: picker.lua says where, this says what.

local M = {}

-- With fewer free columns to the right of the list, the float would show too little to help.
M.MIN_ROOM = 20

local ELLIPSIS = "…"

-- To compare paths: on Windows one side may use "\\" and the other "/".
local function slashed(s)
  return (s:gsub("\\", "/"))
end

--- The row's text, then its detail after two spaces, as the list shows them without the tag.
--- A row with a path that neither of them holds gets `path:lnum:col` too, the path relative to
--- the working directory. Control characters become spaces: a newline throws inside a border,
--- and a tab misaligns it.
---@param item table
---@return string
function M.text(item)
  local text = tostring(item.text or "")
  local detail = item.detail ~= nil and tostring(item.detail) or ""
  local name = detail ~= "" and (text .. "  " .. detail) or text
  -- An = result shows in the preview: without one, the float holds it too.
  if item.preview then
    name = name .. "  " .. table.concat(item.preview, " ")
  end
  local path = type(item.path) == "string" and item.path or ""
  if path ~= "" then
    local rel = vim.fn.fnamemodify(path, ":~:.")
    local key = slashed(rel)
    if not slashed(text):find(key, 1, true) and not slashed(detail):find(key, 1, true) then
      if item.lnum then
        rel = rel .. ":" .. item.lnum .. (item.col and (":" .. item.col) or "")
      end
      name = (name ~= "" and (name .. "  ") or "") .. rel
    end
  end
  return (name:gsub("%c", " "))
end

--- `s` cut from the left to `width` display columns, keeping its end, with … first.
---@param s string
---@param width integer
---@return string
function M.cut(s, width)
  local total = vim.fn.strdisplaywidth(s)
  if total <= width then
    return s
  end
  local budget = width - vim.fn.strdisplaywidth(ELLIPSIS)
  if budget < 0 then
    return ""
  end
  -- Drop characters from the left until the rest fits.
  local chars = vim.fn.strchars(s)
  local start = 0
  while start < chars and total > budget do
    total = total - vim.fn.strdisplaywidth(vim.fn.strcharpart(s, start, 1))
    start = start + 1
  end
  return ELLIPSIS .. vim.fn.strcharpart(s, start)
end

--- The preview's title: the full name of the row's file from the working directory ("~/..."
--- outside it), cut to `width` display columns, without the row's text or line. Nil for a row
--- with no file.
---@param item table
---@param width integer
---@return string|nil
function M.title(item, width)
  local path = type(item.path) == "string" and item.path or ""
  if path == "" then
    return nil
  end
  local name = vim.fn.fnamemodify(path, ":~:.")
  -- "/" on Windows too, as the file rows list paths.
  if vim.fn.has("win32") == 1 then
    name = slashed(name)
  end
  return M.cut((name:gsub("%c", " ")), width)
end

--- The whole row of `item` for the float, cut to `width` display columns.
---@param item table
---@param width integer
---@return string
function M.build(item, width)
  return M.cut(M.text(item), width)
end

--- Where the float goes: on the selected row's screen line, from the list's right edge, as wide
--- as the name, which is cut to the room left. Nil when the row is not on screen, the row has no
--- name, or fewer than MIN_ROOM columns are free.
---@param columns integer the editor's width
---@param row integer|nil 0-based screen row of the selected row
---@param col integer 0-based screen column of the list's right edge (the first column past it)
---@param item table
---@return { row: integer, col: integer, width: integer, text: string }|nil
function M.float_box(columns, row, col, item)
  local room = columns - col
  if row == nil or room < M.MIN_ROOM then
    return nil
  end
  local text = M.build(item, room)
  local width = vim.fn.strdisplaywidth(text)
  if width == 0 then
    return nil
  end
  return { row = row, col = col, width = width, text = text }
end

--- A one-line floating window that never takes focus. Created on the first `show` and moved after.
---@return table
function M.float()
  local float = { win = nil, buf = nil }

  function float:show(box, zindex)
    if not (self.buf and vim.api.nvim_buf_is_valid(self.buf)) then
      self.buf = vim.api.nvim_create_buf(false, true)
      vim.bo[self.buf].bufhidden = "wipe"
    end
    vim.api.nvim_buf_set_lines(self.buf, 0, -1, false, { box.text })
    local config = {
      relative = "editor",
      row = box.row,
      col = box.col,
      width = box.width,
      height = 1,
      zindex = zindex,
    }
    if self.win and vim.api.nvim_win_is_valid(self.win) then
      vim.api.nvim_win_set_config(self.win, config)
    else
      config.style = "minimal"
      config.focusable = false
      config.noautocmd = true
      self.win = vim.api.nvim_open_win(self.buf, false, config)
      vim.wo[self.win].winhighlight = "Normal:NormalFloat"
      -- Names the window, for anyone looking for it (the harness does).
      vim.w[self.win].controlk_fullname = true
    end
  end

  function float:close()
    if self.win and vim.api.nvim_win_is_valid(self.win) then
      vim.api.nvim_win_close(self.win, true)
    end
    self.win, self.buf = nil, nil
  end

  return float
end

return M
