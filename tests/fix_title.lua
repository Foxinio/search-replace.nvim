-- The title and flag editor work when editable-telescope has no flag text
-- (it clears cmd_args_text when a preset sets the flags).
vim.o.columns = 160
local telescope = require("telescope")
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
vim.fn.writefile({ "foo" }, root .. "/a.lua")
vim.fn.writefile({ "foo" }, root .. "/b.txt")

-- Capture the options search-replace hands to editable-telescope.
telescope.load_extension("editable")
local editable = telescope.extensions.editable
local original, captured = editable.editable_picker, nil
editable.editable_picker = function(opts)
  captured = opts
  return original(opts)
end
require("search_replace").setup({ search = { debounce = 0 } })
require("search_replace").open({ cwd = root })
assert(captured, "editable_picker was not called")
local editor = { cwd = root, cmd_args = { "-g", "*.lua", "--hidden" } }
local ok, title = pcall(captured.prompt_title, editor)
assert(ok, "prompt_title failed without cmd_args_text: " .. tostring(title))
-- The parsed flags are shown in a form that parses back to the same flags.
local shown = title:match("%[(.*)%]$")
assert(vim.deep_equal(require("search_replace.args").parse(shown), editor.cmd_args), title)
local formatted = captured.format_cmd_args(editor.cmd_args, editor)
assert(vim.deep_equal(require("search_replace.args").parse(formatted), editor.cmd_args), formatted)
-- With text, the typed text is kept as typed.
editor.cmd_args_text = [[-g "*.lua" --hidden]]
assert(captured.prompt_title(editor):find([=[[-g "*.lua" --hidden]]=], 1, true))
assert(captured.format_cmd_args(editor.cmd_args, editor) == [[-g "*.lua" --hidden]])
-- No flags at all.
assert(captured.prompt_title({ cwd = root, cmd_args = {} }):find("[]", 1, true))
assert(captured.prompt_title({ cwd = root }):find("[]", 1, true))
require("telescope.actions").close(require("telescope.state").get_existing_prompt_bufnrs()[1])

-- With an editable-telescope that has presets, applying one works end to end.
local has_presets = pcall(require, "editable-telescope.presets")
if has_presets then
  editable.editable_picker = function(opts)
    opts.presets = { { name = "Lua only", cmd_args = { "-g", "*.lua" } } }
    return original(opts)
  end
  require("search_replace").open({ cwd = root })
  local telescope_state = require("telescope.state")
  local prompt_bufnr = telescope_state.get_existing_prompt_bufnrs()[1]
  local picker = telescope_state.get_status(prompt_bufnr).picker
  local presets_key = "<C-b>" -- editable-telescope's default
  local callback = vim.api.nvim_buf_call(prompt_bufnr, function() return vim.fn.maparg(presets_key, "i", false, true).callback end)
  if callback then
    callback()
    assert(vim.wait(3000, function()
      local current = telescope_state.get_existing_prompt_bufnrs()[1]
      local status = current and telescope_state.get_status(current)
      return status and status.picker and status.picker.prompt_title == "Presets"
    end, 10), "preset window did not open")
    local window = telescope_state.get_status(telescope_state.get_existing_prompt_bufnrs()[1]).picker
    window:set_prompt("Lua only")
    assert(vim.wait(3000, function() return window:get_selection() and window:get_selection().value.name == "Lua only" end, 10))
    require("telescope.actions").select_default(window.prompt_bufnr)
    assert(vim.wait(3000, function()
      local current = telescope_state.get_existing_prompt_bufnrs()[1]
      local status = current and telescope_state.get_status(current)
      return status and status.picker and status.picker.prompt_title:find("{Lua only}", 1, true)
        and status.picker.prompt_title:find("*.lua", 1, true)
    end, 10), "title after applying a preset")
    picker = telescope_state.get_status(telescope_state.get_existing_prompt_bufnrs()[1]).picker
    picker:set_prompt("/foo")
    local function title_line() return vim.api.nvim_buf_get_lines(picker.layout.results.border.bufnr, 0, 1, false)[1] end
    assert(vim.wait(3000, function() return title_line():find("1 match in 1 file", 1, true) end, 10), title_line())
    require("telescope.actions").close(picker.prompt_bufnr)
    print("(preset flow checked)")
  else
    require("telescope.actions").close(prompt_bufnr)
  end
end
editable.editable_picker = original

print("title fix tests passed")
vim.cmd("qa!")
