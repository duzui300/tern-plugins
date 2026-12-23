--!strict
-- The Postboy request composer and response viewer.
--
-- render(state) draws a block view from the host's draft and result:
--   state.method, state.url, state.headers, state.body  strings
--   state.busy    boolean, true while a request is pending
--   state.result  nil, or { status, headers, body, error } (all strings)
--   state.focus   "url" | "headers" | "body" | nil, the field with the caret
--   state.cursor  UTF-16 offset in the focused field (end of text when nil)
--   state.menu    boolean, the method select's menu is open
--
-- Events the view sends (ids in M.ids; the last id segment is the key):
--   { ev = "focus",  id = ids.url|headers|body }            click in an unfocused field
--   { ev = "edit",   id, from, to, text, cursor, len }      typing, paste or undo in a field
--   { ev = "change", id = ids.method, value = "POST" }      method picked
--   { ev = "toggle", id = ids.method, open = bool }         method menu opened or closed
--   { ev = "action", id = ids.send, act = "send" }          Send clicked; the button ignores clicks while busy

local ui = tern.ui

local M = {}

M.METHODS = { "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" }

-- Text fields in Tab order.
M.ORDER = { "url", "headers", "body" }

-- Node ids. Each id joins the node keys from main down to the control.
M.ids = {
	method = "main.request.line.method",
	url = "main.request.line.url",
	send = "main.request.line.send",
	headers = "main.request.headers_field.headers",
	body = "main.request.body_field.body",
}

local BODY_LIMIT = 256 * 1024

local METHOD_DETAIL: { [string]: string } = {
	GET = "read",
	POST = "create",
	PUT = "replace",
	PATCH = "update",
	DELETE = "remove",
	HEAD = "headers only",
	OPTIONS = "capabilities",
}

local function str(v: any): string
	return if type(v) == "string" then v else ""
end

local function method_options(): { any }
	local options = {}
	for _, m in M.METHODS do
		table.insert(options, { value = m, label = m, detail = METHOD_DETAIL[m] })
	end
	return options
end

-- Parses "Name: value" lines into { name, value } pairs. Skips blank lines; a line without a colon becomes { line, "" }.
local function header_pairs(text: string): { { string } }
	local pairs_ = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		local name, value = string.match(line, "^%s*([^:]+):%s*(.-)%s*$")
		if name and name ~= "" then
			table.insert(pairs_, { name, value or "" })
		elseif string.match(line, "%S") then
			table.insert(pairs_, { line, "" })
		end
	end
	return pairs_
end

local function header_value(text: string, wanted: string): string?
	wanted = string.lower(wanted)
	for _, pair in header_pairs(text) do
		if string.lower(pair[1]) == wanted then
			return pair[2]
		end
	end
	return nil
end

-- Maps a Content-Type value to a highlighter language.
local function lang_of(content_type: string?): string?
	if not content_type then
		return nil
	end
	local ct = string.lower(content_type)
	if string.find(ct, "json", 1, true) then
		return "json"
	elseif string.find(ct, "html", 1, true) then
		return "html"
	elseif string.find(ct, "xml", 1, true) then
		return "xml"
	elseif string.find(ct, "javascript", 1, true) then
		return "javascript"
	elseif string.find(ct, "css", 1, true) then
		return "css"
	elseif string.find(ct, "yaml", 1, true) then
		return "yaml"
	end
	return nil
end

-- Guesses JSON or HTML from the body's first character, for when Content-Type names no language.
local function sniff(body: string): string?
	local first = string.match(body, "^%s*(.)")
	if first == "{" or first == "[" then
		return "json"
	elseif first == "<" then
		return "html"
	end
	return nil
end

local function size(n: number): string
	if n < 1024 then
		return n .. " B"
	elseif n < 1024 * 1024 then
		return string.format("%.1f KB", n / 1024)
	end
	return string.format("%.1f MB", n / (1024 * 1024))
