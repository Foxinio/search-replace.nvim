-- Selected occurrences, kept by match id so they survive result refreshes.
local M = {}

local function line_key(match)
  return match.filename .. "\0" .. match.lnum
end

-- Carry `selected` (a set of match ids) over an edit. `old` and `new` are the
-- match lists before and after it, `replaced` the matches that were edited
-- and `changes` the transaction's per-file changes. Selections on untouched
-- lines keep their ids. On an edited line the occurrences that were not
-- replaced are matched in order with the line's new occurrences; when the
-- counts differ (the edit created or removed matches) that line's selections
-- are dropped. Files whose line structure changed lose their selections.
function M.remap(selected, old, new, replaced, global, changes)
  changes = changes or {}
  local function edited(match)
    local change = changes[match.filename]
    return change and change.lines[match.lnum]
  end
  local function restructured(match)
    local change = changes[match.filename]
    return change and change.line_structure_changed
  end

  local replaced_ids, replaced_lines = {}, {}
  for _, match in ipairs(replaced) do
    replaced_ids[match.id] = true
    replaced_lines[line_key(match)] = true
  end

  local result, old_lines, new_lines = {}, {}, {}
  for _, match in ipairs(old) do
    if selected[match.id] and not restructured(match) then
      if not edited(match) then
        result[match.id] = true
      end
    end
    if edited(match) and not restructured(match) then
      local key = line_key(match)
      old_lines[key] = old_lines[key] or {}
      table.insert(old_lines[key], match)
    end
  end
  for _, match in ipairs(new) do
    if edited(match) and not restructured(match) then
      local key = line_key(match)
      new_lines[key] = new_lines[key] or {}
      table.insert(new_lines[key], match)
    end
  end

  for key, olds in pairs(old_lines) do
    local remaining = {}
    for _, match in ipairs(olds) do
      local gone = replaced_ids[match.id] or (global and replaced_lines[key])
      if not gone then remaining[#remaining + 1] = match end
    end
    local news = new_lines[key] or {}
    if #remaining == #news then
      for index, match in ipairs(remaining) do
        if selected[match.id] then result[news[index].id] = true end
      end
    end
  end
  return result
end

-- Ids of the entries a Telescope picker has selected.
function M.snapshot(picker)
  local ids = {}
  for _, entry in ipairs(picker:get_multi_selection()) do
    if entry.value and entry.value.id then ids[entry.value.id] = true end
  end
  return ids
end

-- Select the picker's entries whose ids are in `selected`.
function M.restore(picker, selected)
  if next(selected) == nil then return end
  local index = 0
  for entry in picker.manager:iter() do
    index = index + 1
    if entry.value and selected[entry.value.id] and not picker:is_multi_selected(entry) then
      picker:add_selection(picker:get_row(index))
    end
  end
end

return M
