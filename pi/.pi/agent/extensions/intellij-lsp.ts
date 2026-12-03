/**
 * IntelliJ language server for pi.
 *
 * Exposes one tool, `ij_lsp`, backed by JetBrains' `intellij-server` bundle (the same server the
 * `JetBrains/intellij-lsp.nvim` plugin uses in Neovim). Java and Kotlin only.
 *
 * How it is wired:
 *
 *   pi ──stdio JSON-RPC──> bin/lsp-router ──tcp──> intellij-server (one per workspace, shared)
 *
 * The router is what makes this usable: it starts the server for a workspace on first use and
 * routes later clients to it, so the expensive part (build-tool import + indexing) is paid once
 * per project, not once per call. Clients are keyed by workspace root and live for the session;
 * `session_shutdown` closes them, and the server itself idles out.
 *
 * The bundle is installed outside the plugin, see the dotfiles README:
 *   ~/.local/share/intellij-server/current/bin/{intellij-server,lsp-router}
 * Override with INTELLIJ_SERVER_BUNDLE (bundle root, not bin/), INTELLIJ_SERVER_SDK (JDK home for
 * projects that configure none) or INTELLIJ_SERVER_CACHE (server system-path parent).
 *
 * Reload with /reload, or restart pi.
 */

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Type } from "typebox";

const BUNDLE = process.env.INTELLIJ_SERVER_BUNDLE ?? join(homedir(), ".local/share/intellij-server/current");
const SERVER = join(BUNDLE, "bin", "intellij-server");
const ROUTER = join(BUNDLE, "bin", "lsp-router");
const DEFAULT_SDK = process.env.INTELLIJ_SERVER_SDK ?? "/usr/lib/jvm/java-21-temurin-jdk";
const CACHE_ROOT = process.env.INTELLIJ_SERVER_CACHE ?? join(homedir(), ".cache/intellij-server-lsp");

/** A cold monorepo imports and indexes for minutes; a warm project answers in milliseconds. */
const INIT_TIMEOUT_MS = 15 * 60_000;
const IDLE_TIMEOUT_MS = 15 * 60_000;
const REQUEST_TIMEOUT_MS = 120_000;
const DIAGNOSTICS_TIMEOUT_MS = 90_000;
/** How long to wait for progress notifications to appear before assuming nothing is running. */
const PROGRESS_GRACE_MS = 2_500;

const LANGUAGE_ID: Record<string, string> = { ".java": "java", ".kt": "kotlin", ".kts": "kotlin" };
/** Build files that make a directory a project root, nearest wins. */
const GRADLE_MARKERS = ["settings.gradle.kts", "settings.gradle"];
const MAVEN_MARKERS = ["pom.xml"];

type Json = any;

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

function hasAny(dir: string, names: string[]): boolean {
	return names.some((n) => existsSync(join(dir, n)));
}

/**
 * Workspace root for a file: the git root when it holds a build file (monorepos such as camunda
 * keep the aggregating `pom.xml` / `settings.gradle.kts` there), otherwise the nearest build file,
 * otherwise the git root itself.
 */
function findRoot(file: string): string | undefined {
	const start = dirname(resolve(file));
	let buildRoot: string | undefined;
	let gitRoot: string | undefined;
	let dir = start;
	for (;;) {
		if (!buildRoot && (hasAny(dir, GRADLE_MARKERS) || hasAny(dir, MAVEN_MARKERS))) buildRoot = dir;
		if (!gitRoot && existsSync(join(dir, ".git"))) gitRoot = dir;
		const parent = dirname(dir);
		if (parent === dir) break;
		dir = parent;
	}
	if (gitRoot && (hasAny(gitRoot, GRADLE_MARKERS) || hasAny(gitRoot, MAVEN_MARKERS))) return gitRoot;
	return buildRoot ?? gitRoot;
}

function systemPathFor(root: string): string {
	const key = createHash("sha256").update(root).digest("hex").slice(0, 16);
	return join(CACHE_ROOT, key);
}