end

local function status_tone(code: number?): string
	if not code then
		return "neutral"
	elseif code >= 500 then
		return "error"
	elseif code >= 400 then
		return "warning"
	elseif code >= 300 then
		return "info"
	elseif code >= 200 then
		return "success"
	end
	return "neutral"
end

-- Returns the cursor for the focused field only; other fields get nil.
local function cursor_for(state: any, field: string): number?
	if state.focus == field then
		return if type(state.cursor) == "number" then state.cursor else nil
	end
	return nil
end

local function head_row(state: any): Node
	local meta: { any } = { ui.span("Postboy", "title") }
	local url = str(state.url)
	if state.busy then
		table.insert(meta, ui.span("  sending " .. str(state.method) .. " request…", "muted"))
	elseif url ~= "" then
		table.insert(meta, ui.span("  " .. str(state.method) .. " ", "muted"))
		table.insert(meta, ui.span(url, "muted mono"))
	else
		table.insert(meta, ui.span("  HTTP request composer", "muted"))
	end
	return ui.node("row", { key = "head", role = "postboy.head", gap = "md", align = "center", justify = "between" }, {
		ui.node("text", { key = "title", spans = meta, grow = 1 }),
	})
end

local function request_view(state: any): Node
	local busy = state.busy == true
	local headers = str(state.headers)
	local body = str(state.body)

	local line = ui.node("row", { key = "line", role = "postboy.line", gap = "sm", align = "center" }, {
		ui.node("select", {
			key = "method",
			value = str(state.method),
			open = state.menu == true,
			options = method_options(),
			label = "Method",
			aria = "HTTP method",
		}),
		ui.node("input", {
			key = "url",
			text = str(state.url),
			cursor = cursor_for(state, "url"),
			placeholder = "https://api.example.com/v1/resource",
			icon = "globe",
			mono = true,
			variant = "field",
			aria = "Request URL",
			grow = 1,
		}),
		ui.node("button", {
			key = "send",
			text = "Send",
			variant = "primary",
			icon = "send",
			keys = { "cmd", "enter" },
			busy = busy,
			disabled = if not busy and str(state.url) == "" then "Enter a URL first" else false,
			actions = { click = "send" },
		}),
	})

	local headers_field = ui.node("field", {
		key = "headers_field",
		label = "Headers",
		hint = "One header per line, as Name: value",
	}, {
		ui.node("editor", {
			key = "headers",
			text = headers,
			cursor = cursor_for(state, "headers"),
			placeholder = "Content-Type: application/json",
			variant = "field",
			nowrap = true,
			maxLines = 8,
			aria = "Request headers",
		}),
	})

	local method = str(state.method)
	local no_body = method == "GET" or method == "HEAD"
	local body_field = ui.node("field", {
		key = "body_field",
		label = "Body",
		hint = if no_body and body ~= "" then nil else "Sent unchanged. Set Content-Type in Headers.",
		warning = if no_body and body ~= "" then method .. " requests usually have no body" else nil,
	}, {
		ui.node("editor", {
			key = "body",
			text = body,
			cursor = cursor_for(state, "body"),
			placeholder = '{ "name": "value" }',
			lang = lang_of(header_value(headers, "content-type")) or sniff(body),
			variant = "field",
			maxLines = 14,
			aria = "Request body",
		}),
	})

	return ui.node("col", { key = "request", role = "postboy.request", gap = "md" }, {
		line,
		headers_field,
		body_field,
	})
end

