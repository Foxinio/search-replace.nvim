vim.o.columns = 160
local selection = require("search_replace.selection")

-- remap: pure bookkeeping over match lists.
local function m(file, lnum, start, line)
  return { filename = file, lnum = lnum, start_byte = start, id = table.concat({ file, lnum, start, line }, "|") }
end
local before = { m("a", 1, 0, "foo foo foo"), m("a", 1, 4, "foo foo foo"), m("a", 1, 8, "foo foo foo"), m("a", 2, 0, "foo"), m("b", 1, 0, "foo") }
local after = { m("a", 1, 0, "foo bar foo"), m("a", 1, 8, "foo bar foo"), m("a", 2, 0, "foo"), m("b", 1, 0, "foo") }
local changes = { a = { lines = { [1] = true }, line_structure_changed = false } }
local function set(...)
  local out = {}
  for _, match in ipairs({ ... }) do out[match.id] = true end
  return out
end
-- Untouched lines keep their ids; the edited line maps the remaining occurrences in order.
local result = selection.remap(set(before[1], before[3], before[4], before[5]), before, after, { before[2] }, false, changes)
assert(vim.deep_equal(result, set(after[1], after[2], after[3], after[4])), vim.inspect(result))
-- Replaced occurrences are not selected afterwards.
result = selection.remap(set(before[2], before[4]), before, after, { before[2] }, false, changes)
assert(vim.deep_equal(result, set(after[3])), vim.inspect(result))
-- With g every occurrence on the line is gone.
local global_after = { m("a", 1, 0, "bar bar bar"), after[3], after[4] }
result = selection.remap(set(before[1], before[3], before[4]), before, { after[3], after[4] }, { before[2] }, true, changes)
assert(vim.deep_equal(result, set(after[3])), vim.inspect(result))
assert(global_after)
-- If the edit changed how many matches the line has, its selections are dropped.
local more = { m("a", 1, 0, "foo foofoo foo"), m("a", 1, 4, "foo foofoo foo"), m("a", 1, 7, "foo foofoo foo"), m("a", 1, 11, "foo foofoo foo"), after[3], after[4] }
result = selection.remap(set(before[1], before[4]), before, more, { before[2] }, false, changes)
assert(vim.deep_equal(result, set(after[3])), vim.inspect(result))
-- Files whose lines were split lose their selections.
result = selection.remap(set(before[4], before[5]), before, after, { before[2] }, false,
  { a = { lines = { [1] = true }, line_structure_changed = true } })
assert(vim.deep_equal(result, set(before[5])), vim.inspect(result))

-- In the picker.
local telescope_state = require("telescope.state")
local actions = require("telescope.actions")
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ "foo foo foo", "foo two" }, root .. "/a.txt")
vim.fn.writefile({ "foo three", "foo four" }, root .. "/b.txt")
local original_notify = vim.notify
vim.notify = function() end
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = root })
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function wait_for(check, message) assert(vim.wait(3000, check, 10), message) end
local function preview()
  local bufnr = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
end
local function searching()
  return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1]:find("Searching", 1, true) ~= nil
end
local function key(mode, lhs)
  return vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg(lhs, mode, false, true) end).callback
end
-- Rows by "file:lnum:col", and the selected ones as shown in the list.
local function find(label)
  local index = 0
  for entry in picker.manager:iter() do
    index = index + 1
    local value = entry.value
    if ("%s:%d:%d"):format(vim.fn.fnamemodify(value.filename, ":t"), value.lnum, value.start_byte + 1) == label then
      return picker:get_row(index), entry
    end
  end
end
local function selected()
  local out = {}
  for entry in picker.manager:iter() do
    if picker:is_multi_selected(entry) then
      local value = entry.value
      out[#out + 1] = ("%s:%d:%d"):format(vim.fn.fnamemodify(value.filename, ":t"), value.lnum, value.start_byte + 1)
    end
  end
  table.sort(out)
  return out
end
local function select(label)
  picker:set_selection((find(label)))
  actions.toggle_selection(prompt_bufnr)
end
local function replace_at(label)
  picker:set_selection((find(label)))
  key("i", "<CR>")()
end
local function ready(count)
  wait_for(function()
    return picker.manager:num_results() == count and not searching() and preview():find("\n%+%d") ~= nil
  end, count .. " results")
end

wait_for(function() return type(picker.manager) == "table" end, "picker")
picker:set_prompt("/foo/bar")
ready(6)
select("a.txt:1:1")
select("a.txt:1:9")
select("b.txt:2:1")
assert(vim.deep_equal(selected(), { "a.txt:1:1", "a.txt:1:9", "b.txt:2:1" }), vim.inspect(selected()))

-- Replacing another occurrence keeps the selection, shifting it on the same line.
replace_at("a.txt:1:5")
ready(5)
wait_for(function() return #selected() == 3 end, "selection restored: " .. vim.inspect(selected()))
assert(vim.deep_equal(selected(), { "a.txt:1:1", "a.txt:1:9", "b.txt:2:1" }), vim.inspect(selected()))
assert(#picker:get_multi_selection() == 3)
replace_at("b.txt:1:1")
ready(4)
wait_for(function() return #selected() == 3 end, "selection after editing another file")
assert(vim.deep_equal(selected(), { "a.txt:1:1", "a.txt:1:9", "b.txt:2:1" }), vim.inspect(selected()))

-- A stale replacement triggers a full search; untouched selections survive it.
local b = vim.fn.bufadd(root .. "/a.txt")
vim.fn.bufload(b)
vim.api.nvim_buf_set_lines(b, 1, 2, false, { "changed foo two" })
replace_at("a.txt:2:1")
wait_for(function() return not searching() and picker.manager:num_results() == 4 and #selected() == 3 end, "selection after a full search: " .. vim.inspect(selected()))
assert(vim.deep_equal(selected(), { "a.txt:1:1", "a.txt:1:9", "b.txt:2:1" }), vim.inspect(selected()))

-- Replacing the selection leaves nothing selected.
key("i", "<C-Y>")()
ready(1)
wait_for(function() return picker.manager:num_results() == 1 end, "selected replaced")
vim.wait(50)
assert(#selected() == 0 and #picker:get_multi_selection() == 0)

-- A new pattern clears selections.
select("a.txt:2:9")
assert(#selected() == 1)
picker:set_prompt("/bar/baz")
wait_for(function() return picker.manager:num_results() == 5 and preview():find("\n%+%d") ~= nil end, "new pattern")
vim.wait(50)
assert(#selected() == 0 and #picker:get_multi_selection() == 0, vim.inspect(selected()))

actions.close(prompt_bufnr)
vim.notify = original_notify
print("selection tests passed")
vim.cmd("qa!")
