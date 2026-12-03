-- JetBrains' official IntelliJ language server for Java and Kotlin.
--
-- The `intellij-server` bundle is installed outside the plugin, in
-- ~/.local/share/intellij-server (see README.md, "Java / Kotlin: IntelliJ language server"), so the same server can
-- also be driven from other clients. `current` points at the extracted version.
--
-- Deliberately NOT lazy-loaded on `ft = { 'java', 'kotlin' }`: the server imports the
-- project from its build file (pom.xml, build.gradle.kts) before any source file is
-- open, and that only happens when the plugin is loaded at startup. With no build file
-- and no java/kotlin buffer, no server starts.
--
-- Note: the bundle is a separate JetBrains product under its own EULA, free for a
-- 30-day trial and requiring an IntelliJ IDEA Ultimate subscription afterwards.
-- `:IntellijLspLicense` handles trial / JetBrains Account / activation code.
return {
  "JetBrains/intellij-lsp.nvim",
  dependencies = { "mfussenegger/nvim-dap" }, -- optional: run and debug
  opts = {
    server_path = vim.fn.expand("~/.local/share/intellij-server/current/bin/intellij-server"),
    server_download = false, -- installed by hand; the plugin never fetches a bundle
    -- accept_eula is left unset on purpose: the EULA is accepted once, interactively.
    region = "europe",
    data_sharing = "none",

    -- Completion stays blink.cmp's job; without these the plugin would also open its
    -- own menu on ".", add 'menuone,fuzzy' to 'completeopt' and remap <CR>.
    autotrigger = false,
    word_triggers = false,
    completeopt = false,
    enter_accepts_completion = false,
    signature_help = false, -- blink.cmp does signature help (signature.enabled = true)

    -- "<leader>b" is a mini.clue group here and "<leader>r" is free, so the plugin's
    -- maps (<localleader>rr, <localleader>rt, <localleader>b, ...) live under
    -- maplocalleader (backslash) instead of clobbering the space-leader tree.
    keymaps = { prefix = "<localleader>" },

    colorscheme = false, -- keep tokyonight; the bundled islands-dark would win
    format_on_save = false, -- conform.nvim formats on its own
    -- Only for projects that configure no JDK of their own (gradle/maven toolchains win).
    default_sdk = "/usr/lib/jvm/java-21-temurin-jdk",
  },
}
