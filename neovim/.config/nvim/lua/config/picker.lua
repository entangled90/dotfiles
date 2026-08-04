local M = {}

local function fit_path_to_width(path, width)
  if vim.fn.strdisplaywidth(path) <= width then return path end

  local chars = vim.fn.strchars(path)
  local keep_width = math.max(width - 1, 0)
  local start = chars
  local used_width = 0

  while start > 0 do
    local char = vim.fn.strcharpart(path, start - 1, 1)
    local char_width = vim.fn.strdisplaywidth(char)
    if used_width + char_width > keep_width then break end
    used_width = used_width + char_width
    start = start - 1
  end

  return "…" .. vim.fn.strcharpart(path, start, chars - start)
end

function M.show_files(buf_id, items, query)
  local win_id = vim.fn.bufwinid(buf_id)
  local width = win_id == -1 and vim.o.columns or vim.api.nvim_win_get_width(win_id)
  local max_path_width = math.max(width - 4, 1)

  local display_items = vim.tbl_map(function(item)
    local text = type(item) == "string" and item or item.text
    local display_text = fit_path_to_width(text, max_path_width)

    if type(item) == "table" then
      return vim.tbl_extend("force", item, { text = display_text })
    end

    return { path = item, text = display_text }
  end, items)

  require("mini.pick").default_show(buf_id, display_items, query, { show_icons = true })
end

return M
