--!strict
-- The `request` block holds an HTTP request draft (method, URL, headers, body)
-- and the last response. view.luau draws it and transport.luau sends it. This
-- file owns the per-block state and its lifecycle.
--
-- Keys: Tab and Shift+Tab move between URL, headers and body. Cmd+Enter or
-- Ctrl+Enter sends, as does Enter in the URL. Option+Up and Option+Down change
-- the method. Esc closes the method menu. Pasting a curl command fills the
-- draft instead of inserting the text.
--
-- Nothing is saved. Headers, bodies and URLs often carry tokens, so a draft
-- lasts only as long as the block's run and never reaches the daemon's pane
-- store.

local view = require("./view")
local transport = require("./transport")
local curl_import = require("./curl")

type Response = { status: string, headers: string, body: string, error: string }

type State = {
	cx: BlockCx,
	method: string,
	url: string,
	headers: string,
	body: string,
	busy: boolean,
	result: Response?,
	focus: string?,
	cursor: number,
	menu: boolean,
	seq: number,
}

local FIELDS: { [string]: boolean } = { url = true, headers = true, body = true }
local MULTILINE: { [string]: boolean } = { headers = true, body = true }

-- Pane IDs survive Restart, so the state object identifies a block run.
local running: { [number]: State } = {}

-- Cursors and edit ranges are offsets in UTF-16 code units.

local function width(c: number): number
	return if c > 0xFFFF then 2 else 1
end

local function u16len(s: string): number
	local n = 0
	for _, c in utf8.codes(s) do
		n += width(c)
	end
	return n
end

