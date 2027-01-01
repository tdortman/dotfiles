// Integration tests for agy-computer-mcp over real stdio JSON-RPC and with a stubbed DesktopSession
// for screenshot and elicitation paths that would otherwise open OS prompts.
//
// Run: BUN_BE_BUN=1 unsafe-omp run --install=fallback home/dot_local/share/agy-computer/server.test.ts

import assert from "node:assert/strict";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { createMcpServer } from "./server";

const LAUNCHER = join(import.meta.dir, "..", "..", "bin", "executable_agy-computer-mcp");
// Valid 1x1 transparent PNG.
const TINY_PNG = Buffer.from(
	"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
	"base64",
);

async function spawnStdioMcp() {
	const proc = Bun.spawn([LAUNCHER], {
		stdin: "pipe",
		stdout: "pipe",
		stderr: "pipe",
	});
	const lines = createInterface({
		input: Readable.fromWeb(proc.stdout as unknown as Parameters<typeof Readable.fromWeb>[0]),
	})[Symbol.asyncIterator]();
	const errLines = createInterface({
		input: Readable.fromWeb(proc.stderr as unknown as Parameters<typeof Readable.fromWeb>[0]),
	})[Symbol.asyncIterator]();
	const stderrChunks: string[] = [];

	async function readStderrLine(): Promise<string> {
		const next = await errLines.next();
		if (next.done) throw new Error("MCP server closed stderr unexpectedly");
		stderrChunks.push(next.value);
		return next.value;
	}

	async function rpc<T = Record<string, unknown>>(msg: Record<string, unknown>): Promise<T> {
		proc.stdin.write(`${JSON.stringify(msg)}\n`);
		await proc.stdin.flush();
		if (!("id" in msg)) return undefined as T;
		const next = await lines.next();
		if (next.done) {
			throw new Error(`MCP server closed stdout unexpectedly. stderr=${stderrChunks.join("\n")}`);
		}
		return JSON.parse(next.value) as T;
	}

	async function close() {
		proc.stdin.end();
		const code = await proc.exited;
		return { code, stderr: stderrChunks.join("\n") };
	}

	return { rpc, readStderrLine, close };
}

function makeFakeDesktopSession() {
	let controlActive = false;
	const capabilities = {
		backend: "fake",
		capture: true,
		input: true,
		ax: true,
		backgroundWindowInput: true,
		takeover: true,
		applications: true,
		menus: false,
		heldInput: false,
		spaces: false,
		globalEscape: false,
		secureInput: false,
		capturePermission: "granted",
		inputPermission: "granted",
		axPermission: "granted",
		screenLocked: false,
		displayAsleep: false,
		displayServer: "wayland",
	};
	return {
		capabilities,
		screenState: { screenLocked: false, displayAsleep: false },
		escapeStops: 0,
		async listDisplays() {
			return [{ id: "d1", name: "Fake", x: 0, y: 0, width: 1280, height: 800, scale: 1, primary: true }];
		},
		async listWindows() {
			return [{ id: "w1", app: "FakeApp", title: "Main", pid: 1234, x: 0, y: 0, width: 640, height: 480, focused: true }];
		},
		async capture(target: string) {
			return {
				data: TINY_PNG,
				width: 1,
				height: 1,
				coordinateWidth: 640,
				coordinateHeight: 480,
				sourceWidth: 640,
				sourceHeight: 480,
				target,
			};
		},
		async captureRegion(target: string, region: { x: number; y: number; width: number; height: number }) {
			return {
				data: TINY_PNG,
				width: 1,
				height: 1,
				coordinateWidth: 640,
				coordinateHeight: 480,
				sourceWidth: 640,
				sourceHeight: 480,
				target,
				region,
			};
		},
		acquireControl() {
			controlActive = true;
			return { active: true };
		},
		releaseControl() {
			controlActive = false;
			return { active: false };
		},
		controlState() {
			return { active: controlActive };
		},
		holdDisplayUntilReleased() {},
		releaseDisplayAwake() {},
		setRunDeadline() {},
		cancel() {},
		retire() {},
		async close() {},
	};
}

