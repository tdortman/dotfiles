-- agy-account answers /usage by writing what each account has left and running `tern open` on it.
-- The report opens in a block over the chat's pane, which comes back when the block closes.
tern.route.open(function(req, cx)
	if not string.match(req.path, "%.agy%-usage$") then
		return nil
	end
	local args = { req.path }
	local pane = tern.json.decode(tern.fs.read(req.path)).pane
	-- A pane this window does not know takes the focused one's place.
	local ok, block = pcall(cx.new_block, cx, "agy-usage.usage", args, "over", { target = pane })
	if not (ok and block) then
		block = cx:new_block("agy-usage.usage", args, "over")
	end
	return if block then { handled = true } else nil
end)
