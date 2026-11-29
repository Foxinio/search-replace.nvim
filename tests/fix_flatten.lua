-- Publishing results no longer walks every cached line: each file's matches
-- are kept as a list until that file changes.
local project = require("search_replace.project")
local config = require("search_replace.config").values.search

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
-- 120 files x 1500 lines; "needle" appears on a few lines of some files.
local total_lines, expected = 0, {}
for f = 1, 120 do
  local lines = {}
  for l = 1, 1500 do
    lines[l] = ("line %d of file %d with some words in it"):format(l, f)
    if f % 7 == 0 and l % 500 == 0 then
      lines[l] = "needle needle " .. lines[l]
    end
  end
  total_lines = total_lines + #lines
  vim.fn.writefile(lines, ("%s/f%03d.txt"):format(root, f))
end
for f = 1, 120 do
  if f % 7 == 0 then
    for l = 500, 1500, 500 do
      for _, col in ipairs({ 0, 7 }) do
        expected[#expected + 1] = ("%s/f%03d.txt:%d:%d"):format(root, f, l, col)
      end
    end
  end
end

local function search(state, pattern, on_progress)
  state.search_pattern = pattern
  local result
  project.search(state, config, function(matches, err) result = { matches = matches, err = err } end, on_progress)
  assert(vim.wait(60000, function() return result ~= nil end, 5), "search timed out")
  assert(not result.err, result.err)
  return result.matches
end
local function labels(matches)
  return vim.tbl_map(function(m) return ("%s:%d:%d"):format(m.filename, m.lnum, m.start_byte) end, matches)
end

-- Count line walks: the old flatten called vim.list_extend once per cached
-- line on every progress update.
local list_extend, extends = vim.list_extend, 0
vim.list_extend = function(...)
  extends = extends + 1
  return list_extend(...)
end
local state = { cwd = root, search_generation = 0, files = {}, files_by_name = {} }
search(state, "zzz no match") -- cold: reads every file
extends = 0
local progress = 0
local matches = search(state, "zzz still no match", function() progress = progress + 1 end)
local walks = extends
vim.list_extend = list_extend
assert(#matches == 0)
-- One walk per line to build each file's list, plus one per file and update.
local budget = total_lines + #state.files * (progress + 2) + 100
assert(walks <= budget, ("%d list_extend calls for %d lines and %d updates (budget %d)"):format(walks, total_lines, progress, budget))

-- Results are complete, ordered, and limited correctly.
matches = search(state, "needle")
assert(vim.deep_equal(labels(matches), expected), "results differ from the files")
local partial, finished = {}, false
state.search_pattern = "needle"
project.search(state, vim.tbl_extend("force", config, { max_results = 5 }),
  function(all) finished = all end,
  function(some) partial[#partial + 1] = some end)
assert(vim.wait(60000, function() return finished end, 5), "limited search timed out")
-- Progress updates stop at the display limit, in order; the final list is complete.
for _, some in ipairs(partial) do
  assert(#some <= 5 and vim.deep_equal(labels(some), vim.list_slice(expected, 1, #some)), "progress limit")
end
assert(#finished == #expected)

-- Edits are reflected after a refresh (the file's cached list is rebuilt).
local file = ("%s/f%03d.txt"):format(root, 7)
local bufnr = vim.fn.bufadd(file)
vim.fn.bufload(bufnr)
vim.api.nvim_buf_set_lines(bufnr, 499, 500, true, { "no longer here" })
vim.api.nvim_buf_set_lines(bufnr, 0, 1, true, { "needle at the top" })
local refreshed = project.refresh(state, { [file] = { bufnr = bufnr, lines = { [1] = true, [500] = true }, line_structure_changed = false } })
local want = vim.tbl_filter(function(label) return not label:find(file .. ":500:", 1, true) end, expected)
table.insert(want, 1, file .. ":1:0")
table.sort(want, function(a, b)
  local fa, la, ca = a:match("^(.*):(%d+):(%d+)$")
  local fb, lb, cb = b:match("^(.*):(%d+):(%d+)$")
  if fa ~= fb then return fa < fb end
  if tonumber(la) ~= tonumber(lb) then return tonumber(la) < tonumber(lb) end
  return tonumber(ca) < tonumber(cb)
end)
assert(vim.deep_equal(labels(refreshed), want), vim.inspect(vim.list_slice(labels(refreshed), 1, 8)))
-- A new search over the edited buffer sees the same.
assert(vim.deep_equal(labels(search(state, "needle")), want))

print("flatten fix tests passed")
vim.cmd("qa!")
