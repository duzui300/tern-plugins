type PopupLiveItem = {
	pane: number,
	agent: string,
	agentLabel: string,
	state: string,
	title: string,
	folder: string,
	cwd: string,
	searchHay: string,
}

type PopupSessionItem = {
	key: string,
	agent: string,
	agentLabel: string,
	title: string,
	folder: string,
	cwd: string,
	ago: string,
	time: number,
	tags: { string },
	tagsText: string,
	isLive: boolean,
	livePane: number?,
	liveState: string?,
	inFolder: boolean,
	exactFolder: boolean,
	isSaved: boolean,
	isNoise: boolean,
	supportsTui: boolean,
	canResume: boolean,
	searchHay: string,
}

type PopupModel = {
	cwd: string,
	cwdLabel: string,
	liveCount: number,
	folderCount: number,
	savedCount: number,
	usefulCount: number,
	totalCount: number,
	scanning: boolean,
	liveOnly: { PopupLiveItem },
	sessions: { PopupSessionItem },
}

type TabId = "useful" | "live" | "folder" | "saved" | "all"

type DisplayRow = {
	kind: "section" | "live" | "session",
	sectionTitle: string?,
	live: PopupLiveItem?,
	session: PopupSessionItem?,
}

local MAX_RENDERED_ROWS = 60

local TABS: { { id: TabId, label: string } } = {
	{ id = "useful", label = "Useful" },
	{ id = "live", label = "Live" },
	{ id = "folder", label = "This Folder" },
	{ id = "saved", label = "Saved" },
	{ id = "all", label = "All" },
}

local currentModel: PopupModel = {
	cwd = "",
	cwdLabel = "",
	liveCount = 0,
	folderCount = 0,
	savedCount = 0,
	usefulCount = 0,
	totalCount = 0,
	scanning = false,
	liveOnly = {},
	sessions = {},
}

local activeTab: TabId = "useful"
local queryText = ""
local showUntitled = false
local renderSeq = 0
local renderedKeys: { string } = {}
local clickActions: { [string]: string } = {}

local function trim(s: string?): string
	return (s or ""):match("^%s*(.-)%s*$") or ""
end

