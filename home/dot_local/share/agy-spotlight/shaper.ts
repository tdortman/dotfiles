// Shortens long tool output of `agy`, for the hook `agy-spotlight`, enforces omp's TTSR rules on its tool calls, and
// trims its long chats, for `agy-account`, with omp's own code and Spotlight login.
//
// Usage: BUN_BE_BUN=1 omp run shaper.ts SOCKET
//
// `agy-account run` starts one and keeps its stdin open. Each connection to the socket carries one JSON request to
// shorten a result, check TTSR rules, or diagnose an edited file and gets one JSON answer. A line on stdin, which the
// sandboxed agent cannot reach, asks to trim a chat that no `agy` has open, or to check that one could be; its answer
// is a line on stdout. Bun fetches the release of omp's package that the running omp was built from, so shaping and
// rules always match the installed omp. The state omp keeps per session is kept per conversation here.

import { Database } from "bun:sqlite";
import {
	appendFileSync,
	closeSync,
	existsSync,
	fstatSync,
	mkdirSync,
	openSync,
	readFileSync,
	readSync,
	rmSync,
	writeFileSync,
} from "node:fs";
import { createServer } from "node:net";
import { homedir } from "node:os";
import { isAbsolute, join, normalize, relative, resolve } from "node:path";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";

type Block = { type: "text"; text: string } | { type: "toolCall"; id: string; name: string; arguments: unknown };
type Message = { role: string; content: Block[]; synthetic?: boolean; toolCallId?: string };
type Request = {
	conversation: string;
	step: number;
	tool: string;
	args: Record<string, unknown>;
	intent: string;
	text: string;
	/** What the model gets when nothing is cut. */
	plain: string;
	path?: string;
	range?: string;
	firstLine?: number;
	exitCode?: number;
	/** A file that holds exactly `text`. */
	artifact?: string;
	/** Where the caller puts the text a cut hides. */
	copy: string;
};

const AGY = join(homedir(), ".gemini/antigravity-cli");
const generated = (conversation: string) => join(AGY, "brain", conversation, ".system_generated");
/** Tells from which step on a trimmed chat still holds what its log says. */
const trimmedFile = (conversation: string) => join(generated(conversation), "spotlight/trimmed.json");

let cachedVersion: string | undefined;

function ompVersion(): string {
	if (cachedVersion) return cachedVersion;
	const { BUN_BE_BUN: _, ...env } = process.env;
	const said = Bun.spawnSync([process.execPath, "--version"], { env }).stdout.toString();
	const version = /omp\/(\S+)/.exec(said)?.[1];
	if (!version) throw new Error(`omp does not tell its version: ${said}`);
	cachedVersion = version;
	return version;
}

async function load() {
	const version = ompVersion();
	const part = (name: string) => import(`@oh-my-pi/pi-coding-agent@${version}/${name}`);
	const [shape, state, context, access, scorer, options, config, compaction, ledger] = await Promise.all(
		[
			"spotlight/shape/shape",
			"spotlight/shape/state",
			"spotlight/context",
			"spotlight/access",
			"spotlight/scorer",
			"spotlight/settings",
			"config/settings",
			"session/compaction/spotlight",
			"lsp/diagnostics-ledger",
		].map(part),
	);
	const core = await import(`@oh-my-pi/pi-agent-core@${version}`);
	const { resolveModelTokenizer } = await import(`@oh-my-pi/pi-catalog@${version}/model-tokenizer`);
	const settings = await config.Settings.init({ cwd: homedir() });
	const client = access.createSpotlightClient(settings);
	return {
		...shape,
		...state,
		...context,
		...compaction,
		...core,
		...ledger,
		version,
		client,
		// Models that omp does not know, such as an Orchestrator, are Gemini 4 too.
		tokenizer: (model = "") => new core.Tokenizer({ tokenizer: resolveModelTokenizer(model) ?? "gemini4" }),
		thinking: () => options.cfgSpotlightThinking.get(settings),
		enabled: () => options.cfgSpotlightExperimentEnabled.get(settings),
		scorer: () => new scorer.RecordingScorer(client, options.cfgSpotlightThinking.get(settings)),
		SCORE_FREE_SCORER: scorer.SCORE_FREE_SCORER,
		/** Picks the results that stay whole or are cut without Spotlight, to compare the others with, as omp does. */
		drawCoins: () => {
			if (Math.random() < options.cfgSpotlightExperimentHoldout.get(settings)) return { holdout: true, scoreFree: false };
			return { holdout: false, scoreFree: Math.random() < options.cfgSpotlightExperimentScoreFree.get(settings) };
		},
	};
}

let loading: ReturnType<typeof load> | undefined;
const getOmp = () =>
	(loading ??= load().catch((error) => {
		loading = undefined;
		throw error;
	}));