function fileUri(path: string): string {
	return pathToFileURL(path).href;
}

/** Path for display: relative to the root, or the raw URI for jar:/jrt: decompiled sources. */
function displayPath(uri: string, root: string): string {
	if (!uri.startsWith("file:")) return uri;
	const path = fileURLToPath(uri);
	return path.startsWith(root + "/") ? path.slice(root.length + 1) : path;
}

/** The text of one line, read lazily and cached, for the snippet printed next to a location. */
class LineCache {
	private files = new Map<string, string[] | null>();

	line(uri: string, line: number): string {
		if (!uri.startsWith("file:")) return "";
		let lines = this.files.get(uri);
		if (lines === undefined) {
			try {
				lines = readFileSync(fileURLToPath(uri), "utf8").split(/\r?\n/);
			} catch {
				lines = null;
			}
			this.files.set(uri, lines);
		}
		return (lines?.[line] ?? "").trim();
	}
}

/** LSP position for a 1-based line/column, counting characters the way the server does (UTF-16). */
function toPosition(text: string, line: number, column: number) {
	const lineText = text.split(/\r?\n/)[line - 1] ?? "";
	const prefix = lineText.slice(0, Math.max(0, column - 1));
	return { line: line - 1, character: Buffer.byteLength(prefix, "utf16le") / 2 };
}

function formatLocation(loc: Json, root: string, lines: LineCache): string {
	const uri = loc.uri ?? loc.targetUri;
	const range = loc.range ?? loc.targetSelectionRange ?? loc.targetRange;
	const where = `${displayPath(uri, root)}:${range.start.line + 1}:${range.start.character + 1}`;
	const snippet = lines.line(uri, range.start.line);
	return snippet ? `${where}  ${snippet}` : where;
}

function formatSymbols(symbols: Json[], root: string, lines: LineCache, depth = 0): string[] {
	const out: string[] = [];
	const pad = "  ".repeat(depth);
	for (const s of symbols) {
		const range = s.selectionRange ?? s.range ?? s.location?.range;
		const uri = s.location?.uri;
		const where = range ? `${range.start.line + 1}:${range.start.character + 1}` : "";
		const detail = s.detail ? ` — ${String(s.detail).replace(/\s+/g, " ")}` : "";
		const name = uri ? `${displayPath(uri, root)}#${s.name}` : s.name;
		out.push(`${pad}${name}${detail} (${where})`);
		if (Array.isArray(s.children) && s.children.length > 0) {
			out.push(...formatSymbols(s.children, root, lines, depth + 1));
		}
	}
	return out;
}

/** IntelliJ puts `command:jetbrains.*` links into hover markdown; keep the label, drop the link. */
function stripIntellijLinks(text: string): string {
	return text.replace(/\[([^\]]+)\]\(command:[^)]*\)/g, "$1").trim();
}

function hoverText(contents: Json): string {
	if (typeof contents === "string") return contents;
	if (Array.isArray(contents)) return contents.map(hoverText).join("\n\n");
	if (contents && typeof contents === "object") {
		if (typeof contents.value === "string") return contents.value;
		if (typeof contents.language === "string") return `\`\`\`${contents.language}\n${contents.value}\n\`\`\``;
	}
	return "";
}

function formatDiagnostics(diags: Json[], uri: string, root: string, lines: LineCache): string[] {
	const severity = ["error", "warning", "info", "hint"];
	return diags.map((d) => {
		const where = `${displayPath(d.uri ?? uri, root)}:${d.range.start.line + 1}:${d.range.start.character + 1}`;
		const kind = severity[d.severity - 1] ?? "info";
		const snippet = lines.line(d.uri ?? uri, d.range.start.line);
		return `${kind}: ${d.message.replace(/\s+/g, " ")} [${d.source ?? "intellij"}] at ${where}` + (snippet ? `\n    ${snippet}` : "");
	});
}

