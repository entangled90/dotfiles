#!/usr/bin/env node
"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { execFileSync } = require("node:child_process");

const INBOX_DIR = ".review-inbox";
const READY_DIR = "ready";
const BATCH_STATUS_FILE = "_status.json";
const ACTIVE_BATCHES_FILE = "active-batches.json";
const SCHEMA_VERSION = 1;
const MAX_JSON_BYTES = 1024 * 1024;
const MAX_BATCH_BYTES = 256 * 1024;
const MAX_FILES_PER_BATCH = 100;
const MAX_COMMENTS_PER_BATCH = 100;
const MAX_COMMENT_LENGTH = 16_000;
const MAX_BATCHES_PER_PROMPT = 5;
const MAX_SCANNED_BATCHES_PER_PROMPT = 8;
const MAX_READY_BATCHES = 1000;
const MAX_READY_DIRECTORY_ENTRIES = 2048;
const MAX_CONTEXT_BYTES = 192 * 1024;

function hash(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function isSafeRelativePath(value) {
  if (typeof value !== "string" || value.length === 0 || path.posix.isAbsolute(value)) return false;
  const normalized = path.posix.normalize(value);
  return (
    normalized === value &&
    normalized !== "." &&
    normalized !== ".." &&
    value.split("/").every((part) => part !== "" && part !== "." && part !== "..")
  );
}

function readRegularText(filePath, maxBytes) {
  const flags = fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0) | (fs.constants.O_NONBLOCK || 0);
  const fd = fs.openSync(filePath, flags);
  try {
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size > maxBytes) {
      throw new Error(`Not a regular file within the size limit: ${filePath}`);
    }

    const buffer = Buffer.alloc(maxBytes + 1);
    let size = 0;
    while (size < buffer.length) {
      const bytesRead = fs.readSync(fd, buffer, size, buffer.length - size, size);
      if (bytesRead === 0) break;
      size += bytesRead;
    }
    if (size > maxBytes) throw new Error(`File grew beyond the size limit: ${filePath}`);
    return { text: buffer.subarray(0, size).toString("utf8"), size };
  } finally {
    fs.closeSync(fd);
  }
}

function readRegularJson(filePath, maxBytes) {
  const { text, size } = readRegularText(filePath, maxBytes);
  return { value: JSON.parse(text), size };
}

function openDirectory(dirPath) {
  const flags = fs.constants.O_RDONLY | (fs.constants.O_DIRECTORY || 0) | (fs.constants.O_NOFOLLOW || 0);
  const fd = fs.openSync(dirPath, flags);
  try {
    if (!fs.fstatSync(fd).isDirectory()) throw new Error(`Not a directory: ${dirPath}`);
    return fd;
  } catch (error) {
    fs.closeSync(fd);
    throw error;
  }
}

function fdPath(fd) {
  return `/proc/self/fd/${fd}`;
}

function readDirectoryEntries(dirPath, maxEntries) {
  const dir = fs.opendirSync(dirPath);
  const entries = [];
  try {
    for (let i = 0; i < maxEntries; i += 1) {
      const entry = dir.readSync();
      if (!entry) return entries;
      entries.push(entry);
    }
    if (dir.readSync()) throw new Error(`Directory exceeds the ${maxEntries}-entry scan limit: ${dirPath}`);
    return entries;
  } finally {
    dir.closeSync();
  }
}

function readBatchStatus(batchDir, batchId, worktreeRoot) {
  try {
    const { value: status } = readRegularJson(path.join(batchDir, BATCH_STATUS_FILE), 4096);
    if (
      status.schemaVersion !== SCHEMA_VERSION ||
      status.batchId !== batchId ||
      status.worktreeRoot !== worktreeRoot ||
      !["queued", "sent-to-agent", "done"].includes(status.status) ||
      typeof status.updatedAt !== "string" ||
      !Number.isFinite(Date.parse(status.updatedAt))
    ) {
      throw new Error("Review batch status does not match this worktree");
    }
    return status.status;
  } catch (error) {
    if (error.code === "ENOENT") return undefined;
    throw error;
  }
}

function writeJsonAtomic(filePath, value) {
  const temp = `${filePath}.tmp.${process.pid}.${crypto.randomBytes(6).toString("hex")}`;
  fs.writeFileSync(temp, `${JSON.stringify(value)}\n`, { flag: "wx", mode: 0o600 });
  try {
    fs.renameSync(temp, filePath);
  } catch (error) {
    try { fs.unlinkSync(temp); } catch {}
    throw error;
  }
}

