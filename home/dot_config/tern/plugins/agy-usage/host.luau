-- The block agy-usage.usage: the report agy-account wrote, drawn by ui.luau.
local function refresh(state, cx)
	-- Found under the home folder, as the daemon's PATH need not hold it. The report names no
	-- program to run.
	local argv = { "sh", "-c", 'exec "$HOME/.local/bin/agy-account" dialog --current "$1"', "sh", state.current }
	tern.process.run(argv, { timeout_ms = 60000 }, function(result)
		if result.status == 0 then
			local report = tern.json.decode(result.stdout)
			state.stats, state.accounts, state.failed = report.stats, report.accounts, nil
		else
			state.failed = result.stderr
		end
		-- The UI module redraws only for a model that differs.
		state.checked = (state.checked or 0) + 1
		cx:render()
	end)
end

tern.block.define("usage", {
	init = function(_cx, args, saved)
		return saved or tern.json.decode(tern.fs.read(args[1]))
	end,
	model = function(state)
		return state
	end,
	save = function(state)
		return state
	end,
	key = function(_state, key, cx)
		if key.name == "escape" then
			cx:exit(0)
		end
		return false
	end,
	event = function(state, ev, cx)
		if ev.ev == "close" then
			cx:exit(0)
		elseif ev.ev == "refresh" then
			refresh(state, cx)
		end
	end,
})
