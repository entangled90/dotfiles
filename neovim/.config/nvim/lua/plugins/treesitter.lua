return {
  "nvim-treesitter/nvim-treesitter",
  build = ":TSUpdate",
  event = { "BufReadPre", "BufNewFile" },
  config = function()
    require("nvim-treesitter").setup()
    require("nvim-treesitter").install({
      "bash", "elixir", "go", "java", "javascript", "json",
      "kotlin", "lua", "markdown", "markdown_inline", "python",
      "regex", "toml", "typescript", "vim", "vimdoc", "yaml", "helm",
    })

    -- nvim-treesitter no longer enables Tree-sitter features automatically.
    -- Start a parser when one is available, then use its fold queries.
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "*",
      callback = function(args)
        local ok = pcall(vim.treesitter.start, args.buf)
        if ok then
          vim.wo.foldmethod = "expr"
          vim.wo.foldexpr = "v:lua.vim.treesitter.foldexpr()"
        end
      end,
    })
  end,
}
