--!strict
-- Registers the palette command that opens a new Postboy request block beside
-- the focused pane. Each run opens a fresh block with its own draft.

local KIND = "tern-postboy.request"

tern.command({
	id = "new",
	title = "New Postboy request",
	icon = "globe",
	run = function(cx: WindowCx)
		if cx:new_block(KIND, nil, "beside") == nil then
			cx:toast("error", "Postboy is not loaded on this host", "Install or link the plugin where your panes run.")
		end
	end,
})
