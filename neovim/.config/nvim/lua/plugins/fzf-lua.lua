return {
  "ibhagwan/fzf-lua",
  lazy = true,
  keys = {
    {
      "<leader><leader>",
      function()
        require("fzf-lua").oldfiles({ cwd_only = false })
      end,
      desc = "Recent Files",
    },
  },
}