async function testStdioIntegration() {
	const client = await spawnStdioMcp();
	try {
		const init = await client.rpc<{
			result: { protocolVersion: string; serverInfo: { name: string; version: string }; instructions: string };
		}>({
			jsonrpc: "2.0",
			id: 1,
			method: "initialize",
			params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "test", version: "1.0" } },
		});
		assert.equal(init.result.protocolVersion, "2025-06-18");
		assert.equal(init.result.serverInfo.name, "omp-computer");
		assert.match(init.result.instructions, /computer:\/\/reference/);
		assert.match(init.result.instructions, /AX/);

		await client.rpc({ jsonrpc: "2.0", method: "notifications/initialized" });

		const tools = await client.rpc<{ result: { tools: Array<{ name: string }> } }>({
			jsonrpc: "2.0",
			id: 2,
			method: "tools/list",
		});
		assert.deepEqual(
			tools.result.tools.map((t) => t.name),
			["run", "capabilities", "close"],
		);

		const resources = await client.rpc<{ result: { resources: Array<{ uri: string }> } }>({
			jsonrpc: "2.0",
			id: 3,
			method: "resources/list",
		});
		assert.deepEqual(
			resources.result.resources.map((r) => r.uri),
			["computer://reference"],
		);

		const templates = await client.rpc<{ result: { resourceTemplates: unknown[] } }>({
			jsonrpc: "2.0",
			id: 4,
			method: "resources/templates/list",
		});
		assert.deepEqual(templates.result.resourceTemplates, []);

		const ref = await client.rpc<{ result: { contents: Array<{ text: string; mimeType: string }> } }>({
			jsonrpc: "2.0",
			id: 5,
			method: "resources/read",
			params: { uri: "computer://reference" },
		});
		assert.equal(ref.result.contents[0]?.mimeType, "text/markdown");
		assert.ok((ref.result.contents[0]?.text.length ?? 0) > 5000);

		const caps = await client.rpc<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 6,
			method: "tools/call",
			params: { name: "capabilities", arguments: {} },
		});
		const parsedCaps: { backend: string; capture: boolean } = JSON.parse(caps.result.content[0]!.text);
		assert.ok(parsedCaps.backend);
		assert.equal(typeof parsedCaps.capture, "boolean");

		// Lexical bindings persist across calls and stray stdout writes do not break JSON-RPC framing.
		const run1 = await client.rpc<{ result: { content: Array<{ type: string; text: string }>; isError?: boolean } }>({
			jsonrpc: "2.0",
			id: 7,
			method: "tools/call",
			params: {
				name: "run",
				arguments: {
					code: `let persisted = 41; process.stdout.write("stdout-ok\\n"); console.log("logged"); const wins = await desktop.windows(); return Array.isArray(wins);`,
					read_only: true,
				},
			},
		});
		assert.equal(run1.result.isError, undefined);
		assert.match(run1.result.content.map((c) => c.text).join("\n"), /logged/);
		assert.equal(run1.result.content.at(-1)?.text, "true");

		const run2 = await client.rpc<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 8,
			method: "tools/call",
			params: { name: "run", arguments: { code: "persisted + 1", read_only: true } },
		});
		assert.equal(run2.result.content[0]?.text, "42");

		// read_only blocks mutating operations.
		const blocked = await client.rpc<{ result: { content: Array<{ text: string }>; isError?: boolean } }>({
			jsonrpc: "2.0",
			id: 9,
			method: "tools/call",
			params: { name: "run", arguments: { code: `await desktop.clipboard.write("blocked")`, read_only: true } },
		});
		assert.equal(blocked.result.isError, true);
		assert.match(blocked.result.content[0]!.text, /read-only run/);

		// notifications/cancelled aborts an in-flight wait once the run writes directly to fd 2.
		const cancelPromise = client.rpc<{ result: { content: Array<{ text: string }>; isError?: boolean } }>({
			jsonrpc: "2.0",
			id: 10,
			method: "tools/call",
			params: {
				name: "run",
				arguments: {
					code: `require("node:fs").writeSync(2, "CANCEL_READY\\n"); await wait(30000);`,
					read_only: true,
				},
			},
		});
		while ((await client.readStderrLine()) !== "CANCEL_READY") {
			// wait until the run enters wait()
		}
		await client.rpc({ jsonrpc: "2.0", method: "notifications/cancelled", params: { requestId: 10 } });
		const cancelled = await cancelPromise;
		assert.equal(cancelled.result.isError, true);
		assert.match(cancelled.result.content[0]!.text, /aborted/i);

		// close terminates the worker process so prior lexical bindings and globals are wiped.
		const closed = await client.rpc<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 11,
			method: "tools/call",
			params: { name: "close", arguments: {} },
		});
		assert.equal(closed.result.content[0]?.text, "Closed computer session");

		const afterClose = await client.rpc<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 12,
			method: "tools/call",
			params: { name: "run", arguments: { code: "typeof persisted", read_only: true } },
		});
		assert.equal(afterClose.result.content[0]?.text, "undefined");
	} finally {
		const { code } = await client.close();
		assert.equal(code, 0);
	}
}

