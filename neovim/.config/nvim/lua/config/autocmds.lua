-- highlight on yank
vim.api.nvim_create_autocmd("TextYankPost", {
  callback = function()
    vim.highlight.on_yank()
  end,
})
vim.api.nvim_create_autocmd("FileType", {
  pattern = "java",
  callback = function()
    local root_dir = vim.fs.dirname(vim.fs.find({ "settings.gradle.kts", ".git" }, { upward = true })[1])
    if not root_dir then
      return
    end
    vim.lsp.start({
      name = "nbjj",
      cmd = { "/home/carlosana/workspace/opensource/nbjj/lsp-server/nbjj-lsp.sh", "--trace", "--verbose" },
      root_dir = root_dir,
    })
  end,
})
