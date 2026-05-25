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
    -- install missing parsers on startup
    local ts = require("nvim-treesitter")
    local installed = ts.get_installed()
    local missing = vim.tbl_filter(function(p)
      return not vim.tbl_contains(installed, p)
    end, languages)
    if #missing > 0 then
      ts.install(missing)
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
