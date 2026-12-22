-- The layout of omp's usage panel: a title, a toolbar, a well of headline figures, a row per
-- account with its limits on shared columns, and a footer.
local tab = "overview"
local age = 0

local function node(ui, key, parent, tag, class, text)
	ui.el(key, parent, tag)
	ui.classes(key, class)
	if text then
		ui.text(key, text)
	end
end

local function button(ui, key, parent, class, text)
	node(ui, key, parent, "button", class, text)
	ui.bind(key, "click")
end

local function level(left)
	return if left == 0 then "error" elseif left < 25 then "warning" else "fine"
end

local function ago()
	return if age < 60 then `Updated {age}s ago` else `Updated {age // 60}m ago`
end

local function show(ui)
	for _, name in { "overview", "details" } do
		local on = name == tab
		ui.classes(`tab-{name}`, if on then "tab on" else "tab")
		ui.classes(name, if on then "page" else "page hidden")
	end
end

-- The dot says the worst of an account's limits.
local function head(ui, key, parent, entry)
	local worst = "success"
	for _, limit in entry.limits do
		if limit.left == 0 then
			worst = "error"
		elseif limit.left < 25 and worst ~= "error" then
			worst = "warning"
		end
	end
	node(ui, key, parent, "div", "line")
	node(ui, key .. "-dot", key, "span", `dot {if entry.error then "unknown" else worst}`, "●")
	node(ui, key .. "-name", key, "span", "name", entry.name)
	ui.attr(key .. "-name", "title", entry.email)
end

-- Like omp's, a bar fills with what is used: a full one is spent.
local function meter(ui, key, parent, left)
	node(ui, key, parent, "div", "track")
	local used = if left == 100 then 0 else math.max(100 - left, 2)
	-- The sandbox takes no style attribute, so the width is drawn.
	ui.svg(
		key,
		`<svg width="100%" height="6"><rect width="{used}%" height="6" rx="3" fill="currentColor"/></svg>`
	)
end

local function overview(ui, entry, key)
	node(ui, key, "overview", "div", "provider")
	node(ui, key .. "-who", key, "div", "who")
	head(ui, key .. "-line", key .. "-who", entry)
	node(ui, key .. "-meta", key .. "-who", "div", "meta", entry.domain)
	if entry.current then
		node(ui, key .. "-current", key .. "-who", "div", "meta success", "in use")
	end
	node(ui, key .. "-windows", key, "div", "windows")
	if entry.error then
		node(ui, key .. "-error", key .. "-windows", "div", "none", entry.error)
	end
	for l, limit in entry.limits do
		local row = `{key}l{l}`
		node(ui, row, key .. "-windows", "div", `window {level(limit.left)}`)
		ui.attr(row, "title", limit.title)
		node(ui, row .. "-label", row, "span", "label", limit.label)
		meter(ui, row .. "-track", row, limit.left)
		node(ui, row .. "-pct", row, "span", "pct")
		node(ui, row .. "-figure", row .. "-pct", "span", "figure", `{limit.left}%`)
		node(ui, row .. "-unit", row .. "-pct", "span", "dim", " left")
		node(ui, row .. "-reset", row, "span", "reset", limit.resets)
	end
end

local function details(ui, entry, key)
	node(ui, key, "details", "div", "report")
	head(ui, key .. "-line", key, entry)
	node(ui, key .. "-email", key .. "-line", "span", "dim", entry.email)
	if entry.error then
		node(ui, key .. "-error", key, "div", "none", entry.error)
		return
	end
	node(ui, key .. "-th", key, "div", "tr th")
	for c, text in { "Limit", "Left", "Resets" } do
		node(ui, `{key}-th{c}`, key .. "-th", "span", "", text)
	end
	for l, limit in entry.limits do
		local row = `{key}l{l}`
		node(ui, row, key, "div", `tr {level(limit.left)}`)
		node(ui, row .. "-label", row, "span", "label", limit.label)
		node(ui, row .. "-left", row, "span", "figure", `{limit.left}%`)
		node(ui, row .. "-reset", row, "span", "dim", (string.gsub(limit.title, "^Resets ", "")))
	end
end

local function draw(ui, model)
	ui.remove("content")
	if model.failed then
		ui.text("age", "Refresh failed")
		ui.attr("age", "title", model.failed)
		ui.text("refresh", "Refresh")
		node(ui, "content", "body", "div", "content")
		node(ui, "failed", "content", "div", "none", model.failed)
		return
	end
	age = 0
	ui.text("age", ago())
	ui.text("refresh", "Refresh")
	node(ui, "content", "body", "div", "content")
	node(ui, "overview", "content", "div", "page")
	node(ui, "stats", "overview", "div", "stats")
	for s, stat in model.stats do
		local key = `s{s}`
		node(ui, key, "stats", "div", "stat")
		node(ui, key .. "-label", key, "div", "stat-label", stat.label)
		node(ui, key .. "-value", key, "div", `stat-value {stat.tone}`)
		node(ui, key .. "-figure", key .. "-value", "span", "", stat.value)
		node(ui, key .. "-unit", key .. "-value", "span", "unit", stat.unit)
		node(ui, key .. "-sub", key, "div", "stat-sub", stat.sub)
	end
	node(ui, "section", "overview", "div", "section")
	node(ui, "section-title", "section", "span", "section-title", "Quotas")
	node(ui, "section-meta", "section", "span", "section-meta", `{#model.accounts} accounts`)
	node(ui, "details", "content", "div", "page")
	for a, entry in model.accounts do
		overview(ui, entry, `a{a}`)
		details(ui, entry, `d{a}`)
	end
	show(ui)
end

return {
	mount = function(ui, model)
		tab, age = "overview", 0
		node(ui, "card", "", "div", "card")
		-- Esc closes while the focus is in the dialog.
		ui.attr("card", "tabindex", "0")
		ui.focus("card")
		ui.shortcut("card", "escape", "close")
		node(ui, "head", "card", "div", "head")
		node(ui, "icon", "head", "span", "icon")
		ui.icon("icon", "gauge")
		node(ui, "title", "head", "span", "", "Usage")
		node(ui, "body", "card", "div", "body")
		node(ui, "toolbar", "body", "div", "toolbar")
		node(ui, "tabs", "toolbar", "div", "tabs")
		button(ui, "tab-overview", "tabs", "tab on", "Overview")
		button(ui, "tab-details", "tabs", "tab", "Details")
		node(ui, "age", "toolbar", "span", "age", ago())
		button(ui, "refresh", "toolbar", "btn", "Refresh")
		node(ui, "foot", "card", "div", "foot")
		button(ui, "close", "foot", "btn", "Close")
		ui.attr("close", "title", "Close  esc")
		draw(ui, model)
		ui.every(1000, function(ui)
			age += 1
			ui.text("age", ago())
		end, "card")
	end,
	update = draw,
	event = function(ui, ev)
		if ev.key == "close" or ev.ev == "shortcut" then
			ui.send("close", "close", "")
		elseif ev.key == "refresh" then
			ui.text("refresh", "Refreshing…")
			ui.send("refresh", "refresh", "")
		else
			tab = if ev.key == "tab-details" then "details" else "overview"
			show(ui)
		end
	end,
}
