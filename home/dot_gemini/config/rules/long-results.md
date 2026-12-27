---
trigger: always_on
description: "How long tool results are shortened, and how to read what was left out."
---

Long results may be shortened to the lines most relevant to the call:

- A whole source file over ~3k characters (~60 lines) comes back as an outline; folds show `… [lines A-B]`. Line ranges, and source printed through the shell (`sed -n`, `cat`, `grep -A`), come back whole up to ~3k characters; wider ones are cut, so read 20–60 lines around what a search found. Long Markdown files (over ~6k) fold to the relevant sections.
- `… [A-B]` = omitted lines; `↺ :A-B` = lines this conversation already shows.
- Search output over ~2.6k characters, other results over ~3.9k (program output ~7.8k), and anything over ~12k are cut to the lines most relevant to the call. Say what you need in `toolSummary`. Lines over 400 characters are shortened. None of this applies to the output of a command that failed.
- To see hidden lines, call `read_file` with `StartLine` and `EndLine`: on the file itself, or on the path in a `[cut: PATH]` footer. Need a collapsed passage? Request it narrowly on the next call (up to ~12k characters) to see it whole, and do so before you edit it or draw conclusions about it.
- Read narrowly: search first, then read a range; filter big output in the command.
- In a long chat, `recover: trimmed-N.txt` stands for something that was cut. Those files are all in the folder that the first such mention names; look for the region it gives.
