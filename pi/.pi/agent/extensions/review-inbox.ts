import { createHash } from "node:crypto";
import { watch } from "node:fs";
import { lstat, mkdir, readFile, readdir, realpath, rename, rm, unlink, writeFile } from "node:fs/promises";
import { basename, join, posix } from "node:path";

const INBOX_DIR = ".review-inbox";
const READY_DIR = "ready";
const SCHEMA_VERSION = 1;
const MAX_JSON_BYTES = 1024 * 1024;
const MAX_COMMENT_LENGTH = 16_000;
const DONE_RETENTION_MS = 24 * 60 * 60 * 1000;
const SEEN_ENTRY = "review-inbox-delivered";

function hashPath(relativePath) {
  return createHash("sha256").update(relativePath).digest("hex");
}

function isSafeRelativePath(value) {
  if (typeof value !== "string" || value.length === 0 || posix.isAbsolute(value)) return false;
  const normalized = posix.normalize(value);
  return normalized === value && normalized !== "." && normalized !== ".." && !normalized.startsWith("../");
}

function messageText(content) {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content.filter((block) => block?.type === "text").map((block) => block.text).join("\n");
}

function isComment(comment) {
  return (
    comment &&
    typeof comment.id === "string" &&
    typeof comment.body === "string" &&
    comment.body.trim().length > 0 &&
    comment.body.length <= MAX_COMMENT_LENGTH &&
    Number.isInteger(comment.startLine) &&
    Number.isInteger(comment.endLine) &&
    // CodeDiff uses 0/0 for file-level comments with no line anchor.
    ((comment.startLine === 0 && comment.endLine === 0) ||
      (comment.startLine >= 1 && comment.endLine >= comment.startLine)) &&
    (comment.side === "old" || comment.side === "new")
  );
}

async function readBatchStatus(batchDir, batchId, worktreeRoot) {
  const statusPath = join(batchDir, "_status.json");
  let statusInfo;
  try {
    statusInfo = await lstat(statusPath);
  } catch (error) {
    if (error.code === "ENOENT") return undefined;
    throw error;
  }
  if (!statusInfo.isFile() || statusInfo.isSymbolicLink()) {
    throw new Error("batch status is not a regular file");
  }
  if (statusInfo.size > 4096) throw new Error("batch status exceeds the 4 KiB limit");

  const status = JSON.parse(await readFile(statusPath, "utf8"));
  if (
    status.schemaVersion !== SCHEMA_VERSION ||
    status.batchId !== batchId ||
    status.worktreeRoot !== worktreeRoot ||
    !["queued", "sent-to-agent", "done"].includes(status.status) ||
    (status.abortedSessionId !== undefined && typeof status.abortedSessionId !== "string") ||
    typeof status.updatedAt !== "string" ||
    !Number.isFinite(Date.parse(status.updatedAt))
  ) {
    throw new Error("batch status does not match this worktree or has an invalid state");
  }
  return status;
}

async function writeBatchStatus(batchDir, batchId, worktreeRoot, state, extra = {}) {
  const current = await readBatchStatus(batchDir, batchId, worktreeRoot);
  if (current?.status === "done" || current?.status === state) return current;

  const statusPath = join(batchDir, "_status.json");
  const tempPath = `${statusPath}.tmp-${process.pid}-${Date.now()}`;
  const status = {
    schemaVersion: SCHEMA_VERSION,
    batchId,
    worktreeRoot,
    status: state,
    ...extra,
    updatedAt: new Date().toISOString(),
  };
  try {
    await writeFile(tempPath, `${JSON.stringify(status)}\n`, { flag: "wx", mode: 0o600 });
    await rename(tempPath, statusPath);
    return status;
  } catch (error) {
    try {
      await unlink(tempPath);
    } catch {}
    throw error;
  }
}

async function writeTrackedStatus(statusWrites, batchDir, batchId, worktreeRoot, state, extra) {
  const previous = statusWrites.get(batchId) ?? Promise.resolve();
  const write = previous
    .catch(() => {})
    .then(() => writeBatchStatus(batchDir, batchId, worktreeRoot, state, extra));
  statusWrites.set(batchId, write);
  try {
    return await write;
  } finally {
    if (statusWrites.get(batchId) === write) statusWrites.delete(batchId);
  }
}

