return {
  "nvim-treesitter/nvim-treesitter",
  build = ":TSUpdate",
  event = { "BufReadPre", "BufNewFile" },
  config = function()
    require("nvim-treesitter").setup({
      ensure_installed = {
        "bash", "elixir", "go", "java", "javascript", "json",
        "kotlin", "lua", "markdown", "markdown_inline", "python",
        "regex", "toml", "typescript", "vim", "vimdoc", "yaml",
      },
    })
  end,
}
