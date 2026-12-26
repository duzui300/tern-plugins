--!strict

local KIND = "flowboard.board"
local POPUP_MOUNT_ID = "flowboard-popup"

type SummaryCard = {
	id: number,
	lane: string,
	text: string,
	raw_text: string?,
	due: string?,
	due_tone: string?,
	tags: { string }?,
}

type SummaryLane = {
	title: string,
	done: boolean,
	count: number,
}

type BoardSummary = {
	pane: number?,
	seq: number?,
	path: string,
	name: string?,
	dir: string?,
	open: number,
	done: number,
	overdue: number?,
	due_today: number?,
	updated_at: number?,
	lanes: { SummaryLane }?,
	top_cards: { SummaryCard }?,
}

type PopupCard = {
	id: string,
	lane: string,
	text: string,
	done: boolean,
	due: string?,
	due_tone: string?,
	tags: { string },
}

type PopupLane = {
	title: string,
	done: boolean,
	open: number,
	total: number,
	cards: { PopupCard },
}

type PopupModel = {
	bound: boolean,
	loading: boolean,
	path: string?,
	name: string?,
	dir: string?,
	open: number,
	done: number,
	overdue: number,
	due_today: number,
	error: string?,
	lanes: { PopupLane },
}

local SYNC_INTERVAL_MS = 1500
local INSPECT_DELAY_MS = 250

local board_panes: { [number]: boolean } = {}
local pane_paths: { [number]: string } = {}
local sync_timer: TimerHandle? = nil
local pending_inspect_timer: TimerHandle? = nil
local pending_inspect_pane: number? = nil
local last_summary_sig = ""

local popup_open = false
local popup_model_cache: PopupModel? = nil
local popup_card_map: { [string]: PopupCard } = {}

local function trim(text: string): string
	return (text:match("^%s*(.-)%s*$")) or ""
end

local function utf8_truncate_bytes(text: string, max_bytes: number): string
	if max_bytes <= 0 then
		return ""
	end
	if #text <= max_bytes then
		return text
	end
	local cut = max_bytes
	while cut > 0 do
		local next_byte = text:byte(cut + 1)
		if next_byte == nil or next_byte < 0x80 or next_byte > 0xBF then
			break
		end
		cut -= 1
	end
	return text:sub(1, cut)
end

local function truncate(text: string, limit: number): string
	if limit <= 0 then
		return ""
	end
	local count = utf8.len(text)
	if count == nil then
		if #text <= limit then
			return text
		end
		if limit <= 3 then
			return utf8_truncate_bytes(text, limit)
		end
		return utf8_truncate_bytes(text, limit - 3) .. "..."
	end
	if count <= limit then
		return text
	end
	if limit <= 3 then
		local stop = utf8.offset(text, limit + 1)
		return if stop then text:sub(1, stop - 1) else text
	end
	local stop = utf8.offset(text, limit - 2)
	return (if stop then text:sub(1, stop - 1) else text) .. "..."
end

local function char_visual_width(cp: number): number
	return if cp >= 0x1100 then 2 else 1
end

local function clamp_visual(text: string, max_cols: number): string
	if max_cols <= 0 then
		return ""
	end
	local ok, total = pcall(function()
		local w = 0
		for _, cp in utf8.codes(text) do
			w += char_visual_width(cp)
		end
		return w
	end)
	if not ok or type(total) ~= "number" then
		return truncate(text, max_cols)
	end
	if total <= max_cols then
		return text
	end
	if max_cols == 1 then
		return "…"
	end
	local budget = max_cols - 1
	local cols = 0
	local cut_byte = 0
	for pos, cp in utf8.codes(text) do
		local w = char_visual_width(cp)
		if cols + w > budget then
			break
		end
		cols += w
		local next_pos = utf8.offset(text, 2, pos)
		cut_byte = if next_pos then (next_pos - 1) else #text
	end
	local head = text:sub(1, cut_byte):gsub("%s+$", "")
	return head .. "…"
end

local function join(directory: string, name: string): string
	if directory == "" then
		return name
	end
	local last = directory:sub(-1)
	if last == "/" or last == "\\" then
		return directory .. name
	end
	local separator = if directory:find("\\", 1, true) then "\\" else "/"
	return directory .. separator .. name
end

local function basename(path: string): string
	local stripped = path:gsub("[\\/]+$", "")
	if stripped == "" then
		return path
	end
	return stripped:match("[^\\/]+$") or stripped
end

local function dirname(path: string): string
	if path == "" then
		return ""
	end
	if path == "/" or path:match("^[A-Za-z]:[\\/]?$") then
		return path
	end
	local stripped = path:gsub("[\\/]+$", "")
	local dir = stripped:match("^(.*)[\\/][^\\/]+$")
	if dir == nil then
		return ""
	end
	if dir == "" then
		return "/"
	end
	if dir:match("^[A-Za-z]:$") then
		local sep = if path:find("\\", 1, true) then "\\" else "/"
		return dir .. sep
	end
	return dir
end

local function clean_display_path(path: string): string
	local prefix8 = path:sub(1, 8):upper()
	if prefix8 == "\\\\?\\UNC\\" then
		return "\\\\" .. path:sub(9)
	elseif prefix8 == "//?/UNC/" then
		return "//" .. path:sub(9)
	end
	local prefix4 = path:sub(1, 4)
	if prefix4 == "\\\\?\\" or prefix4 == "//?/" then
		return path:sub(5)
	end
	return path
end

local function normalize_path(path: string): string
	return clean_display_path(path):gsub("\\", "/"):lower()
end

local function expand_user_path(raw: string): string
	local cleaned = trim(raw)
	if cleaned == "~" or cleaned:sub(1, 2) == "~/" or cleaned:sub(1, 2) == "~\\" then
		local home = tern.getenv("HOME") or tern.getenv("USERPROFILE")
		if home and home ~= "" then
			if cleaned == "~" then
				return home
			end
			return join(home, cleaned:sub(3))
		end
	end
	return cleaned
end