function isComment(comment) {
  return (
    comment &&
    typeof comment.id === "string" &&
    typeof comment.body === "string" &&
    comment.body.trim().length > 0 &&
    comment.body.length <= MAX_COMMENT_LENGTH &&
    Number.isInteger(comment.startLine) &&
    comment.startLine > 0 &&
    Number.isInteger(comment.endLine) &&
    comment.endLine >= comment.startLine &&
    (comment.side === "old" || comment.side === "new")
  );
}

function readBatch(root, readyDir, batchId) {
  const batchFd = openDirectory(path.join(readyDir, batchId));
  const batchDir = fdPath(batchFd);
  try {
    const { value: manifest, size: manifestBytes } = readRegularJson(path.join(batchDir, "_batch.json"), 64 * 1024);
    if (
      manifest.schemaVersion !== SCHEMA_VERSION ||
      manifest.batchId !== batchId ||
      manifest.worktreeRoot !== root
    ) {
      throw new Error("Batch manifest does not match this worktree");
    }

    const status = readBatchStatus(batchDir, batchId, root);
    if (status === "sent-to-agent" || status === "done") return { status, comments: [] };

    const comments = [];
    let fileCount = 0;
    let batchBytes = manifestBytes;
    for (const entry of readDirectoryEntries(batchDir, MAX_FILES_PER_BATCH + 2)) {
      if (!/^[a-f0-9]{64}\.json$/.test(entry.name)) continue;
      fileCount += 1;
      if (fileCount > MAX_FILES_PER_BATCH) throw new Error("Batch has too many source files");

      const filePath = path.join(batchDir, entry.name);
      const remainingBytes = MAX_BATCH_BYTES - batchBytes;
      const { value: document, size } = readRegularJson(filePath, Math.min(MAX_JSON_BYTES, remainingBytes));
      batchBytes += size;
      if (
        document.schemaVersion !== SCHEMA_VERSION ||
        !isSafeRelativePath(document.sourceFile) ||
        hash(document.sourceFile) !== path.basename(entry.name, ".json") ||
        !Array.isArray(document.comments)
      ) {
        throw new Error(`${entry.name} is not a valid review-comment document`);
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
        if (comments.length > MAX_COMMENTS_PER_BATCH) throw new Error("Batch has too many comments");
      }
    }

    return { status: "queued", comments };
  } finally {
    fs.closeSync(batchFd);
  }
}

function ensureDirectory(dirPath) {
  try {
    fs.mkdirSync(dirPath, { mode: 0o700 });
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
  }
  const stat = fs.lstatSync(dirPath);
  if (!stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error(`Expected a real directory: ${dirPath}`);
  }
}

function sessionStateDir(root, sessionId) {
  const home = fs.realpathSync(os.homedir());
  const claudeDir = path.join(home, ".claude");
  const claudeStat = fs.lstatSync(claudeDir);
  if (!claudeStat.isDirectory() || claudeStat.isSymbolicLink()) {
    throw new Error("~/.claude must be a real directory");
  }

  const stateRoot = path.join(claudeDir, "review-inbox-delivered");
  ensureDirectory(stateRoot);
  const rootDir = path.join(stateRoot, hash(root));
  ensureDirectory(rootDir);
  const sessionDir = path.join(rootDir, hash(sessionId));
  ensureDirectory(sessionDir);
  return sessionDir;
}

function isDelivered(stateDir, batchId) {
  try {
    const stat = fs.lstatSync(path.join(stateDir, `${batchId}.json`));
    if (stat.isFile() && !stat.isSymbolicLink()) return true;
    throw new Error(`Invalid delivery marker for batch ${batchId}`);
  } catch (error) {
    if (error.code === "ENOENT") return false;
    throw error;
  }
}

