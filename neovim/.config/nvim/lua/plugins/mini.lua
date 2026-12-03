return {
  {
    "nvim-mini/mini.icons",
    lazy = true,
    opts = {},
    init = function()
      package.preload["nvim-web-devicons"] = function()
        require("mini.icons").mock_nvim_web_devicons()
        return package.loaded["nvim-web-devicons"]
      end
    end,
  },
  {
    "nvim-mini/mini.files",
    version = false,
    opts = {
      windows = {
        preview = true,
        width_preview = 60,
      },
    },
    keys = {
      { "<leader>e", function() require("mini.files").open() end, desc = "File Explorer" },
      { "<leader>E", function() require("mini.files").open(vim.api.nvim_buf_get_name(0), false) end, desc = "Explorer Here" },
      { "<leader>o", function() require("mini.files").open(vim.api.nvim_buf_get_name(0), false) end, desc = "Explorer Here" },
    },
  },
  {
    "nvim-mini/mini.diff",
    event = { "BufReadPre", "BufNewFile" },
    opts = {
      view = {
        style = "sign",
        signs = { add = "▎", change = "▎", delete = "▏" },
      },
      mappings = {
        goto_next_hunk = "]h",
        goto_prev_hunk = "[h",
        textobject = "ih",
      },
    },
    keys = {
      { "<leader>gd", function() require("mini.diff").toggle_overlay() end, desc = "Diff Overlay" },
    },
  },
  {
    "nvim-mini/mini.nvim",
    version = false,
    event = { "BufReadPre", "BufNewFile" },
    opts = {},
    keys = {
      {
        "<leader>ga",
        function()
          local file = vim.api.nvim_buf_get_name(0)
          local root = vim.fs.root(file, ".git")
          if not root then
            vim.notify("File is not in a Git repository", vim.log.levels.WARN)
            return
          end

          local relative = vim.fs.relpath(root, file)
          if not relative then
            vim.notify("Could not determine Git-relative file path", vim.log.levels.WARN)
            return
          end

          vim.cmd("leftabove vertical Git blame --incremental --date=short --abbrev=7 --no-show-name -- " .. vim.fn.fnameescape(relative))
        end,
        desc = "Git Annotate File",
      },
      { "<leader>gL", "<cmd>Git log --oneline --decorate --graph --all<cr>", desc = "Git Log" },
      { "<leader>gS", "<cmd>Git status --short<cr>", desc = "Git Status" },
    },
    config = function(_, opts)
      require("mini.git").setup(opts)
      vim.api.nvim_create_autocmd("User", {
        pattern = "MiniGitCommandSplit",
        callback = function(args)
          if args.data.git_subcommand ~= "blame" then return end

          local source_win = args.data.win_source
          vim.wo.wrap = false
          vim.fn.winrestview({ topline = vim.fn.line("w0", source_win) })
          vim.api.nvim_win_set_cursor(0, { vim.fn.line(".", source_win), 0 })
          vim.wo[source_win].scrollbind, vim.wo.scrollbind = true, true
        end,
      })
    end,
  },
  {
    "nvim-mini/mini.pick",
    version = false,
    init = function()
      -- Make rg-backed pickers include hidden files while respecting ignore rules.
      vim.env.RIPGREP_CONFIG_PATH = vim.fn.stdpath("config") .. "/ripgrep.conf"
    end,
    opts = {},
    keys = {
      { "<leader><leader>", function()
        local cwd = vim.fn.getcwd()
        require("mini.pick").start({
          source = {
            name = "oldfiles",
            cwd = cwd,
            items = vim.tbl_map(function(f) return { path = f, text = f } end,
              vim.tbl_filter(function(f) return f:find(cwd, 1, true) == 1 end, vim.v.oldfiles)),
            show = require("config.picker").show_files,
          },
        })
      end, desc = "Recent Files" },
      { "ff", function()
        require("mini.pick").builtin.files({}, { source = { show = require("config.picker").show_files } })
      end, desc = "Find Files" },
      { "fg", function() require("mini.pick").builtin.grep_live() end, desc = "Live Grep" },
    },
  },
  {
    "nvim-mini/mini.extra",
    version = false,
    dependencies = { "nvim-mini/mini.pick" },
    opts = {},
  },
  {
    "nvim-mini/mini.clue",
    version = false,
    config = function()
      local miniclue = require("mini.clue")
      miniclue.setup({
        triggers = {
          { mode = "n", keys = "<leader>" },
          { mode = "x", keys = "<leader>" },
          { mode = "n", keys = "g" },
          { mode = "x", keys = "g" },
          { mode = "n", keys = "]" },
          { mode = "n", keys = "[" },
          { mode = "n", keys = "z" },
          { mode = "n", keys = "Z" },
          { mode = "n", keys = "'" },
          { mode = "n", keys = "`" },
          { mode = "n", keys = '"' },
          { mode = "i", keys = "<C-x>" },
        },
        clues = {
          miniclue.gen_clues.builtin_completion(),
          miniclue.gen_clues.g(),
          miniclue.gen_clues.z(),
          miniclue.gen_clues.registers(),

          { mode = "n", keys = "<leader><tab>", desc = "Tabs" },
          { mode = "n", keys = "<leader>b", desc = "Buffer" },
          { mode = "n", keys = "<leader>c", desc = "Code" },
          { mode = "n", keys = "<leader>f", desc = "File" },
          { mode = "n", keys = "<leader>g", desc = "Git" },
          { mode = "n", keys = "<leader>q", desc = "Quit" },
          { mode = "n", keys = "<leader>u", desc = "UI" },
          { mode = "n", keys = "<leader>w", desc = "Windows" },
          { mode = "n", keys = "<leader>x", desc = "Diagnostics" },
          { mode = "n", keys = "]", desc = "Next" },
          { mode = "n", keys = "[", desc = "Prev" },
          { mode = "n", keys = "g", desc = "Goto" },
        },
        window = {
          border = "rounded",
          delay = 100,
        },
      })
    end,
  },
  {
    "nvim-mini/mini.indentscope",
    opts = {
      symbol = "│",
      options = { try_as_bytes = false },
    },
    init = function()
      vim.api.nvim_create_autocmd("FileType", {
        pattern = { "help", "lazy", "mason", "notify", "checkhealth", "minifiles", "minipick" },
        callback = function(args)
          vim.b[args.buf].miniindentscope_disable = true
        end,
      })
    end,
  },
  {
    "nvim-mini/mini.notify",
    opts = {},
  },
}
