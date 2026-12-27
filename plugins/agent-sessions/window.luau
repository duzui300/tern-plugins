local DIR = tern.plugin.dir
local DATA_DIR = tern.plugin.data
local BLOCK_KIND = "agent-sessions.manager"
local LINK_PREFIX = "tern-agent-sessions://"
local SAFE_ID = "^[%w_][%w%-_%.]*$"
local RECENT_CACHE_MAX = 80
local POPUP_ID = "agent-sessions-popup"
local IS_WINDOWS = tern.runtime.os == "windows"
local PATH_SEP = if IS_WINDOWS then "\\" else "/"
local WIDGET_VIEW_CACHE_MAX = 32
local WIDGET_SAVED_PREBUILT_MAX = 5
local WIDGET_FALLBACK_PREBUILT_MAX = 5

local AGENT_LABEL = {
	claude = "Claude",
	antigravity = "Agy",
	omp = "omp",
	pi = "Pi",
	carly = "Carly",
}

type PrebuiltSessionRow = {
	key: string,
	cwd_key: string,
	row: WidgetCardRow,
}

type WidgetIndex = {
	live_count: number,
	live_rows: { WidgetCardRow },
	live_keys: { [string]: boolean },
	useful_entries: { PrebuiltSessionRow },
	useful_count: number,
	saved_entries: { PrebuiltSessionRow },
	fallback_entries: { PrebuiltSessionRow },
	footer_row: WidgetCardRow,
	views_by_cwd: { [string]: WidgetView },
	views_count: number,
}

local cached_recent: { any } = {}
local cached_aliases_tags: { [string]: any } = {}
local cached_live: { [string]: any } = {}
local cached_hidden: { [string]: boolean } = {}
local cached_live_sig: string? = nil
local last_focused_cwd = ""
local last_focused_was_manager = false
local unloaded = false
local window_started = false
local sync_timer: TimerHandle? = nil
local sync_first_at: number? = nil
local followup_live_timer: TimerHandle? = nil
local reload_timer: TimerHandle? = nil
local popup_open = false
local widget_row_key_fallbacks: { [string]: string } = {}
local rebuild_widget_index: () -> ()
local live_snapshot_signature: (snap: { [string]: any }) -> string

local function trim(s: string?): string
	return (s or ""):match("^%s*(.-)%s*$") or ""
end

local function normalize_path(p: string?): string
	if type(p) ~= "string" or p == "" then return "" end
	local s = trim(p)
	if s == "" then return "" end
	local drive, rest = s:match("^([a-zA-Z]):([\\/].*)$")
	if drive and rest then
		rest = rest:gsub("/", "\\")
		while #rest > 1 and rest:sub(-1) == "\\" do
			rest = rest:sub(1, -2)
		end
		return drive:upper() .. ":" .. rest
	end
	if IS_WINDOWS then
		s = s:gsub("/", "\\")
		while #s > 1 and s:sub(-1) == "\\" and s:sub(-2) ~= ":\\" do
			s = s:sub(1, -2)
		end
	else
		while #s > 1 and s:sub(-1) == "/" do
			s = s:sub(1, -2)
		end
	end
	return s
end

local function path_key(p: string?): string
	local norm = normalize_path(p)
	if IS_WINDOWS then
		return norm:lower()
	end
	return norm
end

local function single_line(s: any): string
	if type(s) ~= "string" then return "" end
	local flat = s:gsub("[\r\n]+", " ")
	return trim(flat)
end

local function visual_width(text: string): number
	local s = single_line(text)
	if s == "" then return 0 end
	local ok, w = pcall(function()
		local cols = 0
		for _, cp in utf8.codes(s) do
			cols += if cp >= 0x1100 then 2 else 1
		end
		return cols
	end)
	if ok and type(w) == "number" then
		return w
	end
	return #s
end

local function clamp_visual(text: string, max_cols: number): string
	local s = single_line(text)
	if max_cols <= 0 or s == "" then return "" end
	local ok, result = pcall(function()
		local cols = 0
		local cut_at: number? = nil
		local limit_with_ellipsis = max_cols - 1
		for pos, cp in utf8.codes(s) do
			local w = if cp >= 0x1100 then 2 else 1
			if cut_at == nil and (cols + w) > limit_with_ellipsis then
				cut_at = pos
			end
			cols += w
			if cols > max_cols then
				if cut_at and cut_at > 1 then
					local head = (s:sub(1, cut_at - 1):gsub("%s+$", ""))
					return head .. "…"
				end
				return "…"
			end
		end
		return s
	end)
	if ok and type(result) == "string" then
		return result
	end
	return s:sub(1, max_cols)
end

local function cut_chars(t: string?, maxc: number): string
	local s = t or ""
	local ok, n = pcall(utf8.len, s)
	if not ok or not n or n <= maxc then return s end
	local off = utf8.offset(s, maxc + 1)
	if not off then return s end
	return s:sub(1, off - 1) .. "…"
end

local function safe_id(id: any): string?
	if type(id) == "string" and id ~= "" and id ~= "." and id ~= ".." and id:match(SAFE_ID) then
		return id
	end
	return nil
end

local function key_of(s: any): string
	return (s.agent or "") .. ":" .. (s.id or "")
end

local function short_cwd(cwd: string?): string
	if not cwd or cwd == "" then return "" end
	return cwd:match("[^\\/]+$") or cwd
end

local function home_dir(): string
	return tern.getenv("USERPROFILE") or tern.getenv("HOME") or ""
end

local HOME_KEY = path_key(home_dir())

local function agent_icon(a: string): string
	if a == "claude" then return "app-claude" end
	if a == "pi" then return "pi-mark" end
	if a == "omp" then return "app-omp" end
	if a == "antigravity" then return "provider-google" end
	if a == "carly" then return "sparkle" end
	return "puzzle"
end

local function format_ago(ms: number?): string
	if not ms or ms <= 0 then return "" end
	local ok, text = pcall(tern.i18n.ago, math.floor(ms / 1000), { form = "compact" })
	if ok and type(text) == "string" then return text end
	return ""
end

local function kv_table(key: string): { [string]: any }
	local ok, v = pcall(tern.kv.get, key)
	if ok and type(v) == "table" then return v end
	return {}
end

local function reload_caches()
	local ok_r, rec = pcall(tern.kv.get, "recent_sessions")
	cached_recent = (ok_r and type(rec) == "table") and rec or {}
	cached_aliases_tags = kv_table("aliases_tags")
	cached_live = kv_table("live_agents")
	cached_hidden = kv_table("hidden")
	cached_live_sig = live_snapshot_signature(cached_live)
	rebuild_widget_index()
end

local function is_hidden(s: any): boolean
	return cached_hidden[key_of(s)] == true
end

local function is_saved_session(s: any): boolean
	local entry = cached_aliases_tags[key_of(s)]
	if type(entry) ~= "table" then
		return false
	end
	if type(entry.alias) == "string" and trim(entry.alias) ~= "" then
		return true
	end
	if type(entry.tags) == "table" and #entry.tags > 0 then
		return true
	end
	return false
end

local function is_noise_session(s: any): boolean
	if is_saved_session(s) then
		return false
	end
	local title = trim(if type(s.title) == "string" then s.title else "")
	if title == "" then
		return true
	end
	local lower = title:lower()
	if lower == "(untitled)" then
		return true
	end
	if lower:sub(1, 5) == "read "
		and (lower:find("worker.md", 1, true) ~= nil or lower:find("skill.md", 1, true) ~= nil)
	then
		return true
	end
	if lower:sub(1, 10) == "[subagent]"
		or lower:sub(1, 9) == "subagent:"
		or lower:sub(1, 10) == "you are a "
		or lower:sub(1, 11) == "you are an "
	then
		return true
	end
	return false
end

