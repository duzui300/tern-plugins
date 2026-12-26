--!strict

type PopupCard = {
	id: string,
	lane: string,
	text: string,
	done: boolean,
	due: string?,
	due_tone: string?,
	tags: { string }?,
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

local current_model: PopupModel? = nil
local selected_lane: string? = nil
local hide_done = false
local draft_text = ""
local add_lane_title: string? = nil

local filter_gen = 0
local filter_root_key: string? = nil
local list_gen = 0
local list_root_key: string? = nil

local chip_lane_map: { [string]: string } = {}
local check_card_map: { [string]: string } = {}
local open_card_map: { [string]: string } = {}

local function trim(s: string): string
	return (s:match("^%s*(.-)%s*$")) or ""
end

local function resolve_add_lane(lanes: { PopupLane }): string
	if #lanes == 0 then
		return "Todo"
	end
	if add_lane_title ~= nil then
		for _, lane in ipairs(lanes) do
			if lane.title == add_lane_title then
				return lane.title
			end
		end
	end
	for _, lane in ipairs(lanes) do
		if not lane.done then
			add_lane_title = lane.title
			return lane.title
		end
	end
	add_lane_title = lanes[1].title
	return lanes[1].title
end

local function cycle_add_lane(lanes: { PopupLane }): string
	if #lanes == 0 then
		return "Todo"
	end
	local current = resolve_add_lane(lanes)
	for i, lane in ipairs(lanes) do
		if lane.title == current then
			local next_idx = if i >= #lanes then 1 else (i + 1)
			add_lane_title = lanes[next_idx].title
			return lanes[next_idx].title
		end
	end
	add_lane_title = lanes[1].title
	return lanes[1].title
end

local function validate_selected_lane(lanes: { PopupLane })
	if selected_lane == nil then
		return
	end
	for _, lane in ipairs(lanes) do
		if lane.title == selected_lane then
			return
		end
	end
	selected_lane = nil
end

local function render_filters(ui: PaneUI, model: PopupModel)
	if filter_root_key ~= nil then
		ui.remove(filter_root_key)
		filter_root_key = nil
	end
	chip_lane_map = {}

	filter_gen += 1
	local root = "flt-" .. tostring(filter_gen)
	filter_root_key = root
	ui.el(root, "filters-slot", "div")
	ui.classes(root, "fb-pop-filters")

	local all_key = root .. "-all"
	ui.el(all_key, root, "button")
	ui.classes(all_key, if selected_lane == nil then "fb-pop-chip fb-pop-chip-active" else "fb-pop-chip")
	ui.text(all_key, "All (" .. tostring(model.open) .. ")")
	ui.bind(all_key, "click")

	for i, lane in ipairs(model.lanes) do
		local k = root .. "-l" .. tostring(i)
		chip_lane_map[k] = lane.title
		ui.el(k, root, "button")
		local active = selected_lane == lane.title
		ui.classes(k, if active then "fb-pop-chip fb-pop-chip-active" else "fb-pop-chip")
		local count_num = if lane.done then lane.total else lane.open
		ui.text(k, lane.title .. " " .. tostring(count_num))
		ui.bind(k, "click")
	end

	local hide_key = root .. "-hide"
	ui.el(hide_key, root, "button")
	ui.classes(hide_key, if hide_done then "fb-pop-chip fb-pop-chip-hide fb-pop-chip-active" else "fb-pop-chip fb-pop-chip-hide")
	ui.text(hide_key, if hide_done then "Done hidden" else "Hide done")
	ui.bind(hide_key, "click")
end

local function render_card_row(ui: PaneUI, parent: string, prefix: string, card: PopupCard)
	local row = prefix
	ui.el(row, parent, "div")
	ui.classes(row, if card.done then "fb-pop-row fb-pop-row-done" else "fb-pop-row")

	local chk = prefix .. "-c"
	check_card_map[chk] = card.id
	ui.el(chk, row, "button")
	ui.classes(chk, if card.done then "fb-pop-check fb-pop-check-done" else "fb-pop-check")
	ui.attr(chk, "title", if card.done then "Mark open" else "Mark done")
	ui.text(chk, if card.done then "✓" else "")
	ui.bind(chk, "click")

	local body = prefix .. "-b"
	ui.el(body, row, "div")
	ui.classes(body, "fb-pop-row-body")

	local txt = prefix .. "-t"
	ui.el(txt, body, "div")
	ui.classes(txt, "fb-pop-row-text")
	ui.text(txt, if card.text ~= "" then card.text else "(empty)")

	local tags = card.tags or {}
	if card.due ~= nil or #tags > 0 then
		local meta = prefix .. "-m"
		ui.el(meta, body, "div")
		ui.classes(meta, "fb-pop-row-meta")

		if card.due ~= nil and card.due ~= "" then
			local due_k = prefix .. "-d"
			ui.el(due_k, meta, "span")
			local due_cls = "fb-pop-due"
			if card.due_tone == "error" then
				due_cls = "fb-pop-due fb-pop-due-error"
			elseif card.due_tone == "warning" or card.due_tone == "warn" then
				due_cls = "fb-pop-due fb-pop-due-warn"
			end
			ui.classes(due_k, due_cls)
			ui.text(due_k, card.due)
		end

		for ti, tag in ipairs(tags) do
			local tag_k = prefix .. "-g" .. tostring(ti)
			ui.el(tag_k, meta, "span")
			ui.classes(tag_k, "fb-pop-tag")
			ui.text(tag_k, "#" .. tag)
		end
	end

	local open_k = prefix .. "-o"
	open_card_map[open_k] = card.id
	ui.el(open_k, row, "button")
	ui.classes(open_k, "fb-pop-row-open")
	ui.text(open_k, "Open")
	ui.bind(open_k, "click")
end

local function render_list(ui: PaneUI, model: PopupModel)
	if list_root_key ~= nil then
		ui.remove(list_root_key)
		list_root_key = nil
	end
	check_card_map = {}
	open_card_map = {}

	list_gen += 1
	local root = "lst-" .. tostring(list_gen)
	list_root_key = root
	ui.el(root, "list-slot", "div")
	ui.classes(root, "fb-pop-list")

	if model.error ~= nil and model.error ~= "" then
		local err_k = root .. "-err"
		ui.el(err_k, root, "div")
		ui.classes(err_k, "fb-pop-error")
		ui.text(err_k, model.error)
	end

	if model.loading and #model.lanes == 0 then
		local ld = root .. "-ld"
		ui.el(ld, root, "div")
		ui.classes(ld, "fb-pop-empty")
		ui.text(ld, "Loading board…")
		return
	end

	local rendered_cards = 0
	if selected_lane == nil then
		for li, lane in ipairs(model.lanes) do
			local visible: { PopupCard } = {}
			for _, card in ipairs(lane.cards) do
				if not hide_done or not card.done then
					table.insert(visible, card)
				end
			end
			if #visible > 0 then
				local grp = root .. "-g" .. tostring(li)
				ui.el(grp, root, "div")
				ui.classes(grp, "fb-pop-group")

				local gh = grp .. "-h"
				ui.el(gh, grp, "div")
				ui.classes(gh, "fb-pop-group-head")

				local ght = grp .. "-ht"
				ui.el(ght, gh, "span")
				ui.text(ght, lane.title)

				local ghc = grp .. "-hc"
				ui.el(ghc, gh, "span")
				ui.text(ghc, tostring(#visible))

				for ci, card in ipairs(visible) do
					render_card_row(ui, grp, grp .. "-r" .. tostring(ci), card)
					rendered_cards += 1
				end
			end
		end
	else
		for li, lane in ipairs(model.lanes) do
			if lane.title == selected_lane then
				for ci, card in ipairs(lane.cards) do
					if not hide_done or not card.done then
						render_card_row(ui, root, root .. "-f" .. tostring(li) .. "-" .. tostring(ci), card)
						rendered_cards += 1
					end
				end
				break
			end
		end
	end

	if rendered_cards == 0 and (model.error == nil or model.error == "") then
		local emp = root .. "-emp"
		ui.el(emp, root, "div")
		ui.classes(emp, "fb-pop-empty")
		if model.loading then
			ui.text(emp, "Loading tasks…")
		elseif hide_done and model.done > 0 and model.open == 0 then
			ui.text(emp, "All tasks done.")
		elseif selected_lane ~= nil then
			ui.text(emp, "No matching tasks in " .. selected_lane .. ".")
		else
			ui.text(emp, "No tasks yet. Add one above.")
		end
	end
end

local function apply_model(ui: PaneUI, model: PopupModel)
	current_model = model
	if not model.bound then
		ui.classes("unbound", "fb-pop-unbound")
		ui.classes("bound", "fb-pop-bound fb-hidden")
		if filter_root_key ~= nil then
			ui.remove(filter_root_key)
			filter_root_key = nil
		end
		if list_root_key ~= nil then
			ui.remove(list_root_key)
			list_root_key = nil
		end
		chip_lane_map = {}
		check_card_map = {}
		open_card_map = {}
		return
	end

	ui.classes("unbound", "fb-pop-unbound fb-hidden")
	ui.classes("bound", "fb-pop-bound")

	ui.text("head-name", model.name or "TODO.md")
	ui.text("head-dir", model.dir or "")
	ui.text("stat-open", tostring(model.open) .. " open")
	ui.text("stat-done", tostring(model.done) .. " done")

	if model.overdue > 0 then
		ui.classes("stat-overdue", "fb-pop-stat fb-pop-stat-overdue")
		ui.text("stat-overdue", tostring(model.overdue) .. " overdue")
	else
		ui.classes("stat-overdue", "fb-hidden")
	end

	if model.due_today > 0 then
		ui.classes("stat-today", "fb-pop-stat fb-pop-stat-today")
		ui.text("stat-today", tostring(model.due_today) .. " today")
	else
		ui.classes("stat-today", "fb-hidden")
	end

	validate_selected_lane(model.lanes)
	local active_add_lane = resolve_add_lane(model.lanes)
	ui.text("add-lane", active_add_lane)
	ui.attr("add-lane", "title", "Target lane: " .. active_add_lane .. " (click to cycle)")

	render_filters(ui, model)
	render_list(ui, model)
end

local function submit_draft(ui: PaneUI, raw_text: string)
	local clean = trim(raw_text)
	if clean == "" then
		return
	end
	local lanes = if current_model then current_model.lanes else {}
	local lane = resolve_add_lane(lanes)
	draft_text = ""
	ui.field("add-input", "")
	ui.send("popup", "add-card", lane .. "\t" .. clean)
end

local program: PaneProgram<PopupModel> = {
	mount = function(ui: PaneUI, model: PopupModel)
		ui.el("pop", "", "div")
		ui.classes("pop", "fb-pop")
		ui.shortcut("pop", "escape", "close")

		ui.el("unbound", "pop", "div")
		ui.classes("unbound", "fb-pop-unbound fb-hidden")

		ui.el("unbound-title", "unbound", "div")
		ui.classes("unbound-title", "fb-pop-unbound-title")
		ui.text("unbound-title", "No TODO file bound")

		ui.el("unbound-desc", "unbound", "div")
		ui.classes("unbound-desc", "fb-pop-unbound-desc")
		ui.text("unbound-desc", "Flow Board binds to one Markdown TODO file so your widget and quick popup stay pinned across workspaces.")

		ui.el("unbound-actions", "unbound", "div")
		ui.classes("unbound-actions", "fb-pop-unbound-actions")

		ui.el("btn-unbound-bind", "unbound-actions", "button")
		ui.classes("btn-unbound-bind", "fb-pop-btn fb-pop-btn-primary")
		ui.text("btn-unbound-bind", "Bind TODO file...")
		ui.bind("btn-unbound-bind", "click")

		ui.el("btn-unbound-close", "unbound-actions", "button")
		ui.classes("btn-unbound-close", "fb-pop-btn")
		ui.text("btn-unbound-close", "Close")
		ui.bind("btn-unbound-close", "click")

		ui.el("bound", "pop", "div")
		ui.classes("bound", "fb-pop-bound fb-hidden")

		ui.el("head", "bound", "div")
		ui.classes("head", "fb-pop-head")

		ui.el("head-top", "head", "div")
		ui.classes("head-top", "fb-pop-head-top")

		ui.el("title-col", "head-top", "div")
		ui.classes("title-col", "fb-pop-title-col")

		ui.el("head-name", "title-col", "div")
		ui.classes("head-name", "fb-pop-name")

		ui.el("head-dir", "title-col", "div")
		ui.classes("head-dir", "fb-pop-dir")

		ui.el("head-actions", "head-top", "div")
		ui.classes("head-actions", "fb-pop-actions")

		ui.el("btn-bind", "head-actions", "button")
		ui.classes("btn-bind", "fb-pop-btn")
		ui.text("btn-bind", "Bind")
		ui.bind("btn-bind", "click")

		ui.el("btn-open", "head-actions", "button")
		ui.classes("btn-open", "fb-pop-btn")
		ui.text("btn-open", "Open")
		ui.bind("btn-open", "click")

		ui.el("btn-close", "head-actions", "button")
		ui.classes("btn-close", "fb-pop-btn fb-pop-btn-icon")
		ui.attr("btn-close", "title", "Close")
		ui.text("btn-close", "×")
		ui.bind("btn-close", "click")

		ui.el("head-stats", "head", "div")
		ui.classes("head-stats", "fb-pop-stats")

		ui.el("stat-open", "head-stats", "span")
		ui.classes("stat-open", "fb-pop-stat")

		ui.el("stat-done", "head-stats", "span")
		ui.classes("stat-done", "fb-pop-stat fb-pop-stat-done")

		ui.el("stat-overdue", "head-stats", "span")
		ui.classes("stat-overdue", "fb-hidden")

		ui.el("stat-today", "head-stats", "span")
		ui.classes("stat-today", "fb-hidden")

		ui.el("add-bar", "bound", "div")
		ui.classes("add-bar", "fb-pop-add")

		ui.el("add-input", "add-bar", "input")
		ui.classes("add-input", "fb-pop-input")
		ui.attr("add-input", "type", "text")
		ui.attr("add-input", "placeholder", "Add task (#tag due:YYYY-MM-DD)…")
		ui.field("add-input", "")
		ui.bind("add-input", "input")
		ui.bind("add-input", "submit")

		ui.el("add-lane", "add-bar", "button")
		ui.classes("add-lane", "fb-pop-lane-pick")
		ui.text("add-lane", "Todo")
		ui.bind("add-lane", "click")

		ui.el("add-submit", "add-bar", "button")
		ui.classes("add-submit", "fb-pop-add-btn")
		ui.text("add-submit", "Add")
		ui.bind("add-submit", "click")

		ui.el("filters-slot", "bound", "div")
		ui.classes("filters-slot", "fb-pop-filters-slot")

		ui.el("list-slot", "bound", "div")
		ui.classes("list-slot", "fb-pop-list-slot")

		apply_model(ui, model)
	end,

	update = function(ui: PaneUI, model: PopupModel)
		apply_model(ui, model)
	end,

	event = function(ui: PaneUI, ev: PaneEvent)
		if (ev.ev == "shortcut" and ev.value == "close") or ev.ev == "dismiss" then
			ui.send("popup", "close", "")
			return
		end
		if ev.key == "add-input" then
			if ev.ev == "input" then
				draft_text = ev.value
			elseif ev.ev == "submit" then
				local text = if ev.value ~= "" then ev.value else draft_text
				submit_draft(ui, text)
			end
			return
		end

		if ev.ev ~= "click" then
			return
		end

		if ev.key == "btn-bind" or ev.key == "btn-unbound-bind" then
			ui.send("popup", "bind", "")
			return
		elseif ev.key == "btn-open" then
			ui.send("popup", "open-full", "")
			return
		elseif ev.key == "btn-close" or ev.key == "btn-unbound-close" then
			ui.send("popup", "close", "")
			return
		elseif ev.key == "add-submit" then
			submit_draft(ui, draft_text)
			return
		elseif ev.key == "add-lane" then
			if current_model then
				local next_lane = cycle_add_lane(current_model.lanes)
				ui.text("add-lane", next_lane)
				ui.attr("add-lane", "title", "Target lane: " .. next_lane .. " (click to cycle)")
			end
			return
		end

		if filter_root_key ~= nil then
			if ev.key == filter_root_key .. "-all" then
				selected_lane = nil
				if current_model then
					render_filters(ui, current_model)
					render_list(ui, current_model)
				end
				return
			elseif ev.key == filter_root_key .. "-hide" then
				hide_done = not hide_done
				if current_model then
					render_filters(ui, current_model)
					render_list(ui, current_model)
				end
				return
			end
		end

		local chip_lane = chip_lane_map[ev.key]
		if chip_lane ~= nil then
			selected_lane = chip_lane
			if current_model then
				render_filters(ui, current_model)
				render_list(ui, current_model)
			end
			return
		end

		local check_card_id = check_card_map[ev.key]
		if check_card_id ~= nil then
			ui.send("popup", "toggle-card", check_card_id)
			return
		end

		local open_card_id = open_card_map[ev.key]
		if open_card_id ~= nil then
			ui.send("popup", "inspect-card", open_card_id)
			return
		end
	end,

	unmount = function(_ui: PaneUI)
		current_model = nil
		filter_root_key = nil
		list_root_key = nil
		chip_lane_map = {}
		check_card_map = {}
		open_card_map = {}
	end,
}

return program
