local concise = [[
/*
 * Every chat but omp's is an ACP agent's. A call under Fold work is drawn by
 * its fold, as a row or as the card that row opens, and stays as Tern has it.
 */
:is(.sf-main:not([data-app="omp"]), .sf-main:not([data-app="omp"]) .sf-agent-kids)
  > .sf-tool.collapsible.collapsed:is(.st-done, .st-error, .st-cancelled):not(.sf-work) {
  border-color: transparent;
  background: transparent;
  box-shadow: none;

  /* Rows sit closer than the cards they stand in for. */
  + .sf-tool.collapsible.collapsed:is(.st-done, .st-error, .st-cancelled):not(.sf-work) {
    margin-top: -10px;
  }

  > :is(.sf-tool-body, .sf-tool-more) {
    display: none;
  }

  /* A Bash card without a summary has an empty header, so its command stands in from the body. */
  &[data-role="omp.tool.bash"]:has([data-role="omp.tool.bash.command"]):not(:has(> .sf-tool-head .sf-tool-target)) {
    position: relative;
    /* The conversation line through the command belongs to an open card. */
    --line-rest: transparent;

    > .sf-tool-body {
      position: absolute;
      inset: 0 7em 0 4.65em;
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
      background: none;
      border: 0;
      box-shadow: none;
      padding: 0;
    }

    .sf-lt {
      display: block;
      padding-left: 8px;
      white-space: pre;
      overflow: hidden;
      text-overflow: ellipsis;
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

tern.css("subagents", [[
/*
 * An open subagent step takes the chat over, as omp's subagent view does: the
 * rest of the transcript hides, and its pinned head leads back. A running step
 * has its own head; a finished one has its line of the folded work for one.
 */
.sf-main:not([data-app="omp"]):has(> .sf-tool[data-role="omp.tool.task"]:not(.collapsed)) {
  > :not(.sf-tool[data-role="omp.tool.task"]:not(.collapsed)) {
    display: none;
  }

  > .sf-tool[data-role="omp.tool.task"]:not(.collapsed) > .sf-tool-head {
    position: sticky;
    top: 0;
    z-index: 2;
    background: var(--tv-bg, var(--bg));
    /* The upward shadow covers the scroller's top padding, where scrolled rows would show. */
    box-shadow: 0 -24px 0 var(--tv-bg, var(--bg)), 0 1px 0 var(--l1);
  }

  > .sf-tool > .sf-tool-head::before,
  > .sf-work-line > .sf-work-row::before {
    content: "← Chat";
    flex: none;
    margin-right: 6px;
    padding: 0 8px;
    border-radius: 999px;
    font: 500 12px/20px var(--sans);
    color: var(--t2);
    background: var(--l1);
  }
}
]])

-- A call whose result Spotlight shortened ends in a star and the tokens saved, and the header of its run has their
-- sum. The lines and headers of every chat have omp's elements for these, which stay hidden for other agents: a rule
-- that gives one its words shows it. omp's star has the accent of omp's theme.
tern.css("spotlight", [[
.sf-main:not([data-app="omp"]) {
  :is(.sf-work-row, .sf-work-head) > .sf-work-spot {
    position: relative;
    font-weight: 500;
    color: #e95378;

    > .sf-work-spot-icon {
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
	return `--spot-star: "{icon}"; --spot-saved: "{tokens}"; --spot-text: "{icon}  {tokens}";`
end

local function shows(place: string): string
	return `{place} > .sf-work-spot, {place} > .sf-work-spot > .sf-work-spot-icon \{ display: flex !important; }\n`
end

-- A folded call follows its line, among what else the chat has.
local function star_call(id: string, saved: number, note: string): string
	local call = `[data-id$="{id}"]`
	local line = `.sf-work-line:not(.sf-work-more):has(~ {call}):not(:has(~ :is(.sf-work-line, .sf-work-head) ~ {call})) > .sf-work-row`
	local chart = string.match(note, "<svg.-</svg>") or ""
	local width = (tonumber(string.match(chart, 'width="(%d+)"')) or 0) + 24
	chart = string.gsub(string.gsub(chart, "var%(%-%-(%w+)%)", inks), '"', "'")
	chart = string.gsub(string.gsub(chart, "<", "%%3C"), ">", "%%3E")
	local says = string.gsub(string.match(note, "```\n\n(.*)$") or "", '["\\\n]', " ")
	return `{line}, .sf-tool{call} \{ {words(saved)} --spot-says: "{says}"; --spot-width: {width}px; --spot-chart: url("data:image/svg+xml,{chart}"); }\n{shows(line)}`
end

local function star_run(id: string, saved: number): string
	local block = `[data-id$="{id}"]`
	-- The hidden block before the header of a run, or in a subagent the first call after it.
	local head = if string.sub(id, -11) == "/compaction"
		then `{block} + .sf-work-head`
		else `.sf-work-head:has(~ {block}):not(:has(~ .sf-work-head ~ {block}))`
	return `{head} \{ {words(saved)} }\n{shows(head)}`
end

local seen = "" -- the names of the files that were read
local starred = {} -- the calls that have their star, and what it says
local sheets = 0

-- Whether more is to be done at once.
local function show_stars(): boolean
	local ok, names = pcall(tern.fs.list, stars)
	names = if ok then names else {}
	local now = table.concat(names, " ")
	if now == seen then
		return false
	end
	local calls, runs = {}, {}
	for _, name in names do
		if string.sub(name, -5) == ".json" then
			local read, text = pcall(tern.fs.read, stars .. "/" .. name)
			if not read then
				return true -- replaced since
			end
			local told = tern.json.decode(text)
			for id, call in told.calls do
				if starred[id] ~= call[1] then
					-- A chat that is opened again has hundreds, more than Tern gives a plugin time for in one go.
					if #calls == 20 then
						break
					end
					local kept, note = pcall(tern.fs.read, call[2])
					starred[id] = call[1]
					table.insert(calls, star_call(id, call[1], if kept then tern.json.decode(note).description else ""))
				end
			end
			for id, saved in told.runs do
				table.insert(runs, star_run(id, saved))
			end
		end
	end
	if #calls > 0 then
		sheets += 1
		tern.css("stars-" .. sheets, table.concat(calls))
	end
	if #calls == 20 then
		return true
	end
	tern.css("runs", table.concat(runs))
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
