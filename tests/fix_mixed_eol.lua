-- Files mixing CRLF and LF lines open as unix buffers whose CRLF lines end
-- in a literal CR. Their matches used to be "stale" forever.
vim.o.columns = 160
local engine = require("search_replace.engine")
local transaction = require("search_replace.transaction")

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local mixed = "foo one\r\nfoo two\nfoo three\r\n"
local function path(name) return root .. "/" .. name end
local function write_raw(name, content)
  local file = assert(io.open(path(name), "wb"))
  file:write(content)
  file:close()
end
local function read_raw(name)
  local file = assert(io.open(path(name), "rb"))
  local content = file:read("*a")
  file:close()
  return content
end
-- Matches as the search produces them: trailing CR stripped.
local function matches(name, pattern)
  local out = {}
  local content = read_raw(name)
  local lines = vim.split(content, "\n", { plain = true })
  if content:sub(-1) == "\n" then lines[#lines] = nil end
  for lnum, line in ipairs(lines) do
    line = line:gsub("\r$", "")
    for _, match in ipairs(engine.find_matches(pattern, line)) do
      match.filename, match.lnum, match.original_text = path(name), lnum, line
      out[#out + 1] = match
    end
  end
  return out
end

-- An open buffer: lines keep their CR, edits land before it.
write_raw("open.txt", mixed)
local bufnr = vim.fn.bufadd(path("open.txt"))
vim.fn.bufload(bufnr)
assert(vim.bo[bufnr].fileformat == "unix" and vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "foo one\r")
local result = transaction.run(matches("open.txt", "foo"), "foo", "bar", false, { write = "unopened" })
assert(result.applied == 3 and result.stale == 0, vim.inspect(result))
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), { "bar one\r", "bar two", "bar three\r" }),
  vim.inspect(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)))
-- $ matches before the CR, like the search sees it.
local from_buffer = {}
for lnum, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)) do
  line = line:gsub("\r$", "")
  for _, match in ipairs(engine.find_matches([[e$]], line)) do
    match.filename, match.lnum, match.original_text = path("open.txt"), lnum, line
    from_buffer[#from_buffer + 1] = match
  end
end
result = transaction.run(from_buffer, [[e$]], "E", false, { write = "unopened" })
assert(result.applied == 2 and result.stale == 0, vim.inspect(result))
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), { "bar onE\r", "bar two", "bar threE\r" }))
-- With g as well.
local global_target = { from_buffer[1] }
global_target[1].original_text = "bar onE"
result = transaction.run(global_target, "E", "e", true, { write = "unopened" })
assert(result.stale == 0 and vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "bar one\r")

-- write = false loads the file into a buffer the same way.
write_raw("loaded.txt", mixed)
result = transaction.run(matches("loaded.txt", "foo"), "foo", "baz", false, { write = false })
assert(result.applied == 3 and result.stale == 0, vim.inspect(result))
local loaded = vim.fn.bufnr(path("loaded.txt"))
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(loaded, 0, -1, true), { "baz one\r", "baz two", "baz three\r" }))

-- On disk the exact mix of endings is preserved.
write_raw("disk.txt", mixed)
result = transaction.run(matches("disk.txt", "foo"), "foo", "qux", false, { write = "unopened" })
assert(result.applied == 3 and read_raw("disk.txt") == "qux one\r\nqux two\nqux three\r\n", vim.inspect(read_raw("disk.txt")))

-- End to end in the picker, with the file open.
write_raw("picker.txt", mixed)
local picker_buf = vim.fn.bufadd(path("picker.txt"))
vim.fn.bufload(picker_buf)
local notifications = {}
local notify = vim.notify
vim.notify = function(message) notifications[#notifications + 1] = message end
require("search_replace.picker").confirm = function() return true end
require("search_replace").setup({ search = { debounce = 0, globs = { "picker.txt" } } })
require("search_replace").open({ cwd = root })
local telescope_state = require("telescope.state")
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function preview()
  local b = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(b) ~= "number" or not vim.api.nvim_buf_is_valid(b) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n")
end
assert(vim.wait(3000, function() return type(picker.manager) == "table" end, 10))
picker:set_prompt("/foo/bar")
assert(vim.wait(3000, function() return picker.manager:num_results() == 3 and preview():find("\n%+%d") end, 10), "results")
vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg("<C-Y>", "i", false, true).callback end)()
assert(notifications[#notifications] == "Replaced 3 occurrences in 1 file", vim.inspect(notifications))
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(picker_buf, 0, -1, true), { "bar one\r", "bar two", "bar three\r" }))
require("telescope.actions").close(prompt_bufnr)
vim.notify = notify

print("mixed line ending fix tests passed")
vim.cmd("qa!")
