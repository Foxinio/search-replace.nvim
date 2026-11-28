-- Patterns that can only match across lines are rejected with a message,
-- including the \n atom; escaped backslashes and [^\n] are fine.
vim.o.columns = 160
local engine = require("search_replace.engine")
local project = require("search_replace.project")

local rejected = {
  "foo\nbar", [[foo\nbar]], [[\n]], [[a\_s*b]], [[\_.]], [[\_[ab]x]], [[x\\\nb]], [[\vfoo\n]],
}
local accepted = {
  "foo", [[foo\\nbar]], [[\\_x]], [[[^\n]*]], [[a[\n]b]], [[\\\\n]], [[n_]], [[\s\+]], [[\%(n\|_\)]],
}
for _, pattern in ipairs(rejected) do
  assert(engine.multiline(pattern), "should be rejected: " .. pattern)
end
for _, pattern in ipairs(accepted) do
  assert(not engine.multiline(pattern), "should be accepted: " .. pattern)
end

-- Through a search: the \n atom gives an error instead of silently nothing.
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ [[literal \n here]], "foo", "bar" }, root .. "/a.txt")
local function search(pattern)
  local finished, found, failure = false
  local state = { cwd = root, search_pattern = pattern, search_generation = 0 }
  project.search(state, require("search_replace.config").values.search, function(matches, err)
    found, failure, finished = matches, err, true
  end)
  assert(vim.wait(3000, function() return finished end, 10), "search timed out")
  return found, failure
end
local found, failure = search([[foo\nbar]])
assert(#found == 0 and failure == "multiline patterns are not supported", tostring(failure))
found, failure = search([[\\n]])
assert(not failure and #found == 1 and found[1].lnum == 1, vim.inspect({ found, failure }))
found, failure = search([[[^\n]*o\>]])
assert(not failure and #found == 1 and found[1].lnum == 2, vim.inspect({ found, failure }))

-- In the picker the error is shown.
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = root })
local telescope_state = require("telescope.state")
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function preview()
  local bufnr = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
end
assert(vim.wait(3000, function() return type(picker.manager) == "table" end, 10))
picker:set_prompt([[/foo\nbar]])
assert(vim.wait(3000, function() return preview():find("multiline patterns are not supported", 1, true) end, 10),
  "error not shown: " .. preview())
require("telescope.actions").close(prompt_bufnr)
print("newline atom fix tests passed")
vim.cmd("qa!")