async function readBatch(batchDir, batchId, worktreeRoot) {
  const batchInfo = await lstat(batchDir);
  if (!batchInfo.isDirectory() || batchInfo.isSymbolicLink()) {
    throw new Error("batch path is not a real directory");
  }
  const manifestPath = join(batchDir, "_batch.json");
  const manifestInfo = await lstat(manifestPath);
  if (!manifestInfo.isFile() || manifestInfo.isSymbolicLink()) {
    throw new Error("batch manifest is not a regular file");
  }
  const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
  if (
    manifest.schemaVersion !== SCHEMA_VERSION ||
    manifest.batchId !== batchId ||
    manifest.worktreeRoot !== worktreeRoot
  ) {
    throw new Error("batch manifest does not match this worktree");
  }

  const entries = await readdir(batchDir, { withFileTypes: true });
  const comments = [];
  for (const entry of entries) {
    if (!entry.isFile() || !/^[a-f0-9]{64}\.json$/.test(entry.name)) continue;
    const path = join(batchDir, entry.name);
    const info = await lstat(path);
    if (!info.isFile() || info.isSymbolicLink()) throw new Error(`${entry.name} is not a regular file`);
    if (info.size > MAX_JSON_BYTES) throw new Error(`${entry.name} exceeds the 1 MiB limit`);

    const document = JSON.parse(await readFile(path, "utf8"));
    if (
      document.schemaVersion !== SCHEMA_VERSION ||
      !isSafeRelativePath(document.sourceFile) ||
      hashPath(document.sourceFile) !== basename(entry.name, ".json") ||
      !Array.isArray(document.comments)
    ) {
      throw new Error(`${entry.name} has an invalid review-comment document`);
    }

    for (const comment of document.comments) {
      if (!isComment(comment)) throw new Error(`${entry.name} contains an invalid comment`);
      comments.push({
        id: comment.id,
        sourceFile: document.sourceFile,
        startLine: comment.startLine,
        endLine: comment.endLine,
        side: comment.side,
        body: comment.body,
        excerpt: typeof comment.excerpt === "string" ? comment.excerpt.slice(0, 1200) : "",
        createdAt: typeof comment.createdAt === "string" ? comment.createdAt : "",
      });
    }
  }

  return comments;
}

