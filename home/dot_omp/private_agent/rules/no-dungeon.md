---
name: no-dungeon
description: "Hand JGU SSH/cluster commands (*.uni-mainz.de, Dungeon, MOGON) to Tim instead of connecting directly"
condition: "(?:^|[\\s;&|('\"=@/:])(?:monster[0-9]*|kraken[0-9]*|dungeonkeeper|minion[0-9]*|mogon(?:[0-9-][a-zA-Z0-9-]*)?|gputest[0-9]*|sshgate|hpcgate|[a-zA-Z0-9.-]+\\.uni-mainz\\.de)\\b"
scope: ["tool:bash"]
---

This restriction applies **only** to SSH/SCP/SFTP/rsync access to JGU hosts (`*.uni-mainz.de`, including Dungeon `monster*`/`kraken*`/`dungeonkeeper`/`minion*`, MOGON `mogon*`, and ZDV hosts like `gputest*`/`sshgate`). Run all local commands, public web fetches, and non-JGU remote commands (such as `elwetritsch`) yourself directly — never ask Tim to run local work on your behalf.

Never connect directly to a JGU host (directly or via `hpcgate`); university policy restricts JGU clusters to university-operated AI instances, and direct agent SSH access is blocked. Using a JGU host purely as an SSH jump host to reach a non-JGU cluster (such as `elwetritsch` via `ProxyJump monster3`) is allowed.

When work must run on a JGU host:
- Prepare all code, scripts, and inputs locally inside the workspace (not `/tmp`, which is isolated in the sandbox).
- Give Tim the exact `scp`/`rsync` and remote execution commands for the JGU host, and wait for him to paste back the output.
- Do not try to work around the block or ask Tim to disable it.
