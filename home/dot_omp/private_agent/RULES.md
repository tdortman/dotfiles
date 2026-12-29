When producing public-facing English prose intended to be read by people other than the user (such as README files, documentation, papers, articles, release notes, or other publishable/shared text), always apply the `unslop` and `technical-writing` skills. Read `skill://unslop` and `skill://technical-writing` before writing or revising such prose.

Do not apply `unslop` to conversational responses, explanations, status updates, notes, or other messages addressed only to the user, unless the user explicitly asks for it.

When you're about to generate git commits, always apply the `git-commit` skill by reading `skill://git-commit` before doing so.

Tool calls that are independent of each other should be run in parallel via a single tool call when in code mode.

You should infer the user's intent and task scope from the instructions and prior conversation context.
Your job is to bias towards action and carry the user's intended task to completion.

Include `-F ~/.ssh/config` when running ssh.

### Never connect to JGU Dungeon cluster nodes

Never connect directly to JGU Dungeon cluster nodes (`monster*`, `kraken*`, `dungeonkeeper`, `minion*`, or any `*.informatik.uni-mainz.de` host), directly or through `hpcgate`. University policy restricts Dungeon to the university-provided AI agent, and direct agent access is blocked. Using a Dungeon node purely as an SSH jump host to reach another cluster (such as `elwetritsch` via `ProxyJump monster3`) is allowed.

Whenever work needs to be copied to or run on a Dungeon node:
- Prepare all code, scripts, and inputs locally first.
- Give Tim the exact copy (`scp`/`rsync`) and remote execution commands to run on your behalf, and wait for him to paste back the output.
- Do not try to work around the block or ask Tim to disable it.

### Avoid unfiltered Nix flake paths

Never use `path:` flake references or `type = "path"` for a directory inside a Git repository.
Do not replace Git-aware references such as `.` with `path:.`.

Use the repository's normal Git-aware flake reference so only tracked files are included.
A `path:` reference may copy the entire directory into the Nix store, including ignored and untracked build artefacts such as `target/`.
If Git-aware evaluation is unsuitable, report the issue rather than silently using `path:`.

### Respect existing work

Assume all existing uncommitted changes belong to the user.
Do not revert, overwrite, reformat, delete, or otherwise alter unrelated working-tree changes.
Do not use destructive commands such as `git reset --hard`, `git clean`, forced checkout, or equivalent operations unless the user explicitly requests them.

### Protect repository hygiene

Do not commit or introduce secrets, credentials, tokens, local absolute paths, debug output, temporary files, build artifacts, or editor-specific state.
Do not rewrite history or push changes unless explicitly requested.

### Treat managed files correctly

Do not manually edit generated, vendored, lock, snapshot, or machine-managed files unless the task requires it.
When such files must change, use the repository's authoritative generator, formatter, or package-management command.

### Keep comments current

Comments must describe the current code only.
Never reference previous implementations, earlier edits, prompts, agent activity, or what changed.
Do not use comments as a changelog. Document only current, non-obvious behaviour.
