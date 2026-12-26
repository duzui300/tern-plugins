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

type MenuRow =
	{
		id: string,
		label: string,
		keys: string?,
		disabled: boolean?,
		destructive: boolean?,
	}
	| string

local current_model: PopupModel? = nil
local selected_lane: string? = nil
local hide_done = false
local draft_text = ""
local add_lane_title: string? = nil

local unbound_gen = 0
local unbound_root_key: string? = nil
local list_gen = 0
local list_root_key: string? = nil

local check_card_map: { [string]: string } = {}
local open_card_map: { [string]: string } = {}

local function trim(s: string): string
	return (s:match("^%s*(.-)%s*$")) or ""
end

local function lane_count(lane: PopupLane): number
	return if lane.done then lane.total else lane.open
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

local function update_add_lane_button(ui: PaneUI, lane_title: string)
	ui.text("add-lane", lane_title .. " ▾")
	ui.attr("add-lane", "title", "Target lane: " .. lane_title)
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

local function mount_unbound(ui: PaneUI)
	if unbound_root_key ~= nil then
		return
	end
	unbound_gen += 1
	local root = "unb-" .. tostring(unbound_gen)
	unbound_root_key = root

	ui.el(root, "unbound-slot", "div")
	ui.classes(root, "fb-pop-unbound")

	local title_k = root .. "-title"
	ui.el(title_k, root, "div")
	ui.classes(title_k, "fb-pop-unbound-title")
	ui.text(title_k, "No TODO file bound")

	local desc_k = root .. "-desc"
	ui.el(desc_k, root, "div")
	ui.classes(desc_k, "fb-pop-unbound-desc")
	ui.text(desc_k, "Flow Board binds to one Markdown TODO file so your widget and quick popup stay pinned across workspaces.")

	local actions_k = root .. "-actions"
	ui.el(actions_k, root, "div")
	ui.classes(actions_k, "fb-pop-unbound-actions")

	local bind_k = root .. "-bind"
	ui.el(bind_k, actions_k, "button")
	ui.classes(bind_k, "fb-pop-btn fb-pop-btn-primary")
	ui.text(bind_k, "Bind TODO file...")
	ui.bind(bind_k, "click")

	local close_k = root .. "-close"
	ui.el(close_k, actions_k, "button")
	ui.classes(close_k, "fb-pop-btn")
	ui.text(close_k, "Close")
	ui.bind(close_k, "click")
end

local function unmount_unbound(ui: PaneUI)
	if unbound_root_key ~= nil then
		ui.remove(unbound_root_key)
		unbound_root_key = nil
	end
end