async function testScreenshotAndElicitation() {
	const outbound: Array<Record<string, unknown>> = [];
	let approveElicitation = false;
	const server = createMcpServer({
		createSession: () => makeFakeDesktopSession(),
		write(line) {
			const parsed = JSON.parse(line) as Record<string, unknown>;
			outbound.push(parsed);
			if (parsed.method === "elicitation/create" && parsed.id !== undefined) {
				queueMicrotask(() => {
					void server.handleMessage({
						jsonrpc: "2.0",
						id: parsed.id as string | number,
						result: approveElicitation ? { action: "accept", content: { approve: true } } : { action: "decline" },
					});
				});
			}
		},
	});

	const send = async <T = Record<string, unknown>>(msg: Record<string, unknown>): Promise<T> => {
		const before = outbound.length;
		await server.handleMessage(msg);
		const reply = outbound.slice(before).find((m) => m.id === msg.id);
		assert.ok(reply, `No reply for id=${String(msg.id)}`);
		assert.equal("error" in reply, false, `Unexpected RPC error: ${JSON.stringify(reply)}`);
		return reply as T;
	};

	try {
		await send({
			jsonrpc: "2.0",
			id: 1,
			method: "initialize",
			params: { protocolVersion: "2025-06-18", capabilities: {} },
		});

		const shot = await send<{ result: { content: Array<Record<string, unknown>>; isError?: boolean } }>({
			jsonrpc: "2.0",
			id: 2,
			method: "tools/call",
			params: {
				name: "run",
				arguments: { code: `const w = await desktop.window({ app: "FakeApp" }); await w.screenshot();`, read_only: true },
			},
		});
		assert.equal(shot.result.isError, undefined);
		const imageBlock = shot.result.content.find((c) => c.type === "image");
		assert.deepEqual(imageBlock, {
			type: "image",
			data: TINY_PNG.toString("base64"),
			mimeType: "image/png",
		});

		const noUiControl = await send<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 3,
			method: "tools/call",
			params: {
				name: "run",
				arguments: { code: `return await desktop.control.acquire({ reason: "need control" })` },
			},
		});
		const noUiParsed: { active: boolean } = JSON.parse(noUiControl.result.content[0]!.text);
		assert.equal(noUiParsed.active, false);

		await send({
			jsonrpc: "2.0",
			id: 4,
			method: "initialize",
			params: { protocolVersion: "2025-06-18", capabilities: { elicitation: {} } },
		});

		approveElicitation = true;
		const approvedControl = await send<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 5,
			method: "tools/call",
			params: {
				name: "run",
				arguments: {
					code: `const r = await desktop.control.acquire({ reason: "approved test" }); await desktop.control.release(); return r;`,
				},
			},
		});
		assert.deepEqual(JSON.parse(approvedControl.result.content[0]!.text), { active: true });

		approveElicitation = false;
		const declinedControl = await send<{ result: { content: Array<{ text: string }> } }>({
			jsonrpc: "2.0",
			id: 6,
			method: "tools/call",
			params: {
				name: "run",
				arguments: { code: `return await desktop.control.acquire({ reason: "declined test" })` },
			},
		});
		const declinedParsed: { active: boolean } = JSON.parse(declinedControl.result.content[0]!.text);
		assert.equal(declinedParsed.active, false);
	} finally {
		await server.shutdown();
	}
}

await testStdioIntegration();
console.log("PASS: stdio integration");
await testScreenshotAndElicitation();
console.log("PASS: screenshot and elicitation");
