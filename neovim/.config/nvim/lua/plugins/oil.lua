return {
  "stevearc/oil.nvim",
  cmd = { "Oil" },
  keys = {
    { "<leader>o", "<cmd>Oil<cr>", desc = "Oil (File Explorer)" },
  },
  opts = {
    view_options = {
      show_hidden = true,
    },
  },
}
