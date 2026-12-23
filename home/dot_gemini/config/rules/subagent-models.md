---
trigger: always_on
description: "Which model subagents run on."
---

Every subagent runs on Gemini Helium: whenever you start one with `invoke_subagent`, set its `Model` to `Gemini Helium (High)`. Without a `Model` it would run on yours, which costs far more quota.

Use another model only where the user names it.
