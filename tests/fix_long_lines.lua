-- Previews and replacements far into long lines no longer try every column
-- from the start of the line.
local engine = require("search_replace.engine")
local transaction = require("search_replace.transaction")

local function ms(fn)
  local started = vim.uv.hrtime()
  local result = { fn() }
  return (vim.uv.hrtime() - started) / 1e6, unpack(result)
end
local function vim_substitute(line, pattern, replacement, flags)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  vim.api.nvim_buf_call(bufnr, function() vim.cmd(("s/%s/%s/%s"):format(pattern, replacement, flags or "")) end)
  local out = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
  vim.api.nvim_buf_delete(bufnr, { force = true })
  return out
end
local function occurrence(pattern, line, index)
  local match = engine.find_matches(pattern, line)[index or 1]
  match.original_text = line
  return match
end

-- A match at column 50,000 (minified code) is fast to compute.
local long = string.rep("var a=1;", 6250) .. "needle"
local elapsed, computed = ms(function() return engine.compute("needle", "pin", occurrence("needle", long), long, false) end)
assert(computed and computed.new_line == string.rep("var a=1;", 6250) .. "pin")
assert(elapsed < 200, ("compute took %.0f ms"):format(elapsed))
-- Also behind multibyte text.
local wide = string.rep("żółć ", 4000) .. "needle"
elapsed, computed = ms(function() return engine.compute("needle", "X", occurrence("needle", wide), wide, false) end)
assert(computed and computed.new_line == string.rep("żółć ", 4000) .. "X" and elapsed < 200, elapsed)

-- Results equal :s for the occurrence (first one, so :s without g agrees).
local cases = {
  { [[\(a*\)\zsb]], "[\\1]", "aab" },            -- \zs: captures from the leftmost start
  { [[x\zsy]], "Y", "xxy" },
  { [[\v(\w+)\s\zs(\w+)]], "<\\1|\\2>", "one two three" },
  { [[ł\zsa]], "A", "żółłaa" },                   -- \zs after multibyte text
  { [[\<foo]], "bar", "xx foo" },
  { [[o\+]], "0", "fooo" },
  { [[\v^\s*\zs\w]], "X", "   word" },
}
for _, case in ipairs(cases) do
  local pattern, replacement, line = case[1], case[2], case[3]
  local result, err = engine.compute(pattern, replacement, occurrence(pattern, line), line, false)
  assert(result, pattern .. ": " .. tostring(err))
  local expected = vim_substitute(line, pattern, replacement)
  assert(result.new_line == expected, ("%s: %q vs :s %q"):format(pattern, result.new_line, expected))
end
-- \zs on a long line still works (it scans, as it must for correct captures).
local zs_line = string.rep("a", 2000) .. "b"
local zs = engine.compute([[\(a*\)\zsb]], "X", occurrence([[\(a*\)\zsb]], zs_line), zs_line, false)
assert(zs and zs.new_line == string.rep("a", 2000) .. "X")

-- Replace-all over many matches at the end of long lines.
local path = vim.fn.tempname()
local lines = {}
for i = 1, 20 do lines[i] = string.rep("x=1;", 5000) .. "old" .. i end
vim.fn.writefile(lines, path)
local targets = {}
for lnum, line in ipairs(lines) do
  local match = occurrence("old", line)
  match.filename, match.lnum = path, lnum
  targets[#targets + 1] = match
end
local result
elapsed, result = ms(function() return transaction.run(targets, "old", "new", false, { write = "unopened" }) end)
assert(result.applied == 20, vim.inspect(result))
assert(vim.fn.readfile(path)[20] == string.rep("x=1;", 5000) .. "new20")
assert(elapsed < 2000, ("replace-all took %.0f ms"):format(elapsed))

print("long line fix tests passed")
vim.cmd("qa!")
