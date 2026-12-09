-- The saved value of a source that sets a value (`get` and `set`, see :h controlk-get-set).
-- When such a source becomes active, its `get()` is read once and kept: the saved value. With
-- `enable_preview`, the selected row's value is `set` as the selection moves, and the saved value
-- is `set` back when no row is selected, when the source is left, or when the locator closes
-- without Enter. Enter keeps what is set. Pure Lua: the picker feeds it the selection and never
-- has to know what a value is, so this does not touch Telescope.

local M = {}

--- A row's value: `item.value`, or its text when it has none.
---@param item table
---@return any
function M.value_of(item)
  if item.value ~= nil then
    return item.value
  end
  return item.text
end

--- Whether a row's value is the saved one: equal, or, both being tables, every field the row's
--- value has is equal in the saved value. A row can name part of a setting (`{ name = "x" }`)
--- while the saved value holds more of it (`{ name = "x", background = "dark" }`).
---@param value any
---@param saved any
---@return boolean
function M.matches(value, saved)
  if vim.deep_equal(value, saved) then
    return true
  end
  if type(value) ~= "table" or type(saved) ~= "table" then
    return false
  end
  for key, field in pairs(value) do
    if not vim.deep_equal(field, saved[key]) then
      return false
    end
  end
  return true
end

--- Label the rows whose value is the saved one "current", unless a row has a detail of its own.
--- The labelled row is a copy put in its place in `items`: a source that keeps its rows between
--- calls must not find last time's label on them.
---@param items table[]
---@param saved any
function M.mark_current(items, saved)
  for i, item in ipairs(items) do
    if item.detail == nil and M.matches(M.value_of(item), saved) then
      items[i] = vim.tbl_extend("force", {}, item, { detail = "current" })
    end
  end
end

--- Call `source.set(value)`. An error is notified, not raised.
---@param source table
---@param value any
---@param ctx table|nil the locator's ctx, passed on to `set`
---@return boolean ok
local function call_set(source, value, ctx)
  local ok, err = pcall(source.set, value, ctx)
  if not ok then
    vim.notify(
      ("controlk: %s set failed: %s"):format(source.id or "?", tostring(err)),
      vim.log.levels.ERROR
    )
  end
  return ok
end

--- Enter on a row of a source with `set`: put the row's value in place.
---@param source table
---@param item table
---@param ctx table|nil
---@return boolean ok whether `set` worked
function M.apply(source, item, ctx)
  return call_set(source, M.value_of(item), ctx)
end

--- Enter acted on `item`: tell its source, if it has `on_select`. An error is notified.
---@param source table|nil
---@param item table
function M.selected(source, item)
  if not (source and source.on_select) then
    return
  end
  local ok, err = pcall(source.on_select, M.value_of(item), item)
  if not ok then
    vim.notify(
      ("controlk: %s on_select failed: %s"):format(source.id or "?", tostring(err)),
      vim.log.levels.ERROR
    )
  end
end

---@class controlk.Live
---@field source table|nil the active source, when it has `get` and `set`
---@field ok boolean whether `get` answered for this activation
---@field value any the saved value
---@field shown any the value last set by a preview; meaningful while `dirty`
---@field dirty boolean whether a preview set something the saved value has to undo
---@field ctx table|nil the locator's ctx, given to `get` and `set`
local Live = {}
Live.__index = Live

---@return controlk.Live
function M.new()
  return setmetatable({ ok = false, dirty = false }, Live)
end

--- The active source changed (nil: none, or one without `get` and `set`). What the previous one
--- previewed is restored first, then the new one's `get()` is read: since leaving restores, it
--- reads the real setting.
--- Returns whether the same source was active last time and its saved value is not the one read
--- then: the rows built since carry a "current" label that is out of date.
---@param source table|nil
---@param ctx table|nil the locator's ctx, given to `get` and `set`
---@return boolean stale
function Live:activate(source, ctx)
  local was_source, was_ok, was_value = self.source, self.ok, self.value
  self:restore()
  self.source, self.ok, self.value, self.ctx = nil, false, nil, ctx
  if not (source and source.get and source.set) then
    return false
  end
  self.source = source
  local ok, value = pcall(source.get, ctx)
  if ok then
    self.ok, self.value = true, value
  else
    vim.notify(
      ("controlk: %s get failed: %s"):format(source.id or "?", tostring(value)),
      vim.log.levels.ERROR
    )
  end
  return source == was_source and (self.ok ~= was_ok or not vim.deep_equal(self.value, was_value))
end

--- Whether there is a saved value, and the value. With `source`, only when that source is the
--- active one: a finder of the previous prefix can still answer after a switch.
---@param source table|nil
---@return boolean ok
---@return any value
function Live:saved(source)
  if source ~= nil and source ~= self.source then
    return false, nil
  end
  return self.ok, self.value
end

---@return boolean
function Live:previewing()
  return self.source ~= nil and self.ok and self.source.enable_preview == true
end

--- The selection moved to `item` (nil: no row is selected). Its value is set, unless it is the
--- value already shown (a redraw, or a row rebuilt on a keystroke). With no row, the saved value
--- comes back.
---@param item table|nil
function Live:select(item)
  if not self:previewing() then
    return
  end
  -- A hint (a source's error, "type at least…") or a row of another source has no value of
  -- this source to show: as if nothing were selected.
  if item == nil or item.hint or item.source ~= self.source.id then
    return self:restore()
  end
  local value = M.value_of(item)
  if self.dirty and vim.deep_equal(value, self.shown) then
    return
  end
  -- The value set by a failed `set` is unknown: the saved value is still the one to go back to.
  self.dirty, self.shown = true, value
  call_set(self.source, value, self.ctx)
end

--- Put the saved value back, if a preview set something. Calling it again does nothing.
function Live:restore()
  if not self.dirty then
    return
  end
  self.dirty, self.shown = false, nil
  call_set(self.source, self.value, self.ctx)
end

--- Keep what is set: Enter is final, so nothing is restored after it.
function Live:commit()
  self.dirty, self.shown = false, nil
end

return M
