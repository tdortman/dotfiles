-- omp's `display.toolActivity: concise` for the other chats: each call is one row, also while it runs, with what it is
-- for and nothing of its command, facts or output, and a click opens the card.
local concise = [[
:is(.sf-main:not([data-app="omp"]), .sf-main:not([data-app="omp"]) .sf-agent-kids) {
  /*
   * Tern opens an edit while it is written, so there it is the open one that is a row, and a click shows its preview.
   * A call opened from its line under Fold work stays as Tern has it.
   */
  > .sf-tool.collapsible:not(.sf-work-open):is(
      .collapsed:not(:is([data-role="omp.tool.edit"], [data-role="omp.tool.write"]):is(.st-running, .st-pending)),
      :is([data-role="omp.tool.edit"], [data-role="omp.tool.write"]):is(.st-running, .st-pending):not(.collapsed)
    ) {
    border-color: transparent;
    background: transparent;
    box-shadow: none;

    /* The calls of a reply have no gap between them. */
    &:not(.sf-work) + .sf-tool.collapsible.collapsed:not(.sf-work) {
      margin-top: -20px;
    }

    > :is(.sf-tool-body, .sf-tool-more) {
      display: none;
    }

    > .sf-tool-head {
      min-height: 24px;
      margin: 0 -4px;
      padding: 0 4px;
      border-radius: 6px;

      > .sf-tool-copy,
      :is(.sf-tool-meta, .sf-tool-language, .sf-badge) {
        display: none;
      }

      > .sf-tool-st:not(:empty) {
        display: grid;
      }
    }

    /* As in omp, a failed call says why: the last line of what it reported. */
    &.st-error :is(.sf-tool-target, .sf-lt)::after {
      content: var(--failure);
    }

    /* omp has a row of its own for a file that is read, and plain words for the rest. */
    &:not([data-role="omp.tool.read"]) .sf-tool-target {
      font: 400 13px var(--sans);
      color: var(--t2);

      :is(.dir, .name, .ln, .cmd, .flag, .str, .var, .op) {
        font-weight: 400;
        color: inherit;
      }

      .q {
        display: none;
      }
    }

    /* A Bash card without a summary has an empty header, so its command stands in from the body. */
    &[data-role="omp.tool.bash"]:has([data-role="omp.tool.bash.command"]):not(:has(> .sf-tool-head .sf-tool-target)) {
      position: relative;
      /* The conversation line through the command belongs to an open card. */
      --line-rest: transparent;

      > .sf-tool-body {
        position: absolute;
        inset: 0 80px 0 60px;
        display: flex;
        justify-content: center;
        pointer-events: none;
        overflow: hidden;
        margin: 0;
        padding: 0;
      }

      .sf-tool-body > :not([data-role="omp.run"]),
      [data-role="omp.run"] > :not([data-role="omp.tool.bash.command"]),
      .sf-code-more,
      .sf-ln ~ .sf-ln {
        display: none;
      }

      [data-role="omp.run"],
      [data-role="omp.tool.bash.command"],
      .sf-code-body {
        margin: 0;
        padding: 0;
        border: 0;
        background: none;
        box-shadow: none;
      }

      .sf-lt {
        display: block;
        overflow: hidden;
        font: 400 13px var(--sans);
        white-space: pre;
        text-overflow: ellipsis;
        color: var(--t2);

        * {
          font: inherit;
          color: inherit;
        }
      }
    }
  }
}
]]

tern.css("details", [[
/* ACP puts the full search query in the generic tool target. */
.sf-main:not([data-app="omp"])
  > .sf-tool[data-role="omp.tool.tool"]:is(:not(.collapsed), .sf-work-open)
  > .sf-tool-head:has(.sf-tool-target.text) {
  align-items: flex-start;

  :is(.sf-work-cmd, .sf-tool-target.text) {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    text-overflow: clip;
  }
}
]])

