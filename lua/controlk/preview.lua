-- The bookkeeping behind an item's `preview` field: which row is previewed, and the undo that
-- puts things back. Pure Lua; the picker feeds it the selection and never has to know how a
-- preview works, so this does not touch Telescope.
--
-- At most one undo is pending. A new selection calls it before the next preview starts, so every
-- preview begins from the state the user had before the locator opened.

local M = {}

---@class controlk.Preview
---@field item table|nil the selected item, whether or not it has a preview
---@field undo fun()|nil what the current item's preview returned
local Preview = {}
Preview.__index = Preview

---@return controlk.Preview
function M.new()
  return setmetatable({}, Preview)
end

--- The selection moved to `item` (nil: no row is selected). The previous preview is undone, then
--- `item.preview(item)` runs, if it has one. Selecting the item that is already selected, as a
--- redraw does, changes nothing. An error in the preview is notified, and nothing stays pending.
---@param item table|nil
function Preview:select(item)
  if item == self.item then
    return
  end
  self:clear()
  self.item = item
  if item and type(item.preview) == "function" then
    local ok, result = pcall(item.preview, item)
    if not ok then
      vim.notify("controlk: preview failed: " .. tostring(result), vim.log.levels.ERROR)
    elseif type(result) == "function" then
      self.undo = result
    end
  end
end

--- Undo the pending preview, if any, and forget the item. Calling it again does nothing.
--- An error in the undo is notified; the undo is not kept to be called again.
function Preview:clear()
  local undo = self.undo
  self.undo = nil
  self.item = nil
  if undo then
    local ok, err = pcall(undo)
    if not ok then
      vim.notify("controlk: undo of preview failed: " .. tostring(err), vim.log.levels.ERROR)
    end
  end
end

--- Keep what the preview did: forget the undo, and the item, without calling it.
--- For a final selection (Enter on a row that acts).
function Preview:commit()
  self.undo = nil
  self.item = nil
end

return M
