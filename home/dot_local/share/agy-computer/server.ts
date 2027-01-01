// Exposes omp's persistent ComputerWorkerCore desktop runtime over stdio MCP for agy.
//
// Usage: BUN_BE_BUN=1 unsafe-omp run --install=fallback server.ts
//
// Matches the installed omp version the way agy-spotlight/shaper.ts does, so the JS runtime,
// prompts, and pi_natives ABI stay in lockstep with omp without a separate build or lockfile.

import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { createInterface } from "node:readline";

// Keep MCP stdout exclusively for JSON-RPC frames; route any incidental logs to stderr.
const IS_WORKER = process.argv.includes("--worker");
const rawStdoutWrite = process.stdout.write.bind(process.stdout);
if (import.meta.main && !IS_WORKER) {
	process.stdout.write = process.stderr.write.bind(process.stderr) as typeof process.stdout.write;
	for (const level of ["log", "info", "warn", "debug"] as const) {
		console[level] = console.error.bind(console);
	}
}

const SUPPORTED_PROTOCOL_VERSIONS: Record<string, true> = {
	"2025-11-25": true,
	"2025-06-18": true,
	"2025-03-26": true,
	"2024-11-05": true,
};
const DEFAULT_PROTOCOL_VERSION = "2025-06-18";
// Stay under omp's coordinate-safe threshold so screenshots inline cleanly in agy and click coordinates match.
const DEFAULT_MAX_WIDTH = 1280;
const DEFAULT_MAX_HEIGHT = 896;
const DEFAULT_TIMEOUT_SEC = 120;
const MAX_TIMEOUT_SEC = 300;
const CAPABILITIES_TIMEOUT_MS = 10_000;
const CLOSE_TIMEOUT_MS = 2_500;
const REFERENCE_URI = "computer://reference";

type JsonRpcId = string | number;

type JsonRpcMessage = {
	jsonrpc?: string;
	id?: JsonRpcId;
	method?: string;
	params?: Record<string, unknown>;
	result?: unknown;
	error?: { code: number; message: string; data?: unknown };
};

type McpContent =
	| { type: "text"; text: string }
	| { type: "image"; data: string; mimeType: string };

type TakeoverMode = "fallback" | "foreground" | "always" | "refuse";

type ComputerWorkerInbound =
	| { type: "ping"; id: string }
	| {
			type: "run";
			id: string;
			code: string;
			timeoutMs: number;
			session: ComputerSessionSnapshot;
			escape: { key: string; acknowledged: number };
	  }
	| { type: "capabilities"; id: string; session: ComputerSessionSnapshot; escape: { key: string; acknowledged: number } }
	| { type: "abort"; id: string }
	| { type: "tool-reply"; id: string; reply: { ok: true; value: unknown } | { ok: false; error: RunErrorPayload } }
	| { type: "close" };

type RunErrorPayload = {
	name: string;
	message: string;
	stack?: string;
	isToolError: boolean;
	isAbort: boolean;
};

type DesktopCaps = Record<string, unknown> & {
	screenLocked?: boolean;
	displayAsleep?: boolean;
	secureInput?: boolean;
	secureInputApp?: string;
};

type ComputerRunOk = {
	displays: Array<{ type: "text"; text: string } | { type: "image"; data: string; mimeType: string; detail?: string }>;
	returnValue: unknown;
	screenshots: unknown[];
	capabilities?: DesktopCaps;
};

type ComputerWorkerOutbound =
	| { type: "ready" }
	| { type: "session-opened"; agentCursor: boolean }
	| { type: "control-revoked"; id: string }
	| { type: "pong"; id: string }
	| { type: "result"; id: string; ok: true; payload: ComputerRunOk }
	| { type: "result"; id: string; ok: false; error: RunErrorPayload; output?: ComputerRunOk }
	| { type: "capabilities"; id: string; ok: true; capabilities: Record<string, unknown> }
	| { type: "capabilities"; id: string; ok: false; error: RunErrorPayload }
	| { type: "tool-call"; id: string; runId: string; name: string; args: unknown }
	| { type: "control-request"; id: string; runId: string; operation: string; reason: string; timeoutMs: number }
	| { type: "closed" };

type ComputerSessionSnapshot = {
	cwd: string;
	sessionId: string;
	captureMaxWidth: number;
	captureMaxHeight: number;
	display: string;
	agentCursor: boolean;
	readOnly: boolean;
	takeover: TakeoverMode;
};

