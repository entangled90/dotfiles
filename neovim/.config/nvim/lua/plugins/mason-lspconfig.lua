return {
  "williamboman/mason-lspconfig.nvim",
  dependencies = { "mason.nvim" },
  config = function()
    require("mason-lspconfig").setup({
      ensure_installed = { "basedpyright", "lua_ls", "yamlls", "helm_ls" },
      auto_install = true,
    })
  end,
}