-- The 1-based byte index of the character at UTF-16 offset `u` (#s + 1 at the end).
local function byte_at(s: string, u: number): number
	local n = 0
	for pos, c in utf8.codes(s) do
		if n >= u then
			return pos
		end
		n += width(c)
	end
	return #s + 1
end

local function splice(s: string, from: number, to: number, text: string): string
	if to < from then
		from, to = to, from
	end
	return string.sub(s, 1, byte_at(s, from) - 1) .. text .. string.sub(s, byte_at(s, to))
end

-- The UTF-16 offsets of the characters before and after offset `u`.
local function prev_offset(s: string, u: number): number
	local n, last = 0, 0
	for _, c in utf8.codes(s) do
		if n >= u then
			break
		end
		last = n
		n += width(c)
	end
	return last
end

local function next_offset(s: string, u: number): number
	local n = 0
	for _, c in utf8.codes(s) do
		n += width(c)
		if n > u then
			return n
		end
	end
	return n
end

-- The UTF-16 bounds of the line holding offset `u`.
local function line_bounds(s: string, u: number): (number, number)
	local b = byte_at(s, u)
	local head = string.sub(s, 1, b - 1)
	local start_b = 1
	for i = #head, 1, -1 do
		if string.byte(head, i) == 10 then
			start_b = i + 1
			break
		end
	end
	local nl = string.find(s, "\n", b, true)
	local end_b = if nl then nl else #s + 1
	return u16len(string.sub(s, 1, start_b - 1)), u16len(string.sub(s, 1, end_b - 1))
end

-- The offset one line up (`dir` -1) or down (+1) at the same column, or nil
-- on the first or last line.
local function vertical(s: string, u: number, dir: number): number?
	local start, stop = line_bounds(s, u)
	local col = u - start
	if dir < 0 then
		if start == 0 then
			return nil
		end
		local pstart, pstop = line_bounds(s, start - 1)
		return math.min(pstart + col, pstop)
	end
	if stop >= u16len(s) then
		return nil
	end
	local nstart, nstop = line_bounds(s, stop + 1)
	return math.min(nstart + col, nstop)
end

-- Reports whether this run is current and its pane still exists. Blocks get
-- no close callback, so this check drops the state of a closed pane.
local function alive(state: State): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	running[state.cx.pane] = nil
	return false
end

local function focus(state: State, field: string?)
	state.focus = field
	state.cursor = if field then u16len((state :: any)[field]) else 0
	state.cx:frame({ { "focus", if field then view.ids[field] else tern.json.null } })
end

local function cycle_focus(state: State, dir: number)
	local order: { string } = view.ORDER
	local at = 0
	for i, f in order do
		if f == state.focus then
			at = i
		end
	end
	local nxt = if at == 0 then (if dir > 0 then 1 else #order) else ((at - 1 + dir) % #order) + 1
	focus(state, order[nxt])
end

local function cycle_method(state: State, dir: number)
	local methods: { string } = view.METHODS
	local at = 1
	for i, m in methods do
		if m == state.method then
			at = i
		end
	end
	state.method = methods[((at - 1 + dir) % #methods) + 1]
end

-- Replaces `from..to` of the focused field with `text` and puts the caret after it.
local function insert(state: State, text: string, from: number?, to: number?)
	local field = state.focus
	if not field then
		return
	end
	if not MULTILINE[field] then
		text = string.gsub(text, "[\r\n]+", "")
	else
		text = string.gsub(text, "\r\n?", "\n")
	end
	local s: string = (state :: any)[field]
	local a = from or state.cursor
	local b = to or state.cursor
	;(state :: any)[field] = splice(s, a, b, text)
	state.cursor = math.min(a, b) + u16len(text)
end

local function fail(state: State, message: string)
	state.result = { status = "", headers = "", body = "", error = message }
	state.cx:status("error", { msg = message })
end

local function send(state: State)
	if state.busy then
		return
	end
	local url = string.match(state.url, "^%s*(.-)%s*$") or ""
	if url == "" then
		fail(state, "Enter a URL to send.")
		focus(state, "url")
		return
	end
	state.seq += 1
	local seq = state.seq
	state.busy = true
	state.menu = false
	state.cx:status("working", { msg = state.method .. " " .. url })
	local ok, err = pcall(transport.send, state.method, url, state.headers, state.body, function(res: Response)
		-- A stale run, a closed pane or a superseded request drops the answer.
		if not alive(state) or state.seq ~= seq then
			return
		end
		state.busy = false
		local result: Response = {
			status = tostring(res.status or ""),
			headers = tostring(res.headers or ""),
			body = tostring(res.body or ""),
			error = tostring(res.error or ""),
		}
		state.result = result
		if result.error ~= "" then
			state.cx:status("error", { msg = result.error })
		else
			state.cx:status("done", { msg = state.method .. " " .. result.status })
		end
		state.cx:render()
	end)
	if not ok then
		state.busy = false
		fail(state, tostring(err))
	end
end

-- The last segment of a node id, which view.luau keys by field name.
local function field_of(id: any): string?
	if type(id) ~= "string" then
		return nil
	end
	return string.match(id, "([^.]+)$")
end

local function apply_curl(state: State, text: string): boolean
	local draft = curl_import.parse(text)
	if not draft then
		return false
	end
	state.method = draft.method
	state.url = draft.url
	state.headers = draft.headers
	state.body = draft.body
	state.menu = false
	if not state.busy then
		state.result = nil
		state.cx:status(nil)
	end
	focus(state, "url")
	return true
end

local request: BlockDef<State> = {
	features = { "edit" },
	font = "sans",

	-- `args` holds an optional URL, then an optional method, as in
	-- `cx:new_block("tern-postboy.request", { url, "POST" })`.
	init = function(cx, args, _saved)
		local previous = running[cx.pane]
		if previous then
			running[cx.pane] = nil
		end
		local method = string.upper(args[2] or "GET")
		local known = false
		for _, m in view.METHODS do
			known = known or m == method
		end
		local state: State = {
			cx = cx,
			method = if known then method else "GET",
			url = args[1] or "",
			headers = "",
			body = "",
			busy = false,
			result = nil,
			focus = nil,
			cursor = 0,
			menu = false,
			seq = 0,
		}
		running[cx.pane] = state
		focus(state, "url")
		return state
	end,

	title = function(state)
		local host = string.match(state.url, "^%a[%w+.-]*://([^/?#]+)")
		if host then
			return "Postboy · " .. state.method .. " " .. host
		end
		return "Postboy"
	end,

	view = function(state, _cx)
		return view.render(state)
	end,

	key = function(state, key, _cx)
		local name = key.name
		if (key.meta or key.ctrl) and name == "enter" then
			send(state)
			return true
		end
		if key.alt and (name == "up" or name == "down") then
			cycle_method(state, if name == "up" then -1 else 1)
			return true
		end
		if name == "escape" then
			if state.menu then
				state.menu = false
				return true
			end
			return false
		end
		if name == "tab" then
			cycle_focus(state, if key.shift then -1 else 1)
			return true
		end
		if name == "paste" then
			if apply_curl(state, key.text or "") then
				return true
			end
			if not state.focus then
				focus(state, "url")
			end
			insert(state, key.text or "")
			return true
		end
		if key.meta or key.ctrl or key.alt then
			return false
		end
		local field = state.focus
		if not field then
			if key.text and key.text ~= "" and name ~= "enter" then
				focus(state, "url")
				insert(state, key.text)
				return true
			end
			return false
		end
		local s: string = (state :: any)[field]
		if name == "enter" then
			if MULTILINE[field] then
				insert(state, "\n")
			else
				send(state)
			end
		elseif name == "backspace" then
			if state.cursor > 0 then
				insert(state, "", prev_offset(s, state.cursor), state.cursor)
			end
		elseif name == "delete" then
			insert(state, "", state.cursor, next_offset(s, state.cursor))
		elseif name == "left" then
			state.cursor = prev_offset(s, state.cursor)
		elseif name == "right" then
			state.cursor = next_offset(s, state.cursor)
		elseif name == "home" then
			state.cursor = (line_bounds(s, state.cursor))
		elseif name == "end" then
			local _, stop = line_bounds(s, state.cursor)
			state.cursor = stop
		elseif name == "up" or name == "down" then
			local to = if MULTILINE[field] then vertical(s, state.cursor, if name == "up" then -1 else 1) else nil
			if to then
				state.cursor = to
			else
				cycle_focus(state, if name == "up" then -1 else 1)
			end
		elseif key.text and key.text ~= "" then
			insert(state, key.text)
		else
			return false
		end
		return true
	end,

	event = function(state, ev, _cx)
		local e: any = ev
		local field = field_of(e.id)
		if e.ev == "focus" and field and FIELDS[field] then
			focus(state, field)
		elseif e.ev == "edit" and field and FIELDS[field] then
			local s: string = (state :: any)[field]
			if e.len == u16len(s) then
				local text = e.text or ""
				if text ~= "" and apply_curl(state, text) then
					return
				end
				state.focus = field
				state.cursor = tonumber(e.cursor) or state.cursor
				if e.from ~= e.to or text ~= "" then
					insert(state, text, e.from, e.to)
					state.cursor = math.min(tonumber(e.cursor) or state.cursor, u16len((state :: any)[field]))
				end
			end
		elseif e.ev == "change" and field == "method" and type(e.value) == "string" then
			state.method = e.value
		elseif e.ev == "toggle" and field == "method" then
			if e.open ~= nil then
				state.menu = e.open == true
			else
				state.menu = e.collapsed == false
			end
		elseif e.ev == "action" and e.act == "send" then
			send(state)
		end
	end,
}

tern.block.define("request", request)
