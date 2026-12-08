local concise = [[
/* shortcut: ACP reply IDs use main.e…; use an ACP scope hook if Tern exposes one. */
.sf-main > .sf-col[data-role="omp.assistant"][data-id^="main.e"]
  > .sf-tool.collapsible.collapsed:is(.st-done, .st-error, .st-cancelled) {
  border-color: transparent;
  background: transparent;
  box-shadow: none;

  > :is(.sf-tool-body, .sf-tool-more) {
    display: none;
  }

  /* The Bash card puts its command in the body rather than the header. */
  &[data-role="omp.tool.bash"]:has([data-role="omp.tool.bash.command"]) {
    position: relative;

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
.sf-main > .sf-col[data-role="omp.assistant"][data-id^="main.e"]
  > .sf-tool[data-role="omp.tool.tool"]:not(.collapsed)
  > .sf-tool-head:has(.sf-tool-target.text) {
  align-items: flex-start;
  padding-block: 4px;

  .sf-tool-target.text {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    text-overflow: clip;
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