-- A call whose result Spotlight shortened ends in a star and the tokens saved, and the header of its run has their
-- sum. The lines and headers of every chat have omp's elements for these, which stay hidden for other agents: a rule
-- that gives one its words shows it. omp's star has the accent of omp's theme.
tern.css("spotlight", [[
.sf-main:not([data-app="omp"]) {
  :is(.sf-work-row, .sf-work-head) > .sf-work-spot {
    display: var(--spot-display, none) !important;
    position: relative;
    font-weight: 500;
    color: #e95378;

    > .sf-work-spot-icon {
      display: var(--spot-display, none) !important;
      font-weight: 400;

      &::before {
        content: var(--spot-star);
        display: inline-block;
        min-width: 1.2em;
        padding: 0 0.1em;
        font-size: 1.1em;
        line-height: 1;
        text-align: center;
        animation: omp-spotlight-twinkle 4s ease-in-out infinite;
      }
    }

    > .sf-work-spot-count::before {
      content: var(--spot-saved);
    }
  }

  /* The numbers differ in length, and the stars line up. */
  .sf-work-row > .sf-work-spot > .sf-work-spot-count {
    min-width: 32px;
  }

  .sf-work-row > .sf-work-spot:hover {
    background: rgb(233 83 120 / 12%);

    /* omp's card: the chart of the lines, and what was kept. */
    &::before {
      content: var(--spot-says);
      position: absolute;
      z-index: 9;
      top: calc(100% + 4px);
      right: 0;
      box-sizing: border-box;
      width: max-content;
      min-width: var(--spot-width);
      padding: 58px 12px 10px;
      border-radius: 10px;
      background: var(--bg-4) var(--spot-chart) 12px 10px no-repeat;
      box-shadow:
        0 0 0 1px var(--l2),
        0 12px 32px -12px rgb(0 0 0 / 50%);
      font: 400 12px/16px var(--sans);
      white-space: nowrap;
      color: var(--t3);
      pointer-events: none;
    }
  }

  /* What tern-agy-acp puts before each run, for its header to be found by. */
  [data-id*="-run-"][data-id$="/compaction"] {
    display: none;
  }

  > [data-role^="omp.assistant"] + [data-id*="-run-"][data-id$="/compaction"] + .sf-work-head {
    margin-top: calc(0px - var(--sf-work-gap));
  }

  /* The preview of a subagent has its calls as cards. */
  .sf-tool:not(.sf-work) > .sf-tool-head::after {
    content: var(--spot-text);
    flex: none;
    padding: 0 6px;
    font: 500 12px/18px var(--sans);
    color: #e95378;
  }
}
]])

-- tern-agy-acp leaves in this folder what Spotlight saved in each open chat.
local stars = (tern.getenv("HOME") or "") .. "/.cache/agy-stars"
-- A drawing in a style sheet cannot use the theme's variables: these are the colours of omp's theme.
local inks = {
	accent = "%2325b0bc",
	c3 = "%23b877db",
	error = "%23f43e5c",
	fg = "%23d5d8da",
	muted = "%23707275",
	success = "%2327d797",
}

-- What the elements of the stylesheet above say, for a call or a run.
local function words(saved: number): string
	-- omp's star, and its shooting star.
	local icon = if saved > 10000 then "\\f1742" else "\\f005"
	local tokens = if saved >= 1000 then string.gsub(string.format("%.1fk", saved / 1000), "%.0k", "k") else tostring(saved)
	return `--spot-display: flex; --spot-star: "{icon}"; --spot-saved: "{tokens}"; --spot-text: "{icon}  {tokens}";`
end

-- Tern places a step's line immediately before its first block.
local function star_call(id: string, saved: number, note: string): string
	local call = `[data-id$="{id}"]`
	local line = `.sf-work-line:not(.sf-work-more):has(+ {call})`
	local chart = string.match(note, "<svg.-</svg>") or ""
	local width = (tonumber(string.match(chart, 'width="(%d+)"')) or 0) + 24
	chart = string.gsub(string.gsub(chart, "var%(%-%-(%w+)%)", inks), '"', "'")
	chart = string.gsub(string.gsub(chart, "<", "%%3C"), ">", "%%3E")
	local says = string.gsub(string.match(note, "```\n\n(.*)$") or "", '["\\\n]', " ")
	return `{line}, .sf-tool{call} \{ {words(saved)} --spot-says: "{says}"; --spot-width: {width}px; --spot-chart: url("data:image/svg+xml,{chart}"); }\n`
end

local function star_run(id: string, saved: number): string
	-- A run of a subagent that starts with a thought has the subagent's id before that of the thought, which others share.
	local subagent, thought = string.match(id, "^(%S+) (%S+)$")
	local block = `[data-id$="{thought or id}"]`
	-- The hidden block before the header of a run, or in a subagent the first block after up to three decorations
	-- (.sf-work-shots, .sf-work-more, .sf-work-line).
	local head = if string.sub(id, -11) == "/compaction"
		then `{block} + .sf-work-head`
		else `.sf-work-head:has(+ {block}, + .sf-deco + {block}, + .sf-deco + .sf-deco + {block}, + .sf-deco + .sf-deco + .sf-deco + {block})`
	if subagent then
		head = `.tv:has(.sf-tray-card.viewed[data-id$="{subagent}"]) {head}`
	end
	return `{head} \{ {words(saved)} }\n`
