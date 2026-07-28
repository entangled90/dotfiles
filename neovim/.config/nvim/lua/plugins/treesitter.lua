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
  end,
}
