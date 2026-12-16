-- Tern caps the rendered Markdown view's column (`.mde-col`) at 832 px, so wide
-- tables scroll sideways in a wide pane. Each level widens it by STEP; the last
-- one lets it fill the pane.
local BASE = 832
local STEP = 128
local FULL = 7

local level: number = math.clamp(tern.kv.get("level") or 0, 0, FULL)

local function label(): string
	if level == 0 then
		return "Default"
	elseif level == FULL then
		return "Full"
	end
	return `{BASE + level * STEP} px`
end

local function apply()
	if level == 0 then
		tern.css("width", "")
	else
		local width = if level == FULL then "none" else `{BASE + level * STEP}px`
		-- Tern's cap is a rule scoped to `.mde`, which a rule of its own specificity cannot outrank.
		tern.css("width", ".mde .mde-col { max-width: " .. width .. "; }")
	end
end

-- shortcut: other windows keep their width until they reload; listen for a kv change if Tern gains one.
local function set(to: number)
	level = math.clamp(to, 0, FULL)
	tern.kv.set("level", level)
	apply()
	tern.chrome.refresh()
end

tern.command({
	id = "wider",
	title = "Markdown: Wider column",
	icon = "expand",
	run = function()
		set(level + 1)
	end,
})

tern.command({
	id = "narrower",
	title = "Markdown: Narrower column",
	icon = "shrink",
	run = function()
		set(level - 1)
	end,
})

tern.command({
	id = "reset",
	title = "Markdown: Default column width",
	icon = "columns",
	run = function()
		set(0)
	end,
})

tern.chrome.widget("width", {
	name = "Markdown width",
	description = "The rendered Markdown column's width",
	icon = "markdown",
	styles = { "bar", "text" },
	render = function()
		return {
			text = label(),
			value = level / FULL,
			card = {
				{
					id = "width",
					label = "Width",
					text = label(),
					actions = {
						{ id = "narrower", label = "Narrower" },
						{ id = "wider", label = "Wider" },
						{ id = "reset", label = "Reset" },
					},
				},
			},
		}
	end,
})

tern.on("widget_action", function(ev)
	if ev.widget ~= "width" then
		return false
	end
	if ev.act == "wider" then
		set(level + 1)
	elseif ev.act == "narrower" then
		set(level - 1)
	elseif ev.act == "reset" then
		set(0)
	end
	return true
end)

apply()