local function render_filters(ui: PaneUI, model: PopupModel)
	ui.classes("filter-all", if selected_lane == nil then "fb-pop-chip fb-pop-chip-active" else "fb-pop-chip")
	ui.text("filter-all", "All (" .. tostring(model.open) .. ")")

	if selected_lane == nil then
		ui.classes("filter-lane", "fb-pop-chip fb-pop-chip-lane")
		ui.text("filter-lane", "Filter lane ▾")
		ui.attr("filter-lane", "title", "Filter by lane")
	else
		local count = 0
		for _, lane in ipairs(model.lanes) do
			if lane.title == selected_lane then
				count = lane_count(lane)
				break
			end
		end
		ui.classes("filter-lane", "fb-pop-chip fb-pop-chip-lane fb-pop-chip-active")
		ui.text("filter-lane", selected_lane .. " (" .. tostring(count) .. ") ▾")
		ui.attr("filter-lane", "title", "Filtered lane: " .. selected_lane)
	end

	ui.classes(
		"filter-hide",
		if hide_done then "fb-pop-chip fb-pop-chip-hide fb-pop-chip-active" else "fb-pop-chip fb-pop-chip-hide"
	)
	ui.text("filter-hide", if hide_done then "Done hidden" else "Hide done")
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
		ui.classes("unbound-slot", "fb-pop-unbound-slot")
		ui.classes("bound", "fb-pop-bound fb-hidden")
		mount_unbound(ui)
		if list_root_key ~= nil then
			ui.remove(list_root_key)
			list_root_key = nil
		end
		check_card_map = {}
		open_card_map = {}
		return
	end

	unmount_unbound(ui)
	ui.classes("unbound-slot", "fb-pop-unbound-slot fb-hidden")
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
	update_add_lane_button(ui, active_add_lane)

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

		ui.el("unbound-slot", "pop", "div")
		ui.classes("unbound-slot", "fb-pop-unbound-slot fb-hidden")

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
		ui.text("add-lane", "Todo ▾")
		ui.bind("add-lane", "click")

		ui.el("add-submit", "add-bar", "button")
		ui.classes("add-submit", "fb-pop-add-btn")
		ui.text("add-submit", "Add")
		ui.bind("add-submit", "click")

		ui.el("filters", "bound", "div")
		ui.classes("filters", "fb-pop-filters")

		ui.el("filters-left", "filters", "div")
		ui.classes("filters-left", "fb-pop-filters-left")

		ui.el("filter-all", "filters-left", "button")
		ui.classes("filter-all", "fb-pop-chip fb-pop-chip-active")
		ui.text("filter-all", "All (0)")
		ui.bind("filter-all", "click")

		ui.el("filter-lane", "filters-left", "button")
		ui.classes("filter-lane", "fb-pop-chip fb-pop-chip-lane")
		ui.text("filter-lane", "Filter lane ▾")
		ui.bind("filter-lane", "click")

		ui.el("filter-hide", "filters", "button")
		ui.classes("filter-hide", "fb-pop-chip fb-pop-chip-hide")
		ui.text("filter-hide", "Hide done")
		ui.bind("filter-hide", "click")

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

		if ev.ev == "menu" then
			if ev.value == "" or current_model == nil then
				return
			end
			if ev.key == "filter-lane" then
				if ev.value == "__all__" then
					selected_lane = nil
				else
					local idx_str = ev.value:match("^lane:(%d+)$")
					local idx = if idx_str then tonumber(idx_str) else nil
					if idx ~= nil then
						local lane = current_model.lanes[idx]
						if lane ~= nil then
							selected_lane = lane.title
						end
					end
				end
				render_filters(ui, current_model)
				render_list(ui, current_model)
				return
			elseif ev.key == "add-lane" then
				local idx_str = ev.value:match("^lane:(%d+)$")
				local idx = if idx_str then tonumber(idx_str) else nil
				if idx ~= nil then
					local lane = current_model.lanes[idx]
					if lane ~= nil then
						add_lane_title = lane.title
						update_add_lane_button(ui, lane.title)
					end
				end
				return
			end
			return
		end

		if ev.ev ~= "click" then
			return
		end

		if unbound_root_key ~= nil then
			if ev.key == unbound_root_key .. "-bind" then
				ui.send("popup", "bind", "")
				return
			elseif ev.key == unbound_root_key .. "-close" then
				ui.send("popup", "close", "")
				return
			end
		end

		if ev.key == "btn-bind" then
			ui.send("popup", "bind", "")
			return
		elseif ev.key == "btn-open" then
			ui.send("popup", "open-full", "")
			return
		elseif ev.key == "btn-close" then
			ui.send("popup", "close", "")
			return
		elseif ev.key == "add-submit" then
			submit_draft(ui, draft_text)
			return
		elseif ev.key == "add-lane" then
			if current_model and #current_model.lanes > 0 then
				local active_lane = resolve_add_lane(current_model.lanes)
				local rows: { MenuRow } = {}
				local selected_id: string? = nil
				for i, lane in ipairs(current_model.lanes) do
					if #rows >= 64 then
						break
					end
					local row_id = "lane:" .. tostring(i)
					if lane.title == active_lane then
						selected_id = row_id
					end
					table.insert(rows, {
						id = row_id,
						label = lane.title,
					})
				end
				ui.menu("add-lane", rows, { select = selected_id })
			end
			return
		elseif ev.key == "filter-all" then
			selected_lane = nil
			if current_model then
				render_filters(ui, current_model)
				render_list(ui, current_model)
			end
			return
		elseif ev.key == "filter-lane" then
			if current_model then
				local rows: { MenuRow } = {
					{ id = "__all__", label = "All lanes (" .. tostring(current_model.open) .. ")" },
				}
				local selected_id = "__all__"
				if #current_model.lanes > 0 then
					table.insert(rows, "-")
					for i, lane in ipairs(current_model.lanes) do
						if #rows >= 64 then
							break
						end
						local row_id = "lane:" .. tostring(i)
						if selected_lane == lane.title then
							selected_id = row_id
						end
						table.insert(rows, {
							id = row_id,
							label = lane.title .. " (" .. tostring(lane_count(lane)) .. ")",
						})
					end
				end
				ui.menu("filter-lane", rows, { select = selected_id })
			end
			return
		elseif ev.key == "filter-hide" then
			hide_done = not hide_done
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
		unbound_root_key = nil
		list_root_key = nil
		check_card_map = {}
		open_card_map = {}
	end,
}

return program