async function loadTtsr() {
	const version = ompVersion();
	const part = (name: string) => import(`@oh-my-pi/pi-coding-agent@${version}/${name}`);
	const [config, ttsrMod, ttsrSettings, capRule, capBuckets, discovery, harness, utils] = await Promise.all([
		...[
			"config/settings",
			"export/ttsr",
			"export/ttsr-settings",
			"capability/rule",
			"capability/rule-buckets",
			"discovery",
			"session/harness-tags",
		].map(part),
		import(`@oh-my-pi/pi-utils@${version}`),
	]);
	const [interruptTemplate, reminderTemplate] = await Promise.all(
		["prompts/system/ttsr-interrupt", "prompts/system/ttsr-tool-reminder"].map((name) =>
			Bun.file(new URL(import.meta.resolve(`@oh-my-pi/pi-coding-agent@${version}/${name}`))).text(),
		),
	);
	return {
		Settings: config.Settings,
		TtsrManager: ttsrMod.TtsrManager,
		cfgTtsr: ttsrSettings.cfgTtsr,
		BUILTIN_DEFAULTS_PROVIDER_ID: capRule.BUILTIN_DEFAULTS_PROVIDER_ID,
		ruleCapability: capRule.ruleCapability,
		bucketRules: capBuckets.bucketRules,
		initializeWithSettings: discovery.initializeWithSettings,
		loadCapability: discovery.loadCapability,
		escapeHarnessTags: harness.escapeHarnessTags,
		prompt: utils.prompt,
		interruptTemplate,
		reminderTemplate,
	};
}

let loadingTtsr: ReturnType<typeof loadTtsr> | undefined;
const getTtsr = () =>
	(loadingTtsr ??= loadTtsr().catch((error) => {
		loadingTtsr = undefined;
		throw error;
	}));

const TTSR_TAG = /<system-(?:interrupt|reminder) reason="rule_violation" rule="([^"]+)"/g;

/** A conversation of agy as omp's messages, read from the log agy appends to. */
class Conversation {
	messages: Message[] = [];
	/** The first message still in the model's context: a checkpoint replaces all before it. */
	from = 0;
	/** The model that answered last. */
	model?: string;
	/** Number of assistant responses seen in the log, used for TTSR repeat gaps. */
	turns = 0;
	/** Rules already injected in the log, mapped to the turn they last fired on. */
	ttsrInjected = new Map<string, number>();
	#offset = 0;
	/** The first step after the chat was last trimmed. */
	readonly #kept: number;

	constructor(
		readonly log: string,
		readonly state: unknown,
		trimmed: string,
	) {
		this.#kept = existsSync(trimmed) ? JSON.parse(readFileSync(trimmed, "utf8")).step : 0;
	}

