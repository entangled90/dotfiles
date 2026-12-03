# 💤 LazyVim

A starter template for [LazyVim](https://github.com/LazyVim/LazyVim).
Refer to the [documentation](https://lazyvim.github.io/installation) to get started.

## Review inbox

- `<leader>rc`: draft a comment on the current line or visual selection.
- `<leader>rv`: open the current worktree's review inbox in a floating window. Rows show `draft`, `queued`, or `sent`; press `<Enter>` to jump to the source, `q` or `<Esc>` to close.
- Click the subtle `›` gutter marker beside a comment to open the list focused on it.
- `<leader>rs`: atomically submit the draft batch.

The popup includes drafts and ready batches that are queued or sent to the agent. Batches marked `done` in `_status.json` are hidden; status changes refresh the popup and gutter markers automatically.

## CodeDiff commit picker

- `<leader>gc`: pick a commit of the current branch and diff it. The base revision is detected (`main`, `master`, `origin/main`, then the branch upstream).
- `<leader>gC`: same picker, limited to commits touching the current file.

The picker always starts with two entries above the commits: `ALL` opens the branch diff (`:CodeDiff main...`, merge-base vs working tree) and `UNCOMMITTED` opens `:CodeDiff` for staged, unstaged and untracked changes. `ALL` is omitted when the branch has no commits on top of its base, so `UNCOMMITTED` leads instead.

The picker's preview pane lists the changed files of the highlighted entry as a tree with per-file line stats and git status letters (`A`/`M`/`D`/`R`/`U` for untracked). Single-child directory chains are collapsed (`dist/src/main/`), the way VS Code's explorer does it. Choosing a commit runs `:CodeDiff <parent> <commit>`, so root commits are diffed against the empty tree.

Prefer the built-in panel when you want to browse files commit by commit: `:CodeDiff history origin/main..HEAD --base origin/main`.

## Java / Kotlin: IntelliJ language server

`JetBrains/intellij-lsp.nvim` drives JetBrains' own `intellij-server` bundle, which replaces nbjj
(the old `FileType java` autocmd is commented out in `lua/config/autocmds.lua`). Plugin spec:
`lua/plugins/intellij-lsp.lua`.

The bundle is installed outside the plugin so other clients can use the same server:

```sh
# linux x86_64, version pinned to 271.2085.0 (sha256 fb4fbac7…3a4f7e4)
cd ~/.local/share/intellij-server
curl -fLO https://download.jetbrains.com/language-server/intellij-server/271.2085.0/intellij-server-271.2085.0.tar.gz
sha256sum intellij-server-271.2085.0.tar.gz
mkdir -p 271.2085.0 && tar -xzf intellij-server-271.2085.0.tar.gz -C 271.2085.0
ln -sfn 271.2085.0/intellij-server-2027.1 current
```

`current/bin/intellij-server` is what `server_path` points at; `server_download = false` keeps the
plugin from fetching its own copy. Licensing lives in `~/.config/JetBrains/IntelliJServer`
(`intellij-server license status`): the Camunda IDEA Ultimate subscription covers it, so no trial
is needed.

What changed from nbjj: no autocmd, the plugin starts the server itself and imports the project from
`pom.xml` / `settings.gradle.kts` before the first buffer opens. Completion stays blink.cmp's job
(`autotrigger`, `word_triggers`, `completeopt`, `enter_accepts_completion` are off), the bundled
islands-dark colorscheme is off so tokyonight wins, and the plugin's own maps sit under
`maplocalleader` (`\rr` run, `\rt` run test, `\rd` debug, `\dt` debug test, `\b` breakpoint,
`\ts`/`\tu` type hierarchy, `\ci`/`\co` call hierarchy, `\ws` workspace symbols) because
`<leader>b` is a mini.clue group here.

Commands: `:checkhealth intellij-lsp`, `:IntellijLspLicense`, `:IntellijLspOutput`,
`:IntellijLspFormat`, `:IntellijGitStatus`, `:IntellijGitDiff`, `:IntellijGitLog`,
`:IntellijGitBranches`, `:IntellijLspClearCache`.

IntelliJ's Maven importer shells out to `mvn`, so `mvn` on `PATH` must be the real Maven: a
`systemd-run --user` wrapper there makes the import fail, which silently leaves the project without
a module (no diagnostics, weaker navigation). The `mvn` wrapper that used to sit in
`~/.local/bin/mvn` is gone for that reason; `~/.local/bin/mvnd` still has the same shape.

The same server is exposed to pi as the `ij_lsp` tool, see
`pi/.pi/agent/extensions/README.md`.
