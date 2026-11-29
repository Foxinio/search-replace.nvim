-- Lines are tested with a regex compiled once before the full matchstrpos()
-- loop; results must be exactly what the full loop alone finds.
local project = require("search_replace.project")
local engine = require("search_replace.engine")
local config = require("search_replace.config").values.search

local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local lines = {
  "foo Foo FOO fOO", "nothing here", "xyxy x y", "the quick brown fox", "  indented line",
  "CamelCaseWord snake_case_word", "ümlaut über straße", "tabs\tand\tspaces", "", "end",
  "a,ab,a", "foofoo", "abcabc abc",
}
vim.fn.writefile(lines, root .. "/a.txt")
vim.fn.writefile({ "second file foo", "BAR bar" }, root .. "/b.txt")

local function search(state, pattern)
  state.search_pattern = pattern
  local result
  project.search(state, config, function(matches, err) result = { matches = matches, err = err } end)
  assert(vim.wait(5000, function() return result ~= nil end, 5), "search timed out")
  return result.matches, result.err
end
local function labels(matches)
  return vim.tbl_map(function(m)
    return ("%s:%d:%d-%d"):format(vim.fn.fnamemodify(m.filename, ":t"), m.lnum, m.start_byte, m.end_byte)
  end, matches)
end
-- Reference: the full matching loop on every line, no prefilter.
local function brute(pattern)
  local out = {}
  for _, file in ipairs({ { "a.txt", lines }, { "b.txt", { "second file foo", "BAR bar" } } }) do
    for lnum, line in ipairs(file[2]) do
      for _, m in ipairs(engine.find_matches(pattern, line) or {}) do
        out[#out + 1] = ("%s:%d:%d-%d"):format(file[1], lnum, m.start_byte, m.end_byte)
      end
    end
  end
  return out
end

local patterns = {
  "foo", "Foo", "FOO", [[\cfoo]], [[Foo\C]], [[\Cfoo]], [[\v(x)@<=y]], [[\<\w]], [[^\s\+]], [[\zsx]],
  [[x\ze ]], [[\%#=1foo]], [[\%#=2Foo\c]], [[\vCamel(Case)+]], [[ü\w*]], [[straße]], [[\t]], [[^$]],
  [[d$]], [[\(^\|,\)a]], [[o*]], [[\V.]], "[[:upper:]]\\{2,}", [[bar\|BAR]], [[\d]],
}
local state = { cwd = root, search_generation = 0, files = {}, files_by_name = {} }
for _, ic in ipairs({ false, true }) do
  for _, scs in ipairs({ false, true }) do
    vim.o.ignorecase, vim.o.smartcase = ic, scs
    for _, pattern in ipairs(patterns) do
      local matches, err = search(state, pattern)
      assert(not err, pattern .. ": " .. tostring(err))
      local expected = brute(pattern)
      assert(vim.deep_equal(labels(matches), expected),
        ("%s ic=%s scs=%s: %s vs %s"):format(pattern, ic, scs, vim.inspect(labels(matches)), vim.inspect(expected)))
    end
  end
end
vim.o.ignorecase, vim.o.smartcase = false, false

-- Only lines that can match reach the full matching loop.
local find, calls = engine.find_matches, 0
engine.find_matches = function(...)
  calls = calls + 1
  return find(...)
end
search(state, "zzz no match")
assert(calls == 0, calls .. " full matches for a pattern matching nothing")
calls = 0
assert(#search(state, "quick") == 1 and calls == 1, calls)
-- Switching patterns recompiles the filter.
calls = 0
assert(#search(state, "end") == 1 and calls == 1, calls)
-- With 'ignorecase' the filter still lets case variants through.
vim.o.ignorecase = true
calls = 0
assert(#search(state, "bar") == 2 and calls == 1, calls)
vim.o.ignorecase = false
engine.find_matches = find

-- Refreshing changed lines goes through the same filter.
local bufnr = vim.fn.bufadd(root .. "/a.txt")
vim.fn.bufload(bufnr)
search(state, "brown")
vim.api.nvim_buf_set_lines(bufnr, 1, 2, true, { "brown now" })
local refreshed = project.refresh(state, { [root .. "/a.txt"] = { bufnr = bufnr, lines = { [2] = true }, line_structure_changed = false } })
assert(vim.deep_equal(labels(refreshed), { "a.txt:2:0-5", "a.txt:4:10-15" }), vim.inspect(labels(refreshed)))

print("prefilter fix tests passed")
vim.cmd("qa!")
