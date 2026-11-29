-- Later matches on a line are found with the whole line as context, so ^, \<,
-- \%^, look-behinds and column items no longer match in the middle of a line.
vim.o.columns = 160
local engine = require("search_replace.engine")

local function starts(pattern, line)
  local found = assert(engine.find_matches(pattern, line))
  return vim.tbl_map(function(match) return match.start_byte end, found)
end

-- What Neovim's :s///g replaces: positions of X in the result of a marker substitution.
local function vim_starts(pattern, line)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  local positions = {}
  vim.api.nvim_buf_call(bufnr, function()
    vim.fn.cursor(1, 1)
    local flags = "cW"
    while true do
      local pos = vim.fn.searchpos(pattern, flags)
      -- With \zs searchpos() can return the same position again.
      if pos[1] == 0 or (positions[#positions] or -1) >= pos[2] - 1 then break end
      positions[#positions + 1] = pos[2] - 1
      flags = "W"
    end
  end)
  vim.api.nvim_buf_delete(bufnr, { force = true })
  return positions
end

local cases = {
  { [[^foo]], "foofoo", { 0 } },
  { [[\<abc]], "abcabc abc", { 0, 7 } },
  { [[\vfoo$]], "foofoo", { 3 } },
  { [[\(x\)\@<=y]], "xyxy", { 1, 3 } },
  { [[\(^\|,\)\zsa]], "a,ab,a", { 0, 2, 5 } },
  { [[\%1ca]], "aaa", { 0 } },
  { [[\%^a]], "aaa", { 0 } },
  { [[\v^\s*\zsx]], "  x x", { 2 } },
  { [[\c^FOO]], "foofoo", { 0 } },
  { [[\%#=1^a]], "aa", { 0 } },
  { [[\%#=2\<b]], "bb b", { 0, 3 } },
  { "o", "foo boo", { 1, 2, 5, 6 } },
  { [[\ze.]], "éa", { 0, 2 } },
  -- Alternations: the start constraint must apply to every branch.
  { [[foo\|bar]], "bar bar foo", { 0, 4, 8 } },
  { [[\<abc\|^foo]], "foofoo abc", { 0, 7 } },
  { [[\vfoo|^bar]], "barbar foo", { 0, 7 } },
  { [[\Vfoo\|b.r]], "b.r bar foo", { 0, 8 } },
  { [[\(a\)\|b\1]], "bab", { 0, 1, 2 } },
}
for _, case in ipairs(cases) do
  local pattern, line, expected = case[1], case[2], case[3]
  local actual = starts(pattern, line)
  assert(vim.deep_equal(actual, expected), ("%s on %q: %s"):format(pattern, line, vim.inspect(actual)))
  -- Agrees with Neovim's own search over the same line (except zero-width
  -- matches, where searchpos() and :s step differently).
  if not pattern:find("*", 1, true) and not pattern:find([[\ze]], 1, true) then
    assert(vim.deep_equal(actual, vim_starts(pattern, line)), pattern .. " differs from searchpos()")
  end
end

-- Every found occurrence can be previewed and replaced (no more "stale match").
for _, case in ipairs(cases) do
  local pattern, line = case[1], case[2]
  for _, match in ipairs(engine.find_matches(pattern, line)) do
    match.original_text = line
    local computed, err = engine.compute(pattern, "X", match, line, false)
    assert(computed, ("%s on %q at %d: %s"):format(pattern, line, match.start_byte, tostring(err)))
  end
end

-- Replacing all occurrences one by one equals :s///g.
local function replace_all(pattern, line)
  local found = engine.find_matches(pattern, line)
  for index = #found, 1, -1 do
    local match = found[index]
    match.original_text = line
    local computed = assert(engine.compute(pattern, "X", match, line, false))
    line = line:sub(1, match.start_byte) .. computed.new_text .. line:sub(match.end_byte + 1)
    for j = 1, index - 1 do found[j].original_text = line end
  end
  return line
end
for _, case in ipairs({ { [[^foo]], "foofoo" }, { [[\<abc]], "abcabc abc" }, { [[\(x\)\@<=y]], "xyxy" },
  { [[foo\|bar]], "bar bar foo" }, { [[\vfoo|^bar]], "barbar foo" } }) do
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { case[2] })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd(("s/%s/X/g"):format(case[1])) end)
  local expected = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
  vim.api.nvim_buf_delete(bufnr, { force = true })
  assert(replace_all(case[1], case[2]) == expected, case[1] .. ": " .. replace_all(case[1], case[2]) .. " vs " .. expected)
end

-- Searching never loops, whatever the pattern (each call must return quickly).
for _, pattern in ipairs({ [[^\|a]], [[\zs\|x]], [[\%#=1\(^\|b\)]], [[\v^|$]], [[a\{-}]] }) do
  local started = vim.uv.hrtime()
  assert(engine.find_matches(pattern, "ab ab ab"), pattern)
  assert(vim.uv.hrtime() - started < 1e9, pattern .. " took too long")
end

-- End to end: ^foo on "foofoo" is one result, and replacing it works.
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ "foofoo", "abcabc" }, root .. "/a.txt")
local notify = vim.notify
vim.notify = function() end
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = root })
local telescope_state = require("telescope.state")
local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
local picker = telescope_state.get_status(prompt_bufnr).picker
local function wait_for(check, message) assert(vim.wait(3000, check, 10), message) end
local function title() return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1] end
local function preview()
  local bufnr = picker.previewer and picker.previewer.state and picker.previewer.state.bufnr
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then return "" end
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
end
wait_for(function() return type(picker.manager) == "table" end, "picker")
picker:set_prompt([[/\<abc\|^foo/X/g]])
wait_for(function() return title():find("2 matches in 1 file", 1, true) and preview():find("\n%+%d") end, "anchored results")
vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg("<C-Y>", "i", false, true).callback end)()
assert(vim.deep_equal(vim.fn.readfile(root .. "/a.txt"), { "Xfoo", "Xabc" }), vim.inspect(vim.fn.readfile(root .. "/a.txt")))
require("telescope.actions").close(prompt_bufnr)
vim.notify = notify
print("anchor fix tests passed")
vim.cmd("qa!")
