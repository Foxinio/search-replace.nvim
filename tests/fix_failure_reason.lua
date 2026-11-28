-- Skipped occurrences carry the real reason (it was always "missing line").
local engine = require("search_replace.engine")
local transaction = require("search_replace.transaction")

for _, opts in ipairs({ { write = false }, { write = "unopened" } }) do
  local path = vim.fn.tempname()
  vim.fn.writefile({ "foo one", "foo two" }, path)
  local function match_on(lnum, line, pattern)
    local match = engine.find_matches(pattern or "foo", line)[1]
    match.filename, match.lnum, match.original_text = path, lnum, line
    return match
  end
  -- The line changed since the search.
  local stale_line = match_on(1, "foo uno")
  -- Same line, but the occurrence is no longer where it was.
  local stale_match = match_on(2, "foo two")
  stale_match.start_byte, stale_match.end_byte = 4, 7
  -- The line no longer exists.
  local missing = match_on(9, "foo nine")
  local result = transaction.run({ stale_line, stale_match, missing }, "foo", "bar", false, opts)
  assert(result.applied == 0 and result.stale == 3, vim.inspect(result))
  local reasons = {}
  for _, failure in ipairs(result.details) do reasons[failure.match.lnum] = failure.error end
  local label = "write=" .. tostring(opts.write)
  assert(reasons[1] == "stale line", label .. ": " .. vim.inspect(reasons))
  assert(reasons[2] == "stale match", label .. ": " .. vim.inspect(reasons))
  assert(reasons[9] == "missing line", label .. ": " .. vim.inspect(reasons))
  -- A valid occurrence alongside them is still replaced.
  result = transaction.run({ match_on(2, "foo two"), stale_line }, "foo", "bar", false, opts)
  assert(result.applied == 1 and result.stale == 1 and result.details[1].error == "stale line", vim.inspect(result))
end

print("failure reason fix tests passed")
vim.cmd("qa!")