local function visible_rows_of(rows: { any }): { any }
	local out: { any } = {}
	for _, s in ipairs(rows) do
		if not is_hidden(s) then
			out[#out + 1] = s
		end
	end
	return out
end

local function useful_rows_of(rows: { any }): { any }
	local out: { any } = {}
	for _, s in ipairs(rows) do
		if not is_hidden(s) and not is_noise_session(s) then
			out[#out + 1] = s
		end
	end
	return out
end

local function is_same_or_nested_folder(session_cwd_key: string, target_cwd_key: string): (boolean, boolean)
	if session_cwd_key == "" or target_cwd_key == "" then
		return false, false
	end
	if session_cwd_key == target_cwd_key then
		return true, true
	end
	if session_cwd_key == HOME_KEY or target_cwd_key == HOME_KEY then
		return false, false
	end
	if math.min(#session_cwd_key, #target_cwd_key) < 6 then
		return false, false
	end
	if session_cwd_key:sub(1, #target_cwd_key) == target_cwd_key
		and session_cwd_key:sub(#target_cwd_key + 1, #target_cwd_key + 1) == PATH_SEP
	then
		return true, false
	end
	if target_cwd_key:sub(1, #session_cwd_key) == session_cwd_key
		and target_cwd_key:sub(#session_cwd_key + 1, #session_cwd_key + 1) == PATH_SEP
	then
		return true, false
	end
	return false, false
end

local function is_network_path(p: string): boolean
	return p:sub(1, 2) == "\\\\" or p:sub(1, 2) == "//"
end

local CACHE_TTL_S = 120
local SCAN_COOLDOWN_S = 10
local SCAN_TIMEOUT_MS = 30000

type ScanWaiter = (rows: { any }?, err: string?, cx: WindowCx?) -> ()

type ScanRequestOpts = {
	force: boolean?,
	delay_ms: number?,
	on_done: ScanWaiter?,
}

type ActiveScan = {
	child: Child,
	timer: TimerHandle?,
}

local active_scan_children: { [number]: ActiveScan } = {}

local scan_coord: {
	running: boolean,
	dirty: boolean,
	last_finished_at: number,
	retry_timer: TimerHandle?,
	waiters: { ScanWaiter },
} = {
	running = false,
	dirty = false,
	last_finished_at = 0,
	retry_timer = nil,
	waiters = {},
}

local function cache_is_fresh(): boolean
	local ok, at = pcall(tern.kv.get, "recent_at")
	return ok and type(at) == "number" and os.time() - at <= CACHE_TTL_S
end

local function compact_recent_row(s: any): any
	return {
		agent = s.agent,
		id = s.id,
		title = s.title or "",
		cwd = s.cwd or "",
		path = s.path or "",
		time = s.time or 0,
	}
end

local function persist_recent(rows: { any }, limit: number?): { any }
	local max_rows = limit or RECENT_CACHE_MAX
	local top = {}
	for i = 1, math.min(#rows, max_rows) do
		top[i] = compact_recent_row(rows[i])
	end
	cached_recent = top
	pcall(tern.kv.set, "recent_sessions", tern.json.array(top))
	pcall(tern.kv.set, "recent_at", os.time())
	rebuild_widget_index()
	return top
end

local function insert_top(top: { any }, limit: number, row: any)
	local t = row.time or 0
	local n = #top
	if n >= limit and t <= (top[n].time or 0) then
		return
	end
	local pos = n + 1
	while pos > 1 and t > (top[pos - 1].time or 0) do
		pos -= 1
	end
	table.insert(top, pos, row)
	if #top > limit then
		table.remove(top)
	end
end

local function remove_by_key(top: { any }, key: string)
	for i = 1, #top do
		if key_of(top[i]) == key then
			table.remove(top, i)
			return
		end
	end
end

local function scan_recent_stream(
	limit: number,
	filter: ((any) -> boolean)?,
	on_done: (any, string?, WindowCx?) -> (),
	is_cancelled: (() -> boolean)?
): Child?
	local top: { any } = {}
	local seen: { [string]: number } = {}
	local err_lines: { string } = {}
	local spawned_pid: number? = nil
	local spawned_child: Child? = nil
	local timeout_timer: TimerHandle? = nil
	local timed_out = false

	local ok, child_or_err = pcall(function()
		return tern.process.spawn({ "node", DIR .. "/scan.js", "--ndjson" }, {
			env = { TERN_PLUGIN_DATA = DATA_DIR },
			split = "lines",
			stdout = function(line)
				if unloaded then return end
				if is_cancelled and is_cancelled() then
					if spawned_child then
						pcall(function() spawned_child:kill("terminate") end)
					end
					return
				end
				if line == "" then return end
				local okj, row = pcall(tern.json.decode, line)
				if not (okj and type(row) == "table" and row.agent and row.id) then
					return
				end
				local k = key_of(row)
				local t = row.time or 0
				local prev_t = seen[k]
				if prev_t ~= nil and t <= prev_t then
					return
				end
				if #top >= limit and t <= (top[limit].time or 0) then
					return
				end
				if filter and not filter(row) then
					return
				end
				if prev_t ~= nil then
					remove_by_key(top, k)
				end
				seen[k] = t
				insert_top(top, limit, row)
			end,
			stderr = function(line)
				if unloaded then return end
				if is_cancelled and is_cancelled() then
					if spawned_child then
						pcall(function() spawned_child:kill("terminate") end)
					end
					return
				end
				local t = trim(line)
				if t ~= "" and #err_lines < 5 then
					err_lines[#err_lines + 1] = t
				end
			end,
			exit = function(res, cx)
				if timeout_timer then
					pcall(function() timeout_timer:cancel() end)
					timeout_timer = nil
				end
				local exited_pid = res.pid or spawned_pid
				if exited_pid then
					active_scan_children[exited_pid] = nil
				end
				if unloaded then return end
				if res.status ~= 0 then
					local message = if timed_out
						then "scan timed out"
						elseif type(res.stderr) == "string" and trim(res.stderr) ~= "" then trim(res.stderr)
						elseif #err_lines > 0 then table.concat(err_lines, "\n")
						else "scan exited " .. tostring(res.status)
					on_done({}, message:sub(1, 200), cx)
				else
					on_done(top, nil, cx)
				end
			end,
		})
	end)
	if ok and child_or_err then
		local pid = child_or_err.pid
		spawned_child = child_or_err
		spawned_pid = pid
		timeout_timer = tern.timer(SCAN_TIMEOUT_MS, function()
			timeout_timer = nil
			if unloaded then return end
			timed_out = true
			pcall(function() child_or_err:kill("terminate") end)
		end)
		active_scan_children[pid] = {
			child = child_or_err,
			timer = timeout_timer,
		}
		return child_or_err
	elseif not ok then
		if not unloaded then
			on_done({}, tostring(child_or_err):sub(1, 200), nil)
		end
	end
	return nil
end

local notify_manager_blocks: (cx: WindowCx, act: string) -> ()
local update_popup_if_open: (cx: WindowCx?) -> ()

local function start_coordinated_scan()
	if unloaded or scan_coord.running then return end
	scan_coord.running = true
	scan_recent_stream(RECENT_CACHE_MAX, nil, function(rows, err, cx)
		scan_coord.running = false
		if unloaded then
			scan_coord.waiters = {}
			scan_coord.dirty = false
			return
		end
		local waiters = scan_coord.waiters
		scan_coord.waiters = {}
		local result_rows: { any }? = nil
		if not err and rows then
			scan_coord.last_finished_at = os.time()
			result_rows = persist_recent(rows)
			tern.chrome.refresh()
			if cx then
				notify_manager_blocks(cx, "recent-sync")
			end
		end
		update_popup_if_open(cx)
		for _, w in ipairs(waiters) do
			pcall(w, result_rows, err, cx)
		end
		if scan_coord.dirty and not scan_coord.retry_timer then
			scan_coord.dirty = false
			scan_coord.retry_timer = tern.timer(2000, function()
				scan_coord.retry_timer = nil
				if unloaded then return end
				start_coordinated_scan()
			end)
		end
	end)
end

local function request_recent_scan(opts: ScanRequestOpts?)
	if unloaded then return end
	local o = opts or {}
	local force = o.force == true
	local delay_ms = o.delay_ms
	local on_done = o.on_done

	if on_done then
		scan_coord.waiters[#scan_coord.waiters + 1] = on_done
	end

	if scan_coord.running then
		if not force then
			scan_coord.dirty = true
		end
		return
	end

	if force then
		if scan_coord.retry_timer then
			pcall(function() scan_coord.retry_timer:cancel() end)
			scan_coord.retry_timer = nil
		end
		scan_coord.dirty = false
		start_coordinated_scan()
		return
	end

	local elapsed = os.time() - scan_coord.last_finished_at
	local rem_ms = elapsed < SCAN_COOLDOWN_S and ((SCAN_COOLDOWN_S - elapsed) * 1000) or 0
	local wait_ms = math.max(rem_ms, delay_ms or 1500)
	scan_coord.dirty = true
	if not scan_coord.retry_timer then
		scan_coord.retry_timer = tern.timer(wait_ms, function()
			scan_coord.retry_timer = nil
			scan_coord.dirty = false
			if unloaded then return end
			start_coordinated_scan()
		end)
	end
end

local function schedule_recent_refresh(delay_ms: number?)
	request_recent_scan({ delay_ms = delay_ms or 1500 })
end

local function display_title_of(s: any): string
	local entry = cached_aliases_tags[key_of(s)]
	if type(entry) == "table" and type(entry.alias) == "string" and trim(entry.alias) ~= "" then
		return trim(entry.alias)
	end
	if type(s.title) == "string" and trim(s.title) ~= "" then
		return trim(s.title)
	end
	return "(untitled)"
end

local function bypass_enabled(): boolean
	local prefs = kv_table("prefs")
	return prefs.bypass_permissions == true
end

type ResumeMode = "acp" | "tui"

type ResumeModeSpec = {
	cmd: string,
	bypass_flag: string?,
}

local RESUME_SPEC: { [string]: { acp: ResumeModeSpec, tui: ResumeModeSpec } } = {
	claude = {
		acp = { cmd = "tern acp claude --resume ", bypass_flag = " --mode bypassPermissions" },
		tui = { cmd = "tern plain claude --resume ", bypass_flag = " --dangerously-skip-permissions" },
	},
	antigravity = {
		acp = { cmd = "tern acp agy --resume ", bypass_flag = " --mode auto" },
		tui = { cmd = "tern plain agy --conversation ", bypass_flag = " --dangerously-skip-permissions" },
	},
	omp = {
		acp = { cmd = "omp --resume ", bypass_flag = " --approval-mode=yolo" },
		tui = { cmd = "tern plain omp --resume ", bypass_flag = " --approval-mode=yolo" },
	},
	pi = {
		acp = { cmd = "pi --session " },
		tui = { cmd = "pi --session " },
	},
}

local function normalize_resume_mode(mode: any): ResumeMode
	return if mode == "tui" then "tui" else "acp"
end

local function resume_cmd(agent: string, id: string, bypass: boolean, mode: string?): string?
	local sid = safe_id(id)
	if not sid then return nil end
	local spec = RESUME_SPEC[agent]
	if not spec then return nil end
	local entry = spec[normalize_resume_mode(mode)]
	if bypass and entry.bypass_flag then
		return entry.cmd .. sid .. entry.bypass_flag
	end
	return entry.cmd .. sid
end

local function shell_kind(shell: string?): "cmd" | "pwsh" | "posix"
	local base = ((shell or ""):match("[^\\/]+$") or shell or ""):lower()
	if base == "cmd" or base == "cmd.exe" then
		return "cmd"
	elseif base:find("pwsh", 1, true) or base:find("powershell", 1, true) then
		return "pwsh"
	elseif base:find("bash", 1, true) or base:find("zsh", 1, true) or base:find("fish", 1, true) or base == "sh" then
		return "posix"
	end
	return if tern.runtime.os == "windows" then "pwsh" else "posix"
end

local function shell_quote_dir(shell: string?, cwd: string): string
	local clean_cwd = cwd:gsub("[\r\n]+", "")
	local kind = shell_kind(shell)
	if kind == "cmd" then
		local escaped = clean_cwd:gsub('"', ""):gsub("%%", "%%%%")
		return 'cd /d "' .. escaped .. '"'
	elseif kind == "pwsh" then
		return "Set-Location -LiteralPath '" .. clean_cwd:gsub("'", "''") .. "'"
	end
	return "cd '" .. clean_cwd:gsub("'", "'\\''") .. "'"
end

local function program_to_agent(program: string?, command: string?): string?
	local p = ((program or "") .. " " .. (command or "")):lower()
	if p:find("claude", 1, true) then return "claude" end
	if p:find("antigravity", 1, true) or p:match("%f[%w]agy%f[%W]") then return "antigravity" end
	if p:match("%f[%w]omp%f[%W]") then return "omp" end
	if p:match("%f[%w]pi%f[%W]") then return "pi" end
	return nil
end

local function contains_id_token(hay: string, sid: string): boolean
	if #sid < 6 then return false end
	local start = 1
	while true do
		local i, j = hay:find(sid, start, true)
		if not i or not j then return false end
		local before_ok = (i == 1) or (hay:sub(i - 1, i - 1):match("[%w_%-]") == nil)
		local after_ok = (j == #hay) or (hay:sub(j + 1, j + 1):match("[%w_%-]") == nil)
		if before_ok and after_ok then
			return true
		end
		start = i + 1
	end
end

local function match_live_panes_by_id(rows: { any }, live_list: { any }): ({ [string]: number }, { [number]: boolean })
	local map: { [string]: number } = {}
	local claimed_pane: { [number]: boolean } = {}
	for _, s in ipairs(rows) do
		local sid = s.id or ""
		if #sid >= 6 then
			for _, live in ipairs(live_list) do
				local hay = (live.command or "") .. " " .. (live.title or "")
				if contains_id_token(hay, sid) then
					map[key_of(s)] = live.pane
					claimed_pane[live.pane] = true
					break
				end
			end
		end
	end
	return map, claimed_pane
end

local function match_newest_session_per_agent_cwd(rows: { any }, live_list: { any }, map: { [string]: number }, claimed_pane: { [number]: boolean })
	local claimed_bucket: { [string]: boolean } = {}
	for _, s in ipairs(rows) do
		local k = key_of(s)
		local scwd = path_key(s.cwd)
		if not map[k] and scwd ~= "" then
			local bucket = (s.agent or "") .. "|" .. scwd
			if not claimed_bucket[bucket] then
				for _, live in ipairs(live_list) do
					if not claimed_pane[live.pane] then
						local la = program_to_agent(live.program, live.command)
						local lcwd = path_key(live.cwd)
						if la == s.agent and lcwd ~= "" and lcwd == scwd then
							map[k] = live.pane
							claimed_pane[live.pane] = true
							claimed_bucket[bucket] = true
							break
						end
					end
				end
			end
		end
	end
end

local function compute_live_map(rows: { any }): { [string]: number }
	local live_list = {}
	for _, info in pairs(cached_live) do
		if type(info) == "table" and type(info.pane) == "number" then
			live_list[#live_list + 1] = info
		end
	end
	if #live_list == 0 then return {} end

	local map, claimed_pane = match_live_panes_by_id(rows, live_list)
	match_newest_session_per_agent_cwd(rows, live_list, map, claimed_pane)
	return map
end

local sync_live_agents_now: (cx: WindowCx) -> ()

local function focus_pane(cx: WindowCx, pane: number): boolean
	local info = cx.session:pane(pane)
	if not info then
		sync_live_agents_now(cx)
		cx:toast("info", "That agent pane is no longer open")
		return false
	end
	if info.parked then
		cx.layout:unpark(pane)
	end
	cx.layout:focus(pane)
	return true
end

notify_manager_blocks = function(cx: WindowCx, act: string)
	for _, p in ipairs(cx.session:panes()) do
		if p.block == BLOCK_KIND then
			pcall(function()
				cx.session:event(p.pane, { ev = "action", id = "main", act = act })
			end)
		end
	end
end

local function open_manager(cx: WindowCx)
	for _, p in ipairs(cx.session:panes()) do
		if p.block == BLOCK_KIND then
			if p.parked then
				cx.layout:unpark(p.pane)
			end
			cx.layout:focus(p.pane)
			pcall(function()
				cx.session:event(p.pane, { ev = "action", id = "main", act = "kv-sync" })
				cx.session:event(p.pane, { ev = "action", id = "main", act = cache_is_fresh() and "recent-sync" or "rescan" })
			end)
			return
		end
	end
	local focused_id = cx.session:focused()
	local cwd = ""
	if focused_id then
		local info = cx.session:pane(focused_id)
		if info and info.cwd and info.cwd ~= "" then
			cwd = normalize_path(info.cwd)
		end
	end
	if cwd == "" and last_focused_cwd ~= "" then
		cwd = last_focused_cwd
	end
	if cwd ~= "" then
		pcall(tern.kv.set, "focused_cwd", cwd)
	end
	local args = cwd ~= "" and { cwd } or {}
	local pane = cx:new_block(BLOCK_KIND, args)
	if not pane then
		cx:toast("error", "Could not open Agent Sessions block")
	end
end

local function resume_session(cx: WindowCx, s: any, bypass_override: boolean?, mode_override: string?)
	local bypass = if bypass_override ~= nil then bypass_override else bypass_enabled()
	local cmd = resume_cmd(s.agent or "", s.id or "", bypass, mode_override)
	if not cmd then
		if s.path and s.path ~= "" then
			cx:copy(s.path)
			cx:toast("info", "Session cannot be resumed directly; copied transcript path", s.path)
		else
			cx:toast("error", "No resume command for " .. tostring(s.agent))
		end
		return
	end

	local raw_cwd = normalize_path(s.cwd)
	local effective_cwd = raw_cwd
	if effective_cwd == "" then
		effective_cwd = home_dir()
	elseif not is_network_path(effective_cwd) then
		local exists = false
		pcall(function() exists = tern.fs.exists(effective_cwd) end)
		if not exists then
			local fallback = home_dir()
			cx:toast("info", "Original folder not found; opening in home", effective_cwd)
			effective_cwd = fallback
		end
	end

	local title = trim(s.title) ~= "" and trim(s.title) or display_title_of(s)
	local tab_name = cut_chars(title:gsub("%s+", " "), 28)
	if tab_name == "" or tab_name == "(untitled)" then
		tab_name = (AGENT_LABEL[s.agent] or s.agent or "Agent") .. " session"
	end

	local spec: TabSpec = {
		name = tab_name,
		launch = { command = cmd },
	}
	if effective_cwd ~= "" then
		spec.cwd = effective_cwd
	end
	local tab, err = cx.layout:tab(spec)
	if not tab then
		cx:toast("error", "Could not open resume tab", tostring(err):sub(1, 200))
	end
end

local function handoff_to_carly(cx: WindowCx, s: any)
	local title = single_line(s.title)
	if title == "" then title = single_line(display_title_of(s)) end
	local agent_str = single_line(s.agent)
	local id_str = single_line(s.id)
	local cwd_str = single_line(s.cwd)
	local path_str = single_line(s.path)
	local lines = {
		"Continue from this previous " .. (AGENT_LABEL[agent_str] or (agent_str ~= "" and agent_str or "agent")) .. " session:",
		"- Title: " .. title,
		"- Agent: " .. agent_str .. " (id: " .. id_str .. ")",
	}
	if cwd_str ~= "" then
		lines[#lines + 1] = "- Folder: " .. cwd_str
	end
	if path_str ~= "" then
		lines[#lines + 1] = "- Transcript: " .. path_str
	end
	lines[#lines + 1] = 'Read its transcript via `plugins["agent-sessions"].transcript(agent, path)` if helpful, then summarize where it left off and ask how I want to proceed.'
	cx:ask_carly(table.concat(lines, "\n"))
end

live_snapshot_signature = function(snap: { [string]: any }): string
	local keys: { string } = {}
	for k in pairs(snap) do
		keys[#keys + 1] = k
	end
	table.sort(keys)
	local parts: { string } = {}
	for i, k in ipairs(keys) do
		local e = snap[k]
		if type(e) == "table" then
			parts[i] = tostring(e.pane or k)
				.. "|" .. tostring(e.program or "")
				.. "|" .. tostring(e.state or "")
				.. "|" .. tostring(e.cwd or "")
				.. "|" .. tostring(e.command or "")
				.. "|" .. tostring(e.title or "")
				.. "|" .. tostring(e.win or "")
		end
	end
	return table.concat(parts, "\n")
end

sync_live_agents_now = function(cx: WindowCx)
	local ok_wk, wk = pcall(function() return cx:window_key() end)
	local scope_id = (ok_wk and type(wk) == "string") and wk or ""

	local panes = cx.session:panes()
	local pane_by_id: { [number]: PaneInfo } = {}
	for _, p in ipairs(panes) do
		pane_by_id[p.pane] = p
	end

	local cur_host_id: number? = nil
	local host_panes: { [number]: boolean }? = nil
	local ok_h, cur_host = pcall(function() return cx.hosts:current() end)
	if ok_h and type(cur_host) == "table" and type(cur_host.id) == "number" and type(cur_host.panes) == "table" then
		local hp: { [number]: boolean } = {}
		for _, pid in ipairs(cur_host.panes) do
			hp[pid] = true
		end
		local complete = true
		for _, p in ipairs(panes) do
			if not hp[p.pane] then
				complete = false
				break
			end
		end
		cur_host_id = cur_host.id
		if complete then
			host_panes = hp
		end
	end

	local local_snapshot: { [string]: any } = {}
	local bg_agents: { [string]: any } = {}
	local exited_panes: { [string]: boolean } = {}

	local ok_a, agents = pcall(function() return cx.agents:list() end)
	if ok_a and type(agents) == "table" then
		for _, a in ipairs(agents) do
			local key = tostring(a.pane)
			if a.state == "exited" then
				exited_panes[key] = true
			else
				local pinfo = pane_by_id[a.pane]
				local raw_cwd = (type(a.cwd) == "string" and a.cwd ~= "") and a.cwd or (pinfo and pinfo.cwd or "")
				local entry = {
					pane = a.pane,
					cwd = normalize_path(raw_cwd),
					program = (pinfo and pinfo.program) or "",
					command = type(a.command) == "string" and a.command or "",
					title = (pinfo and pinfo.title) or "",
					state = a.state or "idle",
					win = pinfo and scope_id or "__agent__",
					host = cur_host_id,
				}
				if pinfo then
					local_snapshot[key] = entry
				else
					bg_agents[key] = entry
				end
			end
		end
	end

	for _, p in ipairs(panes) do
		local key = tostring(p.pane)
		local is_exec_pane = p.kind == "terminal" or p.kind == "agent"
		if not local_snapshot[key] and not exited_panes[key] and is_exec_pane and not p.exited then
			local running_line = type(p.running) == "table" and type(p.running.line) == "string" and p.running.line or ""
			local ag = running_line ~= "" and program_to_agent(p.program, running_line) or nil
			if not ag and p.kind == "agent" then
				ag = program_to_agent(p.program, nil)
			end
			if ag then
				local_snapshot[key] = {
					pane = p.pane,
					cwd = normalize_path(p.cwd),
					program = p.program or ag,
					command = running_line,
					title = p.title or "",
					state = p.busy and "working" or "idle",
					win = scope_id,
					host = cur_host_id,
				}
			end
		end
	end

	local existing = kv_table("live_agents")
	local merged: { [string]: any } = {}
	for k, entry in pairs(existing) do
		if type(entry) == "table"
			and type(entry.win) == "string"
			and entry.win ~= scope_id
			and entry.win ~= "__agent__"
			and not exited_panes[k]
		then
			local dead_on_host = host_panes ~= nil
				and cur_host_id ~= nil
				and entry.host == cur_host_id
				and type(entry.pane) == "number"
				and not host_panes[entry.pane]
			if not dead_on_host then
				merged[k] = entry
			end
		end
	end
	for k, entry in pairs(bg_agents) do
		if merged[k] == nil and local_snapshot[k] == nil then
			merged[k] = entry
		end
	end
	for k, entry in pairs(local_snapshot) do
		merged[k] = entry
	end

	local sig = live_snapshot_signature(merged)
	local existing_sig = live_snapshot_signature(existing)
	local live_pane_added = false
	for k in pairs(merged) do
		if existing[k] == nil then
			live_pane_added = true
			break
		end
	end
	cached_live = merged
	if sig ~= existing_sig then
		pcall(tern.kv.set, "live_agents", merged)
	end
	if sig ~= cached_live_sig then
		cached_live_sig = sig
		rebuild_widget_index()
		tern.chrome.refresh()
		notify_manager_blocks(cx, "live-sync")
		update_popup_if_open(cx)
		if live_pane_added then
			schedule_recent_refresh(2500)
		end
	end
end

local function schedule_live_sync()
	if unloaded then return end
	local now = tern.now()
	if sync_timer and sync_first_at and (now - sync_first_at) >= 1000 then
		return
	end
	if sync_timer then
		pcall(function() sync_timer:cancel() end)
		sync_timer = nil
	end
	if not sync_first_at then
		sync_first_at = now
	end
	sync_timer = tern.timer(250, function(cx)
		sync_timer = nil
		sync_first_at = nil
		if unloaded or not cx then return end
		sync_live_agents_now(cx)
	end)
end

local function schedule_followup_live_sync()
	if unloaded then return end
	if followup_live_timer then
		pcall(function() followup_live_timer:cancel() end)
		followup_live_timer = nil
	end
	followup_live_timer = tern.timer(1500, function(cx)
		followup_live_timer = nil
		if unloaded or not cx then return end
		sync_live_agents_now(cx)
	end)
end

local function open_quick_resume_picker(cx: WindowCx, rows: { any })
	reload_caches()
	local visible_rows = visible_rows_of(rows)
	local live_map = compute_live_map(visible_rows)
	local items: { PickItem } = {}
	local live_items: { PickItem } = {}
	local recent_items: { PickItem } = {}

	for _, s in ipairs(visible_rows) do
		local title = display_title_of(s)
		local folder = short_cwd(s.cwd)
		local ago = format_ago(s.time)
		local live_pane = live_map[key_of(s)]
		local parts = { AGENT_LABEL[s.agent] or s.agent }
		if folder ~= "" then parts[#parts + 1] = folder end
		if ago ~= "" then parts[#parts + 1] = ago end
		if live_pane then parts[#parts + 1] = "live pane #" .. tostring(live_pane) end

		local item: PickItem = {
			label = cut_chars(title, 64),
			detail = table.concat(parts, " · "),
			group = live_pane and "Live" or "Recent",
			icon = agent_icon(s.agent),
			current = live_pane ~= nil,
			session = s,
			live_pane = live_pane,
		}
		if live_pane then
			live_items[#live_items + 1] = item
		else
			recent_items[#recent_items + 1] = item
		end
	end

	for _, it in ipairs(live_items) do items[#items + 1] = it end
	for _, it in ipairs(recent_items) do items[#items + 1] = it end

	if #items == 0 then
		cx:toast("info", "No agent sessions found")
		return
	end

	cx:pick({
		items = items,
		placeholder = "Quick resume agent session…",
		icon = "history",
		action = "resume",
	}):next(function(picked, _err, cx2)
		if not picked or not cx2 then return end
		if picked.live_pane then
			focus_pane(cx2, picked.live_pane)
		elseif picked.session then
			if picked.session.agent == "carly" then
				open_manager(cx2)
			else
				resume_session(cx2, picked.session)
			end
		end
	end)
end

local function quick_resume(cx: WindowCx)
	reload_caches()
	if #cached_recent > 0 and cache_is_fresh() then
		open_quick_resume_picker(cx, cached_recent)
		return
	end
	cx:toast("info", "Scanning agent sessions…")
	request_recent_scan({
		force = true,
		on_done = function(rows, err, cx2)
			if unloaded then return end
			local use_cx = cx2 or cx
			if err or not rows then
				use_cx:toast("error", "Session scan failed", err or "unknown error")
				return
			end
			open_quick_resume_picker(use_cx, rows)
		end,
	})
end

local function decode_link_payload(url: string): (string, any)
	local clean_url = url:gsub("#.*$", "")
	local rest = clean_url:sub(#LINK_PREFIX + 1)
	local action, query = rest:match("^([^?]+)%??(.*)$")
	action = (action or ""):gsub("/+$", "")
	query = query or ""
	local anchored = "&" .. query
	local p_b64 = anchored:match("&p=([^&]+)")
	if p_b64 then
		local okb, raw = pcall(tern.base64.decode, p_b64)
		if okb and raw then
			local okj, data = pcall(tern.json.decode, raw)
			if okj then return action, data end
		end
	end
	local pane_str = anchored:match("&pane=(%d+)")
	if pane_str then
		return action, { pane = tonumber(pane_str) }
	end
	return action, {}
end

tern.route.link(function(link, cx)
	if link.url:sub(1, #LINK_PREFIX) ~= LINK_PREFIX then
		return nil
	end
	local src = cx.session:pane(link.pane)
	if not src or src.block ~= BLOCK_KIND then
		return nil
	end
	local action, data = decode_link_payload(link.url)
	if type(data) ~= "table" then data = {} end

	if action == "resume" then
		resume_session(cx, data, bypass_enabled(), data.mode)
	elseif action == "copy_cmd" then
		local bypass = bypass_enabled()
		local mode = normalize_resume_mode(data.mode)
		local cmd = resume_cmd(data.agent or "", data.id or "", bypass, mode)
		if cmd then
			local cwd = normalize_path(data.cwd):gsub("[\r\n]+", "")
			local full_cmd = cmd
			if cwd ~= "" then
				local shell = ""
				pcall(function() shell = tostring(cx.settings:get("shell") or "") end)
				local cd_cmd = shell_quote_dir(shell, cwd)
				if shell_kind(shell) == "pwsh" then
					full_cmd = cd_cmd .. "; if ($?) { " .. cmd .. " }"
				else
					full_cmd = cd_cmd .. " && " .. cmd
				end
			end
			cx:copy(full_cmd)
			cx:toast("info", mode == "tui" and "Copied TUI resume command" or "Copied resume command", cmd)
		elseif data.path and data.path ~= "" then
			cx:copy(data.path)
			cx:toast("info", "Copied transcript path", data.path)
		end
	elseif action == "focus" then
		if type(data.pane) == "number" then
			focus_pane(cx, data.pane)
		end
	elseif action == "prompt_rename" then
		local sid = safe_id(data.id)
		if type(data.agent) ~= "string" or AGENT_LABEL[data.agent] == nil or not sid then
			return { handled = true }
		end
		local k = data.agent .. ":" .. sid
		local map = kv_table("aliases_tags")
		local cur = type(map[k]) == "table" and map[k] or { alias = "", tags = {} }
		cx:prompt({
			value = cur.alias or "",
			placeholder = "Custom session name (empty to clear)",
			icon = "pen",
			action = "save",
		}):next(function(line, _err, cx2)
			if line == nil or not cx2 then return end
			local latest = kv_table("aliases_tags")
			local entry = type(latest[k]) == "table" and latest[k] or { alias = "", tags = {} }
			local cleaned = trim(line)
			local cur_tags = type(entry.tags) == "table" and entry.tags or {}
			if cleaned == "" and #cur_tags == 0 then
				latest[k] = nil
			else
				latest[k] = { alias = cleaned, tags = tern.json.array(cur_tags) }
			end
			pcall(tern.kv.set, "aliases_tags", latest)
			cached_aliases_tags = latest
			rebuild_widget_index()
			notify_manager_blocks(cx2, "kv-sync")
			update_popup_if_open(cx2)
			tern.chrome.refresh()
		end)
	elseif action == "prompt_tags" then
		local sid = safe_id(data.id)
		if type(data.agent) ~= "string" or AGENT_LABEL[data.agent] == nil or not sid then
			return { handled = true }
		end
		local k = data.agent .. ":" .. sid
		local map = kv_table("aliases_tags")
		local cur = type(map[k]) == "table" and map[k] or { alias = "", tags = {} }
		local cur_tags = type(cur.tags) == "table" and cur.tags or {}
		cx:prompt({
			value = table.concat(cur_tags, ", "),
			placeholder = "tag1, tag2",
			icon = "tag",
			action = "save",
		}):next(function(line, _err, cx2)
			if line == nil or not cx2 then return end
			local parsed, seen = {}, {}
			for part in line:gmatch("[^,]+") do
				local tag = trim(part)
				if tag ~= "" and not seen[tag] then
					seen[tag] = true
					parsed[#parsed + 1] = tag
				end
			end
			local latest = kv_table("aliases_tags")
			local entry = type(latest[k]) == "table" and latest[k] or { alias = "", tags = {} }
			local alias = type(entry.alias) == "string" and trim(entry.alias) or ""
			if alias == "" and #parsed == 0 then
				latest[k] = nil
			else
				latest[k] = { alias = alias, tags = tern.json.array(parsed) }
			end
			pcall(tern.kv.set, "aliases_tags", latest)
			cached_aliases_tags = latest
			rebuild_widget_index()
			notify_manager_blocks(cx2, "kv-sync")
			update_popup_if_open(cx2)
			tern.chrome.refresh()
		end)
	elseif action == "carly" then
		handoff_to_carly(cx, data)
	end

	return { handled = true }
end)

local function sorted_live_entries(): { any }
	local out: { any } = {}
	for _, info in pairs(cached_live) do
		if type(info) == "table" and type(info.pane) == "number" then
			out[#out + 1] = info
		end
	end
	table.sort(out, function(a, b)
		local aw = a.state == "working"
		local bw = b.state == "working"
		if aw ~= bw then
			return aw
		end
		return (a.pane or 0) < (b.pane or 0)
	end)
	return out
end

local function focused_cwd_from_cx(cx: WindowCx?): string
	if cx then
		local fid = cx.session:focused()
		if fid then
			local info = cx.session:pane(fid)
			if info and info.block ~= BLOCK_KIND and type(info.cwd) == "string" and info.cwd ~= "" then
				local norm = normalize_path(info.cwd)
				if norm ~= "" then
					last_focused_cwd = norm
					return norm
				end
			end
		end
	end
	return last_focused_cwd
end

local function find_session_by_key(target_key: string): any
	for _, item in ipairs(cached_recent) do
		if key_of(item) == target_key then
			return item
		end
	end
	return nil
end

local function build_popup_model(cx: WindowCx?): { [string]: any }
	local cur_cwd = focused_cwd_from_cx(cx)
	local cur_cwd_key = path_key(cur_cwd)
	local visible_recent = visible_rows_of(cached_recent)
	local live_map = compute_live_map(visible_recent)
	local live_entries = sorted_live_entries()
	local live_by_pane: { [number]: any } = {}
	for _, info in ipairs(live_entries) do
		live_by_pane[info.pane] = info
	end

	local matched_panes: { [number]: boolean } = {}
	local sessions_out: { any } = {}
	local folder_count = 0
	local saved_count = 0
	local useful_count = 0

	for _, s in ipairs(visible_recent) do
		local k = key_of(s)
		local live_pane = live_map[k]
		local live_info = if live_pane then live_by_pane[live_pane] else nil
		if live_pane then
			matched_panes[live_pane] = true
		end
		local saved = is_saved_session(s)
		local noise = is_noise_session(s)
		local in_folder, exact_folder = is_same_or_nested_folder(path_key(s.cwd), cur_cwd_key)
		if saved then
			saved_count += 1
		end
		if not noise then
			useful_count += 1
			if in_folder then
				folder_count += 1
			end
		end

		local entry = cached_aliases_tags[k]
		local tags: { string } = (type(entry) == "table" and type(entry.tags) == "table") and entry.tags or {}
		local tag_parts: { string } = {}
		for _, t in ipairs(tags) do
			if type(t) == "string" and t ~= "" then
				tag_parts[#tag_parts + 1] = "#" .. t
			end
		end
		local tags_text = table.concat(tag_parts, " ")
		local title = display_title_of(s)
		local ag = s.agent or ""
		local ag_label = AGENT_LABEL[ag] or ag
		local folder = short_cwd(s.cwd)
		local hay = (title .. " " .. ag_label .. " " .. ag .. " " .. folder .. " " .. (s.cwd or "") .. " " .. tags_text):lower()

		sessions_out[#sessions_out + 1] = {
			key = k,
			agent = ag,
			agentLabel = ag_label,
			title = title,
			folder = folder,
			cwd = s.cwd or "",
			ago = format_ago(s.time),
			time = s.time or 0,
			tags = tags,
			tagsText = tags_text,
			isLive = live_pane ~= nil,
			livePane = live_pane,
			liveState = if live_info then (live_info.state or "idle") else nil,
			inFolder = in_folder,
			exactFolder = exact_folder,
			isSaved = saved,
			isNoise = noise,
			supportsTui = (ag == "claude" or ag == "antigravity" or ag == "omp"),
			canResume = (ag ~= "carly"),
			searchHay = hay,
		}
	end

	local live_only: { any } = {}
	for _, info in ipairs(live_entries) do
		if not matched_panes[info.pane] then
			local ag = program_to_agent(info.program, info.command) or info.program or "agent"
			local ag_label = AGENT_LABEL[ag] or ag
			local folder = short_cwd(info.cwd)
			local raw_title = single_line(info.title)
			local title = if raw_title ~= ""
				then raw_title
				elseif folder ~= "" then folder
				else "pane #" .. tostring(info.pane)
			local hay = (title .. " " .. ag_label .. " " .. ag .. " " .. folder .. " " .. (info.cwd or "") .. " live"):lower()
			live_only[#live_only + 1] = {
				pane = info.pane,
				agent = ag,
				agentLabel = ag_label,
				state = info.state or "idle",
				title = title,
				folder = folder,
				cwd = info.cwd or "",
				searchHay = hay,
			}
		end
	end

	return {
		cwd = cur_cwd,
		cwdLabel = short_cwd(cur_cwd),
		liveCount = #live_entries,
		folderCount = folder_count,
		savedCount = saved_count,
		usefulCount = useful_count,
		totalCount = #visible_recent,
		scanning = scan_coord.running,
		liveOnly = live_only,
		sessions = sessions_out,
	}
end

local function close_popup()
	if not popup_open then return end
	popup_open = false
	pcall(tern.ui.unmount, POPUP_ID)
end

update_popup_if_open = function(cx: WindowCx?)
	if not popup_open or unloaded then return end
	local ok = pcall(tern.ui.update, POPUP_ID, build_popup_model(cx))
	if not ok then
		popup_open = false
	end
end

local function handle_popup_event(ev: { key: string, ev: string, value: string, [string]: any }, cx: WindowCx)
	if ev.ev == "dismiss" then
		close_popup()
		return
	end
	if ev.ev ~= "action" then return end
	local val = ev.value or ""
	if val == "close" then
		close_popup()
	elseif val == "open-full" then
		close_popup()
		open_manager(cx)
	elseif val == "rescan" then
		request_recent_scan({ force = true })
		update_popup_if_open(cx)
	else
		local focus_str = val:match("^focus:(%d+)$")
		if focus_str then
			local pane_id = tonumber(focus_str)
			close_popup()
			if pane_id then
				focus_pane(cx, pane_id)
			end
			return
		end
		local tui_key = val:match("^resume%-tui:(.+)$")
		if tui_key then
			close_popup()
			reload_caches()
			local s = find_session_by_key(tui_key)
			if s then
				resume_session(cx, s, nil, "tui")
			else
				open_manager(cx)
			end
			return
		end
		local res_key = val:match("^resume:(.+)$")
		if res_key then
			close_popup()
			reload_caches()
			local s = find_session_by_key(res_key)
			if not s then
				open_manager(cx)
			elseif s.agent == "carly" then
				open_manager(cx)
			else
				resume_session(cx, s)
			end
		end
	end
end

local function open_popup(cx: WindowCx)
	reload_caches()
	sync_live_agents_now(cx)
	if not cache_is_fresh() or #cached_recent == 0 then
		request_recent_scan({ force = true })
	end
	popup_open = true
	local ok, err = pcall(tern.ui.mount, POPUP_ID, {
		ui = "popup",
		slot = "statusbar.popover",
		model = build_popup_model(cx),
		event = function(ev, cx2)
			handle_popup_event(ev, cx2)
		end,
		closed = function(_reason, _err, _cx2)
			popup_open = false
		end,
	})
	if not ok then
		popup_open = false
		cx:toast("error", "Could not open Agent Sessions popup", tostring(err):sub(1, 200))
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
	title = "Agent sessions",
	icon = "history",
	group = "Agents",
	run = function(cx)
		open_manager(cx)
	end,
})

tern.command({
	id = "quick-resume",
	title = "Quick resume agent session",
	icon = "play",
	group = "Agents",
	run = function(cx)
		quick_resume(cx)
	end,
})

tern.command({
	id = "toggle-popup",
	title = "Agent sessions popup",
	icon = "history",
	group = "Agents",
	run = function(cx)
		toggle_popup(cx)
	end,
})

tern.on("window_start", function(cx)
	window_started = true
	if reload_timer then
		pcall(function() reload_timer:cancel() end)
		reload_timer = nil
	end
	local fid = cx.session:focused()
	if fid then
		local finfo = cx.session:pane(fid)
		last_focused_was_manager = finfo ~= nil and finfo.block == BLOCK_KIND
	end
	reload_caches()
	sync_live_agents_now(cx)
	tern.chrome.refresh()
	if not cache_is_fresh() then
		schedule_recent_refresh(500)
	end
end)

-- window_start does not rerun after a plugin reload; refresh once if it never fired.
reload_timer = tern.timer(1200, function(cx)
	reload_timer = nil
	if unloaded or window_started then return end
	reload_caches()
	if not cache_is_fresh() then
		schedule_recent_refresh(500)
	end
	if cx then
		sync_live_agents_now(cx)
	end
	tern.chrome.refresh()
end)

tern.on("unload", function()
	unloaded = true
	close_popup()
	for pid, active in pairs(active_scan_children) do
		if active.timer then
			pcall(function() active.timer:cancel() end)
		end
		pcall(function()
			active.child:kill("terminate")
		end)
		active_scan_children[pid] = nil
	end
	scan_coord.running = false
	scan_coord.dirty = false
	scan_coord.waiters = {}
	if scan_coord.retry_timer then
		pcall(function() scan_coord.retry_timer:cancel() end)
		scan_coord.retry_timer = nil
	end
	if sync_timer then
		pcall(function() sync_timer:cancel() end)
		sync_timer = nil
	end
	sync_first_at = nil
	if followup_live_timer then
		pcall(function() followup_live_timer:cancel() end)
		followup_live_timer = nil
	end
	if reload_timer then
		pcall(function() reload_timer:cancel() end)
		reload_timer = nil
	end
end)

tern.on("agent_state", function(_ev: AgentStateEvent, _cx: WindowCx)
	schedule_live_sync()
end)

tern.on("agent_finished", function(_ev: AgentFinishedEvent, _cx: WindowCx)
	schedule_live_sync()
	schedule_recent_refresh(1500)
end)

tern.on("pane_created", function(_ev: PaneLifecycleEvent, _cx: WindowCx)
	schedule_live_sync()
	schedule_followup_live_sync()
end)

tern.on("pane_closed", function(_ev: PaneLifecycleEvent, cx: WindowCx)
	local fid = cx.session:focused()
	local finfo = if fid then cx.session:pane(fid) else nil
	last_focused_was_manager = finfo ~= nil and finfo.block == BLOCK_KIND
	reload_caches()
	tern.chrome.refresh()
	update_popup_if_open(cx)
	schedule_live_sync()
	schedule_recent_refresh(1800)
end)

tern.on("command_started", function(ev: CommandStartedEvent, _cx: WindowCx)
	if type(ev) == "table" and program_to_agent(nil, ev.line) then
		schedule_live_sync()
	end
end)

tern.on("command_finished", function(ev: CommandFinishedEvent, _cx: WindowCx)
	if type(ev) == "table" and program_to_agent(nil, ev.line) then
		schedule_live_sync()
		schedule_recent_refresh(1500)
	end
end)

tern.on("focus", function(ev, cx)
	local info = cx.session:pane(ev.pane)
	local is_manager = info ~= nil and info.block == BLOCK_KIND
	local left_manager = last_focused_was_manager and not is_manager
	last_focused_was_manager = is_manager

	local cwd_changed = false
	if info and not is_manager and info.cwd and info.cwd ~= "" then
		local norm = normalize_path(info.cwd)
		if norm ~= last_focused_cwd then
			last_focused_cwd = norm
			cwd_changed = true
		end
	end

	if is_manager or left_manager then
		reload_caches()
		tern.chrome.refresh()
		update_popup_if_open(cx)
	elseif cwd_changed then
		update_popup_if_open(cx)
	end
end)

local function make_footer_row(useful_count: number, live_count: number): WidgetCardRow
	local footer_summary = if useful_count > 0
		then tostring(useful_count) .. " named"
		elseif live_count > 0 then tostring(live_count) .. " live"
		else "No sessions"
	return {
		id = "footer",
		text = clamp_visual(footer_summary, 16),
		tone = "muted",
		actions = {
			{ id = "popup", label = "Browse" },
			{ id = "pick", label = "Pick" },
			{ id = "open", label = "Full" },
		},
	}
end

local widget_index: WidgetIndex = {
	live_count = 0,
	live_rows = {},
	live_keys = {},
	useful_entries = {},
	useful_count = 0,
	saved_entries = {},
	fallback_entries = {},
	footer_row = make_footer_row(0, 0),
	views_by_cwd = {},
	views_count = 0,
}

rebuild_widget_index = function()
	local visible_recent = visible_rows_of(cached_recent)
	local useful = useful_rows_of(cached_recent)
	local live_map = compute_live_map(visible_recent)
	local live_entries = sorted_live_entries()

	local pane_to_session: { [number]: any } = {}
	for _, s in ipairs(visible_recent) do
		local p = live_map[key_of(s)]
		if p and not pane_to_session[p] then
			pane_to_session[p] = s
		end
	end

	local live_keys: { [string]: boolean } = {}
	for k in pairs(live_map) do
		live_keys[k] = true
	end

	local live_rows: { WidgetCardRow } = {}
	if #live_entries > 0 then
		live_rows[#live_rows + 1] = {
			heading = true,
			text = "Live",
			label = tostring(#live_entries),
		}
		local live_limit = math.min(#live_entries, 4)
		for i = 1, live_limit do
			local info = live_entries[i]
			local ag = program_to_agent(info.program, info.command) or info.program or "agent"
			local matched_session = pane_to_session[info.pane]
			local base_text: string
			if matched_session and is_saved_session(matched_session) then
				base_text = display_title_of(matched_session)
			elseif short_cwd(info.cwd) ~= "" then
				base_text = short_cwd(info.cwd)
			elseif matched_session and not is_noise_session(matched_session) then
				base_text = display_title_of(matched_session)
			elseif single_line(info.title) ~= "" then
				base_text = single_line(info.title)
			else
				base_text = "pane #" .. tostring(info.pane)
			end
			local text_val: string
			if info.state == "working" and visual_width(base_text) + 6 <= 18 then
				text_val = single_line(base_text) .. " · run"
			else
				text_val = clamp_visual(base_text, 18)
			end
			live_rows[#live_rows + 1] = {
				id = "live:" .. tostring(info.pane),
				label = clamp_visual(AGENT_LABEL[ag] or ag, 6),
				text = text_val,
				tone = if info.state == "working" then "accent" else "muted",
				actions = { { id = "focus", label = "Focus" } },
			}
		end
	end

	local next_fallbacks: { [string]: string } = {}
	local fallback_seq = 0
	local function card_session_id(k: string): string
		local full = "k:" .. k
		if #full <= 64 then
			return full
		end
		fallback_seq += 1
		local short_id = "x:" .. tostring(fallback_seq)
		next_fallbacks[short_id] = k
		return short_id
	end

	local function make_session_row(s: any, k: string): WidgetCardRow
		local is_carly = s.agent == "carly"
		return {
			id = card_session_id(k),
			label = clamp_visual(AGENT_LABEL[s.agent] or s.agent or "Agent", 6),
			text = clamp_visual(display_title_of(s), 18),
			actions = {
				{
					id = if is_carly then "open" else "resume",
					label = if is_carly then "Open" else "Resume",
				},
			},
		}
	end

	local useful_entries: { PrebuiltSessionRow } = {}
	local saved_entries: { PrebuiltSessionRow } = {}
	local fallback_entries: { PrebuiltSessionRow } = {}

	for _, s in ipairs(useful) do
		local k = key_of(s)
		local entry: PrebuiltSessionRow = {
			key = k,
			cwd_key = path_key(s.cwd),
			row = make_session_row(s, k),
		}
		useful_entries[#useful_entries + 1] = entry
		if not live_keys[k] then
			if #saved_entries < WIDGET_SAVED_PREBUILT_MAX and is_saved_session(s) then
				saved_entries[#saved_entries + 1] = entry
			end
			if #fallback_entries < WIDGET_FALLBACK_PREBUILT_MAX then
				fallback_entries[#fallback_entries + 1] = entry
			end
		end
	end

	widget_row_key_fallbacks = next_fallbacks
	widget_index = {
		live_count = #live_entries,
		live_rows = live_rows,
		live_keys = live_keys,
		useful_entries = useful_entries,
		useful_count = #useful_entries,
		saved_entries = saved_entries,
		fallback_entries = fallback_entries,
		footer_row = make_footer_row(#useful_entries, #live_entries),
		views_by_cwd = {},
		views_count = 0,
	}
end

rebuild_widget_index()

tern.chrome.widget("recent", {
	name = "Agent Sessions",
	description = "Active agents, folder sessions, saved items and quick popup",
	icon = "history",
	styles = { "text" },
	render = function(pane: StatusPaneInfo?): WidgetView?
		local cur_cwd = if pane and type(pane.cwd) == "string" and pane.cwd ~= ""
			then normalize_path(pane.cwd)
			else last_focused_cwd
		local cur_cwd_key = if IS_WINDOWS then cur_cwd:lower() else cur_cwd

		local cached_view = widget_index.views_by_cwd[cur_cwd_key]
		if cached_view then
			return cached_view
		end

		local card: { WidgetCardRow } = {}
		for _, r in ipairs(widget_index.live_rows) do
			card[#card + 1] = r
		end

		local shown_keys: { [string]: boolean } = {}
		local content_rows = math.min(widget_index.live_count, 4)

		local folder_count = 0
		if cur_cwd_key ~= "" then
			local exact_rows: { PrebuiltSessionRow } = {}
			local nested_rows: { PrebuiltSessionRow } = {}
			for _, entry in ipairs(widget_index.useful_entries) do
				local matched, exact = is_same_or_nested_folder(entry.cwd_key, cur_cwd_key)
				if matched then
					folder_count += 1
					if not widget_index.live_keys[entry.key] then
						if exact then
							if #exact_rows < 3 then
								exact_rows[#exact_rows + 1] = entry
							end
						elseif #nested_rows < 3 then
							nested_rows[#nested_rows + 1] = entry
						end
					end
				end
			end

			local folder_rows: { PrebuiltSessionRow } = {}
			for _, entry in ipairs(exact_rows) do
				if #folder_rows >= 3 then break end
				folder_rows[#folder_rows + 1] = entry
			end
			for _, entry in ipairs(nested_rows) do
				if #folder_rows >= 3 then break end
				folder_rows[#folder_rows + 1] = entry
			end

			if #folder_rows > 0 then
				card[#card + 1] = {
					heading = true,
					text = "This folder",
					label = clamp_visual(short_cwd(cur_cwd), 14),
				}
				for _, entry in ipairs(folder_rows) do
					shown_keys[entry.key] = true
					card[#card + 1] = entry.row
					content_rows += 1
				end
			end
		end

		local saved_rows: { PrebuiltSessionRow } = {}
		for _, entry in ipairs(widget_index.saved_entries) do
			if not shown_keys[entry.key] then
				saved_rows[#saved_rows + 1] = entry
				if #saved_rows >= 2 then break end
			end
		end
		if #saved_rows > 0 then
			card[#card + 1] = {
				heading = true,
				text = "Saved",
			}
			for _, entry in ipairs(saved_rows) do
				shown_keys[entry.key] = true
				card[#card + 1] = entry.row
				content_rows += 1
			end
		end

		if content_rows < 3 then
			local need = 3 - content_rows
			local fallback_rows: { PrebuiltSessionRow } = {}
			for _, entry in ipairs(widget_index.fallback_entries) do
				if not shown_keys[entry.key] then
					fallback_rows[#fallback_rows + 1] = entry
					if #fallback_rows >= need then break end
				end
			end
			if #fallback_rows > 0 then
				card[#card + 1] = {
					heading = true,
					text = "Recent named",
				}
				for _, entry in ipairs(fallback_rows) do
					shown_keys[entry.key] = true
					card[#card + 1] = entry.row
					content_rows += 1
				end
			end
		end

		card[#card + 1] = widget_index.footer_row

		local active = widget_index.live_count
		local pill_text: string
		if active > 0 then
			pill_text = tostring(active) .. " live"
		elseif folder_count > 0 then
			pill_text = tostring(folder_count) .. " here"
		elseif widget_index.useful_count > 0 then
			pill_text = tostring(widget_index.useful_count) .. " sessions"
		else
			pill_text = "Sessions"
		end

		local view: WidgetView = {
			text = pill_text,
			tone = if active > 0 then "accent" else nil,
			command = "plugin.agent-sessions.toggle-popup",
			card = card,
		}

		if widget_index.views_count >= WIDGET_VIEW_CACHE_MAX then
			widget_index.views_by_cwd = {}
			widget_index.views_count = 0
		end
		widget_index.views_by_cwd[cur_cwd_key] = view
		widget_index.views_count += 1
		return view
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "recent" then return false end
	local row = ev.row or ""
	local fallback_key = widget_row_key_fallbacks[row]
	reload_caches()

	if row == "footer" then
		if ev.act == "popup" then
			open_popup(cx)
		elseif ev.act == "pick" then
			quick_resume(cx)
		else
			open_manager(cx)
		end
		return true
	end

	local live_str = row:match("^live:(%d+)$")
	if live_str then
		local pane_id = tonumber(live_str)
		if pane_id then
			focus_pane(cx, pane_id)
		end
		return true
	end

	local target_key = row:match("^k:(.+)$") or fallback_key
	local s = if target_key then find_session_by_key(target_key) else nil
	if not s then
		open_manager(cx)
		return true
	end
	if ev.act == "focus" then
		local live_pane = compute_live_map(visible_rows_of(cached_recent))[key_of(s)]
		if live_pane then
			focus_pane(cx, live_pane)
		elseif s.agent == "carly" then
			open_manager(cx)
		else
			resume_session(cx, s)
		end
	elseif ev.act == "resume" then
		if s.agent == "carly" then
			open_manager(cx)
		else
			resume_session(cx, s)
		end
	else
		open_manager(cx)
	end
	return true
end)

local function enrich_session(s: any): { [string]: any }
	local entry = cached_aliases_tags[key_of(s)]
	local alias = (type(entry) == "table" and type(entry.alias) == "string" and trim(entry.alias) ~= "") and trim(entry.alias) or nil
	local tags = (type(entry) == "table" and type(entry.tags) == "table") and entry.tags or {}
	return {
		agent = s.agent or "",
		id = s.id or "",
		title = s.title or "",
		alias = alias,
		tags = tern.json.array(tags),
		cwd = s.cwd or "",
		path = s.path or "",
		time = s.time or 0,
	}
end

tern.carly.context(function(_cx)
	reload_caches()
	local visible_count = 0
	for _, s in ipairs(cached_recent) do
		if not is_hidden(s) then visible_count += 1 end
	end
	local active_names = {}
	for _, info in pairs(cached_live) do
		if type(info) == "table" then
			local ag = program_to_agent(info.program, info.command) or info.program or "agent"
			local dir = short_cwd(info.cwd)
			active_names[#active_names + 1] = dir ~= "" and (ag .. "@" .. dir) or ag
		end
	end
	local msg = "Agent Sessions: " .. tostring(visible_count) .. " cached recent sessions"
	if #active_names > 0 then
		msg ..= "; " .. tostring(#active_names) .. " live (" .. table.concat(active_names, ", ") .. ")"
	end
	msg ..= ". Exports: recent(limit?), search(query, agent?), transcript(agent, path)."
	return cut_chars(msg, 397)
end)

tern.carly.export("recent", {
	sig = "(limit: number?) -> { { agent: string, id: string, title: string, alias: string?, tags: { string }, cwd: string, path: string, time: number } }",
	doc = "List recent agent sessions across Claude Code, Antigravity, omp, Pi and Carly, newest first.",
}, function(limit, _cx, call)
	local n = (type(limit) == "number" and limit > 0) and math.min(math.floor(limit), 100) or 20
	reload_caches()
	local vis_cached = visible_rows_of(cached_recent)
	if #cached_recent > 0 and cache_is_fresh() and (n <= #vis_cached or #cached_recent < RECENT_CACHE_MAX) then
		local out = {}
		for i = 1, math.min(n, #vis_cached) do
			out[i] = enrich_session(vis_cached[i])
		end
		return tern.json.array(out)
	end
	if n <= RECENT_CACHE_MAX then
		request_recent_scan({
			force = true,
			on_done = function(rows, err, _cx2)
				if call.cancelled then return end
				if err or not rows then
					call:fail("scan failed: " .. (err or "unknown error"))
					return
				end
				reload_caches()
				local out = {}
				for _, s in ipairs(rows) do
					if not is_hidden(s) then
						out[#out + 1] = enrich_session(s)
						if #out >= n then break end
					end
				end
				call:reply(tern.json.array(out))
			end,
		})
		return call:wait(30000)
	end
	local child: Child? = nil
	child = scan_recent_stream(
		n,
		function(s) return not is_hidden(s) end,
		function(rows, err, _cx2)
			if call.cancelled then return end
			if err or not rows then
				call:fail("scan failed: " .. (err or "unknown error"))
				return
			end
			reload_caches()
			local out = {}
			for i = 1, math.min(n, #rows) do
				out[i] = enrich_session(rows[i])
			end
			call:reply(tern.json.array(out))
		end,
		function() return call.cancelled end
	)
	local wait = call:wait(30000)
	if call.cancelled and child then
		pcall(function() child:kill("terminate") end)
	end
	return wait
end)

tern.carly.export("search", {
	sig = "(query: string, agent: string?) -> { { agent: string, id: string, title: string, alias: string?, tags: { string }, cwd: string, path: string, time: number } }",
	doc = "Search agent sessions by title, alias, folder path or tag, optionally filtered by agent.",
}, function(query, agent, _cx, call)
	local q = trim(type(query) == "string" and query or ""):lower()
	local ag = (type(agent) == "string" and trim(agent) ~= "") and trim(agent):lower() or nil
	local words: { string } = {}
	if q ~= "" then
		for word in q:gmatch("%S+") do
			words[#words + 1] = word
		end
	end
	reload_caches()
	local function matches(s: any): boolean
		if is_hidden(s) then
			return false
		end
		if ag and (s.agent or ""):lower() ~= ag then
			return false
		end
		if #words == 0 then
			return true
		end
		local entry = cached_aliases_tags[key_of(s)]
		local alias = (type(entry) == "table" and type(entry.alias) == "string") and entry.alias or ""
		local tags = (type(entry) == "table" and type(entry.tags) == "table") and entry.tags or {}
		local hay = (alias .. " " .. (s.title or "") .. " " .. (s.cwd or "") .. " " .. (s.agent or "") .. " " .. table.concat(tags, " ")):lower()
		for _, word in ipairs(words) do
			if not hay:find(word, 1, true) then
				return false
			end
		end
		return true
	end
	local child: Child? = nil
	child = scan_recent_stream(
		40,
		matches,
		function(rows, err, _cx2)
			if call.cancelled then return end
			if err or not rows then
				call:fail("scan failed: " .. (err or "unknown error"))
				return
			end
			local out = {}
			for _, s in ipairs(rows) do
				out[#out + 1] = enrich_session(s)
			end
			call:reply(tern.json.array(out))
		end,
		function() return call.cancelled end
	)
	local wait = call:wait(30000)
	if call.cancelled and child then
		pcall(function() child:kill("terminate") end)
	end
	return wait
end)

tern.carly.export("transcript", {
	sig = "(agent: string, path: string) -> string",
	doc = "Read an agent session transcript rendered as Markdown (capped at 160 KB).",
}, function(agent, file_path, _cx, call)
	if type(agent) ~= "string" or trim(agent) == "" then
		error("agent is required")
	end
	if type(file_path) ~= "string" or trim(file_path) == "" then
		error("path is required")
	end
	local ok, err = pcall(function()
		tern.process.run(
			{ "node", DIR .. "/transcript.js", "--agent", trim(agent):lower(), "--path", file_path },
			{ timeout_ms = 25000 },
			function(r)
				if call.cancelled then return end
				if r.status ~= 0 then
					call:fail("transcript failed: " .. (r.stderr or ""):sub(1, 200))
					return
				end
				call:reply(r.stdout or "")
			end
		)
	end)
	if not ok then
		error("transcript failed: " .. tostring(err):sub(1, 200))
	end
	return call:wait(30000)
end)