type ComputerWorkerTransport = {
	send(message: ComputerWorkerOutbound): void;
	onMessage(handler: (message: ComputerWorkerInbound) => void): () => void;
	close(): void;
};

type OmpModules = {
	version: string;
	ComputerWorkerCore: new (transport: ComputerWorkerTransport, createSession?: unknown) => unknown;
	screenStateNotice: (state: unknown) => string | undefined;
	secureInputNotice: (caps: unknown) => string | undefined;
	secureInputReminder: (caps: unknown) => string;
	modelChoosesTakeover: (mode: TakeoverMode) => boolean;
	renderPrompt: (template: string, vars: Record<string, unknown>) => string;
	packageDir: string;
};

const VALID_TAKEOVER_MODES: Record<TakeoverMode, true> = {
	fallback: true,
	foreground: true,
	always: true,
	refuse: true,
};

function positiveIntEnv(name: string, fallback: number): number {
	const raw = process.env[name];
	if (!raw) return fallback;
	const parsed = Number.parseInt(raw, 10);
	return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

let cachedVersion: string | undefined;

export function ompVersion(): string {
	if (cachedVersion) return cachedVersion;
	const { BUN_BE_BUN: _, ...env } = process.env;
	const said = Bun.spawnSync([process.execPath, "--version"], { env }).stdout.toString();
	const version = /omp\/(\S+)/.exec(said)?.[1];
	if (!version) throw new Error(`omp does not tell its version: ${said.trim()}`);
	cachedVersion = version;
	return version;
}

let cachedModules: Promise<OmpModules> | undefined;

function loadOmpModules(explicitVersion?: string): Promise<OmpModules> {
	return (cachedModules ??= (async () => {
		const version = explicitVersion ?? ompVersion();
		const [workerMod, protocolMod, promptMod] = await Promise.all([
			import(`@oh-my-pi/pi-coding-agent@${version}/tools/computer/worker`),
			import(`@oh-my-pi/pi-coding-agent@${version}/tools/computer/protocol`),
			import(`@oh-my-pi/pi-utils@${version}/prompt`),
		]);
		const pkgPath = Bun.resolveSync(`@oh-my-pi/pi-coding-agent@${version}/package.json`, import.meta.dir);
		return {
			version,
			ComputerWorkerCore: workerMod.ComputerWorkerCore,
			screenStateNotice: protocolMod.screenStateNotice,
			secureInputNotice: protocolMod.secureInputNotice,
			secureInputReminder: protocolMod.secureInputReminder,
			modelChoosesTakeover: protocolMod.modelChoosesTakeover,
			renderPrompt: promptMod.render,
			packageDir: dirname(pkgPath),
		};
	})().catch((error) => {
		cachedModules = undefined;
		throw error;
	}));
}

function readOmpPrompt(packageDir: string, relPath: string): string {
	return readFileSync(join(packageDir, "src", "prompts", relPath), "utf8");
}

function renderInstructions(omp: OmpModules, takeover: TakeoverMode): string {
	const vars = { ompTakeover: !omp.modelChoosesTakeover(takeover), takeover, act: false };
	const core = omp.renderPrompt(readOmpPrompt(omp.packageDir, "tools/computer-core.md"), vars);
	const system = omp.renderPrompt(readOmpPrompt(omp.packageDir, "system/computer-use.md"), vars);
	return [
		"Controls the host desktop through omp's persistent ComputerWorkerCore JavaScript runtime.",
		`Tools: \`run\` (execute JS with \`desktop\`/\`computer\`, \`wait\`, \`assert\` in scope; pass a brief 2-6 word \`summary\` for the UI), \`capabilities\`, and \`close\`. Read MCP resource \`${REFERENCE_URI}\` for the full API reference.`,
		"",
		core,
		"",
		system,
	].join("\n");
}

function formatReturnValue(value: unknown): string {
	if (typeof value === "string") return value;
	try {
		return JSON.stringify(value, null, 2);
	} catch {
		return String(value);
	}
}

function formatRunContent(
	omp: OmpModules,
	secureInputShown: { held: boolean; app?: string },
	payload: ComputerRunOk | undefined,
	error?: RunErrorPayload,
): McpContent[] {
	const content: McpContent[] = [];
	const caps = payload?.capabilities;

	const stateNote = omp.screenStateNotice(caps);
	if (stateNote) content.push({ type: "text", text: stateNote });

	if (caps && !caps.screenLocked) {
		const repeat = Boolean(caps.secureInput && secureInputShown.held && caps.secureInputApp === secureInputShown.app);
		secureInputShown.held = Boolean(caps.secureInput);
		secureInputShown.app = caps.secureInputApp;
		const note = repeat ? omp.secureInputReminder(caps) : omp.secureInputNotice(caps);
		if (note) content.push({ type: "text", text: note });
	}

	const textLines: string[] = [];
	if (payload) {
		for (const item of payload.displays) {
			if (item.type === "text") textLines.push(item.text);
		}
	}
	if (textLines.length > 0) {
		content.push({ type: "text", text: textLines.join("\n") });
	}
	if (payload && payload.returnValue !== undefined) {
		content.push({ type: "text", text: formatReturnValue(payload.returnValue) });
	}
	if (payload) {
		for (const item of payload.displays) {
			if (item.type === "image") {
				content.push({ type: "image", data: item.data, mimeType: item.mimeType });
			}
		}
	}
	if (error) {
		content.push({ type: "text", text: `${error.name}: ${error.message}` });
	}
	if (content.length === 0) {
		content.push({ type: "text", text: "ok" });
	}
	return content;
}

const TOOLS = [
	{
		name: "run",
		description:
			"Run JavaScript in omp's persistent desktop session. Top-level await is supported; `desktop` (alias `computer`), `wait`, `assert`, and `console.log` are in scope. Window handles, screenshot frames, and AX refs persist across calls until `close`. Screenshots are returned inline as images.",
		inputSchema: {
			type: "object",
			properties: {
				code: {
					type: "string",
					description:
						"JavaScript to execute with `desktop` (alias `computer`), `wait`, and `assert` in scope. Example: `const w = await desktop.window({ app: 'Firefox' }); return await w.ax();`",
				},
				summary: {
					type: "string",
					description:
						"Brief 2-6 word description of what this call does for the UI (e.g. 'List LibreWolf windows', 'Screenshot Spotify').",
				},
				read_only: {
					type: "boolean",
					description: "When true, blocks all desktop input/mutation and clipboard writes (inspection only).",
					default: false,
				},
				timeout: {
					type: "number",
					description: `Run budget in seconds (default ${DEFAULT_TIMEOUT_SEC}, max ${MAX_TIMEOUT_SEC}).`,
				},
				cwd: {
					type: "string",
					description: "Working directory for the run (defaults to server cwd).",
				},
			},
			required: ["code"],
			additionalProperties: false,
		},
	},
	{
		name: "capabilities",
		description:
			"Inspect desktop backend capabilities, permissions (capture, input, accessibility), and supported features without performing any action.",
		inputSchema: {
			type: "object",
			properties: {},
			additionalProperties: false,
		},
	},
	{
		name: "close",
		description:
			"End the persistent desktop session, releasing window handles, screenshot frames, AX refs, and any acquired control. The next `run` or `capabilities` call opens a fresh session.",
		inputSchema: {
			type: "object",
			properties: {},
			additionalProperties: false,
		},
	},
] as const;

type WorkerBridge = {
	send: (message: ComputerWorkerInbound) => void;
	close: () => Promise<void>;
	pendingRuns: Map<
		string,
		{
			resolve: (result: { payload?: ComputerRunOk; error?: RunErrorPayload }) => void;
			reject: (error: Error) => void;
		}
	>;
	pendingCapabilities: Map<
		string,
		{
			resolve: (caps: Record<string, unknown>) => void;
			reject: (error: Error) => void;
		}
	>;
};

export type ServerOptions = {
	write?: (line: string) => void;
	createSession?: unknown;
	defaultCwd?: string;
	display?: string;
	maxWidth?: number;
	maxHeight?: number;
	takeover?: TakeoverMode;
	agentCursor?: boolean;
};

export function createMcpServer(options: ServerOptions = {}) {
	const write = options.write ?? ((line: string) => rawStdoutWrite(line));
	const sessionId = `agy-computer-${randomUUID()}`;
	const escapeKey = `agy-computer-${randomUUID()}`;
	const defaultCwd = options.defaultCwd ?? process.cwd();
	const display = options.display ?? process.env.AGY_COMPUTER_DISPLAY ?? "all";
	const maxWidth = options.maxWidth ?? positiveIntEnv("AGY_COMPUTER_MAX_WIDTH", DEFAULT_MAX_WIDTH);
	const maxHeight = options.maxHeight ?? positiveIntEnv("AGY_COMPUTER_MAX_HEIGHT", DEFAULT_MAX_HEIGHT);
	const rawTakeover = process.env.AGY_COMPUTER_TAKEOVER;
	const takeover: TakeoverMode =
		options.takeover ??
		(rawTakeover && Object.hasOwn(VALID_TAKEOVER_MODES, rawTakeover) ? (rawTakeover as TakeoverMode) : "fallback");
	const agentCursor = options.agentCursor ?? process.env.AGY_COMPUTER_AGENT_CURSOR !== "0";

	let nextId = 0;
	let clientSupportsElicitation = false;
	const pendingClientRequests = new Map<JsonRpcId, { resolve: (value: unknown) => void; reject: (err: Error) => void }>();
	const inflightRpcRuns = new Map<JsonRpcId, string>();
	const secureInputShown: { held: boolean; app?: string } = { held: false };

	let worker: WorkerBridge | undefined;

	function sendJson(message: Record<string, unknown>): void {
		write(`${JSON.stringify(message)}\n`);
	}

	function sendResult(id: JsonRpcId, result: unknown): void {
		sendJson({ jsonrpc: "2.0", id, result });
	}

	function sendError(id: JsonRpcId, code: number, message: string): void {
		sendJson({ jsonrpc: "2.0", id, error: { code, message } });
	}

	function requestClient(method: string, params: Record<string, unknown>, timeoutMs: number): Promise<unknown> {
		const id = `srv-${++nextId}`;
		const { promise, resolve, reject } = Promise.withResolvers<unknown>();
		const timer = setTimeout(() => {
			if (!pendingClientRequests.delete(id)) return;
			reject(new Error("timed out"));
		}, Math.max(1, timeoutMs));
		pendingClientRequests.set(id, {
			resolve: (value) => {
				clearTimeout(timer);
				resolve(value);
			},
			reject: (err) => {
				clearTimeout(timer);
				reject(err);
			},
		});
		sendJson({ jsonrpc: "2.0", id, method, params });
		return promise;
	}

	async function handleControlRequest(
		bridge: WorkerBridge,
		msg: Extract<ComputerWorkerOutbound, { type: "control-request" }>,
	): Promise<void> {
		let verdict: "approved" | "denied" | "no-ui" | "unanswered" = "no-ui";
		if (clientSupportsElicitation && msg.timeoutMs > 0) {
			try {
				const raw = await requestClient(
					"elicitation/create",
					{
						message: `Computer use requests "${msg.operation}": ${msg.reason}`,
						requestedSchema: {
							type: "object",
							properties: {
								approve: { type: "boolean", title: "Allow this operation?", default: false },
							},
							required: ["approve"],
						},
					},
					msg.timeoutMs,
				);
				const accepted =
					raw !== null &&
					typeof raw === "object" &&
					"action" in raw &&
					raw.action === "accept" &&
					"content" in raw &&
					raw.content !== null &&
					typeof raw.content === "object" &&
					"approve" in raw.content &&
					raw.content.approve === true;
				verdict = accepted ? "approved" : "denied";
			} catch (err) {
				verdict = err instanceof Error && err.message === "timed out" ? "unanswered" : "no-ui";
			}
		}
		bridge.send({ type: "tool-reply", id: msg.id, reply: { ok: true, value: verdict } });
	}

	async function ensureWorker(): Promise<{ omp: OmpModules; bridge: WorkerBridge }> {
		const omp = await loadOmpModules();
		if (worker) return { omp, bridge: worker };

		const pendingRuns: WorkerBridge["pendingRuns"] = new Map();
		const pendingCapabilities: WorkerBridge["pendingCapabilities"] = new Map();
		const { promise: readyPromise, resolve: readyResolve, reject: readyReject } = Promise.withResolvers<void>();
		const { promise: closedPromise, resolve: closedResolve } = Promise.withResolvers<void>();
		let closed = false;
		let sendInbound: ((message: ComputerWorkerInbound) => void) | undefined;
		let terminateChild: (() => void) | undefined;

		function failPending(reason: string): void {
			for (const p of pendingRuns.values()) p.reject(new Error(reason));
			pendingRuns.clear();
			for (const p of pendingCapabilities.values()) p.reject(new Error(reason));
			pendingCapabilities.clear();
		}

		const bridge: WorkerBridge = {
			send(message) {
				sendInbound?.(message);
			},
			async close() {
				if (closed) return;
				closed = true;
				if (worker === bridge) worker = undefined;
				try {
					sendInbound?.({ type: "close" });
				} catch {
					// Child may already be gone.
				}
				const closeTimer = Promise.withResolvers<void>();
				const closeHandle = setTimeout(closeTimer.resolve, CLOSE_TIMEOUT_MS);
				closeHandle.unref?.();
				try {
					await Promise.race([closedPromise, closeTimer.promise]);
				} finally {
					clearTimeout(closeHandle);
				}
				terminateChild?.();
				failPending("Computer session closed");
			},
			pendingRuns,
			pendingCapabilities,
		};

		function handleOutbound(msg: ComputerWorkerOutbound): void {
			switch (msg.type) {
				case "ready":
					readyResolve();
					return;
				case "result": {
					const pending = pendingRuns.get(msg.id);
					if (!pending) return;
					pendingRuns.delete(msg.id);
					if (msg.ok) pending.resolve({ payload: msg.payload });
					else pending.resolve({ payload: msg.output, error: msg.error });
					return;
				}
				case "capabilities": {
					const pending = pendingCapabilities.get(msg.id);
					if (!pending) return;
					pendingCapabilities.delete(msg.id);
					if (msg.ok) pending.resolve(msg.capabilities);
					else pending.reject(new Error(`${msg.error.name}: ${msg.error.message}`));
					return;
				}
				case "control-request":
					void handleControlRequest(bridge, msg);
					return;
				case "tool-call":
					bridge.send({
						type: "tool-reply",
						id: msg.id,
						reply: {
							ok: false,
							error: {
								name: "ToolError",
								message: "Bridged omp session tools are unavailable in MCP mode",
								isToolError: true,
								isAbort: false,
							},
						},
					});
					return;
				case "closed":
					closed = true;
					if (worker === bridge) worker = undefined;
					failPending("Computer session closed");
					closedResolve();
					return;
			}
		}

		if (options.createSession) {
			// In-process mode when a custom session factory is injected (e.g. deterministic tests).
			const transport: ComputerWorkerTransport = {
				onMessage(handler) {
					sendInbound = handler;
					return () => {
						sendInbound = undefined;
					};
				},
				close() {
					closed = true;
					closedResolve();
				},
				send: handleOutbound,
			};
			new omp.ComputerWorkerCore(transport, options.createSession);
		} else {
			// Subprocess worker isolates globalThis/JsRuntime state so `close` resets cleanly and
			// crashes or stray stdout writes cannot disturb the MCP stdio stream.
			const child = Bun.spawn([process.execPath, "run", "--install=fallback", import.meta.path, "--worker", omp.version], {
				env: { ...process.env, BUN_BE_BUN: "1" },
				stdin: "pipe",
				stdout: "ignore",
				stderr: "inherit",
				ipc(message) {
					if (message && typeof message === "object" && "type" in message) {
						handleOutbound(message as ComputerWorkerOutbound);
					}
				},
			});
			sendInbound = (message) => child.send(message);
			terminateChild = () => {
				try {
					child.kill();
				} catch {
					// Already exited.
				}
			};
			void child.exited.then((code) => {
				if (worker === bridge) worker = undefined;
				const reason = closed ? "Computer session closed" : `Computer worker exited unexpectedly (code ${code})`;
				closed = true;
				readyReject(new Error(reason));
				failPending(reason);
				closedResolve();
			});
		}

		worker = bridge;
		const readyTimer = Promise.withResolvers<never>();
		const readyHandle = setTimeout(
			() => readyTimer.reject(new Error("Timed out starting computer worker")),
			CAPABILITIES_TIMEOUT_MS,
		);
		readyHandle.unref?.();
		try {
			await Promise.race([readyPromise, readyTimer.promise]);
		} catch (error) {
			await bridge.close();
			throw error;
		} finally {
			clearTimeout(readyHandle);
		}
		return { omp, bridge };
	}

	function buildSnapshot(readOnly: boolean, cwd?: string): ComputerSessionSnapshot {
		return {
			cwd: cwd || defaultCwd,
			sessionId,
			captureMaxWidth: maxWidth,
			captureMaxHeight: maxHeight,
			display,
			agentCursor,
			readOnly,
			takeover,
		};
	}

	async function callTool(rpcId: JsonRpcId, name: string, args: Record<string, unknown>) {
		if (name === "close") {
			if (worker) await worker.close();
			secureInputShown.held = false;
			secureInputShown.app = undefined;
			return { content: [{ type: "text", text: "Closed computer session" }] };
		}

		if (name === "capabilities") {
			const { bridge } = await ensureWorker();
			const id = `cap-${++nextId}`;
			const { promise, resolve, reject } = Promise.withResolvers<Record<string, unknown>>();
			const timer = setTimeout(() => {
				if (!bridge.pendingCapabilities.delete(id)) return;
				reject(new Error("Timed out fetching computer capabilities"));
			}, CAPABILITIES_TIMEOUT_MS);
			bridge.pendingCapabilities.set(id, {
				resolve: (caps) => {
					clearTimeout(timer);
					resolve(caps);
				},
				reject: (err) => {
					clearTimeout(timer);
					reject(err);
				},
			});
			bridge.send({
				type: "capabilities",
				id,
				session: buildSnapshot(true),
				escape: { key: escapeKey, acknowledged: 0 },
			});
			const caps = await promise;
			return { content: [{ type: "text", text: JSON.stringify(caps, null, 2) }] };
		}

		if (name === "run") {
			const code = args.code;
			if (typeof code !== "string" || code.trim().length === 0) {
				return {
					content: [{ type: "text", text: "Invalid argument: `code` must be a non-empty JavaScript string." }],
					isError: true,
				};
			}
			const readOnly = args.read_only === true;
			const rawTimeout = typeof args.timeout === "number" && Number.isFinite(args.timeout) ? args.timeout : DEFAULT_TIMEOUT_SEC;
			const timeoutMs = Math.round(Math.min(MAX_TIMEOUT_SEC, Math.max(1, rawTimeout)) * 1000);
			const cwd = typeof args.cwd === "string" && args.cwd.length > 0 ? args.cwd : defaultCwd;

			const { omp, bridge } = await ensureWorker();
			const runId = `run-${++nextId}`;
			const { promise, resolve, reject } = Promise.withResolvers<{ payload?: ComputerRunOk; error?: RunErrorPayload }>();
			bridge.pendingRuns.set(runId, { resolve, reject });
			inflightRpcRuns.set(rpcId, runId);
			try {
				bridge.send({
					type: "run",
					id: runId,
					code,
					timeoutMs,
					session: buildSnapshot(readOnly, cwd),
					escape: { key: escapeKey, acknowledged: 0 },
				});
				const outcome = await promise;
				const content = formatRunContent(omp, secureInputShown, outcome.payload, outcome.error);
				return { content, ...(outcome.error ? { isError: true } : {}) };
			} finally {
				inflightRpcRuns.delete(rpcId);
				bridge.pendingRuns.delete(runId);
			}
		}

		throw Object.assign(new Error(`Unknown tool: ${name}`), { rpcCode: -32602 });
	}

	async function handleMessage(msg: JsonRpcMessage): Promise<void> {
		// Response to a server-initiated request (such as elicitation/create).
		if (msg.method === undefined && msg.id !== undefined) {
			const pending = pendingClientRequests.get(msg.id);
			if (!pending) return;
			pendingClientRequests.delete(msg.id);
			if (msg.error) pending.reject(new Error(msg.error.message));
			else pending.resolve(msg.result);
			return;
		}

		const { id, method } = msg;
		const params = (msg.params ?? {}) as Record<string, unknown>;

		// Notifications (no id).
		if (id === undefined) {
			if (method === "notifications/cancelled") {
				const requestId = params.requestId as JsonRpcId | undefined;
				if (requestId !== undefined) {
					const runId = inflightRpcRuns.get(requestId);
					if (runId && worker) worker.send({ type: "abort", id: runId });
				}
			}
			return;
		}

		try {
			switch (method) {
				case "initialize": {
					const requested = typeof params.protocolVersion === "string" ? params.protocolVersion : DEFAULT_PROTOCOL_VERSION;
					const protocolVersion = Object.hasOwn(SUPPORTED_PROTOCOL_VERSIONS, requested) ? requested : DEFAULT_PROTOCOL_VERSION;
					const clientCaps = params.capabilities && typeof params.capabilities === "object" ? params.capabilities : undefined;
					clientSupportsElicitation = Boolean(clientCaps && "elicitation" in clientCaps && clientCaps.elicitation);
					const omp = await loadOmpModules();
					sendResult(id, {
						protocolVersion,
						capabilities: {
							tools: {},
							resources: {},
						},
						serverInfo: {
							name: "omp-computer",
							version: omp.version,
						},
						instructions: renderInstructions(omp, takeover),
					});
					return;
				}
				case "ping":
					sendResult(id, {});
					return;
				case "tools/list":
					sendResult(id, { tools: TOOLS });
					return;
				case "tools/call": {
					const toolName = String(params.name ?? "");
					const toolArgs = (params.arguments && typeof params.arguments === "object" ? params.arguments : {}) as Record<
						string,
						unknown
					>;
					const result = await callTool(id, toolName, toolArgs);
					sendResult(id, result);
					return;
				}
				case "resources/list":
					sendResult(id, {
						resources: [
							{
								uri: REFERENCE_URI,
								name: "omp Computer Use API Reference",
								description: "Full omp desktop/window/element JavaScript API documentation.",
								mimeType: "text/markdown",
							},
						],
					});
					return;
				case "resources/templates/list":
					sendResult(id, { resourceTemplates: [] });
					return;
				case "resources/read": {
					const uri = String(params.uri ?? "");
					if (uri !== REFERENCE_URI) {
						sendError(id, -32002, `Unknown resource URI: ${uri}`);
						return;
					}
					const omp = await loadOmpModules();
					const vars = { ompTakeover: !omp.modelChoosesTakeover(takeover), takeover, act: false };
					sendResult(id, {
						contents: [
							{
								uri: REFERENCE_URI,
								mimeType: "text/markdown",
								text: omp.renderPrompt(readOmpPrompt(omp.packageDir, "tools/computer.md"), vars),
							},
						],
					});
					return;
				}
				default:
					sendError(id, -32601, `Method not found: ${String(method)}`);
			}
		} catch (error) {
			const code =
				error !== null && typeof error === "object" && "rpcCode" in error && typeof error.rpcCode === "number"
					? error.rpcCode
					: -32603;
			const message = error instanceof Error ? error.message : String(error);
			sendError(id, code, message);
		}
	}

	return {
		handleMessage,
		async shutdown() {
			if (worker) await worker.close();
		},
	};
}

async function runWorkerProcess(): Promise<void> {
	const flagIdx = process.argv.indexOf("--worker");
	const version = flagIdx >= 0 ? process.argv[flagIdx + 1] : undefined;
	const omp = await loadOmpModules(version);
	let inboundHandler: ((message: ComputerWorkerInbound) => void) | undefined;
	const onMessage = (message: unknown) => {
		if (message && typeof message === "object" && "type" in message) {
			inboundHandler?.(message as ComputerWorkerInbound);
		}
	};
	process.on("message", onMessage);
	process.on("disconnect", () => inboundHandler?.({ type: "close" }));

	const transport: ComputerWorkerTransport = {
		onMessage(handler) {
			inboundHandler = handler;
			return () => {
				inboundHandler = undefined;
				process.off("message", onMessage);
			};
		},
		send(message) {
			if (typeof process.send === "function") process.send(message);
		},
		close() {
			process.exit(0);
		},
	};
	new omp.ComputerWorkerCore(transport);
}

async function main(): Promise<void> {
	if (IS_WORKER) {
		await runWorkerProcess();
		return;
	}
	const server = createMcpServer();
	const inflight = new Set<Promise<void>>();

	let shuttingDown = false;
	const shutdown = async (exitCode: number) => {
		if (shuttingDown) return;
		shuttingDown = true;
		await server.shutdown().catch(() => undefined);
		process.exit(exitCode);
	};

	process.on("SIGINT", () => void shutdown(0));
	process.on("SIGTERM", () => void shutdown(0));

	for await (const rawLine of createInterface({ input: process.stdin, crlfDelay: Infinity })) {
		const line = rawLine.trim();
		if (!line) continue;
		let parsed: JsonRpcMessage;
		try {
			parsed = JSON.parse(line) as JsonRpcMessage;
		} catch {
			rawStdoutWrite(`${JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } })}\n`);
			continue;
		}
		const task = server.handleMessage(parsed).finally(() => inflight.delete(task));
		inflight.add(task);
	}

	await Promise.allSettled(inflight);
	await shutdown(0);
}

if (import.meta.main) {
	void main();
}
