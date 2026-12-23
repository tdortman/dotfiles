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

tern.css("spotlight", [[
/*
 * The notice tern-agy-acp puts under a result Spotlight shortened is the only one with a drawing. It reads as
 * omp's line does: what it saved, and on hover a card with the chart of the lines and what was kept.
 */
.sf-main:not([data-app="omp"]) [data-role="omp.notice.agent"]:has(> .sf-section-body .sfig) {
  position: relative;
  font: 500 12px/18px var(--sans);
  color: var(--sf-c-accent);

  &:has(> .sf-section-head > .sf-head:hover) {
    z-index: 5;
  }

  > .sf-section-head {
    padding: 0;
    font: inherit;
    color: inherit;

    > .sf-head {
      flex: none;
      padding: 0 6px;
      border-radius: 5px;

      &:hover {
        background: rgb(from var(--sf-c-accent) r g b / 12%);
      }
    }

    .sf-icon {
      display: none;
    }

    .sf-text,
    .sf-text > span {
      font: inherit;
      color: inherit;
    }
  }

  > .sf-section-body {
    position: absolute;
    top: 100%;
    left: 0;
    visibility: hidden;
    pointer-events: none;
    width: max-content;
    max-width: 520px;
    margin: 4px 0 0;
    padding: 10px 12px;
    border: 0;
    border-radius: 10px;
    background: var(--bg-4);
    box-shadow:
      0 0 0 1px var(--l2),
      0 12px 32px -12px rgb(0 0 0 / 50%);
  }

  > .sf-section-head:has(> .sf-head:hover) + .sf-section-body {
    visibility: visible;
  }

  .sf-md,
  .md {
    margin: 0;
    padding: 0;
  }

  .sfig,
  .sfig-body {
    margin: 0 !important;
    padding: 0 !important;
    border: 0 !important;
    background: none !important;
    box-shadow: none !important;
  }

  .mfig-head {
    display: none;
  }

  .md > p {
    margin: 6px 0 0;
    font: 400 12px/16px var(--sans);
    color: var(--t3);
  }
}
]])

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