local function shorten_dir(dir: string): string
	local display = clean_display_path(dir)
	if display == "" then
		return ""
	end
	local home = tern.getenv("HOME") or tern.getenv("USERPROFILE")
	if home and home ~= "" then
		local norm_dir = normalize_path(display)
		local norm_home = normalize_path(home):gsub("/+$", "")
		if norm_home ~= "" then
			if norm_dir == norm_home then
				return "~"
			elseif norm_dir:sub(1, #norm_home + 1) == norm_home .. "/" then
				return "~" .. display:sub(#home + 1)
			end
		end
	end
	return display
end

local function read_bound_board(): string?
	local ok, val = pcall(tern.kv.get, "bound_board")
	if not ok or type(val) ~= "table" or type(val.path) ~= "string" then
		return nil
	end
	local path = trim(val.path)
	return if path ~= "" then path else nil
end

local function write_bound_board(path: string?)
	if path == nil or trim(path) == "" then
		pcall(tern.kv.set, "bound_board", nil)
	else
		pcall(tern.kv.set, "bound_board", { path = trim(path) })
	end
end

local function display_board_name(summary: BoardSummary): string
	if summary.name and summary.name ~= "" then
		return clean_display_path(summary.name)
	end
	return basename(clean_display_path(summary.path))
end

local function read_summary(): BoardSummary?
	local ok, val = pcall(tern.kv.get, "board_summary")
	if not ok or type(val) ~= "table" or type(val.path) ~= "string" then
		return nil
	end
	return val :: BoardSummary
end

local function today_iso(): string?
	local ok, result = pcall(function(): any
		return os.date("%Y-%m-%d")
	end)
	if ok and type(result) == "string" and result:match("^%d%d%d%d%-%d%d%-%d%d$") then
		return result
	end
	return nil
end

local function compute_due_tone(due: string?, done: boolean): string?
	if due == nil then
		return nil
	end
	if done then
		return "muted"
	end
	local today = today_iso()
	if today == nil then
		return "muted"
	end
	if due < today then
		return "error"
	elseif due == today then
		return "warning"
	end
	return "muted"
end

local function summary_signature(summary: BoardSummary): string
	if type(summary.seq) == "number" then
		return "seq:" .. tostring(summary.seq)
	end
	return tostring(summary.updated_at or 0)
		.. ":" .. tostring(summary.open or 0)
		.. ":" .. tostring(summary.done or 0)
		.. ":" .. summary.path
end

local function push_popup_model(model: PopupModel)
	if not popup_open then
		return
	end
	local ok = pcall(tern.ui.update, POPUP_MOUNT_ID, model)
	if not ok then
		popup_open = false
	end
end

local function build_popup_model_from_snapshot(snap: BoardSnapshot): (PopupModel, { [string]: PopupCard })
	local lanes: { PopupLane } = {}
	local card_map: { [string]: PopupCard } = {}
	local open_count, done_count, overdue_count, due_today_count = 0, 0, 0, 0

	for _, lane in ipairs(snap.lanes or {}) do
		local title = lane.title or "Untitled"
		local lane_cards: { PopupCard } = {}
		local lane_open = 0
		for _, card in ipairs(lane.cards or {}) do
			local done = card.done == true
			local due = card.due
			local due_tone = compute_due_tone(due, done)
			if done then
				done_count += 1
			else
				open_count += 1
				lane_open += 1
				if due_tone == "error" then
					overdue_count += 1
				elseif due_tone == "warning" then
					due_today_count += 1
				end
			end
			local pcard: PopupCard = {
				id = card.id,
				lane = title,
				text = card.text,
				done = done,
				due = due,
				due_tone = due_tone,
				tags = tern.json.array(card.tags or {}),
			}
			table.insert(lane_cards, pcard)
			card_map[card.id] = pcard
		end
		table.insert(lanes, {
			title = title,
			done = lane.complete == true,
			open = lane_open,
			total = #lane_cards + (lane.more or 0),
			cards = tern.json.array(lane_cards),
		})
	end

	local display_path = clean_display_path(snap.path)
	local model: PopupModel = {
		bound = true,
		loading = false,
		path = snap.path,
		name = basename(display_path),
		dir = shorten_dir(dirname(display_path)),
		open = if type(snap.open) == "number" then snap.open else open_count,
		done = if type(snap.done) == "number" then snap.done else done_count,
		overdue = overdue_count,
		due_today = due_today_count,
		error = nil,
		lanes = tern.json.array(lanes),
	}
	return model, card_map
end

local function build_unbound_popup_model(): PopupModel
	return {
		bound = false,
		loading = false,
		path = nil,
		name = nil,
		dir = nil,
		open = 0,
		done = 0,
		overdue = 0,
		due_today = 0,
		error = nil,
		lanes = tern.json.array({}),
	}
end

local function build_initial_popup_model(bound_path: string?): PopupModel
	if bound_path == nil then
		return build_unbound_popup_model()
	end
	local norm_bound = normalize_path(bound_path)
	if popup_model_cache ~= nil and popup_model_cache.path ~= nil and normalize_path(popup_model_cache.path) == norm_bound then
		return {
			bound = true,
			loading = true,
			path = popup_model_cache.path,
			name = popup_model_cache.name,
			dir = popup_model_cache.dir,
			open = popup_model_cache.open,
			done = popup_model_cache.done,
			overdue = popup_model_cache.overdue,
			due_today = popup_model_cache.due_today,
			error = nil,
			lanes = popup_model_cache.lanes,
		}
	end
	local summary = read_summary()
	local display_path = clean_display_path(bound_path)
	if summary ~= nil and normalize_path(summary.path) == norm_bound then
		return {
			bound = true,
			loading = true,
			path = bound_path,
			name = display_board_name(summary),
			dir = shorten_dir(summary.dir or dirname(display_path)),
			open = summary.open or 0,
			done = summary.done or 0,
			overdue = summary.overdue or 0,
			due_today = summary.due_today or 0,
			error = nil,
			lanes = tern.json.array({}),
		}
	end
	return {
		bound = true,
		loading = true,
		path = bound_path,
		name = basename(display_path),
		dir = shorten_dir(dirname(display_path)),
		open = 0,
		done = 0,
		overdue = 0,
		due_today = 0,
		error = nil,
		lanes = tern.json.array({}),
	}
end

local function publish_summary_from_snapshot(snap: BoardSnapshot, pane_id: number?)
	local prev = read_summary()
	local prev_seq = if prev and type(prev.seq) == "number" then prev.seq else 0
	local seq = math.max(math.floor(tern.now()), prev_seq + 1)
	local lanes_info: { SummaryLane } = {}
	local candidates: { { rank: number, lane: string, text: string, due: string?, due_tone: string?, tags: { string } } } = {}
	local open_count, done_count, overdue_count, due_today_count = 0, 0, 0, 0
	local order = 0

	for _, lane in ipairs(snap.lanes or {}) do
		local title = lane.title or "Untitled"
		local cards = lane.cards or {}
		table.insert(lanes_info, {
			title = title,
			done = lane.complete == true,
			count = #cards + (lane.more or 0),
		})
		for _, card in ipairs(cards) do
			if card.done then
				done_count += 1
			else
				open_count += 1
				local due = card.due
				local due_tone = compute_due_tone(due, false)
				if due_tone == "error" then
					overdue_count += 1
				elseif due_tone == "warning" then
					due_today_count += 1
				end
				order += 1
				local rank = order
				if due_tone == "error" then
					rank -= 100000
				elseif due_tone == "warning" then
					rank -= 50000
				elseif due ~= nil then
					rank -= 10000
				end
				table.insert(candidates, {
					rank = rank,
					lane = title,
					text = card.text,
					due = due,
					due_tone = due_tone,
					tags = card.tags or {},
				})
			end
		end
	end

	table.sort(candidates, function(a, b)
		return a.rank < b.rank
	end)
	local top_cards: { SummaryCard } = {}
	for i = 1, math.min(8, #candidates) do
		local entry = candidates[i]
		table.insert(top_cards, {
			id = i,
			lane = entry.lane,
			text = entry.text,
			raw_text = entry.text,
			due = entry.due,
			due_tone = entry.due_tone,
			tags = tern.json.array(entry.tags),
		})
	end

	local ok_time, now = pcall(os.time)
	local display_path = clean_display_path(snap.path)
	local next_summary: BoardSummary = {
		pane = pane_id,
		seq = seq,
		path = snap.path,
		name = basename(display_path),
		dir = dirname(display_path),
		open = if type(snap.open) == "number" then snap.open else open_count,
		done = if type(snap.done) == "number" then snap.done else done_count,
		overdue = overdue_count,
		due_today = due_today_count,
		updated_at = if ok_time then now else 0,
		lanes = tern.json.array(lanes_info),
		top_cards = tern.json.array(top_cards),
	}
	pcall(tern.kv.set, "board_summary", next_summary)
	last_summary_sig = summary_signature(next_summary)
end

local function publish_empty_summary(board_path: string, pane_id: number?)
	local prev = read_summary()
	local prev_seq = if prev and type(prev.seq) == "number" then prev.seq else 0
	local seq = math.max(math.floor(tern.now()), prev_seq + 1)
	local ok_time, now = pcall(os.time)
	local display_path = clean_display_path(board_path)
	local next_summary: BoardSummary = {
		pane = pane_id,
		seq = seq,
		path = board_path,
		name = basename(display_path),
		dir = dirname(display_path),
		open = 0,
		done = 0,
		overdue = 0,
		due_today = 0,
		updated_at = if ok_time then now else 0,
		lanes = tern.json.array({}),
		top_cards = tern.json.array({}),
	}
	pcall(tern.kv.set, "board_summary", next_summary)
	last_summary_sig = summary_signature(next_summary)
end

local function find_flowboard_pane_for_path(cx: WindowCx?, target_path: string): number?
	if cx == nil then
		return nil
	end
	local norm = normalize_path(target_path)
	for pane_id, known in pane_paths do
		if normalize_path(known) == norm then
			local info = cx.session:pane(pane_id)
			if info and info.block == KIND then
				return info.pane
			end
		end
	end
	local summary = read_summary()
	if summary and normalize_path(summary.path) == norm and type(summary.pane) == "number" then
		local info = cx.session:pane(summary.pane)
		if info and info.block == KIND then
			pane_paths[info.pane] = summary.path
			return info.pane
		end
	end
	for _, pane in cx.session:panes() do
		if pane.block == KIND and pane.path and normalize_path(pane.path) == norm then
			pane_paths[pane.pane] = pane.path
			return pane.pane
		end
	end
	return nil
end

local function refresh_summary_from_board(cx: WindowCx, board_path: string, on_done: ((cx_after: WindowCx?) -> ())?)
	cx.board:read(board_path, { rows = 500 }):next(function(snap, err, cx_after)
		local current_bound = read_bound_board()
		local still_bound = current_bound == nil or normalize_path(current_bound) == normalize_path(board_path)
		if still_bound then
			if not err and snap then
				publish_summary_from_snapshot(snap, find_flowboard_pane_for_path(cx_after, board_path))
				local model, card_map = build_popup_model_from_snapshot(snap)
				popup_model_cache = model
				popup_card_map = card_map
				push_popup_model(model)
			elseif err then
				local display_path = clean_display_path(board_path)
				local existing = read_summary()
				if existing == nil or normalize_path(existing.path) ~= normalize_path(board_path) then
					publish_empty_summary(board_path, find_flowboard_pane_for_path(cx_after, board_path))
				end
				push_popup_model({
					bound = true,
					loading = false,
					path = board_path,
					name = basename(display_path),
					dir = shorten_dir(dirname(display_path)),
					open = 0,
					done = 0,
					overdue = 0,
					due_today = 0,
					error = tostring(err),
					lanes = tern.json.array({}),
				})
			end
		end
		tern.chrome.refresh()
		if on_done then
			on_done(cx_after)
		end
	end)
end

local function ensure_bound_summary(cx: WindowCx)
	local bound_path = read_bound_board()
	if bound_path == nil then
		return
	end
	local summary = read_summary()
	if summary == nil or normalize_path(summary.path) ~= normalize_path(bound_path) then
		refresh_summary_from_board(cx, bound_path, nil)
	end
end

local function url_decode(text: string): string
	local spaced = text:gsub("%+", " ")
	return (spaced:gsub("%%(%x%x)", function(hex: string)
		local byte = tonumber(hex, 16)
		return if byte then string.char(byte) else ""
	end))
end

local function parse_query(url: string): { [string]: string }
	local params: { [string]: string } = {}
	local query = url:match("%?(.*)$")
	if not query then
		return params
	end
	for pair in query:gmatch("[^&]+") do
		local k, v = pair:match("^([^=]+)=(.*)$")
		if k then
			params[url_decode(k)] = url_decode(v or "")
		end
	end
	return params
end

local function has_board_panes(): boolean
	return next(board_panes) ~= nil
end

local function stop_sync()
	if sync_timer then
		pcall(function()
			sync_timer:cancel()
		end)
		sync_timer = nil
	end
end

local function cancel_pending_inspect()
	if pending_inspect_timer then
		pcall(function()
			pending_inspect_timer:cancel()
		end)
		pending_inspect_timer = nil
	end
	pending_inspect_pane = nil
end

local function close_popup()
	if popup_open then
		popup_open = false
		pcall(tern.ui.unmount, POPUP_MOUNT_ID)
	end
end

local schedule_sync: () -> ()

local function sync_once(cx: WindowCx?)
	sync_timer = nil
	if cx == nil then
		return
	end
	local live: { [number]: boolean } = {}
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			live[pane.pane] = true
			board_panes[pane.pane] = true
		end
	end
	for pane_id in board_panes do
		if not live[pane_id] then
			board_panes[pane_id] = nil
			pane_paths[pane_id] = nil
		end
	end
	for pane_id in pane_paths do
		if not live[pane_id] then
			pane_paths[pane_id] = nil
		end
	end
	local summary = read_summary()
	if summary then
		local summary_pane = summary.pane
		if type(summary_pane) == "number" and live[summary_pane] and summary.path ~= "" then
			pane_paths[summary_pane] = summary.path
		end
		local sig = summary_signature(summary)
		if sig ~= last_summary_sig then
			last_summary_sig = sig
			tern.chrome.refresh()
			if popup_open then
				local bound_path = read_bound_board()
				if bound_path ~= nil then
					refresh_summary_from_board(cx, bound_path, nil)
				end
			end
		end
	end
	if has_board_panes() then
		schedule_sync()
	end
end

schedule_sync = function()
	if sync_timer ~= nil or not has_board_panes() then
		return
	end
	sync_timer = tern.timer(SYNC_INTERVAL_MS, sync_once)
end

local function scan_panes(cx: WindowCx)
	board_panes = {}
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			board_panes[pane.pane] = true
		end
	end
	for pane_id in pane_paths do
		if not board_panes[pane_id] then
			pane_paths[pane_id] = nil
		end
	end
	local summary = read_summary()
	if summary then
		local summary_pane = summary.pane
		if type(summary_pane) == "number" and board_panes[summary_pane] and summary.path ~= "" then
			pane_paths[summary_pane] = summary.path
		end
	end
	if has_board_panes() then
		schedule_sync()
	else
		stop_sync()
	end
end

tern.on("window_start", function(cx: WindowCx)
	scan_panes(cx)
	ensure_bound_summary(cx)
end)

-- window_start does not rerun after a plugin reload; catch surviving panes and sync bound summary.
tern.timer(1000, function(cx)
	if cx then
		if not has_board_panes() then
			scan_panes(cx)
		end
		ensure_bound_summary(cx)
	end
end)

tern.on("pane_created", function(ev: PaneLifecycleEvent, cx: WindowCx)
	local info = cx.session:pane(ev.pane)
	if info and info.block == KIND then
		board_panes[ev.pane] = true
		schedule_sync()
	end
end)

tern.on("pane_closed", function(ev: PaneLifecycleEvent, _cx: WindowCx)
	board_panes[ev.pane] = nil
	pane_paths[ev.pane] = nil
	if pending_inspect_pane == ev.pane then
		cancel_pending_inspect()
	end
	if not has_board_panes() then
		stop_sync()
	end
end)

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	local info = cx.session:pane(ev.pane)
	if info and info.block == KIND then
		board_panes[ev.pane] = true
		schedule_sync()
		tern.chrome.refresh()
	end
	ensure_bound_summary(cx)
end)

tern.on("unload", function()
	stop_sync()
	cancel_pending_inspect()
	close_popup()
end)

local function notify_board_panes(cx: WindowCx, act: string, value: any?)
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			pcall(function()
				cx.session:event(pane.pane, { ev = "action", act = act, value = value })
			end)
		end
	end
end

local function open_path(cx: WindowCx, path: string, how: How): number?
	local pane = cx:new_block(KIND, { path }, how)
	if pane == nil then
		cx:toast("error", "Flow Board", "Flow Board isn't loaded on this host.")
		return nil
	end
	board_panes[pane] = true
	pane_paths[pane] = path
	schedule_sync()
	return pane
end

local function open_bound_path(cx: WindowCx, bound_path: string, how: How): number?
	if how == "beside" then
		local existing = find_flowboard_pane_for_path(cx, bound_path)
		if existing ~= nil then
			cx.layout:focus(existing)
			return existing
		end
	end
	return open_path(cx, bound_path, how)
end

local function find_matching_summary_card_id(
	summary: BoardSummary,
	needle_lane: string,
	needle_raw: string,
	needle_text: string
): number?
	local cards = summary.top_cards
	if cards == nil then
		return nil
	end
	for _, c in ipairs(cards) do
		local c_raw = c.raw_text or c.text
		if c.lane == needle_lane and (c_raw == needle_raw or c.text == needle_text) then
			return c.id
		end
	end
	for _, c in ipairs(cards) do
		local c_raw = c.raw_text or c.text
		if c_raw == needle_raw or c.text == needle_text then
			return c.id
		end
	end
	return nil
end

local function schedule_deferred_inspect(pane_id: number, card: SummaryCard, had_live_pane: boolean)
	cancel_pending_inspect()
	local fallback_id: string? = if had_live_pane then tostring(card.id) else nil
	local needle_lane = card.lane
	local needle_raw = card.raw_text or card.text
	local needle_text = card.text
	pending_inspect_pane = pane_id
	pending_inspect_timer = tern.timer(INSPECT_DELAY_MS, function(timer_cx: WindowCx?)
		pending_inspect_timer = nil
		pending_inspect_pane = nil
		if timer_cx == nil then
			return
		end
		local info = timer_cx.session:pane(pane_id)
		if info == nil or info.block ~= KIND then
			return
		end
		local target_id: string? = fallback_id
		local latest = read_summary()
		if latest and latest.pane == pane_id then
			local matched = find_matching_summary_card_id(latest, needle_lane, needle_raw, needle_text)
			if matched ~= nil then
				target_id = tostring(matched)
			end
		end
		if target_id ~= nil then
			pcall(function()
				timer_cx.session:event(pane_id, { ev = "action", act = "inspect_card", value = target_id })
			end)
		end
	end)
end

local function bind_board_flow(cx: WindowCx, on_bound: ((path: string, cx: WindowCx) -> ())?)
	local current_bound = read_bound_board()

	local function apply_bound(cx_apply: WindowCx, chosen: string)
		local path = trim(chosen)
		if path == "" then
			return
		end
		write_bound_board(path)
		popup_model_cache = nil
		popup_card_map = {}
		refresh_summary_from_board(cx_apply, path, function(cx_after)
			if cx_after == nil then
				return
			end
			cx_after:toast("success", "Flow Board bound", basename(clean_display_path(path)))
			if on_bound then
				on_bound(path, cx_after)
			end
		end)
	end

	cx.board:boards():next(function(boards, _err, cx1)
		if cx1 == nil then
			return
		end
		local items: { PickItem } = {}
		local seen: { [string]: boolean } = {}

		if current_bound ~= nil then
			local display = clean_display_path(current_bound)
			seen[normalize_path(current_bound)] = true
			table.insert(items, {
				label = basename(display),
				detail = shorten_dir(dirname(display)),
				group = "Bound",
				icon = "kanban",
				current = true,
				path = current_bound,
			})
		end

		for _, b in ipairs(boards or {}) do
			local norm = normalize_path(b.path)
			if not seen[norm] then
				seen[norm] = true
				local display = clean_display_path(b.path)
				table.insert(items, {
					label = basename(display),
					detail = shorten_dir(dirname(display)),
					group = "Workspace boards",
					icon = if b.open then "kanban" else "file",
					path = b.path,
				})
			end
		end

		table.insert(items, {
			id = "__custom__",
			label = "Enter file path...",
			detail = "Bind any Markdown TODO file (supports ~/...)",
			group = "Other",
			icon = "file",
		})

		if current_bound ~= nil then
			table.insert(items, {
				id = "__unbind__",
				label = "Unbind current board",
				detail = "Clear the bound TODO file",
				group = "Other",
				icon = "x",
			})
		end

		cx1:pick({
			items = items,
			placeholder = "Choose a Markdown TODO file to bind",
			icon = "kanban",
			action = "bind",
		}):next(function(picked, _pick_err, cx2)
			if cx2 == nil or picked == nil then
				return
			end
			if picked.id == "__unbind__" then
				write_bound_board(nil)
				pcall(tern.kv.set, "board_summary", nil)
				last_summary_sig = ""
				popup_model_cache = nil
				popup_card_map = {}
				tern.chrome.refresh()
				push_popup_model(build_unbound_popup_model())
				cx2:toast("info", "Flow Board", "Unbound TODO file.")
				return
			end
			if picked.id == "__custom__" then
				cx2:prompt({
					value = current_bound or "",
					placeholder = "Path to TODO file (e.g. ~/notes/TODO.md)",
					icon = "file",
					action = "bind",
				}):next(function(raw_path, _prompt_err, cx3)
					if cx3 == nil or raw_path == nil then
						return
					end
					local expanded = expand_user_path(raw_path)
					if expanded == "" then
						return
					end
					apply_bound(cx3, expanded)
				end)
				return
			end
			if type(picked.path) == "string" and picked.path ~= "" then
				apply_bound(cx2, picked.path)
			end
		end)
	end)
end

local function open_board(cx: WindowCx, how: How)
	local bound_path = read_bound_board()
	if bound_path == nil then
		bind_board_flow(cx, function(path: string, cx2: WindowCx)
			open_bound_path(cx2, path, how)
		end)
		return
	end
	open_bound_path(cx, bound_path, how)
end

local function quick_add_flow(cx: WindowCx, preferred_path: string?)
	local function with_board(target_path: string, cx1: WindowCx)
		local summary = read_summary()
		cx1.board:read(target_path):next(function(snap, err, cx2)
			if cx2 == nil then
				return
			end
			local lane_items: { PickItem } = {}
			local lanes = snap and snap.lanes or {}
			if #lanes > 0 then
				for _, lane in ipairs(lanes) do
					local title = lane.title or "Untitled"
					table.insert(lane_items, {
						label = title,
						detail = tostring(#lane.cards) .. " cards",
						icon = if lane.complete then "check" else "kanban",
					})
				end
			elseif err then
				cx2:toast("error", "Flow Board", tostring(err))
				return
			elseif summary and summary.path and normalize_path(summary.path) == normalize_path(target_path)
				and summary.lanes and #summary.lanes > 0 then
				for _, lane in ipairs(summary.lanes) do
					table.insert(lane_items, {
						label = lane.title,
						detail = tostring(lane.count) .. " cards",
						icon = if lane.done then "check" else "kanban",
					})
				end
			else
				cx2:toast("info", "Flow Board", "Board has no lanes yet. Open it to create default lanes.")
				return
			end
			cx2:pick({
				items = lane_items,
				placeholder = "Add card to lane in " .. basename(clean_display_path(target_path)),
				icon = "kanban",
				action = "choose lane",
			}):next(function(picked, _pick_err, cx3)
				if cx3 == nil or picked == nil then
					return
				end
				local lane_title = picked.label
				cx3:prompt({
					placeholder = "Card title (supports #tags and due:YYYY-MM-DD)",
					icon = "plus",
					action = "add card",
				}):next(function(text, _prompt_err, cx4)
					if cx4 == nil or text == nil then
						return
					end
					local clean = trim(text)
					if clean == "" then
						return
					end
					cx4.board:add(target_path, { lane = lane_title, text = clean }):next(function(_id, add_err, cx5)
						if cx5 == nil then
							return
						end
						if add_err then
							cx5:toast("error", "Flow Board", tostring(add_err))
							return
						end
						cx5:toast("success", "Card added", lane_title .. " · " .. clean)
						notify_board_panes(cx5, "reload_external", nil)
						refresh_summary_from_board(cx5, target_path, nil)
					end)
				end)
			end)
		end)
	end

	local target = if preferred_path and trim(preferred_path) ~= "" then trim(preferred_path) else read_bound_board()
	if target ~= nil then
		with_board(target, cx)
		return
	end
	bind_board_flow(cx, function(path: string, cx2: WindowCx)
		with_board(path, cx2)
	end)
end

local open_popup: (cx: WindowCx) -> ()

local function handle_popup_event(ev: { key: string, ev: string, value: string, [string]: any }, cx: WindowCx)
	if ev.ev == "close" then
		close_popup()
		return
	elseif ev.ev == "bind" then
		bind_board_flow(cx, function(_path: string, cx2: WindowCx)
			if not popup_open then
				open_popup(cx2)
			end
		end)
		return
	elseif ev.ev == "open-full" then
		close_popup()
		open_board(cx, "beside")
		return
	elseif ev.ev == "inspect-card" then
		local card = popup_card_map[ev.value]
		close_popup()
		local bound_path = read_bound_board()
		if bound_path == nil then
			open_board(cx, "beside")
			return
		end
		local summary = read_summary()
		local existing = find_flowboard_pane_for_path(cx, bound_path)
		if existing ~= nil then
			cx.layout:focus(existing)
			if card and summary then
				local matched = find_matching_summary_card_id(summary, card.lane, card.text, card.text)
				if matched ~= nil then
					pcall(function()
						cx.session:event(existing, { ev = "action", act = "inspect_card", value = tostring(matched) })
					end)
				end
			end
		else
			local created = open_path(cx, bound_path, "beside")
			if created ~= nil and card ~= nil then
				local stub: SummaryCard = {
					id = 0,
					lane = card.lane,
					text = card.text,
					raw_text = card.text,
					due = card.due,
					due_tone = card.due_tone,
					tags = card.tags,
				}
				schedule_deferred_inspect(created, stub, false)
			end
		end
		return
	elseif ev.ev == "toggle-card" then
		local bound_path = read_bound_board()
		local card_id = ev.value
		if bound_path == nil or card_id == "" then
			return
		end
		local existing_card = popup_card_map[card_id]
		local next_done = if existing_card then not existing_card.done else true
		cx.board:check(card_id, next_done):next(function(_ok, check_err, cx2)
			if cx2 == nil then
				return
			end
			if check_err then
				cx2:toast("error", "Flow Board", tostring(check_err))
				refresh_summary_from_board(cx2, bound_path, nil)
				return
			end
			notify_board_panes(cx2, "reload_external", nil)
			refresh_summary_from_board(cx2, bound_path, nil)
		end)
		return
	elseif ev.ev == "add-card" then
		local bound_path = read_bound_board()
		if bound_path == nil then
			return
		end
		local lane_raw, text_raw = ev.value:match("^([^\t]*)\t(.*)$")
		if lane_raw == nil or text_raw == nil then
			return
		end
		local clean_text = trim(text_raw)
		if clean_text == "" then
			return
		end
		local target_lane = trim(lane_raw)
		if target_lane == "" then
			if popup_model_cache and #popup_model_cache.lanes > 0 then
				for _, l in ipairs(popup_model_cache.lanes) do
					if not l.done then
						target_lane = l.title
						break
					end
				end
				if target_lane == "" then
					target_lane = popup_model_cache.lanes[1].title
				end
			else
				target_lane = "Todo"
			end
		end
		cx.board:add(bound_path, { lane = target_lane, text = clean_text }):next(function(_id, add_err, cx2)
			if cx2 == nil then
				return
			end
			if add_err then
				cx2:toast("error", "Flow Board", tostring(add_err))
				return
			end
			cx2:toast("success", "Card added", target_lane .. " · " .. clean_text)
			notify_board_panes(cx2, "reload_external", nil)
			refresh_summary_from_board(cx2, bound_path, nil)
		end)
		return
	end
end

open_popup = function(cx: WindowCx)
	local bound_path = read_bound_board()
	local initial_model = build_initial_popup_model(bound_path)
	popup_open = true
	tern.ui.mount(POPUP_MOUNT_ID, {
		ui = "popup",
		slot = "statusbar.popover",
		model = initial_model,
		event = handle_popup_event,
		closed = function(_reason, _err, _cx_closed)
			popup_open = false
		end,
	})
	if bound_path ~= nil then
		refresh_summary_from_board(cx, bound_path, nil)
	end
end

local function toggle_popup(cx: WindowCx)
	if popup_open then
		close_popup()
	else
		open_popup(cx)
	end
end

tern.command({
	id = "open",
	title = "Flow Board: Open board",
	icon = "kanban",
	group = "Flow Board",
	run = function(cx: WindowCx)
		open_board(cx, "beside")
	end,
})

tern.command({
	id = "open-tab",
	title = "Flow Board: Open board in a tab",
	icon = "kanban",
	group = "Flow Board",
	run = function(cx: WindowCx)
		open_board(cx, "tab")
	end,
})

tern.command({
	id = "quick-add",
	title = "Flow Board: Quick add card",
	icon = "plus",
	group = "Flow Board",
	run = function(cx: WindowCx)
		quick_add_flow(cx, nil)
	end,
})

tern.command({
	id = "bind-board",
	title = "Flow Board: Bind TODO file...",
	icon = "kanban",
	group = "Flow Board",
	run = function(cx: WindowCx)
		bind_board_flow(cx, nil)
	end,
})

tern.command({
	id = "toggle-popup",
	title = "Flow Board: Toggle popup",
	icon = "kanban",
	group = "Flow Board",
	run = function(cx: WindowCx)
		toggle_popup(cx)
	end,
})

tern.route.link(function(link: LinkRequest, cx: WindowCx): RouteDecision?
	if not link.url:match("^tern%-flowboard://agent") then
		return nil
	end
	local params = parse_query(link.url)
	local title = trim(params.title or "")
	if title == "" then
		return { handled = true }
	end
	local path = params.path or ""
	local lane = params.lane or ""
	local body = trim(params.body or "")
	local cwd = params.cwd or ""
	local display_path = clean_display_path(path)
	if cwd == "" and display_path ~= "" then
		cwd = dirname(display_path)
	end
	if cwd == "" then
		local focused = cx.session:focused()
		local info = focused and cx.session:pane(focused)
		cwd = (info and info.cwd) or "~"
	end

	local lines: { string } = {
		"Work on this task from " .. (if display_path ~= "" then basename(display_path) else "the board") .. (if lane ~= "" then " (lane: " .. lane .. ")" else "") .. ":",
		"Task: " .. title,
	}
	if display_path ~= "" then
		table.insert(lines, "Board file: " .. display_path)
	end
	if body ~= "" then
		table.insert(lines, "")
		table.insert(lines, "Details:")
		table.insert(lines, body)
	end
	table.insert(lines, "")
	table.insert(lines, "Inspect the workspace, complete the task, and update the board file when done.")

	local prompt = table.concat(lines, "\n")
	local ok, err = pcall(function()
		cx.agents:start({
			prompt = prompt,
			cwd = cwd,
			how = "split",
		})
	end)
	if ok then
		cx:toast("info", "Flow Board", "Sent task to agent")
	else
		cx:toast("error", "Flow Board", "Failed to start agent: " .. tostring(err))
	end
	return { handled = true }
end)

tern.chrome.widget("progress", {
	name = "Flow Board",
	description = "Open/done task progress and quick popup for the bound TODO board",
	icon = "kanban",
	styles = { "text", "ring", "bar" } :: { WidgetStyle },
	render = function(_pane: StatusPaneInfo?): WidgetView?
		local bound_path = read_bound_board()
		if bound_path == nil then
			return {
				text = "Bind TODO",
				tone = "muted",
				command = "plugin.flowboard.toggle-popup",
				card = {
					{
						id = "unbound",
						label = "Flow Board",
						text = "No TODO bound",
						tone = "muted",
						actions = {
							{ id = "bind", label = "Bind…" },
						},
					},
				},
			}
		end

		local summary = read_summary()
		local matching = summary ~= nil and normalize_path(summary.path) == normalize_path(bound_path)
		local open = if matching and summary then (summary.open or 0) else 0
		local done = if matching and summary then (summary.done or 0) else 0
		local total = open + done
		local overdue = if matching and summary then (summary.overdue or 0) else 0
		local due_today = if matching and summary then (summary.due_today or 0) else 0
		local ratio = if total > 0 then done / total else 0
		local tone: string? = nil
		if overdue > 0 then
			tone = "error"
		elseif due_today > 0 then
			tone = "warning"
		elseif total > 0 and open == 0 then
			tone = "success"
		end

		local board_name = if matching and summary
			then display_board_name(summary)
			else basename(clean_display_path(bound_path))

		local rows: { WidgetCardRow } = {
			{
				id = "board",
				label = clamp_visual(board_name, 14),
				text = tostring(open) .. " open · " .. tostring(done) .. " done",
				meter = ratio,
				tone = if overdue > 0 then "error" else nil,
				actions = {
					{ id = "popup", label = "View" },
					{ id = "add", label = "Add" },
					{ id = "bind", label = "Bind" },
				},
			},
			{
				heading = true,
				text = "Next up",
				label = if overdue > 0
					then (tostring(overdue) .. " overdue")
					elseif due_today > 0 then (tostring(due_today) .. " today")
					else nil,
			},
		}

		local top_cards = if matching and summary and summary.top_cards then summary.top_cards else {}
		if #top_cards == 0 then
			table.insert(rows, {
				id = "empty",
				text = if total > 0 then "All tasks done" else "No open tasks",
				tone = if total > 0 then "ok" else "muted",
			})
		else
			for i = 1, math.min(5, #top_cards) do
				local card = top_cards[i]
				local row_tone: string? = nil
				if card.due_tone == "error" then
					row_tone = "error"
				elseif card.due_tone == "warning" then
					row_tone = "warn"
				end
				local label_raw = card.due or card.lane or ""
				local label_text = clamp_visual(label_raw, 10)
				local card_text = clamp_visual(if card.text and card.text ~= "" then card.text else "(empty)", 20)
				table.insert(rows, {
					id = "card:" .. tostring(i),
					label = if label_text ~= "" then label_text else nil,
					text = card_text,
					tone = row_tone,
					actions = {
						{ id = "done", label = "Done" },
					},
				})
			end
		end

		local lane_parts: { string } = {}
		local summary_lanes: { SummaryLane } = if matching and summary and summary.lanes then summary.lanes else {}
		for _, lane in ipairs(summary_lanes) do
			table.insert(lane_parts, lane.title .. " " .. tostring(lane.count))
		end
		local lanes_text = if #lane_parts > 0 then table.concat(lane_parts, " · ") else "No lanes"
		table.insert(rows, {
			id = "lanes",
			text = clamp_visual(lanes_text, 24),
			tone = "muted",
			actions = {
				{ id = "open", label = "Full" },
			},
		})

		return {
			text = tostring(open) .. "/" .. tostring(total),
			value = ratio,
			tone = tone,
			command = "plugin.flowboard.toggle-popup",
			card = rows,
		}
	end,
})

tern.on("widget_action", function(ev: WidgetActionEvent, cx: WindowCx): boolean?
	if ev.widget ~= "progress" then
		return false
	end
	if ev.act == "bind" then
		bind_board_flow(cx, nil)
		return true
	end
	if ev.act == "popup" then
		open_popup(cx)
		return true
	end
	if ev.act == "add" then
		quick_add_flow(cx, read_bound_board())
		return true
	end
	if ev.act == "open" then
		open_board(cx, "beside")
		return true
	end

	local bound_path = read_bound_board()
	local summary = read_summary()
	if bound_path == nil or summary == nil then
		return true
	end

	local idx_s = ev.row:match("^card:(%d+)$")
	if idx_s and ev.act == "done" then
		local idx = tonumber(idx_s)
		local card = idx and summary.top_cards and summary.top_cards[idx]
		if card == nil then
			return true
		end
		local existing = find_flowboard_pane_for_path(cx, bound_path)
		if existing ~= nil then
			board_panes[existing] = true
			schedule_sync()
			cx.session:event(existing, { ev = "action", act = "complete_card", value = tostring(card.id) })
			return true
		end
		local needle = card.raw_text or card.text
		cx.board:read(bound_path, { rows = 500 }):next(function(snap, err, cx2)
			if cx2 == nil then
				return
			end
			if err or snap == nil then
				cx2:toast("error", "Flow Board", tostring(err or "Failed to read board"))
				return
			end
			local target_id: BoardId? = nil
			for _, lane in ipairs(snap.lanes or {}) do
				for _, c in ipairs(lane.cards or {}) do
					if not c.done and (c.text == needle or c.text == card.text) then
						target_id = c.id
						break
					end
				end
				if target_id then
					break
				end
			end
			if target_id == nil then
				cx2:toast("info", "Flow Board", "Card no longer found on disk.")
				return
			end
			cx2.board:check(target_id, true):next(function(_ok, check_err, cx3)
				if cx3 == nil then
					return
				end
				if check_err then
					cx3:toast("error", "Flow Board", tostring(check_err))
					return
				end
				cx3:toast("success", "Completed", card.text)
				notify_board_panes(cx3, "reload_external", nil)
				refresh_summary_from_board(cx3, bound_path, nil)
			end)
		end)
		return true
	end
	return true
end)

tern.carly.context(function(_cx: WindowCx): string?
	local summary = read_summary()
	if summary == nil then
		return nil
	end
	local open = summary.open or 0
	local done = summary.done or 0
	local overdue = summary.overdue or 0
	local head = "Flow Board ("
		.. display_board_name(summary)
		.. "): "
		.. tostring(open)
		.. " open, "
		.. tostring(done)
		.. " done"
		.. (if overdue > 0 then " (" .. tostring(overdue) .. " overdue)" else "")
	local cards: { SummaryCard } = summary.top_cards or {}
	if #cards == 0 then
		return truncate(head, 400)
	end
	local parts: { string } = {}
	for i, card in ipairs(cards) do
		if i > 4 then
			break
		end
		local label = "[" .. (card.lane or "") .. "] " .. (card.text or "")
		if card.due then
			label ..= " (due " .. card.due .. ")"
		end
		table.insert(parts, label)
	end
	return truncate(head .. ". Top: " .. table.concat(parts, "; "), 400)
end)

tern.carly.export("summary", {
	sig = "() -> {path: string?, name: string?, open: number, done: number, overdue: number, top_cards: {any}}",
	doc = "Return the latest Flow Board summary (counts and top open cards) from plugin KV.",
}, function(_cx: WindowCx, _call: ExportCall)
	local summary = read_summary()
	if summary == nil then
		return {
			open = 0,
			done = 0,
			overdue = 0,
			top_cards = tern.json.array(),
		}
	end
	return {
		path = summary.path,
		name = display_board_name(summary),
		open = summary.open or 0,
		done = summary.done or 0,
		overdue = summary.overdue or 0,
		top_cards = tern.json.array(summary.top_cards or {}),
	}
end)

tern.carly.export("list_boards", {
	sig = "() -> {{path: string, pane: number?, open: boolean}}",
	doc = "List open boards and Markdown task board files in local workspace folders.",
}, function(cx: WindowCx, call: ExportCall)
	cx.board:boards():next(function(boards, err, _fresh_cx)
		if call.cancelled then
			return
		end
		if err then
			call:fail(tostring(err))
			return
		end
		call:reply(tern.json.array(boards or {}))
	end)
	return call:wait(10000)
end)

tern.carly.export("quick_add", {
	sig = "(text: string, lane: string?, path: string?) -> {ok: boolean, path: string, lane: string, id: string?}",
	doc = "Add a card to the bound Markdown task board (or an explicit path) and refresh open Flow Board views.",
}, function(text: any, lane: any, path: any, cx: WindowCx, call: ExportCall)
	if type(text) ~= "string" or trim(text) == "" then
		error("text must be a non-empty string")
	end
	local card_text = trim(text)
	local requested_lane = if type(lane) == "string" and trim(lane) ~= "" then trim(lane) else nil
	local requested_path = if type(path) == "string" and trim(path) ~= "" then trim(path) else read_bound_board()

	if requested_path == nil then
		call:fail("No bound board; bind a TODO file or pass an explicit path")
		return call:wait(15000)
	end
	local target_path = requested_path

	local function do_add(target_lane: string, cx_add: WindowCx)
		cx_add.board:add(target_path, { lane = target_lane, text = card_text }):next(function(card_id, add_err, cx_done)
			if call.cancelled then
				return
			end
			if add_err then
				call:fail(tostring(add_err))
				return
			end
			local function reply_ok()
				if not call.cancelled then
					call:reply({
						ok = true,
						path = target_path,
						lane = target_lane,
						id = card_id,
					})
				end
			end
			if cx_done then
				notify_board_panes(cx_done, "reload_external", nil)
				refresh_summary_from_board(cx_done, target_path, function()
					reply_ok()
				end)
				return
			end
			reply_ok()
		end)
	end

	if requested_lane then
		do_add(requested_lane, cx)
		return call:wait(15000)
	end

	cx.board:read(target_path):next(function(snap, read_err, cx_read)
		if call.cancelled then
			return
		end
		if read_err or snap == nil or not snap.lanes or #snap.lanes == 0 then
			call:fail(tostring(read_err or "Board has no lanes"))
			return
		end
		local default_lane: string? = nil
		for _, candidate in ipairs(snap.lanes) do
			if not candidate.complete and candidate.title and candidate.title ~= "" then
				default_lane = candidate.title
				break
			end
		end
		local chosen_lane: string = default_lane or snap.lanes[1].title or "Todo"
		if cx_read then
			do_add(chosen_lane, cx_read)
		else
			call:fail("Window context unavailable")
		end
	end)
	return call:wait(15000)
end)
