-- With g, each occurrence on a line is a separate edit: literal CRs inside
-- the line no longer split it, and extmarks between matches survive.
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
local function first_match(name, lnum, line, pattern)
  local match = engine.find_matches(pattern, line)[1]
  match.filename, match.lnum, match.original_text = path(name), lnum, line
  return match
end
local function open_buffer(name, lines)
  vim.fn.writefile(lines, path(name))
  local bufnr = vim.fn.bufadd(path(name))
  vim.fn.bufload(bufnr)
  return bufnr
end

-- A literal CR in the middle of a line stays where it is (buffer edit).
local bufnr = open_buffer("cr.txt", { "a\rb a" })
local result = transaction.run({ first_match("cr.txt", 1, "a\rb a", "a") }, "a", "X", true, { write = "unopened" })
assert(result.applied == 2 and not result.changes[path("cr.txt")].line_structure_changed)
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), { "X\rb X" }),
  vim.inspect(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true)))

-- ... and on disk.
write_raw("cr_disk.txt", "a\rb a\n")
result = transaction.run({ first_match("cr_disk.txt", 1, "a\rb a", "a") }, "a", "X", true, { write = "unopened" })
assert(result.applied == 2 and read_raw("cr_disk.txt") == "X\rb X\n", vim.inspect(read_raw("cr_disk.txt")))
-- Without g, a literal CR elsewhere on the line was already kept; on disk too now.
write_raw("cr_single.txt", "a\rb a\n")
result = transaction.run({ first_match("cr_single.txt", 1, "a\rb a", "a") }, "a", "X", false, { write = "unopened" })
assert(read_raw("cr_single.txt") == "X\rb a\n", vim.inspect(read_raw("cr_single.txt")))

-- A \r in the replacement still splits lines, with g as well.
write_raw("split.txt", "a-a\r\n")
local split = first_match("split.txt", 1, "a-a", "a")
result = transaction.run({ split }, "a", [[1\r2]], true, { write = "unopened" })
assert(result.changes[path("split.txt")].line_structure_changed)
assert(read_raw("split.txt") == "1\r\n2-1\r\n2\r\n", vim.inspect(read_raw("split.txt")))

-- Extmarks between matches (diagnostics, highlights) keep their position.
bufnr = open_buffer("marks.txt", { "foo keep foo" })
local ns = vim.api.nvim_create_namespace("fix_global_test")
local mark = vim.api.nvim_buf_set_extmark(bufnr, ns, 0, 4, { end_col = 8 })
result = transaction.run({ first_match("marks.txt", 1, "foo keep foo", "foo") }, "foo", "longer", true, { write = "unopened" })
assert(vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "longer keep longer")
local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, mark, { details = true })
assert(pos[1] == 0 and pos[2] == 7 and pos[3].end_col == 11, vim.inspect(pos))

-- Results match :s///g for a range of patterns.
local cases = {
  { "foo", "bar", "foo foo foo" },
  { [[\v(o)]], "<\\1>", "foo boo" },
  { [[\(a\)\(b\)]], [[\2\1]], "abab-ab" },
  { "o", "", "foo boo" },
  { [[\<\w]], [[\u&]], "one two three" },
  { [[\s\+]], " ", "a   b    c" },
  { [[^foo]], "X", "foofoo" },
}
for index, case in ipairs(cases) do
  local name = "s" .. index .. ".txt"
  local buf = open_buffer(name, { case[3] })
  local expected
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { case[3] })
  vim.api.nvim_buf_call(scratch, function() vim.cmd(("s/%s/%s/g"):format(case[1], case[2])) end)
  expected = vim.api.nvim_buf_get_lines(scratch, 0, 1, false)[1]
  transaction.run({ first_match(name, 1, case[3], case[1]) }, case[1], case[2], true, { write = "unopened" })
  local actual = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
  assert(actual == expected, ("%s: %q vs :s %q"):format(case[1], actual, expected))
end

-- Undo of a g run is still a single step per buffer.
bufnr = open_buffer("undo.txt", { "foo foo foo" })
transaction.run({ first_match("undo.txt", 1, "foo foo foo", "foo") }, "foo", "x", true, { write = "unopened" })
assert(vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "x x x")
vim.api.nvim_buf_call(bufnr, function() vim.cmd("silent undo") end)
assert(vim.api.nvim_buf_get_lines(bufnr, 0, 1, true)[1] == "foo foo foo")

-- A stale line is reported once and nothing is edited.
vim.api.nvim_buf_set_lines(bufnr, 0, 1, true, { "foo changed foo" })
result = transaction.run({ first_match("undo.txt", 1, "foo foo foo", "foo") }, "foo", "x", true, { write = "unopened" })
assert(result.applied == 0 and result.stale == 1)

print("global fix tests passed")
vim.cmd("qa!")
