return {
  "neovim/nvim-lspconfig",
  event = { "BufReadPre", "BufNewFile" },
  config = function()
    vim.api.nvim_create_autocmd("LspAttach", {
      callback = function(args)
        local map = vim.keymap.set
        local buf = args.buf

        -- goto
        map("n", "gd", vim.lsp.buf.definition, { buffer = buf, desc = "Go to Definition" })
        map("n", "gD", vim.lsp.buf.declaration, { buffer = buf, desc = "Go to Declaration" })
        map("n", "gri", function()
          require("mini.extra").pickers.lsp(
            { scope = "implementation" },
            { source = { show = require("config.picker").show_files } }
          )
        end, { buffer = buf, desc = "Go to Implementation" })
        map("n", "gy", vim.lsp.buf.type_definition, { buffer = buf, desc = "Go to Type Definition" })
        map("n", "grr", function()
          require("mini.extra").pickers.lsp(
            { scope = "references" },
            { source = { show = require("config.picker").show_files } }
          )
        end, { buffer = buf, desc = "References" })

        -- hover / signature
        map("n", "K", vim.lsp.buf.hover, { buffer = buf, desc = "Hover" })
        map("n", "gK", vim.lsp.buf.signature_help, { buffer = buf, desc = "Signature Help" })
        map("i", "<C-k>", vim.lsp.buf.signature_help, { buffer = buf, desc = "Signature Help" })

        -- code
        map({ "n", "v" }, "<leader>ca", vim.lsp.buf.code_action, { buffer = buf, desc = "Code Action" })
        map("n", "<leader>cr", vim.lsp.buf.rename, { buffer = buf, desc = "Rename" })
        map("n", "<leader>cs", vim.lsp.buf.document_symbol, { buffer = buf, desc = "Document Symbols" })
        map("n", "<leader>cS", vim.lsp.buf.workspace_symbol, { buffer = buf, desc = "Workspace Symbols" })
        map({ "n", "x" }, "<leader>cf", function()
          require("conform").format()
        end, { buffer = buf, desc = "Format" })

        -- inlay hints toggle (nvim 0.10+)
        if vim.lsp.inlay_hint then
          map("n", "<leader>uh", function()
            vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled({ bufnr = buf }), { bufnr = buf })
          end, { buffer = buf, desc = "Toggle Inlay Hints" })
        end
      end,
    })

    vim.lsp.config.basedpyright = {
      filetypes = { "python" },
      root_markers = {
        "pyproject.toml", "setup.py", "setup.cfg", "requirements.txt",
        "Pipfile", "pyrightconfig.json", ".git",
      },
      settings = {
        basedpyright = {
          analysis = {
            autoSearchPaths = true,
            diagnosticMode = "openFilesOnly",
            useLibraryCodeForTypes = true,
          },
        },
      },
    }
    vim.lsp.enable("basedpyright")

    vim.lsp.config.lua_ls = {
      filetypes = { "lua" },
      root_markers = { ".luarc.json", ".luarc.jsonc", ".git" },
      settings = {
        Lua = {
          runtime = { version = "LuaJIT" },
          diagnostics = { globals = { "vim" } },
          workspace = {
            library = vim.api.nvim_get_runtime_file("", true),
            checkThirdParty = false,
          },
        },
      },
    }
    vim.lsp.enable("lua_ls")

    vim.lsp.config.yamlls = {
      filetypes = { "yaml" },
      root_markers = { "Chart.yaml", "kustomization.yaml", ".git" },
      settings = {
        yaml = {
          schemaStore = { enable = true },
        },
      },
    }
    vim.lsp.enable("yamlls")

    vim.lsp.config.helm_ls = {
      cmd = { "helm_ls", "serve" },
      filetypes = { "helm", "yaml.helm-values" },
      root_markers = { "Chart.yaml" },
      settings = {
        ["helm-ls"] = {
          yamlls = {
            enabled = true,
            path = "yaml-language-server",
            config = {
              schemas = { kubernetes = "templates/**" },
              completion = true,
              hover = true,
            },
          },
        },
      },
    }
    vim.lsp.enable("helm_ls")
  end,
}
