-- 'smartcase' is applied like "/" and ":s" do.
vim.o.columns = 160
local engine = require("search_replace.engine")

local function with_options(ignorecase, smartcase, fn)
  local ic, scs = vim.o.ignorecase, vim.o.smartcase
  vim.o.ignorecase, vim.o.smartcase = ignorecase, smartcase
  local ok, err = pcall(fn)
  vim.o.ignorecase, vim.o.smartcase = ic, scs
  assert(ok, err)
end

-- engine.smartcase only adds \C when Vim would match case-sensitively.
with_options(true, true, function()
  assert(engine.smartcase("Foo") == [[\CFoo]])
  assert(engine.smartcase("foo") == "foo")
  assert(engine.smartcase([[\Sfoo\W]]) == [[\Sfoo\W]], "uppercase inside backslash items does not count")
  assert(engine.smartcase([[Foo\c]]) == [[Foo\c]])
  assert(engine.smartcase([[\cFoo]]) == [[\cFoo]])
  assert(engine.smartcase([[Foo\C]]) == [[Foo\C]])
  assert(engine.smartcase([[\%#=1Foo]]) == [[\%#=1\CFoo]], "engine selection must stay first")
  assert(engine.smartcase([[\vFoo(bar)]]) == [[\C\vFoo(bar)]])
end)
with_options(true, false, function() assert(engine.smartcase("Foo") == "Foo") end)
with_options(false, true, function() assert(engine.smartcase("Foo") == "Foo") end)
with_options(false, false, function() assert(engine.smartcase("Foo") == "Foo") end)

-- Matching and replacing agree with :s for every option combination.
local line = "foo Foo FOO fOO"
local patterns = { "foo", "Foo", "FOO", [[\cFoo]], [[Foo\C]], [[\<f\w\+]], [[\<F\w\+]], [[\vF(o)o]] }
for _, ic in ipairs({ true, false }) do
  for _, scs in ipairs({ true, false }) do
    with_options(ic, scs, function()
      for _, pattern in ipairs(patterns) do
        local effective = engine.smartcase(pattern)
        local found = engine.find_matches(effective, line)
        local expected_count = 0
        local bufnr = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
        vim.api.nvim_buf_call(bufnr, function()
          expected_count = vim.fn.searchcount({ pattern = effective, maxcount = 0 }).total
          vim.cmd(("silent! s/%s/X/g"):format(pattern:gsub("/", "\\/")))
        end)
        local expected_line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
        vim.api.nvim_buf_delete(bufnr, { force = true })
        local label = ("%s ic=%s scs=%s"):format(pattern, ic, scs)
        local new_line = line
        if #found > 0 then
          found[1].original_text = line
          new_line = engine.compute(effective, "X", found[1], line, true).new_line
        end
        assert(new_line == expected_line, label .. ": " .. new_line .. " vs :s " .. expected_line)
        assert(#found == select(2, expected_line:gsub("X", "")), label .. ": count " .. #found)
        assert(expected_count == #found or expected_count == 0, label)
      end
    end)
  end
end

-- End to end with the usual ignorecase + smartcase: "Foo" only replaces "Foo".
vim.o.ignorecase, vim.o.smartcase = true, true
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ "foo Foo FOO" }, root .. "/a.txt")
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
picker:set_prompt("/Foo")
wait_for(function() return title():find("1 match in 1 file", 1, true) end, "smartcase search: " .. title())
picker:set_prompt("/Foo/Bar/g")
wait_for(function() return preview():find("+1 foo Bar FOO", 1, true) end, "smartcase preview")
vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg("<C-Y>", "i", false, true).callback end)()
assert(vim.fn.readfile(root .. "/a.txt")[1] == "foo Bar FOO", vim.fn.readfile(root .. "/a.txt")[1])
picker:set_prompt("/foo")
wait_for(function() return title():find("2 matches in 1 file", 1, true) end, "lowercase ignores case")
require("telescope.actions").close(prompt_bufnr)
vim.notify = notify
print("smartcase fix tests passed")
vim.cmd("qa!")