interface Pending {
	resolve: (value: Json) => void;
	reject: (error: Error) => void;
	timer: NodeJS.Timeout;
	method: string;
}

/**
 * One JSON-RPC client on a router process, i.e. one workspace.
 *
 * Read-only by design: it opens files to ask questions about them and never applies edits, so no
 * `workspace/applyEdit`, no `intellij/` extension notifications (`intellijExtensions: false` in the
 * init options, which tells the server not to expect answers it will never get).
 */
class LspClient {
	private proc: ChildProcessWithoutNullStreams;
	private seq = 0;
	private pending = new Map<number, Pending>();
	private chunk = Buffer.alloc(0);
	private stderr = "";
	private exited = false;
	private ready?: Promise<void>;
	private initCapabilities: Json;
	private opened = new Set<string>();
	/** Progress tokens the server currently reports on: import, indexing, analysis. */
	private progress = new Map<string, string>();
	private progressTitles: string[] = [];
	private pushedDiagnostics = new Map<string, Json[]>();
	private diagnosticWaiters = new Map<string, Array<() => void>>();
	/** Set when the server advertises LSP 3.17 pull diagnostics, which answers authoritatively. */
	private pullDiagnostics = false;

	constructor(readonly root: string) {
		this.proc = spawn(
			ROUTER,
			["--server-launcher", SERVER, "--workspace-id", root, "--system-path", systemPathFor(root), "--"],
			{ stdio: ["pipe", "pipe", "pipe"], env: process.env },
		);
		this.proc.stdout.on("data", (data: Buffer) => this.onData(data));
		this.proc.stderr.on("data", (data: Buffer) => {
			this.stderr = (this.stderr + data.toString()).slice(-8_000);
		});
		this.proc.stdin.on("error", () => {});
		this.proc.on("exit", (code, signal) => {
			this.exited = true;
			const why = `intellij-server for ${this.root} exited (${signal ?? code})${this.stderr ? `: ${this.stderr.trim().split("\n").slice(-3).join(" | ")}` : ""}`;
			for (const p of this.pending.values()) {
				clearTimeout(p.timer);
				p.reject(new Error(`${why} while ${p.method} was pending`));
			}
			this.pending.clear();
		});
	}

	get dead(): boolean {
		return this.exited;
	}

	/** Import + index state as one short line, for tool progress updates. */
	get busy(): string | undefined {
		return this.progressTitles[this.progressTitles.length - 1];
	}

	async ensureReady(): Promise<void> {
		if (!this.ready) this.ready = this.handshake();
		return this.ready;
	}

	private async handshake(): Promise<void> {
		const rootUri = fileUri(this.root);
		const initResult = await this.request(
			"initialize",
			{
				processId: process.pid,
				clientInfo: { name: "pi" },
				rootUri,
				workspaceFolders: [{ uri: rootUri, name: basename(this.root) }],
				// Read-only client: enough to get real answers, nothing that promises write support.
				capabilities: {
					general: { positionEncodings: ["utf-16"] },
					workspace: { workspaceFolders: true, configuration: true, workspaceEdit: { documentChanges: false } },
					textDocument: {
						synchronization: { didSave: false, willSave: false },
						definition: { linkSupport: true },
						implementation: { linkSupport: true },
						typeDefinition: { linkSupport: true },
						references: {},
						hover: { contentFormat: ["markdown", "plaintext"] },
						documentSymbol: { hierarchicalDocumentSymbolSupport: true },
						publishDiagnostics: { relatedInformation: true },
					},
					window: { workDoneProgress: true },
				},
				initializationOptions: {
					// null = let the server detect the importer for this workspace.
					buildTools: { [rootUri]: null },
					defaultSdk: DEFAULT_SDK,
					projects: [],
					disableRocksDBWriteAheadLog: false,
					// No `intellij/` notification handlers here, so the server must not promise them.
					intellijExtensions: false,
					lazyIntentions: false,
					runMainCodeLens: false,
					runTestCodeLens: false,
				},
				workDoneToken: "pi-init",
			},
			INIT_TIMEOUT_MS,
		);
		this.initCapabilities = initResult?.capabilities;
		this.pullDiagnostics = Boolean(this.initCapabilities?.diagnosticProvider);
		this.notify("initialized", {});
	}

