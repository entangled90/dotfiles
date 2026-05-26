local languages = {
  "bash", "elixir", "go", "java", "javascript", "json",
  "kotlin", "lua", "markdown", "markdown_inline", "python",
  "regex", "toml", "typescript", "vim", "vimdoc", "yaml",
}

return {
  "nvim-treesitter/nvim-treesitter",
  build = ":TSUpdate",
  event = { "BufReadPre", "BufNewFile" },
  config = function()
    -- workaround: Neovim 0.12 get_range crashes on stale nodes
    -- https://github.com/nvim-treesitter/nvim-treesitter/issues
    local orig_get_range = vim.treesitter.get_range
    vim.treesitter.get_range = function(node, ...)
      if not node then
        return { 0, 0, 0, 0 }
      end
      local ok, result = pcall(orig_get_range, node, ...)
      if ok then
        return result
      end
      return { 0, 0, 0, 0 }
    end

    -- install missing parsers on startup
    local installed = require("nvim-treesitter.info").installed_parsers()
    local missing = vim.tbl_filter(function(p)
      return not vim.tbl_contains(installed, p)
    end, languages)
    if #missing > 0 then
      vim.cmd("TSInstallSync " .. table.concat(missing, " "))
    end

    -- treesitter-based indentation
    vim.api.nvim_create_autocmd("FileType", {
      callback = function()
        if pcall(vim.treesitter.get_parser, 0) then
          vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
        end
      end,
    })
  end,
}
