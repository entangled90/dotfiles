return {
  "esmuellert/codediff.nvim",
  cmd = "CodeDiff",
  keys = {
    {
      "<leader>gc",
      function() require("config.codediff_commits").pick() end,
      desc = "Diff Commit (picker)",
    },
    {
      "<leader>gC",
      function() require("config.codediff_commits").pick({ path = true }) end,
      desc = "Diff Commit (current file)",
    },
  },
  opts = {
    highlights = {
      -- tokyonight storm's DiffAdd (#2b485a) is too close to Normal (#24283b),
      -- so added lines were indistinguishable from unchanged ones.
      line_insert = "#2b5c46",
      line_delete = "#5c2b3c",
      -- Brighter tint for the characters that actually changed.
      char_insert = "#3d7d5e",
      char_delete = "#7d3d52",
    },
    explorer = {
      view_mode = "tree",
      auto_open_on_cursor = true,
      line_stat = {
        enabled = true,
      },
    },
  },
}
