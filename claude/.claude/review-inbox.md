# Claude Code review inbox

Claude Code shares the Neovim review inbox at `<worktree>/.review-inbox/ready/<batch-id>/`.

A global `UserPromptSubmit` hook validates ready batches and adds them as `additionalContext` to the next user prompt in that worktree. Unlike the Pi watcher, this does not wake an idle Claude Code session. After the hook output is accepted, it marks each batch `sent-to-agent`; a `Stop` hook marks the active batch `done` when Claude finishes the turn. Neovim hides `done` batches. Hook runs are serialized with Linux `flock`, and delivery is deduplicated per Claude session using markers under `~/.claude/review-inbox-delivered/`.

To bound hook latency and prompt size, one prompt scans at most eight ready batches in rotating order, inspects at most 2 MiB of batch JSON, and includes at most five batches and 192 KiB of context. The hook supports up to 1,000 ready batches and stops with a warning above that; archive old batches to continue. A single batch is limited to 256 KiB, 100 source files, and 100 comments. Oversized or invalid batches stay in `ready/` and are reported by the hook.

Install the hook script with `stow claude` from the dotfiles root. The matching `UserPromptSubmit` and `Stop` hook entries are registered in `~/.claude/settings.json`; restart Claude Code after installing or changing hook settings.

The hook is worktree-specific and does nothing when there are no eligible batches. Batches already marked `sent-to-agent` or `done` are not injected into another Claude session. A crash before status persistence may still cause at-least-once redelivery. Avoid running multiple agent runtimes on the same inbox.
