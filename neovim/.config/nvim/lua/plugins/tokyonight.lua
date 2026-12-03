return {
  "folke/tokyonight.nvim",
  lazy = false,
  priority = 1000,
  opts = {
    style = "storm",
    on_highlights = function(hl, colors)
      -- Default comment (#565f89) is too dim to read; use the palette's fg_dark.
      hl.Comment = { fg = colors.fg_dark, italic = true }
    end,
  },
  config = function(_, opts)
    require("tokyonight").setup(opts)
    vim.cmd.colorscheme("tokyonight")
  end,
}
