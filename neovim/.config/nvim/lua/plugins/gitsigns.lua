return {
  "lewis6991/gitsigns.nvim",
  event = { "BufReadPre", "BufNewFile" },
  opts = {
    signs = {
      add = { text = "▎" },
      change = { text = "▎" },
      delete = { text = "▏" },
      topdelete = { text = "▔" },
      changedelete = { text = "▎" },
      untracked = { text = "░" },
    },

    on_attach = function(bufnr)
      local gs = package.loaded.gitsigns

      local function map(mode, lhs, rhs, desc)
        vim.keymap.set(mode, lhs, rhs, {
          buffer = bufnr,
          desc = desc,
        })
      end

      map("n", "<leader>gb", gs.blame_line, "Blame Current Line")
      map("n", "<leader>gB", function()
        gs.blame_line({ full = true })
      end, "Blame Current Line Fully")
      map("n", "<leader>gp", gs.preview_hunk, "Preview Git Hunk")
      map("n", "<leader>gD", gs.diffthis, "Diff Current File")
      map("n", "<leader>gs", gs.stage_hunk, "Stage Git Hunk")
      map("n", "<leader>gu", gs.undo_stage_hunk, "Undo Stage Hunk")
      map("n", "<leader>gR", gs.reset_hunk, "Reset Git Hunk")
    end,
  },
}