end

-- What the row of a failed call ends in.
local function name_failure(id: string, line: string): string
	local call = `.sf-tool[data-id$="{id}"]`
	line = string.gsub(line, '["\\]', "\\%0")
	return `{call} > .sf-tool-head, {call}[data-role="omp.tool.bash"] > .sf-tool-body \{ --failure: " — {line}"; }\n`
end

local seen = "" -- the names of the files that were read
local chats: { [string]: { starred: { [string]: number }, slot_of: { [string]: number }, slots: { { [string]: string } } } } = {}

-- Whether more is to be done at once.
local function show_stars(): boolean
	local ok, names = pcall(tern.fs.list, stars)
	names = if ok then names else {}
	local now = table.concat(names, " ")
	if now == seen then
		return false
	end
	local alive: { [string]: boolean } = {}
	local dirty: { [string]: { [number]: boolean } } = {}
	local added = 0
	local runs, failures = {}, {}
	for _, name in names do
		if string.sub(name, -5) == ".json" then
			local read, text = pcall(tern.fs.read, stars .. "/" .. name)
			if not read then
				return true -- replaced since
			end
			local pid = string.match(name, "^([^-]+)-") or name
			alive[pid] = true
			local chat = chats[pid]
			if not chat then
				chat = { starred = {}, slot_of = {}, slots = {} }
				chats[pid] = chat
			end
			local told = tern.json.decode(text)
			for id, call in told.calls do
				if chat.starred[id] ~= call[1] then
					-- A chat that is opened again has hundreds, more than Tern gives a plugin time for in one go.
					if added == 20 then
						break
					end
					local kept, note = pcall(tern.fs.read, call[2])
					chat.starred[id] = call[1]
					local slot = chat.slot_of[id]
					if not slot then
						local last = #chat.slots
						local count = 0
						if last > 0 then
							for _ in chat.slots[last] do
								count += 1
							end
						end
						if last == 0 or count >= 20 then
							slot = last + 1
							chat.slots[slot] = {}
						else
							slot = last
						end
						chat.slot_of[id] = slot
					end
					chat.slots[slot][id] = star_call(id, call[1], if kept then tern.json.decode(note).description else "")
					if not dirty[pid] then
						dirty[pid] = {}
					end
					dirty[pid][slot] = true
					added += 1
				end
			end
			for id, saved in told.runs do
				table.insert(runs, star_run(id, saved))
			end
			-- A shim that started before it told failures runs until its chat ends.
			for id, line in told.failures or {} do
				table.insert(failures, name_failure(id, line))
			end
		end
	end
	for pid, chat in chats do
		if not alive[pid] then
			for slot = 1, #chat.slots do
				tern.css(`stars-{pid}-{slot}`, "")
			end
			chats[pid] = nil
		end
	end
	for pid, slots in dirty do
		local chat = chats[pid]
		for slot in slots do
			local rules = {}
			for _, rule in chat.slots[slot] do
				table.insert(rules, rule)
			end
			tern.css(`stars-{pid}-{slot}`, table.concat(rules))
		end
	end
	if added == 20 then
		return true
	end
	tern.css("runs", table.concat(runs))
	tern.css("failures", table.concat(failures))
	seen = now
	return false
end

local function watch_stars()
	tern.timer(if show_stars() then 20 else 1000, watch_stars)
end

watch_stars()

local enabled = tern.kv.get("enabled") ~= false

local function apply()
	tern.css("concise", if enabled then concise else "")
end

tern.command({
	id = "toggle",
	title = "ACP: Toggle concise tool rows",
	icon = "terminal",
	run = function(cx)
		enabled = not enabled
		tern.kv.set("enabled", enabled)
		apply()
		cx:toast("info", if enabled then "ACP concise tool rows on" else "ACP concise tool rows off")
	end,
})

apply()

-- tern-agy-acp links the subagent a reply names to this address, the subagent's name after it.
local subagent = "https://subagent.invalid/"

tern.route.link(function(link, cx)
	if string.sub(link.url, 1, #subagent) ~= subagent then
		return nil
	end
	local name = string.gsub(string.sub(link.url, #subagent + 1), "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
	local chat = cx.session:surface(link.pane, { root = "dock", depth = 0 })
	if type(chat) ~= "table" then
		return nil
	end
	-- The composer of an ACP chat opens the subagent of that name, as its tray does.
	cx.session:event(
		link.pane,
		{ ev = "action", sf = chat.surface.id, id = "dock.composer.editor", act = "focus:" .. name }
	)
	return { handled = true }
end)
