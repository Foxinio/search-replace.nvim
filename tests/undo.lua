vim.o.columns = 160
local engine = require("search_replace.engine")
local transaction = require("search_replace.transaction")

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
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
local function loaded(name)
  local bufnr = vim.fn.bufnr(path(name))
  return bufnr > 0 and vim.api.nvim_buf_is_loaded(bufnr)
end
-- Matches of `pattern` in a file's current lines (CR stripped, like a search).
local function matches_in(name, pattern)
  local out = {}
  local content = read_raw(name)
  local lines = vim.split(content, "\n", { plain = true })
  if content:sub(-1) == "\n" then lines[#lines] = nil end
  local bufnr = vim.fn.bufnr(path(name))
  if bufnr > 0 and vim.api.nvim_buf_is_loaded(bufnr) then lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, true) end
  for lnum, line in ipairs(lines) do
    line = line:gsub("\r$", "")
    for _, match in ipairs(engine.find_matches(pattern, line)) do
      match.filename, match.lnum, match.original_text = path(name), lnum, line
      match.id = table.concat({ name, lnum, match.start_byte }, ":")
      out[#out + 1] = match
    end
  end
  return out
end
local unopened = { write = "unopened" }

-- Unopened files are edited on disk: no buffer, endings and permissions kept.
write_raw("crlf.txt", "foo one\r\nfoo two\r\n")
write_raw("noeol.txt", "foo\nlast foo")
write_raw("script.sh", "echo foo\n")
vim.uv.fs_chmod(path("script.sh"), tonumber("755", 8))
local all = vim.list_extend(vim.list_extend(matches_in("crlf.txt", "foo"), matches_in("noeol.txt", "foo")),
  matches_in("script.sh", "foo"))
local result = transaction.run(all, "foo", "bar", false, unopened)
assert(result.applied == 5 and result.failed == 0 and result.written == 3, vim.inspect(result))
assert(read_raw("crlf.txt") == "bar one\r\nbar two\r\n", vim.inspect(read_raw("crlf.txt")))
assert(read_raw("noeol.txt") == "bar\nlast bar")
assert(read_raw("script.sh") == "echo bar\n")
assert(vim.uv.fs_stat(path("script.sh")).mode % 512 == tonumber("755", 8), "permissions changed")
assert(not loaded("crlf.txt") and not loaded("noeol.txt") and not loaded("script.sh"), "a buffer was loaded")
assert(vim.deep_equal(result.changes[path("crlf.txt")].new_lines, { "bar one", "bar two" }))

-- Undo restores the exact bytes.
assert(transaction.undo() == 3)
assert(read_raw("crlf.txt") == "foo one\r\nfoo two\r\n" and read_raw("noeol.txt") == "foo\nlast foo")
assert(transaction.undo() == nil, "history should be empty")

-- Line breaks inserted with \r on disk inherit the line's ending.
result = transaction.run(matches_in("crlf.txt", "one"), "one", [[1\r2]], false, unopened)
assert(result.changes[path("crlf.txt")].line_structure_changed)
assert(read_raw("crlf.txt") == "foo 1\r\n2\r\nfoo two\r\n", vim.inspect(read_raw("crlf.txt")))
transaction.undo()

-- Open buffers are edited in place and left unsaved; disk files are written.
write_raw("open.txt", "foo open\n")
local open_buf = vim.fn.bufadd(path("open.txt"))
vim.fn.bufload(open_buf)
all = vim.list_extend(matches_in("open.txt", "foo"), matches_in("noeol.txt", "foo"))
result = transaction.run(all, "foo", "baz", false, unopened)
assert(result.applied == 3 and result.written == 1)
assert(vim.api.nvim_buf_get_lines(open_buf, 0, -1, true)[1] == "baz open" and vim.bo[open_buf].modified)
assert(read_raw("open.txt") == "foo open\n" and read_raw("noeol.txt") == "baz\nlast baz")
-- Undo reverts both kinds.
assert(transaction.undo() == 2)
assert(vim.api.nvim_buf_get_lines(open_buf, 0, -1, true)[1] == "foo open")
assert(read_raw("noeol.txt") == "foo\nlast foo")

-- write = true also saves buffers that had no unsaved changes, not dirty ones.
write_raw("dirty.txt", "foo dirty\n")
local dirty_buf = vim.fn.bufadd(path("dirty.txt"))
vim.fn.bufload(dirty_buf)
vim.api.nvim_buf_set_lines(dirty_buf, 1, 1, true, { "unsaved foo" })
all = vim.list_extend(matches_in("open.txt", "foo"), matches_in("dirty.txt", "foo"))
result = transaction.run(all, "foo", "qux", false, { write = true })
assert(result.applied == 3 and result.written == 1, vim.inspect(result))
assert(read_raw("open.txt") == "qux open\n" and not vim.bo[open_buf].modified)
assert(read_raw("dirty.txt") == "foo dirty\n" and vim.bo[dirty_buf].modified)
assert(transaction.undo() == 2)
assert(read_raw("open.txt") == "foo open\n", "undo should write the buffer it wrote")
assert(vim.api.nvim_buf_get_lines(dirty_buf, 0, -1, true)[2] == "unsaved foo")

-- write = false keeps the old behaviour: files are loaded into buffers.
result = transaction.run(matches_in("noeol.txt", "foo"), "foo", "x", false, { write = false })
assert(loaded("noeol.txt") and read_raw("noeol.txt") == "foo\nlast foo")
transaction.undo()
vim.api.nvim_buf_delete(vim.fn.bufnr(path("noeol.txt")), { force = true })

-- Files changed after the run are skipped by undo.
transaction.run(vim.list_extend(matches_in("script.sh", "foo"), matches_in("open.txt", "foo")), "foo", "y", false, unopened)
vim.wait(20)
write_raw("script.sh", "echo changed\n")
vim.api.nvim_buf_set_lines(open_buf, 0, 1, true, { "edited again" })
local reverted, skipped = transaction.undo()
assert(reverted == 0 and #skipped == 2, vim.inspect({ reverted, skipped }))
assert(read_raw("script.sh") == "echo changed\n")
vim.api.nvim_buf_delete(open_buf, { force = true })
vim.api.nvim_buf_delete(dirty_buf, { force = true })

-- In the picker: disk edits refresh results, <C-z> reverts and re-searches.
local telescope_state = require("telescope.state")
local notifications = {}
local original_notify = vim.notify
vim.notify = function(message, level) notifications[#notifications + 1] = { message = message, level = level } end
require("search_replace.picker").confirm = function() return true end
local pick_root = root .. "/picker"
vim.fn.mkdir(pick_root, "p")
vim.fn.writefile({ "foo a", "foo b" }, pick_root .. "/one.txt")
vim.fn.writefile({ "foo c" }, pick_root .. "/two.txt")
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = pick_root })
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function wait_for(check, message) assert(vim.wait(3000, check, 10), message) end
local function title() return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1] end
local function key(mode, lhs)
  return vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg(lhs, mode, false, true) end).callback
