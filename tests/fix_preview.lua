-- The replacement preview shows preview.context lines around the match (not
-- the whole file) and highlights the diff without setting filetype=diff.
vim.o.columns = 160
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local lines = {}
for i = 1, 2000 do lines[i] = ("line %d"):format(i) end
for _, lnum in ipairs({ 500, 1000, 1500 }) do lines[lnum] = ("foo at %d"):format(lnum) end
vim.fn.writefile(lines, root .. "/big.txt")

local filetype_events = 0
vim.api.nvim_create_autocmd("FileType", { pattern = "diff", callback = function() filetype_events = filetype_events + 1 end })

require("search_replace").setup({ search = { debounce = 0 }, preview = { context = 3 } })
require("search_replace").open({ cwd = root })
local telescope_state = require("telescope.state")
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function wait_for(check, message) assert(vim.wait(3000, check, 10), message) end
local function preview_buf() return picker.previewer.state.bufnr end
local function preview_lines() return vim.api.nvim_buf_get_lines(preview_buf(), 0, -1, false) end
local function preview_text() return table.concat(preview_lines(), "\n") end
wait_for(function() return type(picker.manager) == "table" end, "picker")

picker:set_prompt("/foo/bar")
wait_for(function() return picker.manager:num_results() == 3 and preview_text():find("+%d+ bar at") end, "replace preview")
local function check(lnum)
  wait_for(function() return preview_text():find(("-%d foo at %d"):format(lnum, lnum), 1, true) end, "preview of " .. lnum)
  local shown = preview_lines()
  -- 3 lines of context on each side, the old line and its replacement.
  assert(#shown == 8, vim.inspect(shown))
  assert(shown[1] == (" %d line %d"):format(lnum - 3, lnum - 3), shown[1])
  assert(shown[4] == ("-%d foo at %d"):format(lnum, lnum) and shown[5] == ("+%d bar at %d"):format(lnum, lnum))
  assert(shown[8] == (" %d line %d"):format(lnum + 3, lnum + 3), shown[8])
  wait_for(function() return vim.api.nvim_win_get_cursor(picker.previewer.state.winid)[1] == 4 end, "cursor on the changed line")
  -- Diff colours come from extmarks.
  local groups = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(preview_buf(), -1, 0, -1, { details = true })) do
    if mark[4].line_hl_group then groups[mark[2] + 1] = mark[4].line_hl_group end
  end
  assert(groups[4] == "DiffDelete" and groups[5] == "DiffAdd", vim.inspect(groups))
  assert(vim.bo[preview_buf()].filetype ~= "diff")
end
check(500)
for _, lnum in ipairs({ 1000, 1500, 1000, 500 }) do
  local index
  local i = 0
  for entry in picker.manager:iter() do
    i = i + 1
    if entry.value.lnum == lnum then index = i end
  end
  picker:set_selection(picker:get_row(index))
  check(lnum)
end
assert(filetype_events == 0, filetype_events .. " FileType autocommands for the preview")

-- Near the start of a file the window is cut at line 1.
vim.fn.writefile({ "foo first", "second", "third", "fourth", "fifth" }, root .. "/small.txt")
require("telescope.actions").close(prompt_bufnr)
require("search_replace").open({ cwd = root })
prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
picker = telescope_state.get_status(prompt_bufnr).picker
wait_for(function() return type(picker.manager) == "table" end, "picker")
picker:set_prompt("/first/1st")
wait_for(function() return preview_text():find("+1 foo 1st", 1, true) end, "small preview")
local shown = preview_lines()
assert(shown[1] == "-1 foo first" and shown[2] == "+1 foo 1st" and shown[5] == " 4 fourth" and #shown == 5, vim.inspect(shown))
wait_for(function() return vim.api.nvim_win_get_cursor(picker.previewer.state.winid)[1] == 1 end, "cursor")
-- A replacement with \r shows each new line.
picker:set_prompt([[/first/1\r2]])
wait_for(function() return preview_text():find("+1 foo 1\n+1 2", 1, true) end, "multi-line replacement preview")
require("telescope.actions").close(prompt_bufnr)

print("preview fix tests passed")
vim.cmd("qa!")
