tern.command({
	id = "close",
	title = "Browser: Close all in this tab",
	icon = "globe",
	run = function(cx)
		local focused = cx.session:focused()
		local tab = focused and cx.session:tab_of(focused)
		if not tab then
			return
		end
		for _, pane in cx.session:panes() do
			if pane.kind == "browser" and pane.tab == tab then
				cx.layout:close(pane.pane)
			end
		end
	end,
})