	/** Resolves once no progress token is active, or when the deadline passes (not an error). */
	async awaitIdle(timeoutMs: number, onProgress?: (note: string) => void): Promise<boolean> {
		const deadline = Date.now() + timeoutMs;
		// A cold start reports progress a moment after `initialized`; wait briefly before concluding
		// that nothing is running.
		const grace = Date.now() + PROGRESS_GRACE_MS;
		while (Date.now() < grace && this.progress.size === 0) await sleep(200);
		let lastNote = 0;
		while (this.progress.size > 0) {
			if (this.exited) return false;
			if (Date.now() > deadline) return false;
			if (onProgress && Date.now() - lastNote > 3_000) {
				lastNote = Date.now();
				onProgress(this.busy ?? "indexing");
			}
			await sleep(400);
		}
		return true;
	}

	async openFile(path: string): Promise<string> {
		const uri = fileUri(path);
		if (!this.opened.has(uri)) {
			const text = readFileSync(path, "utf8");
			this.notify("textDocument/didOpen", {
				textDocument: { uri, languageId: LANGUAGE_ID[extname(path)] ?? "java", version: 1, text },
			});
			this.opened.add(uri);
		}
		return uri;
	}

	/** Runs a request once the server is done importing/indexing, retrying if it answered empty. */
	async query(method: string, params: Json, onProgress?: (note: string) => void): Promise<Json> {
		await this.awaitIdle(IDLE_TIMEOUT_MS, onProgress);
		let result = await this.request(method, params, REQUEST_TIMEOUT_MS);
		if (isEmpty(result) && this.progress.size > 0) {
			await this.awaitIdle(IDLE_TIMEOUT_MS, onProgress);
			result = await this.request(method, params, REQUEST_TIMEOUT_MS);
		}
		return result;
	}

	/**
	 * Diagnostics for an open file. Pull first when the server supports it: that answers "nothing is
	 * wrong" definitively, where a push-only client cannot tell that apart from "not analyzed yet".
	 */
	async diagnostics(uri: string, timeoutMs: number): Promise<Json[]> {
		if (this.pullDiagnostics) {
			try {
				const report = await this.request("textDocument/diagnostic", { textDocument: { uri } }, timeoutMs);
				if (report?.kind === "full" && Array.isArray(report.items)) {
					this.pushedDiagnostics.set(uri, report.items);
					return report.items;
				}
				if (report?.kind === "unchanged") return this.pushedDiagnostics.get(uri) ?? [];
			} catch {
				// Fall through to the pushed diagnostics below.
			}
		}
		return this.waitDiagnostics(uri, timeoutMs);
	}

	async waitDiagnostics(uri: string, timeoutMs: number): Promise<Json[]> {
		const known = this.pushedDiagnostics.get(uri);
		if (known) return known;
		return new Promise((resolve_) => {
			const finish = () => {
				clearTimeout(timer);
				resolve_(this.pushedDiagnostics.get(uri) ?? []);
			};
			const timer = setTimeout(finish, timeoutMs);
			const waiters = this.diagnosticWaiters.get(uri) ?? [];
			waiters.push(finish);
			this.diagnosticWaiters.set(uri, waiters);
		});
	}

	request(method: string, params: Json, timeoutMs = REQUEST_TIMEOUT_MS): Promise<Json> {
		if (this.exited) return Promise.reject(new Error(`intellij-server for ${this.root} is not running`));
		const id = ++this.seq;
		return new Promise((resolve_, reject) => {
			const timer = setTimeout(() => {
				this.pending.delete(id);
				reject(new Error(`${method} timed out after ${Math.round(timeoutMs / 1000)}s`));
			}, timeoutMs);
			this.pending.set(id, { resolve: resolve_, reject, timer, method });
			this.write({ jsonrpc: "2.0", id, method, params });
		});
	}

