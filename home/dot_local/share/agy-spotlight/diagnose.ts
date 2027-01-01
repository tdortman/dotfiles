// Tells what omp's language servers find wrong in files that `agy` edited, for shaper.ts, by the user's settings of omp.
// Subagents are told too, whatever `task.enableLsp` says: that one formats their edits as well.
//
// Usage: BUN_BE_BUN=1 omp --install=fallback -e "$(cat diagnose.ts)" VERSION
//
// Has to run in the sandbox of omp: a language server runs code of the project, such as its build scripts. A line on
// stdin names an edited file of the project in the working directory. A line on stdout has what was found within the
// short wait that omp's own edits allow, and a later one what a slow server, such as one that just started, found then.

import { createInterface } from "node:readline";

type Edit = { id: number; path: string; tool: string; created?: boolean };

const [lsp, options, config, client, types] = await Promise.all(
	["lsp/writethrough", "lsp/settings", "config/settings", "lsp/client", "lsp/types"].map(
		(name) => import(`@oh-my-pi/pi-coding-agent@${process.argv.at(-1)}/${name}`),
	),
);
const cwd = process.cwd();
const settings = await config.Settings.init({ cwd });
const written = lsp.createLspWritethrough(cwd, {
	enableFormat: false,
	enableDiagnostics: true,
	requestTimeoutSec: options.cfgLspRequestTimeout.get(settings),
	sourcePolicy: options.cfgOperatorLspSources.get(settings),
});
const say = (answer: object) => process.stdout.write(`${JSON.stringify(answer)}\n`);
/** What still waits for a slow server, by file: another edit makes it worthless. */
const late = new Map<string, AbortController>();

async function diagnose({ id, path, tool, created }: Edit) {
	late.get(path)?.abort();
	late.delete(path);
	const wanted = tool === "write_file" ? options.cfgLspDiagnosticsOnWrite : options.cfgLspDiagnosticsOnEdit;
	if (!options.cfgLspEnabled.get(settings) || !wanted.get(settings)) return {};
	const waiting = new AbortController();
	late.set(path, waiting);
	// agy wrote the file before PostToolUse, so writethrough sees it as Changed unless we announce Created first.
	if (created) await client.notifyWorkspaceWatchedFiles(cwd, [{ filePath: path, type: types.FileChangeType.Created }]);
	// agy wrote the file already. A file that is not `path` has omp write there, which is nowhere.
	const nowhere = { name: "", write: async () => 0 };
	const { diagnostics } = await written(path, await Bun.file(path).text(), undefined, nowhere, undefined, () => ({
		onDeferredDiagnostics: (result: object) => say({ id, result }),
		signal: waiting.signal,
		finalize: () => {},
	}));
	return { result: diagnostics };
}

for await (const line of createInterface({ input: process.stdin })) {
	const edit: Edit = JSON.parse(line);
	diagnose(edit).then(
		(found) => say({ id: edit.id, done: true, ...found }),
		(error) => say({ id: edit.id, done: true, error: String(error) }),
	);
}
await client.shutdownAll();
process.exit();
