vim.o.columns = 160
local picker_module = require("search_replace.picker")
local telescope_state = require("telescope.state")
local actions = require("telescope.actions")

-- Excerpts around a match: cut at character boundaries, match range kept.
local excerpt = picker_module.excerpt
local text, s, e = excerpt("short foo line", 6, 9, 40)
assert(text == "short foo line" and text:sub(s + 1, e) == "foo")
local long = string.rep("a", 100) .. "needle" .. string.rep("b", 100)
text, s, e = excerpt(long, 100, 106, 10)
assert(text == "…" .. string.rep("a", 10) .. "needle" .. string.rep("b", 10) .. "…", text)
assert(text:sub(s + 1, e) == "needle")
local utf = string.rep("ż", 20) .. "x" .. string.rep("ł", 20)
local x = utf:find("x", 1, true) - 1
text, s, e = excerpt(utf, x, x + 1, 3)
assert(vim.str_utfindex(text, "utf-32") and text:sub(s + 1, e) == "x", text)
assert(text == "…żżżxłłł…", text)

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local function write_files()
  vim.fn.writefile({ "foo one", "foo two" }, root .. "/a.txt")
  vim.fn.writefile({ "foo three" }, root .. "/b.txt")
  for _, name in ipairs({ "a.txt", "b.txt" }) do
    local bufnr = vim.fn.bufnr(root .. "/" .. name)
    if bufnr > 0 then vim.api.nvim_buf_delete(bufnr, { force = true }) end
  end
end
write_files()

local notifications = {}
local original_notify = vim.notify
vim.notify = function(message, level) notifications[#notifications + 1] = { message = message, level = level } end
local questions, answer = {}, true
picker_module.confirm = function(question)
  questions[#questions + 1] = question
  return answer
end

require("search_replace").setup({ search = { debounce = 0 } })

local picker, prompt_bufnr
local function wait_for(check, message) assert(vim.wait(3000, check, 10), message) end
local function open()
  assert(require("search_replace").open({ cwd = root }) == true)
  prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
  picker = telescope_state.get_status(prompt_bufnr).picker
  wait_for(function() return type(picker.manager) == "table" end, "picker")
end
local function title()
  return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1]
end
local function key(mode, lhs)
  return vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg(lhs, mode, false, true) end)
end
local function preview()
  local bufnr = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
end
-- Wait until the replacement prompt is parsed and its results are final.
local function wait_replace(count)
  wait_for(function()
    return picker.manager:num_results() == count and not title():find("Searching", 1, true)
      and preview():find("\n%+%d") ~= nil
  end, "replace mode with " .. count .. " results")
end
local function disk(name) return vim.fn.readfile(root .. "/" .. name) end
local function buffer(name)
  local bufnr = vim.fn.bufnr(root .. "/" .. name)
  return bufnr > 0 and vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) or disk(name)
end

open()
-- Default keys: <C-y> replaces, <C-r> is left to Telescope and register insertion.
for _, mode in ipairs({ "i", "n" }) do
  for _, lhs in ipairs({ "<CR>", "<Tab>", "<C-Y>" }) do
    assert(key(mode, lhs).callback, mode .. " " .. lhs .. " not mapped")
  end
end
assert(vim.tbl_isempty(key("i", "<C-R>")), "<C-R> must stay unmapped")
assert(key("i", "<C-R><C-W>").callback, "Telescope's <C-r><C-w> lost")

-- Status title.
assert(title():find("Results", 1, true), title())
picker:set_prompt("/foo")
wait_for(function() return title():find("3 matches in 2 files", 1, true) end, "status")
-- Results rows highlight the match.
local entry = picker.manager:get_entry(1)
local display, highlights = entry.display(entry)
assert(display:find("foo", 1, true) and highlights[1][2] == "TelescopeMatching")
assert(display:sub(highlights[1][1][1] + 1, highlights[1][1][2]) == "foo", display)

-- Normal-mode <Tab> toggles without moving.
local row = picker:get_selection_row()
key("n", "<Tab>").callback()
assert(#picker:get_multi_selection() == 1 and picker:get_selection_row() == row)
key("n", "<Tab>").callback()
assert(#picker:get_multi_selection() == 0)

-- Replace-all across several files asks first; declining changes nothing.
picker:set_prompt("/foo/bar")
wait_replace(3)
answer = false
key("i", "<C-Y>").callback()
assert(#questions == 1 and questions[1] == "Replace 3 occurrences in 2 files?", vim.inspect({ questions, notifications }))
assert(buffer("a.txt")[1] == "foo one" and buffer("b.txt")[1] == "foo three")
answer = true
notifications = {}
key("n", "<C-Y>").callback()
assert(#questions == 2)
assert(buffer("a.txt")[1] == "bar one" and buffer("a.txt")[2] == "bar two" and buffer("b.txt")[1] == "bar three")
assert(notifications[#notifications].message == "Replaced 3 occurrences in 2 files (2 files written)", vim.inspect(notifications))
assert(notifications[#notifications].level == vim.log.levels.INFO)
actions.close(prompt_bufnr)

-- No question for a selection, or for a few occurrences in one file.
write_files()
open()
picker:set_prompt("/foo/bar")
wait_replace(3)
actions.toggle_selection(prompt_bufnr)
key("i", "<C-Y>").callback()
assert(#questions == 2, "selection asked for confirmation")
assert(notifications[#notifications].message == "Replaced 1 occurrence in 1 file (1 file written)")
picker:set_prompt("/two/2/g")
wait_replace(1)
key("i", "<C-Y>").callback()
assert(#questions == 2, "single small replace asked for confirmation")
assert(notifications[#notifications].message == "Replaced 1 occurrence in 1 file (1 file written)", notifications[#notifications].message)
actions.close(prompt_bufnr)

-- In search mode <CR> jumps to the occurrence.
write_files()
open()
picker:set_prompt("/three")
wait_for(function() return picker.manager:num_results() == 1 and picker:get_selection() end, "search results")
key("i", "<CR>").callback()
wait_for(function() return vim.api.nvim_buf_get_name(0) == root .. "/b.txt" end, "did not open the file")

-- Paths rg could not read are reported once and noted in the status.
vim.fn.mkdir(root .. "/links", "p")
vim.uv.fs_symlink(root .. "/does-not-exist", root .. "/links/broken")
notifications = {}
assert(require("search_replace").open({ cwd = root, search = { args = { "-L" } } }) == true)
prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
picker = telescope_state.get_status(prompt_bufnr).picker
wait_for(function() return type(picker.manager) == "table" end, "picker")
picker:set_prompt("/three")
wait_for(function() return title():find("1 match in 1 file — 1 path skipped", 1, true) end, "skipped path status")
local warnings = vim.tbl_filter(function(n) return n.level == vim.log.levels.WARN end, notifications)
assert(#warnings == 1 and warnings[1].message:find("links/broken", 1, true), vim.inspect(notifications))
picker:set_prompt("/foo")
wait_for(function() return title():find("path skipped", 1, true) and not title():find("Searching", 1, true) end, "second search")
assert(#vim.tbl_filter(function(n) return n.level == vim.log.levels.WARN end, notifications) == 1, "warned twice")
actions.close(prompt_bufnr)

-- Problems are reported, not raised.
notifications = {}
assert(require("search_replace").open({ cwd = root .. "/missing" }) == false)
assert(notifications[1].message:find("not a directory", 1, true) and notifications[1].level == vim.log.levels.ERROR)

vim.notify = original_notify
print("usability tests passed")
vim.cmd("qa!")