	notify(method: string, params: Json): void {
		this.write({ jsonrpc: "2.0", method, params });
	}

	async stop(): Promise<void> {
		if (this.exited) return;
		try {
			await this.request("shutdown", null, 5_000);
			this.notify("exit", null);
		} catch {
			// Fall through to the kill below: the server may already be gone.
		}
		const proc = this.proc;
		setTimeout(() => {
			if (!this.exited) proc.kill("SIGTERM");
		}, 3_000).unref?.();
	}

	private write(message: Json): void {
		if (this.exited) return;
		const body = Buffer.from(JSON.stringify(message), "utf8");
		this.proc.stdin.write(`Content-Length: ${body.length}\r\n\r\n`);
		this.proc.stdin.write(body);
	}

	private onData(data: Buffer): void {
		this.chunk = Buffer.concat([this.chunk, data]);
		for (;;) {
			const headerEnd = this.chunk.indexOf("\r\n\r\n");
			if (headerEnd < 0) return;
			const header = this.chunk.subarray(0, headerEnd).toString("ascii");
			const match = /content-length:\s*(\d+)/i.exec(header);
			const start = headerEnd + 4;
			if (!match) {
				this.chunk = this.chunk.subarray(start);
				continue;
			}
			const length = Number(match[1]);
			if (this.chunk.length < start + length) return;
			const body = this.chunk.subarray(start, start + length).toString("utf8");
			this.chunk = this.chunk.subarray(start + length);
			try {
				this.onMessage(JSON.parse(body));
			} catch {
				// A malformed frame is not worth failing a query over.
			}
		}
	}

	private onMessage(message: Json): void {
		if (message.method && message.id !== undefined) {
			this.onServerRequest(message);
			return;
		}
		if (message.method) {
			this.onNotification(message);
			return;
		}
		const pending = this.pending.get(message.id);
		if (!pending) return;
		this.pending.delete(message.id);
		clearTimeout(pending.timer);
		if (message.error) pending.reject(new Error(`${pending.method}: ${message.error.message ?? "server error"}`));
		else pending.resolve(message.result);
	}

	private onServerRequest(message: Json): void {
		let result: Json = null;
		switch (message.method) {
			case "workspace/configuration":
				result = (message.params?.items ?? []).map(() => null);
				break;
			case "workspace/applyEdit":
				result = { applied: false };
				break;
			default:
				result = null;
		}
		this.write({ jsonrpc: "2.0", id: message.id, result });
	}

	private onNotification(message: Json): void {
		const params = message.params ?? {};
		switch (message.method) {
			case "$/progress": {
				const token = String(params.token);
				const kind = params.value?.kind;
				if (kind === "begin") {
					this.progress.set(token, params.value?.title ?? "");
					const title = [params.value?.title, params.value?.message].filter(Boolean).join(": ");
					this.progressTitles.push(title || "working");
				} else if (kind === "report") {
					if (params.value?.message) this.progressTitles.push(params.value.message);
				} else if (kind === "end") {
					this.progress.delete(token);
					this.progressTitles = [];
				}
				break;
			}
			case "textDocument/publishDiagnostics": {
				const uri = params.uri as string;
				this.pushedDiagnostics.set(uri, Array.isArray(params.diagnostics) ? params.diagnostics : []);
				for (const waiter of this.diagnosticWaiters.get(uri) ?? []) waiter();
				this.diagnosticWaiters.delete(uri);
				break;
			}
			default:
				break;
		}
	}
}

function isEmpty(result: Json): boolean {
	if (result == null) return true;
	if (Array.isArray(result)) return result.length === 0;
	if (typeof result === "object" && Array.isArray(result.locations)) return result.locations.length === 0;
	return false;
}

/** Clients by workspace root, alive for the session. */
const clients = new Map<string, LspClient>();