local function response_view(state: any): Node
	local result = state.result
	local children: { Node }

	if state.busy then
		children = {
			ui.node("spinner", {
				key = "spinner",
				style = "dots",
				label = { ui.span("Waiting for " .. str(state.url), "muted") },
			}),
		}
	elseif type(result) ~= "table" then
		children = {
			ui.node("empty", {
				key = "empty",
				variant = "inline",
				frame = true,
				icon = "send",
				title = "No response yet",
				text = "Compose a request above and press Send.",
			}),
		}
	elseif str(result.error) ~= "" then
		children = {
			ui.node("empty", {
				key = "error",
				variant = "inline",
				frame = true,
				tone = "error",
				title = "Request failed",
				text = str(result.error),
			}, {
				ui.button("Retry", { variant = "quiet", size = "sm", icon = "repeat", actions = { click = "send" } }),
			}),
		}
	else
		local status = str(result.status)
		local code = tonumber(string.match(status, "(%d%d%d)"))
		local body = str(result.body)
		local rheaders = str(result.headers)
		local hpairs = header_pairs(rheaders)

		local summary: { any } = {
			ui.span(size(#body), "muted num"),
			ui.span("  ·  " .. #hpairs .. " headers", "muted"),
		}
		local status_row = ui.node("row", { key = "status", role = "postboy.status", gap = "md", align = "center" }, {
			ui.badge(if status ~= "" then status else "no status", status_tone(code)),
			ui.node("text", { key = "summary", spans = summary }),
		})

		local kv_rows = {}
		for _, pair in hpairs do
			table.insert(kv_rows, { pair[1], { ui.span(pair[2], "mono") } })
		end
		local headers_section = ui.node("section", {
			key = "headers",
			head = { ui.span("Headers", "strong"), ui.span("  " .. #hpairs, "muted num") },
			collapsible = true,
			collapsed = #hpairs > 12,
		}, {
			if #kv_rows > 0 then ui.kv(kv_rows) else ui.text({ ui.span("No headers", "muted") }),
		})

		local shown = body
		local cut: Node? = nil
		if #body > BODY_LIMIT then
			shown = string.sub(body, 1, BODY_LIMIT)
			cut = ui.text({ ui.span("Showing the first " .. size(BODY_LIMIT) .. " of " .. size(#body), "muted") })
		end
		-- A cut may split a UTF-8 sequence: drop up to 3 trailing bytes. Anything still invalid is binary.
		if cut then
			for _ = 1, 3 do
				if utf8.len(shown) ~= nil then
					break
				end
				shown = string.sub(shown, 1, #shown - 1)
			end
		end
		local body_children: { Node } = {}
		if body == "" then
			table.insert(body_children, ui.text({ ui.span("Empty body", "muted") }))
		elseif utf8.len(shown) == nil then
			table.insert(
				body_children,
				ui.text({ ui.span("Binary body not shown, " .. size(#body), "muted") })
			)
		else
			table.insert(body_children, ui.code(shown, lang_of(header_value(rheaders, "content-type")) or sniff(body)))
			if cut then
				table.insert(body_children, cut)
			end
		end
		local body_section = ui.node("section", {
			key = "body",
			head = { ui.span("Body", "strong") },
		}, body_children)

		children = { status_row, headers_section, body_section }
	end

	return ui.node("col", { key = "response", role = "postboy.response", gap = "md" }, {
		ui.rule("Response"),
		ui.node("col", { key = "content", gap = "md" }, children),
	})
end

local function legend(): Node
	return ui.node("col", { key = "legend", role = "postboy.legend" }, {
		ui.text({
			ui.span("Tab", "key"),
			ui.span(" next field  ", "dim"),
			ui.span("⇧Tab", "key"),
			ui.span(" previous field  ", "dim"),
			ui.span("⌘⏎", "key"),
			ui.span(" send  ", "dim"),
			ui.span("⌥↑ ⌥↓", "key"),
			ui.span(" change method", "dim"),
		}),
	})
end

function M.render(state: any): BlockView
	return {
		main = ui.node("col", { role = "postboy.main", gap = "lg" }, {
			head_row(state),
			request_view(state),
			response_view(state),
		}),
		dock = ui.node("col", { role = "postboy.dock" }, { legend() }),
	}
end

return M
