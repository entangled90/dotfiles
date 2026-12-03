-- highlight on yank
vim.api.nvim_create_autocmd("TextYankPost", {
  callback = function()
    vim.highlight.on_yank()
  end,
})
-- nbjj is disabled; java/kotlin go to the JetBrains IntelliJ server instead
-- (lua/plugins/intellij-lsp.lua). Kept here for an easy switch back.
--
-- nbjj: project root comes from the java buffer being opened, not from the cwd.
-- vim.fs.find defaults to uv.cwd(), which attached a worktree file to the
-- monorepo root (and any java file opened from ~/dotfiles to ~/dotfiles).
-- .git first: vim.fs.root returns the closest marker, and nested
-- settings.gradle.kts files exist (camunda's gradle/build-logic, nbjj's
-- gradle-plugin), so they would win over the repository root.
--
-- vim.api.nvim_create_autocmd("FileType", {
--   pattern = "java",
--   callback = function(args)
--     local name = vim.api.nvim_buf_get_name(args.buf)
--     local start = name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd()
--     local root_dir = vim.fs.root(start, ".git") or vim.fs.root(start, "settings.gradle.kts")
--     if not root_dir then
--       return
--     end
--     vim.lsp.start({
--       name = "nbjj",
--       -- The server logs to stderr and nvim copies that into lsp.log. At the
--       -- default INFO level every didChange is logged with the whole buffer
--       -- text, which grew lsp.log to ~900 MB. WARN keeps real problems only;
--       -- the server also writes its own log to /tmp/nbjj-lsp.log.
--       cmd = { vim.fn.expand("~/workspace/opensource/nbjj/lsp-server/nbjj-lsp.sh"), "-Dnbjj.log.level=WARN" },
--       root_dir = root_dir,
--     })
--   end,
-- })