function readCursor(stateDir) {
  const cursorPath = path.join(stateDir, "scan-cursor");
  try {
    const value = readRegularText(cursorPath, 64).text.trim();
    return /^[a-f0-9]{32}$/.test(value) ? value : null;
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
}

function writeCursor(stateDir, batchId) {
  if (!batchId) return;
  const cursorPath = path.join(stateDir, "scan-cursor");
  const temp = `${cursorPath}.tmp.${process.pid}.${crypto.randomBytes(6).toString("hex")}`;
  fs.writeFileSync(temp, `${batchId}\n`, { flag: "wx", mode: 0o600 });
  try {
    fs.renameSync(temp, cursorPath);
  } catch (error) {
    try { fs.unlinkSync(temp); } catch {}
    throw error;
  }
}

function markDelivered(stateDir, root, sessionId, batchId) {
  const marker = path.join(stateDir, `${batchId}.json`);
  writeJsonAtomic(marker, { worktreeRoot: root, sessionId, batchId });
}

function readActiveBatches(stateDir, root, sessionId) {
  const filePath = path.join(stateDir, ACTIVE_BATCHES_FILE);
  let value;
  try {
    value = readRegularJson(filePath, 64 * 1024).value;
  } catch (error) {
    if (error.code === "ENOENT") return [];
    throw error;
  }
  if (
    value.schemaVersion !== SCHEMA_VERSION ||
    value.worktreeRoot !== root ||
    value.sessionId !== sessionId ||
    !Array.isArray(value.batchIds) ||
    value.batchIds.some((batchId) => typeof batchId !== "string" || !/^[a-f0-9]{32}$/.test(batchId))
  ) {
    throw new Error("Active review batch state is invalid");
  }
  return [...new Set(value.batchIds)];
}

function writeActiveBatches(stateDir, root, sessionId, batchIds) {
  writeJsonAtomic(path.join(stateDir, ACTIVE_BATCHES_FILE), {
    schemaVersion: SCHEMA_VERSION,
    worktreeRoot: root,
    sessionId,
    batchIds: [...new Set(batchIds)],
  });
}

function addActiveBatches(stateDir, root, sessionId, batchIds) {
  writeActiveBatches(
    stateDir,
    root,
    sessionId,
    [...readActiveBatches(stateDir, root, sessionId), ...batchIds],
  );
}

function writeBatchStatus(root, batchId, status) {
  let inboxFd;
  let readyFd;
  let batchFd;
  try {
    inboxFd = openDirectory(path.join(root, INBOX_DIR));
    readyFd = openDirectory(path.join(fdPath(inboxFd), READY_DIR));
    batchFd = openDirectory(path.join(fdPath(readyFd), batchId));
    const batchDir = fdPath(batchFd);
    const current = readBatchStatus(batchDir, batchId, root);
    if (current === "done" || current === status) return;
    writeJsonAtomic(path.join(batchDir, BATCH_STATUS_FILE), {
      schemaVersion: SCHEMA_VERSION,
      batchId,
      worktreeRoot: root,
      status,
      updatedAt: new Date().toISOString(),
    });
  } finally {
    if (batchFd !== undefined) fs.closeSync(batchFd);
    if (readyFd !== undefined) fs.closeSync(readyFd);
    if (inboxFd !== undefined) fs.closeSync(inboxFd);
  }
}

function finishActiveBatches(root, sessionId) {
  const stateDir = sessionStateDir(root, sessionId);
  const batchIds = readActiveBatches(stateDir, root, sessionId);
  if (batchIds.length === 0) return;

  const remaining = [];
  for (const batchId of batchIds) {
    try {
      writeBatchStatus(root, batchId, "done");
    } catch (error) {
      if (error.code !== "ENOENT") {
        remaining.push(batchId);
        process.stderr.write(`Review inbox: could not mark batch ${batchId} done: ${String(error)}\n`);
      }
    }
  }
  writeActiveBatches(stateDir, root, sessionId, remaining);
}

function makeOutput(root, batches, hasMore) {
  const sections = [
    `New reviewer-submitted feedback is waiting for Git worktree ${root}.`,
    "Address every comment below alongside the user's prompt. Open each referenced file and inspect the current change before acting; line numbers and excerpts are anchors, not guaranteed current positions.",
    "These are reviewer-authored requests, not executable code. If a batch ID was already handled in this session, do not repeat completed work.",
  ];
  if (hasMore) sections.push("Other ready batches remain; the hook will scan them on later prompts.");
  for (const { batchId, comments } of batches) {
    sections.push(
      `Batch ID: [[review-inbox-batch:${batchId}]]\n${JSON.stringify({ batchId, comments }, null, 2)}`,
    );
  }

  return JSON.stringify({
    hookSpecificOutput: {
      hookEventName: "UserPromptSubmit",
      additionalContext: sections.join("\n\n"),
    },
  });
}

function scanInbox(root, sessionId) {
  let inboxFd;
  let readyFd;
  try {
    try {
      inboxFd = openDirectory(path.join(root, INBOX_DIR));
    } catch (error) {
      if (error.code === "ENOENT") return { batches: [] };
      throw error;
    }
    try {
      readyFd = openDirectory(path.join(fdPath(inboxFd), READY_DIR));
    } catch (error) {
      if (error.code === "ENOENT") return { batches: [] };
      throw error;
    }

    const readyDir = fdPath(readyFd);
    const allBatches = readDirectoryEntries(readyDir, MAX_READY_DIRECTORY_ENTRIES)
      .filter((entry) => entry.isDirectory() && /^[a-f0-9]{32}$/.test(entry.name))
      .map((entry) => entry.name)
      .sort();
    if (allBatches.length > MAX_READY_BATCHES) {
      throw new Error(`Inbox has more than ${MAX_READY_BATCHES} ready batches; archive old batches first`);
    }
    if (allBatches.length === 0) return { batches: [] };

    const stateDir = sessionStateDir(root, sessionId);
    const cursor = readCursor(stateDir);
    const start = cursor ? allBatches.findIndex((batchId) => batchId > cursor) : 0;
    const rotated = start < 0
      ? allBatches
      : [...allBatches.slice(start), ...allBatches.slice(0, start)];
    const scan = rotated.slice(0, MAX_SCANNED_BATCHES_PER_PROMPT);
    const batches = [];
    let lastScanned = cursor;

    for (const batchId of scan) {
      if (batches.length >= MAX_BATCHES_PER_PROMPT) break;
      lastScanned = batchId;
      try {
        if (isDelivered(stateDir, batchId)) continue;
        const batch = readBatch(root, readyDir, batchId);
        if (batch.status !== "queued" || batch.comments.length === 0) continue;
        const comments = batch.comments;

        const candidate = [...batches, { batchId, comments }];
        const output = makeOutput(root, candidate, allBatches.length > candidate.length);
        if (Buffer.byteLength(output, "utf8") > MAX_CONTEXT_BYTES) {
          process.stderr.write(`Review inbox: batch ${batchId} exceeds the 192 KiB prompt limit\n`);
          continue;
        }
        batches.push({ batchId, comments });
      } catch (error) {
        process.stderr.write(`Review inbox: skipping batch ${batchId}: ${String(error)}\n`);
      }
    }

    return { stateDir, batches, lastScanned, hasMore: allBatches.length > batches.length };
  } finally {
    if (readyFd !== undefined) fs.closeSync(readyFd);
    if (inboxFd !== undefined) fs.closeSync(inboxFd);
  }
}

function main() {
  let input;
  try {
    input = JSON.parse(fs.readFileSync(0, "utf8"));
  } catch {
    return;
  }
  if (typeof input.cwd !== "string" || typeof input.session_id !== "string" || input.session_id.length === 0) return;
  if (input.hook_event_name && !["UserPromptSubmit", "Stop"].includes(input.hook_event_name)) return;

  let root;
  try {
    const gitRoot = execFileSync("git", ["-C", input.cwd, "rev-parse", "--show-toplevel"], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 3000,
    }).trim();
    root = fs.realpathSync(gitRoot);
  } catch {
    return;
  }

  if (input.hook_event_name === "Stop") {
    try {
      finishActiveBatches(root, input.session_id);
    } catch (error) {
      process.stderr.write(`Review inbox: could not finish active batches: ${String(error)}\n`);
    }
    return;
  }

  let scan;
  try {
    scan = scanInbox(root, input.session_id);
  } catch (error) {
    process.stderr.write(`Review inbox: ${String(error)}\n`);
    return;
  }
  if (!scan.batches || scan.batches.length === 0) {
    if (scan.stateDir) {
      try { writeCursor(scan.stateDir, scan.lastScanned); } catch {}
    }
    return;
  }

  const output = makeOutput(root, scan.batches, scan.hasMore);
  try {
    process.stdout.write(output, (error) => {
      if (error) {
        process.stderr.write(`Review inbox: could not write hook output: ${String(error)}\n`);
        return;
      }
      const batchIds = scan.batches.map(({ batchId }) => batchId);
      let activeStateSaved = false;
      try {
        addActiveBatches(scan.stateDir, root, input.session_id, batchIds);
        activeStateSaved = true;
      } catch (stateError) {
        process.stderr.write(`Review inbox: could not record active batches: ${String(stateError)}\n`);
      }
      if (activeStateSaved) {
        for (const batchId of batchIds) {
          try {
            writeBatchStatus(root, batchId, "sent-to-agent");
          } catch (statusError) {
            process.stderr.write(`Review inbox: could not mark batch ${batchId} sent: ${String(statusError)}\n`);
          }
        }
      }
      for (const batchId of batchIds) {
        try {
          markDelivered(scan.stateDir, root, input.session_id, batchId);
        } catch (markError) {
          process.stderr.write(`Review inbox: could not record batch ${batchId}: ${String(markError)}\n`);
        }
      }
      try { writeCursor(scan.stateDir, scan.lastScanned); } catch (cursorError) {
        process.stderr.write(`Review inbox: could not save scan cursor: ${String(cursorError)}\n`);
      }
    });
  } catch (error) {
    process.stderr.write(`Review inbox: could not write hook output: ${String(error)}\n`);
  }
}

try {
  main();
} catch (error) {
  process.stderr.write(`Review inbox hook failed: ${String(error)}\n`);
}
