local config = require("search_replace.config")
local engine = require("search_replace.engine")
local project = require("search_replace.project")
local prompt = require("search_replace.prompt")
local transaction = require("search_replace.transaction")
local args = require("search_replace.args")
local selection = require("search_replace.selection")

local M = {}
local preview_ns = vim.api.nvim_create_namespace("search_replace_preview")

-- Byte offset `count` characters before (negative) or after `byte` in `line`.
local function shift(line, byte, count)
  if byte >= #line and count >= 0 then return #line end
  local char = vim.fn.charidx(line, byte)
  if char < 0 then return #line end
  local target = char + count
  if target <= 0 then return 0 end
  local result = vim.fn.byteidx(line, target)
  return result < 0 and #line or result
end

-- The part of `line` around the match (`context` characters on each side),
-- with ellipses where it was cut, and the match's byte range in that text.
function M.excerpt(line, start_byte, end_byte, context)
  local first = shift(line, start_byte, -context)
  local last = shift(line, end_byte, context)
  local prefix = first > 0 and "…" or ""
  local suffix = last < #line and "…" or ""
  local text = prefix .. line:sub(first + 1, last) .. suffix
  local hl_start = #prefix + start_byte - first
  return text, hl_start, hl_start + (end_byte - start_byte)
end

local function entry(match, cwd)
  if match.error then
    return { value = match, ordinal = match.id, display = "Error: " .. match.error }
  end
  local relative = vim.fn.fnamemodify(match.filename, ":.")
  if match.filename:sub(1, #cwd + 1) == cwd .. "/" then relative = match.filename:sub(#cwd + 2) end
  return {
    value = match,
    ordinal = match.id,
    filename = match.filename,
    lnum = match.lnum,
    col = match.start_byte + 1,
    display = function()
      local location = ("%s:%d:%d    "):format(relative, match.lnum, match.start_byte + 1)
      local text, hl_start, hl_end = M.excerpt(match.original_text, match.start_byte, match.end_byte,
        config.values.display.context)
      local highlights = {}
      if hl_end > hl_start then
        highlights[1] = { { #location + hl_start, #location + hl_end }, "TelescopeMatching" }
      end
      return location .. text, highlights
    end,
  }
end

local function plural(count, word)
  if count == 1 then return ("%d %s"):format(count, word) end
  local suffix = (word:match("[sxz]$") or word:match("[cs]h$")) and "es" or "s"
  return ("%d %s%s"):format(count, word, suffix)
end

local function file_count(matches)
  local files, count = {}, 0
  for _, match in ipairs(matches) do
    if match.filename and not files[match.filename] then files[match.filename], count = true, count + 1 end
  end
  return count
end

-- Ask before a replace-all that touches several files or many occurrences.
function M.confirm(message)
  return vim.fn.confirm(message, "&Yes\n&No", 2) == 1
end

local function summary(result)
  local parts = { ("Replaced %s in %s"):format(plural(result.applied, "occurrence"),
    plural(vim.tbl_count(result.changes or {}), "file")) }
  if result.stale > 0 then parts[#parts + 1] = ("skipped %d stale"):format(result.stale) end
  if result.failed > 0 then parts[#parts + 1] = ("%d failed"):format(result.failed) end
  local text = table.concat(parts, ", ")
  if (result.written or 0) > 0 then text = text .. (" (%s written)"):format(plural(result.written, "file")) end
  return text
end

local function current_lines(state, match, context)
  local lines = project.lines(state, match.filename)
  if not lines then return nil, "missing cached file" end
  local first = math.max(1, match.lnum - context)
  return vim.list_slice(lines, first, match.lnum + context), first
end

local function previewer(state)
-- TODO: Check if it is possible to refactor this function
  local result = require("telescope.previewers").new_buffer_previewer({
    title = "Replacement preview",
    define_preview = function(self, selected)
      vim.api.nvim_buf_clear_namespace(self.state.bufnr, preview_ns, 0, -1)
      if state.search_error then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, { "Search error:", state.search_error })
        return
      end
      if state.parse_error then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, { "Prompt error:", state.parse_error })
        return
      end
      if state.mode == "idle" then
        local i, n = config.values.mappings.i, config.values.mappings.n or {}
        local function keys(action)
          local insert, normal = i[action], n[action]
          if normal and normal ~= insert then
            return (insert or "-") .. " / " .. normal .. " (normal)"
          end
          return insert or normal or "-"
        end
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, {
          "Enter /pattern/replacement/g",
          "Any non-alphanumeric single-byte delimiter works.",
          "",
          "Key bindings:",
          keys("replace_current") .. "  Replace current occurrence",
          keys("toggle_selection") .. "  Toggle selection",
          keys("replace_selected_or_all") .. "  Replace selected occurrences, or all when none are selected",
          keys("undo_last") .. "  Undo the last replacement run",
          (i.change_root or "-") .. "  Change search root",
          (i.edit_search_args or "-") .. "  Edit rg flags",
        })
        return
      end
      local match = selected and selected.value
      if not match then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, {})
        return
      end
      if match.error then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, { "Search error:", match.error })
        return
      end
      -- Both modes show preview.context lines around the match, not the file.
      local lines, first = current_lines(state, match, config.values.preview.context)
      if not lines then
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, { "Preview unavailable: " .. first })
        return
      end
      local line = lines[match.lnum - first + 1]
      if state.mode == "search" then
        local out = {}
        for index, text in ipairs(lines) do out[index] = (" %d %s"):format(first + index - 1, text) end
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, out)
        local row, prefix = match.lnum - first, #(" " .. match.lnum .. " ")
        pcall(vim.api.nvim_buf_set_extmark, self.state.bufnr, preview_ns, row, prefix + match.start_byte,
          { end_col = prefix + match.end_byte, hl_group = "Search" })
        vim.schedule(function() pcall(vim.api.nvim_win_set_cursor, self.state.winid, { row + 1, 0 }) end)
        return
      end
      local computed, err = engine.compute(state.pattern, state.replacement, match, line, state.flags.global)
      local out, highlights = {}, {}
      for index, text in ipairs(lines) do
        local lnum = first + index - 1
        if lnum == match.lnum then
          out[#out + 1], highlights[#out + 1] = ("-%d %s"):format(lnum, text), "DiffDelete"
          if computed then
            for _, replacement_line in ipairs(vim.split(computed.new_line, "\r", { plain = true })) do
              out[#out + 1], highlights[#out + 1] = ("+%d %s"):format(lnum, replacement_line:gsub("\n", "\0")), "DiffAdd"
            end
          else
            out[#out + 1], highlights[#out + 1] = "! " .. err, "ErrorMsg"
          end
        else
          out[#out + 1] = (" %d %s"):format(lnum, text)
        end
      end
      vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, out)
      -- Highlight the diff lines directly: setting filetype=diff on every
      -- cursor move re-ran FileType autocommands.
      for row, group in pairs(highlights) do
        vim.api.nvim_buf_set_extmark(self.state.bufnr, preview_ns, row - 1, 0, { line_hl_group = group })
      end
      local row = match.lnum - first + 1
      vim.schedule(function() pcall(vim.api.nvim_win_set_cursor, self.state.winid, { row, 0 }) end)
    end,
  })
  local preview = result.preview
  function result:preview(selected, status)
    return preview(self, selected or {}, status)
  end
  return result
end

local function open(opts, search_config, editor)
  search_config = vim.tbl_extend("force", {}, search_config, { args = editor.cmd_args })
  local arg_error = editor.cmd_args_error
  -- editable-telescope hands over an already normalized root.
  local cwd = opts.cwd
  local state = {
    pattern = "",
    search_pattern = "",
    replacement = nil,
    flags = { global = false },
    mode = "idle",
    parse_error = nil,
    search_generation = 0,
    matches = {},
    searching = false,
    files = {},
    files_by_name = {},
    cwd = cwd,
    search_error = arg_error,
    -- Selected match ids. Telescope forgets selections whenever the result
    -- list is replaced; they are restored once the new list has loaded.
    selected = {},
    restore_pending = false,
    clear_selection = false,
  }
  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local sorters = require("telescope.sorters")
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local telescope_state = require("telescope.state")
  local timer = vim.uv.new_timer()
  local picker

  local function active()
    return picker and picker.prompt_bufnr and telescope_state.get_status(picker.prompt_bufnr).layout
  end
  -- The results window title reports progress and totals.
  local function set_status(text)
    if not active() or state.status == text then return end
    state.status = text
    pcall(function() picker.layout.results.border:change_title(text) end)
  end
  local function update_status()
    local total = #state.matches
    if state.search_error then
      set_status("Error")
    elseif state.mode == "idle" or state.pattern == "" then
      set_status("Results")
    elseif state.searching then
      set_status(("Searching… %s so far"):format(plural(total, "match")))
    else
      local text = ("%s in %s"):format(plural(total, "match"), plural(file_count(state.matches), "file"))
      if total > search_config.max_results then
        text = text .. (" (showing %d)"):format(search_config.max_results)
      end
      if state.discovery_warnings then
        text = text .. (" — %s skipped"):format(plural(#state.discovery_warnings, "path"))
      end
      set_status(text)
    end
  end
  local function refresh_results()
    if active() and vim.api.nvim_buf_is_valid(picker.prompt_bufnr) then
      if state.clear_selection then
        state.selected, state.clear_selection = {}, false
      elseif not state.restore_pending then
        state.selected = selection.snapshot(picker)
      end
      state.restore_pending = true
      local displayed = state.search_error and { { error = state.search_error, id = state.search_error } } or state.matches
      displayed = vim.list_slice(displayed, 1, search_config.max_results)
      picker:refresh(finders.new_table({ results = displayed, entry_maker = function(m) return entry(m, cwd) end }), { reset_prompt = false })
    end
    update_status()
  end
  local function refresh_preview()
    if active() then picker:refresh_previewer() end
  end
  local function search()
    if not active() then return end
    if arg_error then
      state.matches, state.search_error, state.searching = {}, arg_error, false
      refresh_results()
      refresh_preview()
      return
    end
    state.searching = true
    update_status()
    project.search(state, search_config, function(matches, err, generation)
      if generation ~= state.search_generation then return end
      if state.discovery_warnings and not state.discovery_warned then
        state.discovery_warned = true
        local shown = vim.list_slice(state.discovery_warnings, 1, 5)
        local more = #state.discovery_warnings - #shown
        if more > 0 then shown[#shown + 1] = ("…and %d more"):format(more) end
        vim.notify("File discovery skipped some paths:\n" .. table.concat(shown, "\n"), vim.log.levels.WARN)
      end
      state.matches, state.search_error, state.searching = matches, err, false
      refresh_results()
    end, function(matches, generation)
      if generation ~= state.search_generation then return end
      -- Only redraw when the visible list would change.
      local shown = math.min(#state.matches, search_config.max_results)
      local changed = math.min(#matches, search_config.max_results) ~= shown or shown == 0
      state.matches, state.search_error = matches, nil
      if changed then refresh_results() else update_status() end
    end)
  end
  local function schedule_search()
    timer:stop()
    state.search_generation = state.search_generation + 1
    -- Results are out of date from now on: block replacing until the new search ends.
    state.searching = true
    -- A new pattern means new occurrences: old selections no longer apply.
    state.clear_selection = true
    update_status()
    timer:start(search_config.debounce, 0, vim.schedule_wrap(search))
  end
  local function apply(matches, all)
    if state.mode ~= "replace" or state.parse_error then return end
    if state.search_error then return end
    if state.searching then return vim.notify("search still in progress", vim.log.levels.INFO) end
    if not matches or #matches == 0 then return end
    local replace_config = config.values.replace
    if all and replace_config.confirm then
      local files = file_count(matches)
      if files > 1 or #matches >= replace_config.confirm_threshold then
        local question = ("Replace %s in %s?"):format(plural(#matches, "occurrence"), plural(files, "file"))
        if not M.confirm(question) then return end
      end
    end
    if not state.restore_pending then state.selected = selection.snapshot(picker) end
    local result = transaction.run(matches, state.pattern, state.replacement, state.flags.global,
      { write = replace_config.write })
    if result.error then
      vim.notify(result.error, vim.log.levels.ERROR)
    else
      local level = (result.stale > 0 or result.failed > 0) and vim.log.levels.WARN or vim.log.levels.INFO
      vim.notify(summary(result), level)
    end
    if result.stale > 0 then
      -- Positions are unknown until the new search: keep what was not replaced.
      for _, match in ipairs(matches) do state.selected[match.id] = nil end
      state.restore_pending = true
      search()
    elseif result.applied > 0 then
      local old = state.matches
      local refreshed, refresh_err = project.refresh(state, result.changes)
      state.matches, state.search_error = refreshed or {}, refresh_err
      state.selected = selection.remap(state.selected, old, state.matches, matches, state.flags.global, result.changes)
      state.restore_pending = true
      refresh_results()
    end
  end

  local picker_opts = vim.tbl_extend("force", {}, opts, { cwd = cwd })
  picker_opts.attach_mappings = nil
  picker = pickers.new(picker_opts, {
    prompt_prefix = "S/R: ",
    history = false,
    selection_strategy = "row",
    finder = finders.new_table({ results = {} }),
    sorter = sorters.empty(),
    previewer = previewer(state),
    attach_mappings = function(prompt_bufnr, map)
      action_state.get_current_picker(prompt_bufnr):register_completion_callback(function(current)
        if not state.restore_pending then return end
        state.restore_pending = false
        selection.restore(current, state.selected)
      end)
      prompt.attach(prompt_bufnr, state, function(pattern_changed)
        state.search_pattern = state.pattern
        if pattern_changed then schedule_search() else refresh_preview() end
      end)
      local function replace_current()
        -- Without a replacement yet, the key jumps to the occurrence.
        if state.mode == "search" and not state.parse_error then
          local selected = action_state.get_selected_entry()
          if selected and selected.filename then actions.select_default(prompt_bufnr) end
          return
        end
        if state.mode ~= "replace" or state.parse_error then return end
        local selected = action_state.get_selected_entry()
        if selected and not selected.value.error then apply({ selected.value }) end
      end
      local function replace_selected_or_all()
        if state.mode ~= "replace" or state.parse_error then return end
        local current = action_state.get_current_picker(prompt_bufnr)
        local selected = current:get_multi_selection()
        local targets = {}
        for _, item in ipairs(selected) do targets[#targets + 1] = item.value end
        apply(transaction.targets(state.matches, targets), #targets == 0)
      end
      local function undo_last()
        if not require("search_replace").undo() then return end
        state.clear_selection = true
        if state.pattern ~= "" and not state.parse_error then search() end
      end
      local handlers = {
        undo_last = undo_last,
        replace_current = replace_current,
        toggle_selection = function()
          local current = action_state.get_current_picker(prompt_bufnr)
          local selected_entry = current:get_selection()
          actions.toggle_selection(prompt_bufnr)
          if selected_entry and selected_entry.value and selected_entry.value.id then
            state.selected[selected_entry.value.id] = current:is_multi_selected(selected_entry) or nil
          end
        end,
        replace_selected_or_all = replace_selected_or_all,
      }
      for _, mode in ipairs({ "i", "n" }) do
        local mappings = config.values.mappings[mode] or {}
        for action, handler in pairs(handlers) do
          if mappings[action] then map(mode, mappings[action], handler) end
        end
      end
      return not opts.attach_mappings or opts.attach_mappings(prompt_bufnr, map)
    end,
  })
  picker:find()
  if arg_error then
    vim.schedule(function()
      refresh_results()
      refresh_preview()
    end)
  end
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = picker.prompt_bufnr,
    once = true,
    callback = function()
      timer:stop()
      timer:close()
      project.cancel(state)
    end,
  })
end

-- Minimum editable-telescope: the release providing editable_picker,
-- args.format, strict args.split and args.normalize_root.
function M.editable_telescope()
  local ok, shared = pcall(require, "editable-telescope.args")
  local ext_ok, ext = pcall(function() return require("telescope").extensions.editable end)
  if not ok or not ext_ok or type(ext) ~= "table" then
    return nil, "search-replace.nvim requires Foxinio/editable-telescope.nvim"
  end
  if type(shared.format) ~= "function" or type(shared.normalize_root) ~= "function"
    or type(ext.editable_picker) ~= "function" then
    return nil, "search-replace.nvim requires a newer editable-telescope.nvim (editable_picker, args.normalize_root)"
  end
  return shared
end

local function fail(message)
  vim.notify(message, vim.log.levels.ERROR)
  return false
end

-- Opens the picker; reports problems with vim.notify and returns false.
function M.open(opts)
  if vim.fn.has("nvim-0.10") == 0 then return fail("search-replace.nvim requires Neovim 0.10+") end
  local ok, telescope = pcall(require, "telescope")
  if not ok then return fail("search-replace.nvim requires telescope.nvim") end
  opts = opts or {}
  local search_config = vim.tbl_deep_extend("force", vim.deepcopy(config.values.search), opts.search or {})
  for _, key in ipairs({ "args", "globs", "command" }) do
    if opts.search and opts.search[key] ~= nil then search_config[key] = vim.deepcopy(opts.search[key]) end
  end
  if vim.fn.executable("rg") == 0 and not search_config.command then
    return fail("search-replace.nvim requires rg for file discovery")
  end
  local shared, dependency_err = M.editable_telescope()
  if not shared then return fail(dependency_err) end
  local cwd, cwd_err = shared.normalize_root(opts.cwd)
  if not cwd then return fail(cwd_err) end
  local mappings = config.values.mappings.i
  -- The typed flags; editable-telescope clears the text when a preset sets
  -- the flags, so fall back to formatting the parsed ones.
  local function args_text(editor)
    return editor.cmd_args_text or shared.format(editor.cmd_args or {})
  end
  telescope.extensions.editable.editable_picker({
    picker_opts = opts,
    initial_state = {
      cwd = cwd,
      cmd_args = search_config.args,
      cmd_args_text = shared.format(search_config.args),
      cmd_args_error = not search_config.command and args.validate(search_config.args) or nil,
    },
    mappings = { change_root = mappings.change_root, edit_args = mappings.edit_search_args },
    cmd_args_prompt = "rg flags: ",
    parse_cmd_args = function(input)
      if search_config.command then
        if input ~= "" then return nil, "rg flags are unavailable with a custom discovery command" end
        return search_config.args
      end
      return args.parse(input)
    end,
    format_cmd_args = function(_, editor) return args_text(editor) end,
    prompt_title = function(editor)
      return "Search and replace — " .. vim.fs.normalize(editor.cwd) .. " [" .. args_text(editor) .. "]"
    end,
    open = function(editor, picker_opts) open(picker_opts, search_config, editor) end,
  })
  return true
end

return M