local function query_tokens(q: string): { string }
	local tokens: { string } = {}
	local clean = trim(q):lower()
	if clean == "" then
		return tokens
	end
	for tok in clean:gmatch("%S+") do
		tokens[#tokens + 1] = tok
	end
	return tokens
end

local function matches_tokens(hay: string, tokens: { string }): boolean
	if #tokens == 0 then
		return true
	end
	for _, tok in ipairs(tokens) do
		if hay:find(tok, 1, true) == nil then
			return false
		end
	end
	return true
end

local function safe_list<T>(v: any): { T }
	if type(v) == "table" then
		return v
	end
	return {}
end

local function is_row_visible_for_noise(s: PopupSessionItem): boolean
	if showUntitled or s.isLive or s.isSaved then
		return true
	end
	return not s.isNoise
end

local function build_display_rows(model: PopupModel): ({ DisplayRow }, number)
	local tokens = query_tokens(queryText)
	local sessions = safe_list(model.sessions) :: { PopupSessionItem }
	local liveOnly = safe_list(model.liveOnly) :: { PopupLiveItem }
	local rows: { DisplayRow } = {}
	local itemCount = 0

	local function push_section(title: string)
		rows[#rows + 1] = { kind = "section", sectionTitle = title }
	end

	local function push_live(item: PopupLiveItem)
		if itemCount >= MAX_RENDERED_ROWS then
			return
		end
		rows[#rows + 1] = { kind = "live", live = item }
		itemCount += 1
	end

	local function push_session(item: PopupSessionItem)
		if itemCount >= MAX_RENDERED_ROWS then
			return
		end
		rows[#rows + 1] = { kind = "session", session = item }
		itemCount += 1
	end

	local function collect_live(): ({ PopupSessionItem }, { PopupLiveItem })
		local liveSessions: { PopupSessionItem } = {}
		for _, s in ipairs(sessions) do
			if s.isLive and matches_tokens(s.searchHay or "", tokens) then
				liveSessions[#liveSessions + 1] = s
			end
		end
		table.sort(liveSessions, function(a, b)
			local aw = a.liveState == "working"
			local bw = b.liveState == "working"
			if aw ~= bw then
				return aw
			end
			return (a.livePane or 0) < (b.livePane or 0)
		end)
		local unmatchedLive: { PopupLiveItem } = {}
		for _, l in ipairs(liveOnly) do
			if matches_tokens(l.searchHay or "", tokens) then
				unmatchedLive[#unmatchedLive + 1] = l
			end
		end
		return liveSessions, unmatchedLive
	end

	if activeTab == "live" then
		local liveSessions, unmatchedLive = collect_live()
		for _, s in ipairs(liveSessions) do
			push_session(s)
		end
		for _, l in ipairs(unmatchedLive) do
			push_live(l)
		end
		return rows, itemCount
	end

	if activeTab == "folder" then
		local exactRows: { PopupSessionItem } = {}
		local nestedRows: { PopupSessionItem } = {}
		for _, s in ipairs(sessions) do
			if s.inFolder and is_row_visible_for_noise(s) and matches_tokens(s.searchHay or "", tokens) then
				if s.exactFolder then
					exactRows[#exactRows + 1] = s
				else
					nestedRows[#nestedRows + 1] = s
				end
			end
		end
		for _, s in ipairs(exactRows) do
			push_session(s)
		end
		for _, s in ipairs(nestedRows) do
			push_session(s)
		end
		return rows, itemCount
	end

	if activeTab == "saved" then
		for _, s in ipairs(sessions) do
			if s.isSaved and matches_tokens(s.searchHay or "", tokens) then
				push_session(s)
			end
		end
		return rows, itemCount
	end

	if activeTab == "all" then
		for _, s in ipairs(sessions) do
			if is_row_visible_for_noise(s) and matches_tokens(s.searchHay or "", tokens) then
				push_session(s)
			end
		end
		return rows, itemCount
	end

	local seen: { [string]: boolean } = {}
	local liveSessions, unmatchedLive = collect_live()
	local folderExact: { PopupSessionItem } = {}
	local folderNested: { PopupSessionItem } = {}
	local savedRows: { PopupSessionItem } = {}
	local namedRows: { PopupSessionItem } = {}

	for _, s in ipairs(liveSessions) do
		seen[s.key] = true
	end
	for _, s in ipairs(sessions) do
		if not seen[s.key] and s.inFolder and is_row_visible_for_noise(s) and matches_tokens(s.searchHay or "", tokens) then
			seen[s.key] = true
			if s.exactFolder then
				folderExact[#folderExact + 1] = s
			else
				folderNested[#folderNested + 1] = s
			end
		end
	end
	for _, s in ipairs(sessions) do
		if not seen[s.key] and s.isSaved and matches_tokens(s.searchHay or "", tokens) then
			seen[s.key] = true
			savedRows[#savedRows + 1] = s
		end
	end
	for _, s in ipairs(sessions) do
		if not seen[s.key] and is_row_visible_for_noise(s) and matches_tokens(s.searchHay or "", tokens) then
			seen[s.key] = true
			namedRows[#namedRows + 1] = s
		end
	end

	local liveTotal = #liveSessions + #unmatchedLive
	local folderTotal = #folderExact + #folderNested
	local groupCount = (if liveTotal > 0 then 1 else 0)
		+ (if folderTotal > 0 then 1 else 0)
		+ (if #savedRows > 0 then 1 else 0)
		+ (if #namedRows > 0 then 1 else 0)

	if liveTotal > 0 then
		if groupCount > 1 then
			push_section("Live")
		end
		for _, s in ipairs(liveSessions) do
			push_session(s)
		end
		for _, l in ipairs(unmatchedLive) do
			push_live(l)
		end
	end

	if folderTotal > 0 and itemCount < MAX_RENDERED_ROWS then
		if groupCount > 1 then
			local heading = if model.cwdLabel ~= "" then "This Folder · " .. model.cwdLabel else "This Folder"
			push_section(heading)
		end
		for _, s in ipairs(folderExact) do
			push_session(s)
		end
		for _, s in ipairs(folderNested) do
			push_session(s)
		end
	end

	if #savedRows > 0 and itemCount < MAX_RENDERED_ROWS then
		if groupCount > 1 then
			push_section("Saved")
		end
		for _, s in ipairs(savedRows) do
			push_session(s)
		end
	end

	if #namedRows > 0 and itemCount < MAX_RENDERED_ROWS then
		if groupCount > 1 then
			push_section(if showUntitled then "Recent" else "Recent Named")
		end
		for _, s in ipairs(namedRows) do
			push_session(s)
		end
	end

	return rows, itemCount
end

local function update_header_and_tabs(ui: PaneUI)
	local m = currentModel

	if m.liveCount > 0 then
		ui.classes("badge-live", "as-pop-badge as-pop-badge-live")
		ui.text("badge-live", tostring(m.liveCount) .. " live")
	else
		ui.classes("badge-live", "as-pop-badge as-pop-badge-live is-hidden")
		ui.text("badge-live", "")
	end

	if m.cwdLabel ~= "" then
		ui.classes("badge-cwd", "as-pop-badge as-pop-badge-cwd")
		ui.text("badge-cwd", m.cwdLabel)
		ui.attr("badge-cwd", "title", m.cwd)
	else
		ui.classes("badge-cwd", "as-pop-badge as-pop-badge-cwd is-hidden")
		ui.text("badge-cwd", "")
		ui.unset("badge-cwd", "title")
	end

	ui.text("btn-rescan", if m.scanning then "Scanning…" else "Rescan")
	if m.scanning then
		ui.attr("btn-rescan", "disabled", "true")
	else
		ui.unset("btn-rescan", "disabled")
	end

	ui.classes("btn-untitled", if showUntitled then "as-pop-toggle is-on" else "as-pop-toggle")
	ui.attr("btn-untitled", "aria-pressed", if showUntitled then "true" else "false")

	local counts: { [TabId]: number } = {
		useful = m.usefulCount,
		live = m.liveCount,
		folder = m.folderCount,
		saved = m.savedCount,
		all = if showUntitled then m.totalCount else m.usefulCount,
	}

	for _, t in ipairs(TABS) do
		local key = "tab:" .. t.id
		local c = counts[t.id] or 0
		local label = if t.id ~= "useful" and c > 0 then (t.label .. " " .. tostring(c)) else t.label
		ui.text(key, label)
		ui.classes(key, if activeTab == t.id then "as-pop-tab is-active" else "as-pop-tab")
	end
end

local function clear_list(ui: PaneUI)
	for _, k in ipairs(renderedKeys) do
		ui.remove(k)
	end
	renderedKeys = {}
	clickActions = {}
end

local function render_list(ui: PaneUI)
	clear_list(ui)
	renderSeq += 1
	local prefix = "r" .. tostring(renderSeq) .. "_"
	local rows, itemCount = build_display_rows(currentModel)

	if itemCount == 0 then
		local emptyKey = prefix .. "empty"
		ui.el(emptyKey, "list", "div")
		ui.classes(emptyKey, "as-pop-empty")
		local msg: string
		if currentModel.scanning then
			msg = "Scanning agent sessions…"
		elseif trim(queryText) ~= "" then
			msg = 'No sessions match "' .. trim(queryText) .. '"'
		elseif activeTab == "live" then
			msg = "No live agent panes right now."
		elseif activeTab == "folder" then
			msg = if currentModel.cwdLabel ~= ""
				then "No saved or named sessions for " .. currentModel.cwdLabel .. "."
				else "Focus a terminal pane to filter by folder."
		elseif activeTab == "saved" then
			msg = "No aliased or tagged sessions yet."
		else
			msg = "No named sessions found. Try Rescan or toggle Show untitled."
		end
		ui.text(emptyKey, msg)
		renderedKeys[#renderedKeys + 1] = emptyKey
	else
		for idx, entry in ipairs(rows) do
			local rk = prefix .. tostring(idx)
			if entry.kind == "section" then
				ui.el(rk, "list", "div")
				ui.classes(rk, "as-pop-sec")
				ui.text(rk, entry.sectionTitle or "")
				renderedKeys[#renderedKeys + 1] = rk
			elseif entry.kind == "live" and entry.live then
				local l = entry.live
				ui.el(rk, "list", "div")
				ui.classes(rk, "as-pop-row is-live")
				renderedKeys[#renderedKeys + 1] = rk

				local mainK = rk .. ":m"
				local topK = rk .. ":t"
				local chipK = rk .. ":c"
				local dotK = rk .. ":d"
				local titleK = rk .. ":ti"
				local subK = rk .. ":s"
				local actsK = rk .. ":a"
				local btn1K = rk .. ":b1"

				ui.el(mainK, rk, "div")
				ui.classes(mainK, "as-pop-row-main")

				ui.el(topK, mainK, "div")
				ui.classes(topK, "as-pop-row-top")

				ui.el(chipK, topK, "span")
				ui.classes(chipK, "as-pop-chip")
				ui.attr(chipK, "data-agent", l.agent)
				ui.text(chipK, l.agentLabel)

				ui.el(dotK, topK, "span")
				ui.classes(dotK, "as-pop-dot")
				ui.attr(dotK, "data-state", l.state)

				ui.el(titleK, topK, "span")
				ui.classes(titleK, "as-pop-row-title")
				ui.text(titleK, l.title)
				ui.attr(titleK, "title", l.title)

				local subParts: { string } = {}
				if l.folder ~= "" then
					subParts[#subParts + 1] = l.folder
				end
				subParts[#subParts + 1] = if l.state == "working" then "working" else "live"
				subParts[#subParts + 1] = "pane #" .. tostring(l.pane)

				ui.el(subK, mainK, "div")
				ui.classes(subK, "as-pop-row-sub")
				ui.text(subK, table.concat(subParts, " · "))

				ui.el(actsK, rk, "div")
				ui.classes(actsK, "as-pop-row-acts")

				ui.el(btn1K, actsK, "button")
				ui.classes(btn1K, "as-pop-btn as-pop-btn-accent")
				ui.text(btn1K, "Focus")
				ui.bind(btn1K, "click")
				clickActions[btn1K] = "focus:" .. tostring(l.pane)
			elseif entry.kind == "session" and entry.session then
				local s = entry.session
				ui.el(rk, "list", "div")
				ui.classes(rk, if s.isLive then "as-pop-row is-live" else "as-pop-row")
				renderedKeys[#renderedKeys + 1] = rk

				local mainK = rk .. ":m"
				local topK = rk .. ":t"
				local chipK = rk .. ":c"
				local titleK = rk .. ":ti"
				local subK = rk .. ":s"
				local actsK = rk .. ":a"
				local btn1K = rk .. ":b1"

				ui.el(mainK, rk, "div")
				ui.classes(mainK, "as-pop-row-main")

				ui.el(topK, mainK, "div")
				ui.classes(topK, "as-pop-row-top")

				ui.el(chipK, topK, "span")
				ui.classes(chipK, "as-pop-chip")
				ui.attr(chipK, "data-agent", s.agent)
				ui.text(chipK, s.agentLabel)

				if s.isLive then
					local dotK = rk .. ":d"
					ui.el(dotK, topK, "span")
					ui.classes(dotK, "as-pop-dot")
					ui.attr(dotK, "data-state", s.liveState or "idle")
				end

				ui.el(titleK, topK, "span")
				ui.classes(titleK, "as-pop-row-title")
				ui.text(titleK, s.title)
				ui.attr(titleK, "title", s.title)

				local subParts: { string } = {}
				if s.folder ~= "" then
					subParts[#subParts + 1] = s.folder
				end
				if s.ago ~= "" then
					subParts[#subParts + 1] = s.ago
				end
				if s.tagsText ~= "" then
					subParts[#subParts + 1] = s.tagsText
				end

				ui.el(subK, mainK, "div")
				ui.classes(subK, "as-pop-row-sub")
				ui.text(subK, table.concat(subParts, " · "))

				ui.el(actsK, rk, "div")
				ui.classes(actsK, "as-pop-row-acts")

				if s.isLive and s.livePane then
					ui.el(btn1K, actsK, "button")
					ui.classes(btn1K, "as-pop-btn as-pop-btn-accent")
					ui.text(btn1K, "Focus")
					ui.bind(btn1K, "click")
					clickActions[btn1K] = "focus:" .. tostring(s.livePane)
				elseif not s.canResume then
					ui.el(btn1K, actsK, "button")
					ui.classes(btn1K, "as-pop-btn")
					ui.text(btn1K, "Open")
					ui.bind(btn1K, "click")
					clickActions[btn1K] = "open-full"
				else
					ui.el(btn1K, actsK, "button")
					ui.classes(btn1K, "as-pop-btn as-pop-btn-primary")
					ui.text(btn1K, "Resume")
					ui.bind(btn1K, "click")
					clickActions[btn1K] = "resume:" .. s.key

					if s.supportsTui then
						local btn2K = rk .. ":b2"
						ui.el(btn2K, actsK, "button")
						ui.classes(btn2K, "as-pop-btn as-pop-btn-tui")
						ui.text(btn2K, "TUI")
						ui.attr(btn2K, "title", "Resume as vanilla TUI")
						ui.bind(btn2K, "click")
						clickActions[btn2K] = "resume-tui:" .. s.key
					end
				end
			end
		end
	end

	local footSummary: string
	if currentModel.scanning then
		footSummary = "Scanning stores…"
	else
		footSummary = tostring(itemCount)
			.. " shown · "
			.. tostring(currentModel.usefulCount)
			.. " named"
	end
	ui.text("foot-stat", footSummary)
end

local function mount(ui: PaneUI, model: PopupModel)
	currentModel = model
	activeTab = "useful"
	queryText = ""
	showUntitled = false
	renderedKeys = {}
	clickActions = {}

	ui.el("pop", "", "div")
	ui.classes("pop", "as-pop")
	ui.shortcut("pop", "escape", "close")

	ui.el("head", "pop", "div")
	ui.classes("head", "as-pop-head")

	ui.el("head-left", "head", "div")
	ui.classes("head-left", "as-pop-head-left")

	ui.el("title", "head-left", "span")
	ui.classes("title", "as-pop-title")
	ui.text("title", "Agent Sessions")

	ui.el("badge-live", "head-left", "span")
	ui.el("badge-cwd", "head-left", "span")

	ui.el("head-acts", "head", "div")
	ui.classes("head-acts", "as-pop-head-acts")

	ui.el("btn-rescan", "head-acts", "button")
	ui.classes("btn-rescan", "as-pop-hbtn")
	ui.text("btn-rescan", "Rescan")
	ui.bind("btn-rescan", "click")

	ui.el("btn-full", "head-acts", "button")
	ui.classes("btn-full", "as-pop-hbtn")
	ui.text("btn-full", "Open Full")
	ui.bind("btn-full", "click")

	ui.el("btn-close", "head-acts", "button")
	ui.classes("btn-close", "as-pop-hbtn as-pop-close")
	ui.text("btn-close", "×")
	ui.attr("btn-close", "title", "Close (Esc)")
	ui.bind("btn-close", "click")

	ui.el("controls", "pop", "div")
	ui.classes("controls", "as-pop-controls")

	ui.el("search", "controls", "input")
	ui.classes("search", "as-pop-search")
	ui.attr("search", "type", "text")
	ui.attr("search", "placeholder", "Search title, folder, agent, tag…")
	ui.field("search", "")
	ui.bind("search", "input")

	ui.el("btn-untitled", "controls", "button")
	ui.classes("btn-untitled", "as-pop-toggle")
	ui.text("btn-untitled", "Show untitled")
	ui.attr("btn-untitled", "title", "Include untitled and subagent sessions")
	ui.bind("btn-untitled", "click")

	ui.el("tabs", "pop", "div")
	ui.classes("tabs", "as-pop-tabs")
	for _, t in ipairs(TABS) do
		local key = "tab:" .. t.id
		ui.el(key, "tabs", "button")
		ui.classes(key, "as-pop-tab")
		ui.text(key, t.label)
		ui.bind(key, "click")
	end

	ui.el("list", "pop", "div")
	ui.classes("list", "as-pop-list")

	ui.el("foot", "pop", "div")
	ui.classes("foot", "as-pop-foot")

	ui.el("foot-stat", "foot", "span")
	ui.classes("foot-stat", "as-pop-foot-stat")

	ui.el("foot-hint", "foot", "span")
	ui.classes("foot-hint", "as-pop-foot-hint")
	ui.text("foot-hint", "Esc to close")

	update_header_and_tabs(ui)
	render_list(ui)
	ui.focus("search")
end

local function update(ui: PaneUI, model: PopupModel)
	currentModel = model
	update_header_and_tabs(ui)
	render_list(ui)
end

local function event(ui: PaneUI, ev: PaneEvent)
	if ev.ev == "shortcut" and ev.value == "close" then
		ui.send("popup", "action", "close")
		return
	end
	if ev.ev == "dismiss" then
		ui.send("popup", "action", "close")
		return
	end
	if ev.ev == "input" and ev.key == "search" then
		queryText = ev.value or ""
		render_list(ui)
		return
	end
	if ev.ev == "click" then
		local k = ev.key
		if k == "btn-close" then
			ui.send("popup", "action", "close")
		elseif k == "btn-full" then
			ui.send("popup", "action", "open-full")
		elseif k == "btn-rescan" then
			ui.send("popup", "action", "rescan")
		elseif k == "btn-untitled" then
			showUntitled = not showUntitled
			update_header_and_tabs(ui)
			render_list(ui)
		elseif k == "tab:useful" then
			activeTab = "useful"
			update_header_and_tabs(ui)
			render_list(ui)
		elseif k == "tab:live" then
			activeTab = "live"
			update_header_and_tabs(ui)
			render_list(ui)
		elseif k == "tab:folder" then
			activeTab = "folder"
			update_header_and_tabs(ui)
			render_list(ui)
		elseif k == "tab:saved" then
			activeTab = "saved"
			update_header_and_tabs(ui)
			render_list(ui)
		elseif k == "tab:all" then
			activeTab = "all"
			update_header_and_tabs(ui)
			render_list(ui)
		else
			local act = clickActions[k]
			if act then
				ui.send("popup", "action", act)
			end
		end
	end
end

local function unmount(_ui: PaneUI)
	renderedKeys = {}
	clickActions = {}
end

local program: PaneProgram<PopupModel> = {
	mount = mount,
	update = update,
	event = event,
	unmount = unmount,
}

return program
