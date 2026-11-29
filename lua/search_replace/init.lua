local M = {}

function M.setup(opts)
  require("search_replace.config").setup(opts)
end

-- Revert the most recent replacement run (every file it changed, unless a
-- file was changed again since). Returns false when there was nothing to undo.
function M.undo()
  local reverted, skipped = require("search_replace.transaction").undo()
  if not reverted then
    vim.notify("search-replace: nothing to undo", vim.log.levels.INFO)
    return false
  end
  local message = ("Reverted %d file%s"):format(reverted, reverted == 1 and "" or "s")
  if #skipped > 0 then
    local names = vim.tbl_map(function(name) return vim.fn.fnamemodify(name, ":~:.") end, skipped)
    message = message .. (", skipped %d changed since: %s"):format(#skipped, table.concat(names, ", "))
  end
  vim.notify(message, #skipped > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
  return true
end

function M.open(opts)
  return require("search_replace.picker").open(opts)
end

return M