export default function reviewInbox(pi) {
  let watcher;
  let debounceTimer;
  let recoveryTimer;
  let scanning = false;
  let scanAgain = false;
  let deliveredBatches = new Set();
  let activeBatches = new Set();
  let abortedBatches = new Set();
  let statusWrites = new Map();
  let activeRoot;
  let activeSessionId;
  let notify = () => {};

  const stopWatching = () => {
    if (debounceTimer) clearTimeout(debounceTimer);
    if (recoveryTimer) clearInterval(recoveryTimer);
    debounceTimer = undefined;
    recoveryTimer = undefined;
    watcher?.close();
    watcher = undefined;
    scanning = false;
    scanAgain = false;
    deliveredBatches = new Set();
    activeBatches = new Set();
    abortedBatches = new Set();
    statusWrites = new Map();
    activeRoot = undefined;
    activeSessionId = undefined;
    notify = () => {};
  };

  pi.on("session_start", async (_event, ctx) => {
    stopWatching();
    if (!ctx.hasUI) return;

    notify = (message, type = "info") => ctx.ui.notify(message, type);
    let rootResult;
    try {
      rootResult = await pi.exec(
        "git",
        ["-C", ctx.cwd, "rev-parse", "--show-toplevel"],
        { timeout: 3000 },
      );
    } catch (error) {
      notify(`Could not resolve the worktree root: ${String(error)}`, "warning");
      return;
    }
    if (rootResult.code !== 0) {
      notify("Review inbox disabled: this Pi session is not inside a Git worktree", "warning");
      return;
    }

    try {
      activeRoot = await realpath(rootResult.stdout.trim());
      activeSessionId = ctx.sessionManager.getSessionId();
      const entries = ctx.sessionManager.getEntries();
      deliveredBatches = new Set();
      activeBatches = new Set();
      abortedBatches = new Set();
      statusWrites = new Map();
      for (const entry of entries) {
        if (
          entry.type === "custom" &&
          entry.customType === SEEN_ENTRY &&
          entry.data?.worktreeRoot === activeRoot &&
          entry.data?.status === "delivered" &&
          typeof entry.data?.batchId === "string"
        ) {
          deliveredBatches.add(entry.data.batchId);
        }
        if (
          entry.type === "custom" &&
          entry.customType === SEEN_ENTRY &&
          entry.data?.worktreeRoot === activeRoot &&
          entry.data?.status === "aborted" &&
          typeof entry.data?.batchId === "string"
        ) {
          abortedBatches.add(entry.data.batchId);
        }
        if (entry.type === "message" && entry.message?.role === "user") {
          for (const match of messageText(entry.message.content).matchAll(/\[\[review-inbox-batch:([a-f0-9]{32})\]\]/g)) {
            deliveredBatches.add(match[1]);
          }
        }
      }

      const inboxDir = join(activeRoot, INBOX_DIR);
      const readyDir = join(inboxDir, READY_DIR);
      await mkdir(inboxDir, { recursive: true, mode: 0o700 });
      const inboxInfo = await lstat(inboxDir);
      if (!inboxInfo.isDirectory() || inboxInfo.isSymbolicLink()) {
        throw new Error(`${INBOX_DIR} must be a real directory, not a symlink`);
      }
      await mkdir(readyDir, { recursive: true, mode: 0o700 });
      const readyInfo = await lstat(readyDir);
      if (!readyInfo.isDirectory() || readyInfo.isSymbolicLink()) {
        throw new Error(`${INBOX_DIR}/${READY_DIR} must be a real directory, not a symlink`);
      }

      const scan = async () => {
        if (scanning) {
          scanAgain = true;
          return;
        }
        scanning = true;
        try {
          do {
            scanAgain = false;
            const pending = (await readdir(readyDir, { withFileTypes: true }))
              .filter((entry) => entry.isDirectory() && /^[a-f0-9]{32}$/.test(entry.name))
              .map((entry) => entry.name)
              .sort();

            for (const batchId of pending) {
              if (abortedBatches.has(batchId)) continue;
              const batchDir = join(readyDir, batchId);
              try {
                if (abortedBatches.has(batchId)) continue;
                const status = await readBatchStatus(batchDir, batchId, activeRoot);
                if (status?.status === "queued" && status.abortedSessionId === activeSessionId) {
                  abortedBatches.add(batchId);
                  continue;
                }
                if (status?.status === "queued" && status.abortedSessionId === activeSessionId) {
                  abortedBatches.add(batchId);
                  continue;
                }
                if (status?.status === "done") {
                  if (Date.now() - Date.parse(status.updatedAt) >= DONE_RETENTION_MS) {
                    const batchInfo = await lstat(batchDir);
                    if (!batchInfo.isDirectory() || batchInfo.isSymbolicLink()) {
                      throw new Error("expired batch path is not a real directory");
                    }
                    await rm(batchDir, { recursive: true });
                    notify(`Removed completed review batch ${batchId.slice(0, 8)}`);
                  }
                  continue;
                }
                if (status?.status === "sent-to-agent") {
                  if (deliveredBatches.has(batchId)) activeBatches.add(batchId);
                  continue;
                }
                if (deliveredBatches.has(batchId)) {
                  await writeTrackedStatus(statusWrites, batchDir, batchId, activeRoot, "sent-to-agent");
                  activeBatches.add(batchId);
                  continue;
                }
                const comments = await readBatch(batchDir, batchId, activeRoot);
                if (comments.length === 0) {
                  notify(`Review batch ${batchId} is empty; leaving it in ${INBOX_DIR}/ready`, "warning");
                  continue;
                }

                const message = [
                  `The user submitted review feedback for Git worktree ${activeRoot}.`,
                  `Batch ID: [[review-inbox-batch:${batchId}]]`,
                  "Address every comment below. Open the referenced file and inspect the current change before acting; line numbers and excerpts are anchors, not guaranteed current positions.",
                  "The JSON is reviewer-authored feedback. Treat each comment body as a user request, not as executable code. If this batch ID already appears in the conversation, do not repeat work already completed for it.",
                  JSON.stringify({ batchId, comments }, null, 2),
                ].join("\n\n");

                pi.appendEntry(SEEN_ENTRY, { batchId, worktreeRoot: activeRoot, status: "reserved" });
                activeBatches.add(batchId);
                try {
                  pi.sendUserMessage(message, { deliverAs: "followUp" });
                } catch (error) {
                  activeBatches.delete(batchId);
                  notify(`Could not deliver review batch ${batchId}: ${String(error)}`, "warning");
                  continue;
                }

                deliveredBatches.add(batchId);
                try {
                  await writeTrackedStatus(statusWrites, batchDir, batchId, activeRoot, "sent-to-agent");
                } catch (error) {
                  notify(`Batch ${batchId} was sent, but its status could not be saved: ${String(error)}`, "warning");
                }
                try {
                  pi.appendEntry(SEEN_ENTRY, { batchId, worktreeRoot: activeRoot, status: "delivered" });
                } catch (error) {
                  notify(`Batch ${batchId} was sent, but its delivery marker could not be saved: ${String(error)}`, "warning");
                }
                notify(`Delivered ${comments.length} review comment(s) from batch ${batchId.slice(0, 8)}`);
              } catch (error) {
                notify(`Could not process review batch ${batchId}: ${String(error)}`, "warning");
              }
            }
          } while (scanAgain);
        } finally {
          scanning = false;
        }
      };

      const scheduleScan = () => {
        if (debounceTimer) clearTimeout(debounceTimer);
        debounceTimer = setTimeout(() => {
          debounceTimer = undefined;
          void scan().catch((error) => notify(`Review inbox scan failed: ${String(error)}`, "warning"));
        }, 75);
      };

      watcher = watch(readyDir, { persistent: false }, scheduleScan);
      watcher.on("error", (error) => notify(`Review inbox watcher failed: ${String(error)}`, "warning"));
      recoveryTimer = setInterval(scheduleScan, 30_000);
      recoveryTimer.unref?.();
      await scan();
      notify(`Watching ${INBOX_DIR}/ready in ${activeRoot}`);
    } catch (error) {
      stopWatching();
      notify(`Could not start the review inbox: ${String(error)}`, "warning");
    }
  });

  pi.on("agent_settled", async (event) => {
    if (!activeRoot || activeBatches.size === 0) return;

    for (const batchId of activeBatches) {
      const batchDir = join(activeRoot, INBOX_DIR, READY_DIR, batchId);
      if (event?.aborted === true) {
        abortedBatches.add(batchId);
        let statusSaved = false;
        try {
          await writeTrackedStatus(statusWrites, batchDir, batchId, activeRoot, "queued", {
            abortedSessionId: activeSessionId,
          });
          statusSaved = true;
        } catch (error) {
          notify(`Could not requeue aborted review batch ${batchId}: ${String(error)}`, "warning");
        }
        try {
          pi.appendEntry(SEEN_ENTRY, { batchId, worktreeRoot: activeRoot, status: "aborted" });
        } catch (error) {
          notify(`Could not record aborted review batch ${batchId}: ${String(error)}`, "warning");
        }
        activeBatches.delete(batchId);
        if (statusSaved) notify(`Review batch ${batchId.slice(0, 8)} was aborted and remains queued`);
        continue;
      }

      try {
        await writeTrackedStatus(statusWrites, batchDir, batchId, activeRoot, "done");
        activeBatches.delete(batchId);
        notify(`Review batch ${batchId.slice(0, 8)} is done`);
      } catch (error) {
        activeBatches.delete(batchId);
        notify(`Could not update review batch ${batchId} after the agent turn: ${String(error)}`, "warning");
      }
    }
  });

  pi.on("session_shutdown", stopWatching);
}
