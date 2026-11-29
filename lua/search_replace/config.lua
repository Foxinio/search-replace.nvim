local M = {}

M.defaults = {
  search = { debounce = 100, max_results = 5000, hidden = false, ignored = false, globs = {}, args = {}, command = nil },
  preview = { context = 3 },
  -- Characters of the line shown on each side of a match in the results list.
  display = { context = 40 },
  replace = {
    -- Ask before replacing every result (nothing selected) when that touches
    -- more than one file or at least `confirm_threshold` occurrences.
    confirm = true,
    confirm_threshold = 50,
  },
  mappings = {
    i = {
      change_root = "<C-s>", -- insert and normal mode
      edit_search_args = "<C-a>", -- insert and normal mode
      replace_current = "<CR>",
      toggle_selection = "<Tab>",
      -- <C-y> "accepts" like in the completion menu. <C-r> stays free for
      -- inserting registers and Telescope's <C-r><C-w> family.
      replace_selected_or_all = "<C-y>",
    },
    n = {
      replace_current = "<CR>",
      toggle_selection = "<Tab>",
      replace_selected_or_all = "<C-y>",
    },
  },
}

M.values = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.values = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
end

return M
