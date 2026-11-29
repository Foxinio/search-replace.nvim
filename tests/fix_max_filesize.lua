-- Files above search.max_filesize (default 1M) are skipped by discovery, so
-- they are neither scanned nor kept in memory.
vim.o.columns = 160
local project = require("search_replace.project")
local config = require("search_replace.config")

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ "needle small" }, root .. "/small.txt")
-- ~2 MB of lines, one of them with the needle.
local big = {}
for i = 1, 40000 do big[i] = ("filler line %05d with enough text to be long"):format(i) end
big[20000] = "needle big"
vim.fn.writefile(big, root .. "/big.log")
assert(vim.uv.fs_stat(root .. "/big.log").size > 1024 * 1024 * 1.5)

local function search(overrides)
  local search_config = vim.tbl_extend("force", config.values.search, overrides or {})
  local state = { cwd = root, search_pattern = "needle", search_generation = 0, files = {}, files_by_name = {} }
  local result
  project.search(state, search_config, function(matches, err) result = { matches = matches, err = err } end)
  assert(vim.wait(10000, function() return result ~= nil end, 5), "search timed out")
  assert(not result.err, result.err)
  local names = vim.tbl_map(function(m) return vim.fn.fnamemodify(m.filename, ":t") end, result.matches)
  table.sort(names)
  return names, state
end

assert(config.values.search.max_filesize == "1M")
local names, state = search()
assert(vim.deep_equal(names, { "small.txt" }), vim.inspect(names))
assert(state.files_by_name[root .. "/big.log"] == nil, "big file was read")
-- Edited flags come after the default, so they win.
names = search({ args = { "--max-filesize", "10M" } })
assert(vim.deep_equal(names, { "big.log", "small.txt" }), vim.inspect(names))
names = search({ args = { "--max-filesize=10M" } })
assert(vim.deep_equal(names, { "big.log", "small.txt" }), vim.inspect(names))
-- The option itself: a larger limit, or none.
assert(vim.deep_equal(search({ max_filesize = "3M" }), { "big.log", "small.txt" }))
assert(vim.deep_equal(search({ max_filesize = false }), { "big.log", "small.txt" }))
assert(vim.deep_equal(search({ max_filesize = "1K" }), { "small.txt" }))

-- Through setup() and open().
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = root })
local telescope_state = require("telescope.state")
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function title() return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1] end
assert(vim.wait(3000, function() return type(picker.manager) == "table" end, 10))
picker:set_prompt("/needle")
assert(vim.wait(5000, function() return title():find("1 match in 1 file", 1, true) end, 10), title())
require("telescope.actions").close(prompt_bufnr)
require("search_replace").setup({ search = { debounce = 0, max_filesize = false } })
require("search_replace").open({ cwd = root })
prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
picker = telescope_state.get_status(prompt_bufnr).picker
assert(vim.wait(3000, function() return type(picker.manager) == "table" end, 10))
picker:set_prompt("/needle")
assert(vim.wait(5000, function() return title():find("2 matches in 2 files", 1, true) end, 10), title())
require("telescope.actions").close(prompt_bufnr)

print("max filesize fix tests passed")
vim.cmd("qa!")