function clientFor(root: string): LspClient {
	let client = clients.get(root);
	if (!client || client.dead) {
		client = new LspClient(root);
		clients.set(root, client);
	}
	return client;
}

function missingBundle(): string | undefined {
	if (existsSync(SERVER) && existsSync(ROUTER)) return undefined;
	return `IntelliJ server bundle not found at ${BUNDLE}. Install it as described in the dotfiles README (section "Java / Kotlin: IntelliJ language server"), or set INTELLIJ_SERVER_BUNDLE.`;
}

function clamp(text: string, limit = 24_000): string {
	return text.length > limit ? `${text.slice(0, limit)}\n… (truncated)` : text;
}

export default function (pi: ExtensionAPI) {
	pi.registerTool({
		name: "ij_lsp",
		label: "IntelliJ LSP",
		description:
			"Ask JetBrains' IntelliJ language server about Java/Kotlin code: go-to-definition, references, hover (resolved signature and docs), implementations, document or workspace symbols, and the project's own diagnostics. Positions are 1-based. The first call on a project imports and indexes it (minutes on a large build); later calls are fast.",
		promptSnippet: "ij_lsp: IntelliJ-grade Java/Kotlin navigation, symbols and diagnostics",
		promptGuidelines: [
			"Use ij_lsp for Java/Kotlin questions that grep answers badly: where a symbol is really defined, who references it, its resolved signature, or which compiler errors the project reports.",
			"ij_lsp's first call on a project imports and indexes it, which can take minutes on a large build; expect that and do not retry, later calls reuse the warm server.",
		],
		parameters: Type.Object({
			action: StringEnum(["definition", "references", "hover", "implementations", "symbols", "diagnostics"] as const),
			file: Type.String({ description: "Java or Kotlin file to query, absolute or relative to the session cwd" }),
			line: Type.Optional(Type.Number({ description: "1-based line for definition/references/hover/implementations" })),
			column: Type.Optional(Type.Number({ description: "1-based column (character, not byte); defaults to 1" })),
			query: Type.Optional(
				Type.String({ description: "action=symbols only: search workspace symbols matching this text instead of the file's symbols" }),
			),
			includeDeclaration: Type.Optional(Type.Boolean({ description: "action=references: include the declaration itself (default true)" })),
		}),

		async execute(_toolCallId, params, _signal, onUpdate, ctx: ExtensionContext) {
			const missing = missingBundle();
			if (missing) return { content: [{ type: "text", text: missing }], details: { error: "missing-bundle" } };

			const path = isAbsolute(params.file) ? params.file : resolve(ctx.cwd, params.file);
			if (!existsSync(path)) {
				return { content: [{ type: "text", text: `No such file: ${path}` }], details: { error: "no-file" } };
			}
			if (!LANGUAGE_ID[extname(path)]) {
				return {
					content: [{ type: "text", text: `ij_lsp only serves Java and Kotlin; ${basename(path)} is neither.` }],
					details: { error: "unsupported-filetype" },
				};
			}
			const root = findRoot(path);
			if (!root) {
				return {
					content: [{ type: "text", text: `Could not find a project root (git, pom.xml, settings.gradle) above ${path}.` }],
					details: { error: "no-root" },
				};
			}
			const needsPosition = ["definition", "references", "hover", "implementations"].includes(params.action);
			if (needsPosition && !params.line) {
				return { content: [{ type: "text", text: `action=${params.action} needs a 1-based line.` }], details: { error: "no-position" } };
			}

			const client = clientFor(root);
			const note = (text: string) => onUpdate?.({ content: [{ type: "text", text }], details: { root, status: text } });
			note(`intellij-server: ${client.busy ?? "starting"}`);

			const started = Date.now();
			await client.ensureReady();
			const uri = await client.openFile(path);
			const lines = new LineCache();

			if (params.action === "symbols") {
				if (params.query) {
					const result = (await client.query("workspace/symbol", { query: params.query }, (s) => note(`intellij-server: ${s}`))) ?? [];
					const text = result.length
						? formatSymbols(result, root, lines).join("\n")
						: `No workspace symbol matches "${params.query}".`;
					return finish(text, { root, count: result.length, ms: Date.now() - started });
				}
				const result = (await client.query("textDocument/documentSymbol", { textDocument: { uri } }, (s) => note(`intellij-server: ${s}`))) ?? [];
				const text = result.length ? formatSymbols(result, root, lines).join("\n") : `No symbols in ${basename(path)}.`;
				return finish(text, { root, count: result.length, ms: Date.now() - started });
			}

			if (params.action === "diagnostics") {
				// Analysis needs the build-tool import to have produced a module first; on a cold
				// monorepo that is the same minutes-long wait as the first navigation request.
				await client.awaitIdle(IDLE_TIMEOUT_MS, (s) => note(`intellij-server: ${s}`));
				note("intellij-server: analyzing");
				const diags = await client.diagnostics(uri, DIAGNOSTICS_TIMEOUT_MS);
				const text = diags.length
					? formatDiagnostics(diags, uri, root, lines).join("\n")
					: `No diagnostics for ${basename(path)}: the server analyzed it and reports no problems.`;
				return finish(text, { root, count: diags.length, ms: Date.now() - started });
			}

			const text = readFileSync(path, "utf8");
			const position = toPosition(text, params.line as number, params.column ?? 1);
			const textDocument = { uri };
			const progress = (s: string) => note(`intellij-server: ${s}`);

			switch (params.action) {
				case "hover": {
					const result = await client.query("textDocument/hover", { textDocument, position }, progress);
					const body = stripIntellijLinks(hoverText(result?.contents));
					return finish(body || `No hover information at ${params.line}:${params.column ?? 1}.`, { root, ms: Date.now() - started });
				}
				case "definition":
				case "implementations": {
					const method = params.action === "definition" ? "textDocument/definition" : "textDocument/implementation";
					const result = (await client.query(method, { textDocument, position }, progress)) ?? [];
					const locations = Array.isArray(result) ? result : [result];
					const text_ = locations.length
						? locations.map((loc: Json) => formatLocation(loc, root, lines)).join("\n")
						: `No ${params.action} found at ${params.line}:${params.column ?? 1}.`;
					return finish(text_, { root, count: locations.length, ms: Date.now() - started });
				}
				case "references": {
					const result =
						(await client.query(
							"textDocument/references",
							{ textDocument, position, context: { includeDeclaration: params.includeDeclaration ?? true } },
							progress,
						)) ?? [];
					const text_ = result.length
						? result.map((loc: Json) => formatLocation(loc, root, lines)).join("\n")
						: `No references found at ${params.line}:${params.column ?? 1}.`;
					return finish(text_, { root, count: result.length, ms: Date.now() - started });
				}
				default:
					return { content: [{ type: "text", text: `Unsupported action ${params.action}.` }], details: { error: "bad-action" } };
			}

			function finish(text: string, details: Record<string, unknown>) {
				return { content: [{ type: "text" as const, text: clamp(text) }], details };
			}
		},
	});

	pi.registerCommand("ij-lsp", {
		description: "IntelliJ language server: status | stop",
		handler: async (args, ctx) => {
			const sub = (args ?? "").trim();
			if (sub === "stop") {
				const all = [...clients.values()];
				clients.clear();
				await Promise.all(all.map((c) => c.stop()));
				ctx.ui.notify(`Stopped ${all.length} IntelliJ language server client(s).`, "info");
				return;
			}
			if (clients.size === 0) {
				ctx.ui.notify(`No IntelliJ language server running. Bundle: ${BUNDLE}`, "info");
				return;
			}
			const rows = [...clients.entries()].map(([root, client]) => `${root} — ${client.busy ?? "idle"}`);
			ctx.ui.notify(rows.join("\n"), "info");
		},
	});

	pi.on("session_shutdown", async () => {
		const all = [...clients.values()];
		clients.clear();
		await Promise.all(all.map((c) => c.stop()));
	});
}
