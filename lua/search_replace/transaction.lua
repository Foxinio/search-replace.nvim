local engine = require("search_replace.engine")
local M = {}

local uv = vim.uv

-- Undo journal: one entry per run that changed something, newest last.
M.history = {}
M.history_limit = 20

local function normalize(name)
  return vim.fs.normalize(name)
end

-- A loaded buffer for `filename`, compared by full path (bufnr() would treat
-- the name as a pattern).
local function loaded_buffer(filename)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) and normalize(vim.api.nvim_buf_get_name(bufnr)) == filename then
      return bufnr
    end
  end
end

local function buffer_for(filename)
  local bufnr = loaded_buffer(filename)
  if bufnr then return bufnr end
  bufnr = vim.fn.bufadd(filename)
  if not vim.api.nvim_buf_is_loaded(bufnr) then vim.fn.bufload(bufnr) end
  return bufnr
end

-- Read a file for editing on disk: its lines without line endings, which
-- lines ended in CRLF, whether it ends with a newline, and the raw content.
local function read_file(filename)
  local file, open_err = io.open(filename, "rb")
  if not file then return nil, open_err end
  local content = file:read("*a")
  file:close()
  if content:find("\0", 1, true) then return nil, "binary file" end
  local stat = uv.fs_stat(filename)
  local lines = vim.split(content, "\n", { plain = true })
  local final_newline = content:sub(-1) == "\n"
  if final_newline then lines[#lines] = nil end
  local crlf = {}
  for index, line in ipairs(lines) do
    if line:sub(-1) == "\r" then lines[index], crlf[index] = line:sub(1, -2), true end
  end
  return {
    kind = "disk",
    filename = filename,
    lines = lines,
    crlf = crlf,
    final_newline = final_newline,
    original = content,
    mode = stat and stat.mode,
  }
end

local function write_file(target)
  local out = {}
  for index, line in ipairs(target.lines) do
    out[index] = target.crlf[index] and line .. "\r" or line
  end
  local content = table.concat(out, "\n") .. (target.final_newline and "\n" or "")
  local file, open_err = io.open(target.filename, "wb")
  if not file then return nil, open_err end
  local ok, write_err = file:write(content)
  file:close()
  if not ok then return nil, write_err end
  return uv.fs_stat(target.filename)
end

local function later(a, b)
  return a.lnum > b.lnum or (a.lnum == b.lnum and a.start_byte > b.start_byte)
end

function M.targets(all, selected)
  return #selected > 0 and selected or all
end

-- Where each file's edits go. With `write = false` every file is edited in a
-- buffer (loading it if needed); otherwise files without a loaded buffer
-- are edited on disk directly.
local function target_for(cache, filename, opts)
  if cache[filename] ~= nil then return cache[filename] end
  local target, err
  local bufnr = loaded_buffer(filename)
  if bufnr then
    target = { kind = "buffer", bufnr = bufnr, modified = vim.bo[bufnr].modified }
  elseif opts.write == false then
    local ok, loaded = pcall(buffer_for, filename)
    if ok then
      target = { kind = "buffer", bufnr = loaded, modified = false, loaded_here = true }
    else
      err = tostring(loaded)
    end
  else
    target, err = read_file(filename)
  end
  cache[filename] = target or { error = err }
  return cache[filename]
end

local function target_line(target, lnum)
  if target.kind == "buffer" then
    -- Search strips a trailing CR (mixed line endings in a unix buffer); do
    -- the same so the line compares equal. Edits end before the CR, which stays.
    local line = vim.api.nvim_buf_get_lines(target.bufnr, lnum - 1, lnum, false)[1]
    return line and (line:gsub("\r$", ""))
  end
  return target.lines[lnum]
end

function M.plan(matches, pattern, replacement, global, opts)
  opts = opts or { write = false }
  local operations, failures, targets = {}, {}, {}
  local seen = {}
  for _, match in ipairs(matches) do
    local key = table.concat({ match.filename, match.lnum, match.original_text }, "\0")
    if not global or not seen[key] then
      seen[key] = true
      local target = target_for(targets, match.filename, opts)
      if target.error then
        failures[#failures + 1] = { match = match, error = target.error }
      else
        local line = target_line(target, match.lnum)
        -- With g, every occurrence on the line becomes its own edit, so text
        -- between matches (literal CRs, marks, extmarks) is left untouched.
        local occurrences, expanded = { match }, global and line == match.original_text
        if expanded then
          occurrences = engine.find_matches(pattern, line, true) or {}
          for _, occurrence in ipairs(occurrences) do occurrence.original_text = line end
        end
        for _, occurrence in ipairs(occurrences) do
          -- Not `line and engine.compute(...)`: that keeps only the first result
          -- and loses the error message.
          local computed, err
          if line then computed, err = engine.compute(pattern, replacement, occurrence, line, false) end
          -- On an unchanged line (expanded), an occurrence that cannot be
          -- anchored is not a real match as :s would see it: skip it silently.
          if computed then
            computed.target, computed.bufnr = target, target.bufnr
            computed.filename, computed.lnum = match.filename, match.lnum
            operations[#operations + 1] = computed
          elseif not expanded then
            failures[#failures + 1] = { match = match, error = err or "missing line" }
          end
        end
      end
    end
  end
  table.sort(operations, function(a, b)
    return a.filename == b.filename and later(a, b) or a.filename < b.filename
  end)
  for i = 2, #operations do
    local a, b = operations[i - 1], operations[i]
    if a.filename == b.filename and a.lnum == b.lnum then
      local overlap = b.end_byte > a.start_byte
        or (a.start_byte == a.end_byte and b.start_byte == b.end_byte and a.start_byte == b.start_byte)
      if overlap then return nil, "overlapping replacement ranges" end
    end
  end
  return operations, failures
end

local function apply_disk(op)
  local target = op.target
  local line = target.lines[op.lnum]
  -- Only line breaks from the replacement split the line, not literal CRs in it.
  local pieces = vim.split((op.new_text:gsub("\n", "\0")), "\r", { plain = true })
  pieces[1] = line:sub(1, op.start_byte) .. pieces[1]
  pieces[#pieces] = pieces[#pieces] .. line:sub(op.end_byte + 1)
  target.lines[op.lnum] = pieces[1]
  local crlf = target.crlf[op.lnum]
  for index = 2, #pieces do
    table.insert(target.lines, op.lnum + index - 1, pieces[index])
  end
  if #pieces > 1 then
    -- Shift line-ending flags of the following lines; new lines inherit this one's.
    local shifted = {}
    for lnum, flag in pairs(target.crlf) do
      if lnum > op.lnum then shifted[lnum + #pieces - 1] = flag else shifted[lnum] = flag end
    end
    for index = 1, #pieces - 1 do shifted[op.lnum + index] = crlf end
    target.crlf = shifted
  end
  return true
end

-- Apply planned operations. Returns the applied/failed counts, the changes per
-- file (for refreshing results) and the undo journal entry.
function M.apply(operations, opts)
  opts = opts or { write = false }
  local joined, changes, applied, failed = {}, {}, 0, 0
  local disk_targets, disk_order, buffer_targets = {}, {}, {}
  local applied_per_target = {}
  for _, op in ipairs(operations) do
    local ok
    if op.target.kind == "disk" then
      ok = apply_disk(op)
      if not disk_targets[op.filename] then
        disk_targets[op.filename] = op.target
        disk_order[#disk_order + 1] = op.filename
      end
    else
      vim.api.nvim_buf_call(op.bufnr, function()
        if joined[op.bufnr] then
          pcall(vim.cmd, "undojoin")
        else
          -- Start a new undo block, so undoing the run never also takes back
          -- an edit made just before it.
          vim.cmd("let &l:undolevels = &l:undolevels")
        end
      end)
      local replacement = op.new_text:gsub("\n", "\0")
      ok = pcall(
        vim.api.nvim_buf_set_text,
        op.bufnr, op.lnum - 1, op.start_byte, op.lnum - 1, op.end_byte,
        vim.split(replacement, "\r", { plain = true })
      )
      if ok then joined[op.bufnr], buffer_targets[op.bufnr] = true, op.target end
    end
    if ok then
      applied = applied + 1
      applied_per_target[op.target] = (applied_per_target[op.target] or 0) + 1
      local change = changes[op.filename] or { bufnr = op.bufnr, lines = {}, line_structure_changed = false }
      change.lines[op.lnum] = true
      change.line_structure_changed = change.line_structure_changed or op.new_text:find("\r", 1, true) ~= nil
      changes[op.filename] = change
    else
      failed = failed + 1
    end
  end

  local journal, written = { files = {} }, 0
  for _, filename in ipairs(disk_order) do
    local target = disk_targets[filename]
    local stat, err = write_file(target)
    if stat then
      written = written + 1
      changes[filename].new_lines = target.lines
      table.insert(journal.files, {
        kind = "disk", filename = filename, original = target.original,
        size = stat.size, mtime_sec = stat.mtime.sec, mtime_nsec = stat.mtime.nsec,
      })
    else
      -- Nothing reached the file: report its edits as failed.
      local count = applied_per_target[target] or 0
      applied, failed = applied - count, failed + count
      changes[filename] = nil
      vim.notify(("search-replace: could not write %s: %s"):format(filename, err), vim.log.levels.ERROR)
    end
  end
  for bufnr, target in pairs(buffer_targets) do
    local was_written = false
    -- write = true also saves open buffers that had no unsaved changes before.
    if opts.write == true and not target.modified then
      was_written = pcall(vim.api.nvim_buf_call, bufnr, function() vim.cmd("silent keepalt update") end)
      if was_written then written = written + 1 end
    end
    table.insert(journal.files, {
      kind = "buffer", bufnr = bufnr, filename = vim.api.nvim_buf_get_name(bufnr),
      changedtick = vim.api.nvim_buf_get_changedtick(bufnr), written = was_written,
    })
  end
  if #journal.files > 0 then
    M.history[#M.history + 1] = journal
    if #M.history > M.history_limit then table.remove(M.history, 1) end
  end
  return applied, failed, changes, written
end

-- opts.write: false edits every file in a buffer (default); "unopened" edits
-- files without a loaded buffer directly on disk; true additionally writes
-- open buffers that had no unsaved changes.
function M.run(matches, pattern, replacement, global, opts)
  opts = opts or { write = false }
  local operations, failures = M.plan(matches, pattern, replacement, global, opts)
  -- On overlapping matches plan() returns nil and an error message.
  if not operations then return { applied = 0, stale = 0, failed = #matches, error = failures --[[@as string]] } end
  local applied, failed, changes, written = M.apply(operations, opts)
  return { applied = applied, stale = #failures, failed = failed, details = failures, changes = changes, written = written }
end

-- Revert the most recent run. Files changed since are left alone. Returns
-- the number of reverted and skipped files, or nil when there is nothing to undo.
function M.undo()
  local journal = table.remove(M.history)
  if not journal then return nil end
  local reverted, skipped = 0, {}
  for _, file in ipairs(journal.files) do
    if file.kind == "disk" then
      local stat = uv.fs_stat(file.filename)
      local bufnr = loaded_buffer(file.filename)
      -- A buffer opened since is fine as long as it has no unsaved edits.
      local unchanged = stat and stat.size == file.size and stat.mtime.sec == file.mtime_sec
        and stat.mtime.nsec == file.mtime_nsec and not (bufnr and vim.bo[bufnr].modified)
      local handle = unchanged and io.open(file.filename, "wb")
      if handle then
        handle:write(file.original)
        handle:close()
        if bufnr then pcall(vim.api.nvim_buf_call, bufnr, function() vim.cmd("silent edit") end) end
        reverted = reverted + 1
      else
        skipped[#skipped + 1] = file.filename
      end
    else
      local bufnr = file.bufnr
      local ok = vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr)
        and vim.api.nvim_buf_get_changedtick(bufnr) == file.changedtick
      if ok then
        ok = pcall(vim.api.nvim_buf_call, bufnr, function()
          vim.cmd("silent undo")
          if file.written then vim.cmd("silent keepalt update") end
        end)
      end
      if ok then reverted = reverted + 1 else skipped[#skipped + 1] = file.filename end
    end
  end
  return reverted, skipped
end

return M
