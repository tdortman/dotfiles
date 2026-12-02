---
name: no-tmux
description: "Start long-running background jobs with nohup, never tmux"
condition: "(?:^|[\\s;&|('\"])tmux\\s+(?:new(?:-session|-window)?|send-keys|attach)\\b"
scope: ["tool:bash"]
---

Do not start background jobs in `tmux`, locally or over `ssh`. Use `nohup <command> > <log> 2>&1 &` and check progress by tailing the log. Read-only checks such as `tmux ls` are fine.