end
local function preview()
  local bufnr = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
end
wait_for(function() return type(picker.manager) == "table" end, "picker")
picker:set_prompt("/foo/bar")
wait_for(function()
  return picker.manager:num_results() == 3 and not title():find("Searching", 1, true) and preview():find("\n%+%d")
end, "results")
key("i", "<C-Y>")()
wait_for(function() return picker.manager:num_results() == 0 end, "replaced on disk")
assert(vim.deep_equal(vim.fn.readfile(pick_root .. "/one.txt"), { "bar a", "bar b" }))
assert(vim.fn.bufnr(pick_root .. "/one.txt") == -1, "picker loaded a buffer")
assert(notifications[#notifications].message == "Replaced 3 occurrences in 2 files (2 files written)")
assert(key("n", "<C-Z>") and key("i", "<C-Z>"))
key("i", "<C-Z>")()
assert(notifications[#notifications].message == "Reverted 2 files", notifications[#notifications].message)
assert(vim.deep_equal(vim.fn.readfile(pick_root .. "/one.txt"), { "foo a", "foo b" }))
wait_for(function() return picker.manager:num_results() == 3 and not title():find("Searching", 1, true) end, "re-searched after undo")
key("n", "<C-Z>")()
assert(notifications[#notifications].message == "search-replace: nothing to undo")
require("telescope.actions").close(prompt_bufnr)
assert(vim.fn.exists(":SearchReplaceUndo") == 2)

vim.notify = original_notify
print("undo tests passed")
vim.cmd("qa!")
