# Review inbox

Linux-first, worktree-local review comments shared between Neovim and the Pi agent.

## Flow

1. In Neovim, use `:ReviewComment` or `<leader>rc` to add a draft comment at the current line. A visual selection records its line range and excerpt.
2. Add comments across as many files as needed. Drafts are stored under `<worktree>/.review-inbox/drafts/current/`, with one JSON file per source path.
3. Use `:ReviewSubmit` or `<leader>rs`. Neovim atomically renames the entire draft directory into `ready/<batch-id>/` on the same filesystem.
4. The Pi extension watches `ready/` with Node's Linux filesystem watcher (inotify via libuv), scans the complete batch, and sends all comments in it as one user message. It writes `_status.json` as `sent-to-agent` after enqueueing, then changes it to `done` when Pi settles after processing the queued feedback. A startup scan and a low-frequency recovery scan cover missed notifications.

The extension is installed globally by `stow pi` from the dotfiles root. Reload Pi extensions with `/reload`, or restart Pi.

## Data layout

```text
.review-inbox/
  drafts/
    current/
      _batch.json
      <sha256-of-worktree-relative-path>.json
  ready/
    <batch-id>/
      _batch.json
      _status.json               # sent-to-agent, then done
      <sha256-of-worktree-relative-path>.json
```

Each source file's JSON stores its relative path and an array of comments (stable ID, 1-based line range, CodeDiff side, selected excerpt, text, and timestamp). Batch contents are immutable after publication; `_status.json` is the mutable delivery/processing state. Completed batches remain in `ready/` for 24 hours after being marked `done`, then are removed during a startup or recovery scan. `sent-to-agent` and `queued` batches are never removed automatically. If Pi exits after delivery but before settling, the batch remains `sent-to-agent`; if the run is aborted, it returns to `queued` and is eligible for a new Pi session rather than being marked done. The inbox is worktree-local, so linked worktrees do not share comment batches.

The inbox is intentionally not added to Git's ignore rules automatically. Add `/.review-inbox/` to the repository's `.git/info/exclude` if you do not want drafts and submitted batches to appear as untracked files. In linked worktrees, Git may share that exclude file across the worktrees.

For the first version, use one reviewer Neovim and one Pi session per worktree. The extension also records batch IDs in Pi session history for recovery. A crash in the narrow window between enqueueing a user message and persisting its status can still cause at-least-once redelivery; the agent is told to check the batch ID before repeating work. Global claiming between multiple concurrent Pi sessions is not implemented.

# IntelliJ language server (`intellij-lsp.ts`)

One tool, `ij_lsp`, backed by JetBrains' `intellij-server` bundle — the same server
`JetBrains/intellij-lsp.nvim` uses in Neovim. Java and Kotlin only.

```text
pi ──stdio JSON-RPC──> bin/lsp-router ──tcp──> intellij-server (one per workspace, shared)
```

The router starts a server per workspace on first use and routes later clients to it, so the
expensive part — build-tool import plus indexing — is paid once per project, not once per call.
Clients live for the session; `/ij-lsp status` lists them, `/ij-lsp stop` closes them, and
`session_shutdown` closes them too. The server itself idles out.

Actions (`line`/`column` are 1-based; `column` defaults to 1):

| Action | Needs a position | Answers |
|---|---|---|
| `definition` | yes | where the symbol under the cursor is declared |
| `references` | yes | every use, `includeDeclaration` defaults to true |
| `hover` | yes | resolved signature, annotations and docs |
| `implementations` | yes | implementations of the method or type |
| `symbols` | no | the file's symbols, or `query` searches workspace symbols |
| `diagnostics` | no | the project's own compiler errors and warnings |

The first call on a cold project imports and indexes it: minutes on a large build, and the tool
reports that as progress rather than timing out. Later calls are fast.

Bundle and overrides (all optional):

- `INTELLIJ_SERVER_BUNDLE`: bundle root, default `~/.local/share/intellij-server/current`
- `INTELLIJ_SERVER_SDK`: JDK home for projects that configure none
- `INTELLIJ_SERVER_CACHE`: parent of the server's per-workspace system path

The server is a separate JetBrains product under its own EULA; licensing lives in
`~/.config/JetBrains/IntelliJServer` (`intellij-server license status`).