	/** Synchronous, so that calls of one turn do not read the same lines twice. */
	read() {
		if (!existsSync(this.log)) return;
		const file = openSync(this.log, "r");
		try {
			const added = Buffer.alloc(Math.max(0, fstatSync(file).size - this.#offset));
			const text = added.subarray(0, readSync(file, added, 0, added.length, this.#offset));
			const end = text.lastIndexOf(10) + 1;
			this.#offset += end;
			for (const line of text.subarray(0, end).toString().split("\n")) if (line) this.#add(JSON.parse(line));
		} finally {
			closeSync(file);
		}
	}

	#add(entry: any) {
		const content: Block[] = entry.content ? [{ type: "text", text: entry.content }] : [];
		this.model = entry.model || this.model;
		if (entry.type === "CHECKPOINT" || entry.step_index < this.#kept) this.from = this.messages.length;
		if (typeof entry.content === "string" && entry.content.includes('reason="rule_violation"')) {
			for (const match of entry.content.matchAll(TTSR_TAG)) this.ttsrInjected.set(match[1], this.turns);
		}
		if (entry.type === "USER_INPUT") {
			const asked = /<USER_REQUEST>\n?([\s\S]*?)\n?<\/USER_REQUEST>/.exec(entry.content ?? "")?.[1];
			this.messages.push({ role: "user", content: asked ? [{ type: "text", text: asked }] : content });
		} else if (entry.type === "PLANNER_RESPONSE") {
			this.turns++;
			// The steps after a response are its calls, in order.
			for (const [i, call] of (entry.tool_calls ?? []).entries()) {
				const command = call.args?.CommandLine;
				content.push({
					type: "toolCall",
					id: String(entry.step_index + 1 + i),
					name: command ? "bash" : call.name,
					arguments: command ? { command } : call.args,
				});
			}
			this.messages.push({ role: "assistant", content });
		} else if (entry.source === "MODEL") {
			this.messages.push({ role: "toolResult", toolCallId: String(entry.step_index), content });
		} else {
			this.messages.push({ role: "user", synthetic: true, content });
		}
	}
}

const conversations = new Map<string, Conversation>();

/** Models often read what a cut hid of a file. To tell whether saying that they need not helps, half of such cuts do. */
const LEAVE =
	"\n[The hidden lines look irrelevant to the task. Read them only to edit them, or if something you need is missing.]";

/** Notes for `spotlight-stats` what was done to a chat. The chat goes on without the note if it cannot be written. */
function record(conversation: string, entry: Record<string, unknown>) {
	try {
		const folder = join(generated(conversation), "spotlight");
		mkdirSync(folder, { recursive: true });
		appendFileSync(join(folder, "shaped.jsonl"), `${JSON.stringify({ at: new Date().toISOString(), ...entry })}\n`);
	} catch (error) {
		console.error(`agy-spotlight: cannot note what was shortened: ${error}`);
	}
}

async function answer(asked: Request) {
	const omp = await getOmp();
	if (!omp.enabled()) return {};
	// The sandboxed agent can reach the socket too, so it names a conversation and not a file.
	if (!/^[\w-]+$/.test(asked.conversation)) throw new Error("not a conversation");
	let chat = conversations.get(asked.conversation);
	if (!chat) {
		const log = join(generated(asked.conversation), "logs/transcript_full.jsonl");
		chat = new Conversation(log, omp.newShapeState(), trimmedFile(asked.conversation));
		conversations.set(asked.conversation, chat);
	}
	chat.read();
	omp.syncSeen(chat.state, chat.messages.slice(chat.from));

	const { tool, text, args } = asked;
	const path = asked.path && asked.path + (asked.range ? `:${asked.range}` : "");
	const command = tool === "bash" ? String(args.CommandLine) : tool === "read" ? undefined : omp.callSummary(tool, args);
	const id = String(asked.step);
	const context = omp.buildCallContext(chat.messages, id, command ?? `read ${path}`, asked.intent);
	const lines = text.split("\n");
	const read = asked.path && {
		path: asked.path,
		lines,
		shown: lines,
		firstLine: asked.firstLine,
		selected: Boolean(asked.range),
	};
	let copy: string | undefined;
	const save = async (whole: string) => {
		copy = whole;
		return asked.copy;
	};
	const coins = omp.drawCoins();
	const scorer = omp.scorer();
	const started = performance.now();
	const outcome = await omp.shapeResult(
		{
			tool,
			text,
			command,
			toolCallId: id,
			cwd: typeof args.Cwd === "string" ? args.Cwd : undefined,
			exitCode: asked.exitCode,
			artifact: asked.artifact,
			...(read && { path, read }),
		},
		context,
		coins.scoreFree ? omp.SCORE_FREE_SCORER : scorer,
		chat.state,
		{ save },
		undefined,
		coins.holdout,
		// omp compares this with estimates of its own.
		{ text: asked.plain, tokens: omp.countTokens(asked.plain) },
	);
	// A file is read again to be looked at again: with the lines it saw before hidden, the model asks once more.
	const cut = !outcome.capped && outcome.text !== text && !(read && outcome.steps.join() === "seen");
	const held = cut && coins.holdout;
	const tokenizer = omp.tokenizer(chat.model);
	const plainTokens = tokenizer.countTokens(asked.plain);
	const told = Boolean(read) && cut && !held && Math.random() < 0.5;
	const shown = told ? outcome.text + LEAVE : outcome.text;
	const saved = cut ? plainTokens - tokenizer.countTokens(shown) : 0;
	record(asked.conversation, {
		step: asked.step,
		tool,
		steps: outcome.steps,
		plainTokens,
		saved,
		...(held && { held }),
		...(read && cut && !held && { told }),
		...(coins.scoreFree && { scoreFree: true }),
		ms: Math.round(performance.now() - started),
		spotlight: scorer.usage,
		// With the text a held-out cut would have left, this tells which lines a cut hides.
		...(cut && { whole: text }),
		...(held && { cut: outcome.text }),
	});
	if (!cut || held) return {};
	return {
		text: shown,
		copy,
		saved,
		scores: outcome.lines?.scores ?? [],
		why: (outcome.lines?.why ?? []).map((reason?: string) => reason ?? "-").join(""),
		kept: (outcome.lines?.kept ?? []).filter(Boolean).length,
	};
}

/** A protobuf message as its fields: number, wire type, and the value as it is stored. */
type Field = [number: number, wire: number, value: Buffer];

function varint(bytes: Buffer, at: number): [value: number, next: number] {
	for (let value = 0, scale = 1; at < bytes.length; scale *= 128) {
		const byte = bytes[at++];
		value += (byte & 127) * scale;
		if (byte < 128) return [value, at];
	}
	throw new Error("a stored step ends early");
}

function encode(value: number): Buffer {
	const bytes: number[] = [];
	for (; value > 127; value = Math.floor(value / 128)) bytes.push((value % 128) | 128);
	return Buffer.from([...bytes, value]);
}

function fields(bytes: Buffer): Field[] {
	const out: Field[] = [];
	for (let at = 0; at < bytes.length;) {
		let key: number;
		let end: number;
		[key, at] = varint(bytes, at);
		const wire = key % 8;
		if (wire === 0) end = varint(bytes, at)[1];
		else if (wire === 1) end = at + 8;
		else if (wire === 5) end = at + 4;
		else if (wire === 2) {
			let length: number;
			[length, at] = varint(bytes, at);
			end = at + length;
		} else throw new Error(`a stored step has wire type ${wire}`);
		if (end > bytes.length) throw new Error("a stored step ends early");
		out.push([Math.floor(key / 8), wire, bytes.subarray(at, end)]);
		at = end;
	}
	return out;
}

const message = (parts: Field[]) =>
	Buffer.concat(
		parts.flatMap(([number, wire, value]) => [
			encode(number * 8 + wire),
			...(wire === 2 ? [encode(value.length)] : []),
			value,
		]),
	);

/** Every value at a path of field numbers. */
function values(bytes: Buffer, [first, ...rest]: number[]): Buffer[] {
	const found = fields(bytes).filter(([number, wire]) => number === first && wire === 2);
	return found.flatMap(([, , value]) => (rest.length ? values(value, rest) : [value]));
}

/** The message with each value at a path replaced; `replace` gets the value and which one at the path it is, and leaves
 * the field out by returning nothing. */
function change(bytes: Buffer, path: number[], replace: (value: Buffer, nth: number) => Buffer | undefined): Buffer {
	let nth = 0;
	const walk = (part: Buffer, [first, ...rest]: number[]): Buffer =>
		message(
			fields(part).flatMap(([number, wire, value]): Field[] => {
				if (number !== first || wire !== 2) return [[number, wire, value]];
				const now = rest.length ? walk(value, rest) : replace(value, nth++);
				return now ? [[number, wire, now]] : [];
			}),
		);
	return walk(bytes, path);
}

// The types of agy's stored steps, and where in one its texts are.
const USER = 14;
const REPLY = 15;
const SUMMARY = 23;
const NOTICE = 101;
const TOOL = 132;
const ASKED = [19, 2];
const SAID = [
	[20, 1],
	[20, 8],
];
const CALL = [20, 7];
/** The call a tool step answers: its id, name and arguments are fields 1 to 3, as in {@link CALL}. */
const ANSWERED = [5, 4];
const RESULT = [140, 2, 1];
/** The model's thoughts, encrypted, on its calls and on its text. Google gets them back with every request. */
const THOUGHTS = [
	[20, 7, 7],
	[20, 14],
];
/** What a byte of them costs, as measured over chats: about what a byte of text does. */
const THOUGHT_TOKENS = 0.32;
/** What the model gets of a notice, such as that a background command ended, with what it printed. */
const NOTE = [114, 1];
const PLAN = /^(?:\[plan review\] )?Plan mode is .*\n/;
const ENDED = /^\[Message\] .* sender=\S+\/task-\d+ .*finished with result:\n/;
// As omp has its model told of such a command: it cuts what stands between these.
const NOTICED = ["<system-notice>\n", "\n</system-notice>"];

/** A call under the name and arguments by which omp knows reads that a later one replaces, and skills. */
function known(name: string, args: Record<string, any>): { name: string; arguments: Record<string, unknown> } {
	if (args.CommandLine) return { name: "bash", arguments: { command: args.CommandLine } };
	const path = args.Path;
	if (typeof path !== "string") return { name, arguments: args };
	if (name === "edit_file") return { name: "edit", arguments: { ...args, path } };
	if (name === "write_file") return { name: "write", arguments: { path, content: args.Content } };
	if (name !== "read_file") return { name, arguments: args };
	if (/\/(?:skills|rules)\//.test(path)) return { name: "read", arguments: { path: `skill://${path}` } };
	const range = args.StartLine || args.EndLine ? `:${args.StartLine ?? 1}-${args.EndLine ?? ""}` : "";
	return { name: "read", arguments: { path: path + range } };
}

const open = (conversation: string, options: object) =>
	new Database(join(AGY, "conversations", `${conversation}.db`), options);

/** What the model gets of a stored chat, as omp's entries, with the steps they come from. */
function stored(db: Database) {
	type Row = { idx: number; step_type: number; step_format: number; step_payload: Uint8Array };
	const rows = db
		.query("select idx, step_type, step_format, step_payload from steps order by idx")
		.all() as Row[];
	// The model gets nothing from before agy's last summary.
	const sent = rows.slice(Math.max(0, rows.findLastIndex((row) => row.step_type === SUMMARY)));
	const entries: any[] = [];
	const steps = new Map<number, { payload: Buffer; entry: any; calls: string[] }>();
	const noted = (row: Row) => values(Buffer.from(row.step_payload ?? []), NOTE).map(String).join("\n");
	// The plan that the model is at, or was last, is kept.
	const plan = sent.findLast((row) => row.step_type === NOTICE && PLAN.test(noted(row)))?.idx;
	for (const row of sent) {
		const payload = Buffer.from(row.step_payload ?? []);
		if (row.step_format !== 0 || !message(fields(payload)).equals(payload)) {
			throw new Error("a stored step is written in another way");
		}
		const text = (path: number[]) => values(payload, path).map(String).join("\n");
		const content: any[] = [];
		const calls: string[] = [];
		let said: any;
		if (row.step_type === USER) said = { role: "user", content: [{ type: "text", text: text(ASKED) }] };
		else if (row.step_type === REPLY) {
			if (text(SAID[0])) content.push({ type: "text", text: text(SAID[0]) });
			for (const call of values(payload, CALL)) {
				const [id, name, args] = [1, 2, 3].map((field) => String(values(call, [field])[0] ?? ""));
				calls.push(id);
				content.push({ type: "toolCall", id, ...known(name, JSON.parse(args || "{}")) });
			}
			said = { role: "assistant", content };
		} else if (row.step_type === TOOL && values(payload, RESULT).length === 1) {
			const [id, name, args] = [1, 2, 3].map((field) => text([...ANSWERED, field]));
			const toolName = known(name, JSON.parse(args || "{}")).name;
			said = { role: "toolResult", toolCallId: id, toolName, isError: false };
			said.content = [{ type: "text", text: text(RESULT) }];
		} else if (row.step_type === NOTICE && row.idx !== plan && (ENDED.test(text(NOTE)) || PLAN.test(text(NOTE)))) {
			const [head] = (ENDED.exec(text(NOTE)) ?? PLAN.exec(text(NOTE)))!;
			const printed = head + NOTICED.join(text(NOTE).slice(head.length));
			said = { type: "custom_message", customType: "async-result", content: [{ type: "text", text: printed }] };
		} else continue;
		const id = { id: String(row.idx), parentId: null, timestamp: "" };
		const entry = said.role ? { type: "message", ...id, message: said } : { ...id, ...said };
		entries.push(entry);
		steps.set(row.idx, { payload, entry: structuredClone(entry), calls });
	}
	return { rows, entries, steps };
}

/** Whether a chat is stored in the way that {@link trim} knows, told by its results of tools, if it has any yet. */
async function check({ check: conversation }: { check: string }) {
	const log = join(generated(conversation), "logs/transcript_full.jsonl");
	const logged = new Conversation(log, undefined, trimmedFile(conversation));
	logged.read();
	const results = logged.messages.slice(logged.from).filter((said) => said.role === "toolResult").length;
	if (!results) return { checked: false };
	const db = open(conversation, { readonly: true });
	try {
		const { entries } = stored(db);
		const said = entries.flatMap((entry) => entry.message ?? []);
		const calls = said.flatMap(({ content }) => content.map((block: Block) => block.type === "toolCall" && block.id));
		const known = said.some(({ role, toolCallId }) => role === "toolResult" && calls.includes(toolCallId));
		if (!known) throw new Error("no result of a tool is where it used to be");
		// The hook agy-spotlight reads it there.
		if (!/"input_tokens":\s*\d/.test(readFileSync(log, "utf8"))) throw new Error("its log does not tell the size of a chat");
		return { checked: true };
	} finally {
		db.close();
	}
}

/** Cuts a stored chat down to `target` tokens in place, as omp's `spotlight` compaction does. */
async function trim({ conversation, target, query }: { conversation: string; target: number; query?: string }) {
	const omp = await getOmp();
	const db = open(conversation, { readwrite: true });
	try {
		const { rows, entries, steps } = stored(db);
		const logged = new Conversation(
			join(generated(conversation), "logs/transcript_full.jsonl"),
			undefined,
			trimmedFile(conversation),
		);
		logged.read();
		const { plan, ranking } = await omp.planSpotlightCompaction(
			entries,
			omp.tokenizer(logged.model),
			{ ...omp.AGGRESSIVE_SHAKE_CONFIG, targetTokens: target },
			{ client: omp.client, query, thinking: omp.thinking(), artifactId: "0" },
		);
		// omp cuts old thoughts first and leaves the newest part of a chat alone.
		let thoughts = 0;
		let kept = 0;
		let stale = Number.POSITIVE_INFINITY;
		for (const [idx, { payload }] of [...steps].reverse()) {
			for (const path of THOUGHTS) for (const value of values(payload, path)) thoughts += value.length * THOUGHT_TOKENS;
			if (thoughts <= omp.AGGRESSIVE_SHAKE_CONFIG.protectTokens) [kept, stale] = [thoughts, idx];
		}
		const before = Math.round(plan.tokensBefore + thoughts);
		const after = Math.round(plan.tokensAfter + kept);
		// A chat that stays about as long would be trimmed again at once.
		if (after > before * 0.8) throw new Error("too little of the chat can be cut");

		const next = rows[rows.length - 1].idx + 1;
		const folder = join(generated(conversation), "spotlight");
		const copy = join(folder, `trimmed-${next}.txt`);
		const backup = join(AGY, "spotlight-backups", `${conversation}.db`);
		mkdirSync(folder, { recursive: true });
		mkdirSync(join(AGY, "spotlight-backups"), { recursive: true });
		rmSync(backup, { force: true });
		db.query("vacuum into ?").run(backup);
		const regions = plan.artifactRegions.map(
			(region: any, i: number) => `### region ${i + 1} (${region.label})\n\n${region.originalText}\n`,
		);
		writeFileSync(copy, regions.join("\n"));
		omp.applyShakeRegions(plan.items);

		const cut = new Map(entries.map((entry) => [Number(entry.id), entry.message ?? entry]));
		// What was cut names the file that has it, hundreds of times in a long chat: only the first time with its folder.
		let named = false;
		const link = (text: string) =>
			text.replaceAll("local://0.log", copy).replace(/(recover: )(?:\/\S*\/)?(trimmed-\d+\.txt)/g, (_, before, file) => {
				const path = named ? file : join(folder, file);
				named = true;
				return before + path;
			});
		const said = (from: any) => from.content.find((block: any) => block.type === "text")?.text ?? "";
		const emptied = new Set<string>();
		for (const now of cut.values()) {
			if (now.role !== "assistant") continue;
			for (const block of now.content) {
				if (block.type === "toolCall" && !Object.keys(block.arguments).length) emptied.add(block.id);
			}
		}
		const update = db.query("update steps set step_payload = ? where idx = ?");
		db.transaction(() => {
			for (const [idx, { payload, entry, calls }] of steps) {
				const now = cut.get(idx);
				const was = said(entry.message ?? entry);
				const text = link(said(now));
				const changed = text !== was;
				let bytes = payload;
				if (now.role === "toolResult") {
					if (changed) bytes = change(bytes, RESULT, () => Buffer.from(text));
					if (emptied.has(now.toolCallId)) bytes = change(bytes, [...ANSWERED, 3], () => Buffer.from("{}"));
				} else if (now.role === "assistant") {
					if (changed) for (const path of SAID) bytes = change(bytes, path, () => Buffer.from(text));
					bytes = change(bytes, [...CALL, 3], (args, nth) => (emptied.has(calls[nth]) ? Buffer.from("{}") : args));
				} else if (changed) {
					const plain = NOTICED.reduce((left, mark) => left.replace(mark, ""), text);
					bytes = change(bytes, now.role ? ASKED : NOTE, () => Buffer.from(plain));
				}
				if (idx < stale) for (const path of THOUGHTS) bytes = change(bytes, path, () => undefined);
				if (!bytes.equals(payload)) update.run(bytes, idx);
			}
		})();
		writeFileSync(trimmedFile(conversation), JSON.stringify({ step: next }));
		conversations.delete(conversation);
		return { before, after, ranked: ranking.usedSpotlight };
	} finally {
		db.close();
	}
}

type Found = { messages: string[]; summary: string };
/** What language servers found for a conversation since it was last told, by file, and what it was told. */
type Told = { ledger?: { reduce(path: string, found: Found): Found }; found: Map<string, Found>; edits: Map<string, number> };
const told = new Map<string, Told>();
const waiting = new Map<number, { chat: Told; path: string; done: (error?: string) => void }>();
let checker: Bun.Subprocess<"pipe", "pipe", "inherit"> | undefined;

/** Starts diagnose.ts. `omp` is where the sandbox is, if this machine has one, which need not let it read the file. */
function startChecker(version: string) {
	const script = readFileSync(join(import.meta.dir, "diagnose.ts"), "utf8");
	// `-e` resolves from `<cwd>/[eval]`, where a project's `node_modules` disables Bun's default auto-install.
	const child = Bun.spawn(["omp", "--install=fallback", "-e", script, version], {
		stdin: "pipe",
		stdout: "pipe",
		stderr: "inherit",
	});
	void (async () => {
		const stdout = child.stdout as unknown as Parameters<typeof Readable.fromWeb>[0];
		for await (const line of createInterface({ input: Readable.fromWeb(stdout) })) {
			let msg: { id: number; done?: boolean; result?: Found; error?: string };
			try {
				msg = JSON.parse(line);
			} catch {
				console.error(`agy-spotlight: ignoring non-JSON from diagnose.ts: ${line}`);
				continue;
			}
			const { id, done, result, error } = msg;
			const edit = waiting.get(id);
			if (!edit) continue;
			// Of a file that was edited again meanwhile, nothing found before holds.
			if (result && edit.chat.edits.get(edit.path) === id) edit.chat.found.set(edit.path, result);
			if (done) edit.done(error);
		}
	})().catch((error) => console.error(`agy-spotlight: ${error}`));
	child.exited.then((code) => {
		checker = undefined;
		for (const edit of waiting.values()) edit.done(`diagnose.ts ended with ${code}`);
	});
	return child;
}

/** Has diagnose.ts look at a file a conversation just edited, and starts it first if need be. */
async function inspect(chat: Told, path: string, tool: string, created = false) {
	const id = waiting.size + 1;
	const { promise, resolve } = Promise.withResolvers<string | undefined>();
	waiting.set(id, { chat, path, done: resolve });
	chat.edits.set(path, id);
	chat.found.delete(path);
	const omp = await getOmp();
	chat.ledger ??= new omp.DiagnosticsLedger() as NonNullable<Told["ledger"]>;
	checker ??= startChecker(omp.version);
	checker.stdin.write(`${JSON.stringify({ id, path, tool, created })}\n`);
	checker.stdin.flush();
	const error = await promise;
	if (error) throw new Error(error);
}

/** What is newly wrong in the files a conversation edited, the one it just edited included. */
async function diagnose(asked: {
	conversation: string;
	edited: string | null;
	tool: string;
	subagent: boolean;
	created?: boolean;
}) {
	const { conversation, edited } = asked;
	const chat = told.get(conversation) ?? { found: new Map(), edits: new Map() };
	const rel = edited ? relative(process.cwd(), edited) : "";
	if (edited && rel !== ".." && !rel.startsWith("../") && !isAbsolute(rel)) {
		told.set(conversation, chat);
		const inspected = inspect(chat, edited, asked.tool, Boolean(asked.created));
		inspected.catch((error) => console.error(`agy-spotlight: ${error}`));
		// The first one starts a server, which takes longer: what it finds goes with a later result.
		await Promise.race([inspected, Bun.sleep(3000)]);
	}
	const parts: string[] = [];
	for (const [path, found] of chat.found) {
		const { messages, summary } = chat.ledger?.reduce(path, found) ?? found;
		if (messages.length) parts.push(`LSP Diagnostics for ${path} (${summary}):\n${messages.join("\n")}`);
	}
	chat.found.clear();
	if (parts.length && asked.subagent) {
		parts.push("Another agent may be halfway through a change that causes these: leave what your own edits did not cause.");
	}
	return parts.length ? { text: parts.join("\n\n") } : {};
}

type TtsrRequest =
	| {
			ttsr: "pre";
			conversation: string;
			callId: string;
			tool: string;
			path?: string | null;
			text: string;
			cwd?: string | null;
	  }
	| {
			ttsr: "post";
			conversation: string;
			callId: string;
			failed?: boolean;
	  };

type TtsrChat = {
	manager: any;
	cwd: string;
	turns: number;
	log: Conversation;
	pending: Map<string, any[]>;
};

const ttsrChats = new Map<string, Promise<TtsrChat>>();

function withinWorkspace(candidate: string | null | undefined): string {
	const root = process.cwd();
	if (!candidate) return root;
	const resolved = resolve(candidate);
	const rel = relative(root, resolved);
	return rel && (rel === ".." || rel.startsWith("../") || isAbsolute(rel)) ? root : resolved;
}

function pathCandidates(rawPath: string | null | undefined, cwd: string): string[] | undefined {
	const trimmed = rawPath?.trim();
	if (!trimmed) return undefined;
	const normalized = trimmed.replaceAll("\\", "/");
	const candidates = new Set<string>([normalized]);
	if (normalized.startsWith("./")) candidates.add(normalized.slice(2));
	const absolute = isAbsolute(trimmed) ? normalize(trimmed) : resolve(cwd, trimmed);
	candidates.add(absolute.replaceAll("\\", "/"));
	const rel = relative(cwd, absolute).replaceAll("\\", "/");
	if (rel && rel !== "." && !rel.startsWith("../") && rel !== "..") candidates.add(rel);
	return Array.from(candidates);
}

function displayRulePath(rulePath: string, cwd: string): string {
	if (!isAbsolute(rulePath)) return rulePath;
	const rel = relative(resolve(cwd), resolve(rulePath));
	if (rel && !rel.startsWith("..") && !isAbsolute(rel)) return rel;
	const home = relative(homedir(), resolve(rulePath));
	if (home && !home.startsWith("..") && !isAbsolute(home)) return `~/${home}`;
	return rulePath;
}

function ttsrChat(conversation: string, cwd?: string | null): Promise<TtsrChat> {
	const existing = ttsrChats.get(conversation);
	if (existing) return existing;
	const created = (async (): Promise<TtsrChat> => {
		const mod = await getTtsr();
		const safeCwd = withinWorkspace(cwd);
		const settings = await mod.Settings.init({ cwd: safeCwd });
		mod.initializeWithSettings(settings);
		const cfg = mod.cfgTtsr.get(settings);
		const manager = new mod.TtsrManager(cfg);
		const result = await mod.loadCapability(mod.ruleCapability.id, { cwd: safeCwd });
		mod.bucketRules(result.items, manager, {
			builtinRules: cfg.builtinRules,
			disabledRules: cfg.disabledRules,
			agentName: "main",
		});
		const log = new Conversation(
			join(generated(conversation), "logs/transcript_full.jsonl"),
			null,
			trimmedFile(conversation),
		);
		log.read();
		const byTurn = new Map<number, string[]>();
		for (const [name, turn] of log.ttsrInjected) {
			const list = byTurn.get(turn) ?? [];
			list.push(name);
			byTurn.set(turn, list);
		}
		for (let turn = 0; turn <= log.turns; turn++) {
			const injected = byTurn.get(turn);
			if (injected) manager.markInjectedByNames(injected);
			if (turn < log.turns) manager.incrementMessageCount();
		}
		return { manager, cwd: safeCwd, turns: log.turns, log, pending: new Map() };
	})();
	created.catch(() => ttsrChats.delete(conversation));
	ttsrChats.set(conversation, created);
	return created;
}

/** Enforces omp's TTSR rules on tool calls: blocks interrupting matches before execution, queues others for after. */
async function ttsr(asked: TtsrRequest) {
	if (!/^[\w-]+$/.test(asked.conversation)) throw new Error("not a conversation");
	if (asked.ttsr === "post") {
		const existing = ttsrChats.get(asked.conversation);
		if (!existing) return {};
		const chat = await existing;
		const rules = chat.pending.get(asked.callId);
		chat.pending.delete(asked.callId);
		if (!rules?.length || asked.failed) return {};
		const mod = await getTtsr();
		const reminder = rules
			.map((rule: any) =>
				mod.prompt.render(mod.reminderTemplate, {
					name: rule.name,
					path: displayRulePath(rule.path, chat.cwd),
					content: rule.content,
					builtin: rule._source?.provider === mod.BUILTIN_DEFAULTS_PROVIDER_ID,
				}),
			)
			.join("\n\n");
		chat.manager.markInjectedByNames(rules.map((rule: any) => rule.name));
		return { text: reminder };
	}

	const chat = await ttsrChat(asked.conversation, asked.cwd);
	if (!chat.manager.hasRules()) return {};
	chat.log.read();
	while (chat.turns < chat.log.turns) {
		chat.manager.incrementMessageCount();
		chat.turns++;
	}
	const streamKey = `toolcall:${asked.callId}`;
	const context = {
		source: "tool" as const,
		toolName: asked.tool,
		streamKey,
		filePaths: pathCandidates(asked.path, chat.cwd),
	};
	let matches: any[];
	const matched: Record<string, string> = {};
	try {
		const regexMatches: any[] = chat.manager.checkSnapshot(asked.text, context, { final: true });
		for (const rule of regexMatches) {
			const excerpt = chat.manager.matchExcerpt(rule.name, context);
			if (excerpt !== undefined) matched[rule.name] = excerpt;
		}
		const astMatches: any[] = chat.manager.hasAstRules()
			? await chat.manager.checkAstSnapshot(asked.text, context)
			: [];
		matches = [...regexMatches, ...astMatches].filter(
			(rule, index, all) => all.findIndex((other) => other.name === rule.name) === index,
		);
	} finally {
		chat.manager.clearStream(streamKey);
	}
	if (!matches.length) return {};

	if (!matches.some((rule) => chat.manager.interrupts(rule, "tool"))) {
		chat.pending.set(asked.callId, matches);
		return { pending: true };
	}

	const mod = await getTtsr();
	const rendered = matches
		.map((rule) =>
			mod.prompt.render(mod.interruptTemplate, {
				name: rule.name,
				path: displayRulePath(rule.path, chat.cwd),
				matched: matched[rule.name] === undefined ? undefined : mod.escapeHarnessTags(JSON.stringify(matched[rule.name])),
				content: rule.content,
			}),
		)
		.join("\n\n");
	chat.manager.markInjectedByNames(matches.map((rule) => rule.name));
	const label = matches.length === 1 ? "rule" : "rules";
	// Put the summary last so Tern's acp-concise (which shows a failed call's last line) names the triggered rule.
	const summary = `TTSR matched ${label}: ${matches.map((rule) => rule.name).join(", ")}`;
	return { block: true, reason: `${rendered}\n${summary}` };
}

const server = createServer({ allowHalfOpen: true }, (socket) => {
	const chunks: Buffer[] = [];
	socket.on("error", (error) => console.error(`agy-spotlight: ${error.message}`));
	socket.on("data", (chunk) => chunks.push(chunk));
	socket.on("end", async () => {
		try {
			const asked = JSON.parse(Buffer.concat(chunks).toString());
			const reply =
				"ttsr" in asked ? await ttsr(asked) : "edited" in asked ? await diagnose(asked) : await answer(asked);
			socket.end(JSON.stringify(reply));
		} catch (error) {
			console.error(`agy-spotlight: ${error}`);
			socket.end(JSON.stringify({ error: String(error) }));
		}
	});
});
server.listen(process.argv[2]);
// agy-account holds the other end: without it nobody asks.
for await (const line of createInterface({ input: process.stdin })) {
	const asked = JSON.parse(line);
	const done = await ("check" in asked ? check(asked) : trim(asked)).catch((error) => ({ error: String(error) }));
	process.stdout.write(`${JSON.stringify(done)}\n`);
}
process.exit();
