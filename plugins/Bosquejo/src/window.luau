--!strict

local KIND = "bosquejo.explorer"
local LINK_SCHEME = "tern-bosquejo://"
local KV_APPEARANCE_KEY = "appearance"
local KV_FAVORITES_KEY = "favorite_folders"
local DEFAULT_BG_STYLE = "theme"
local DEFAULT_DRAWER_STYLE = "solid"
local AUTO_REFRESH_DEBOUNCE_MS = 350
local FOLLOW_DEBOUNCE_MS = 150
local MAX_WIDGET_FAVORITES = 28

type StyleOption = {
	id: string,
	label: string,
	detail: string,
	css: string,
}

type AppearancePrefs = {
	bg_style: string,
	drawer_style: string,
}

type FavoriteFolder = {
	path: string,
	label: string?,
}

type PendingRefresh = {
	all: boolean,
	panes: { [number]: boolean },
	reason: string,
}

type PendingFollow = {
	tab: number,
	dir: string,
}

local BG_STYLES: { StyleOption } = {
	{
		id = "transparent",
		label = "Transparent",
		detail = "Follow Tern window transparency with no extra fill",
		css = table.concat({
			".sf-main[data-surface='plugin.bosquejo.explorer'],",
			".sf-dock[data-surface='plugin.bosquejo.explorer'] {",
			"\tbackground: transparent;",
			"}",
		}, "\n"),
	},
	{
		id = "theme",
		label = "Theme (Default)",
		detail = "Match Tern theme surface background (--bg-3)",
		css = "",
	},
	{
		id = "solid",
		label = "Solid",
		detail = "Fully opaque background even in translucent windows",
		css = table.concat({
			".sf-main[data-surface='plugin.bosquejo.explorer'],",
			".sf-main[data-surface='plugin.bosquejo.explorer'] [data-role~='bq.preview-head'] {",
			"\tbackground: rgb(from var(--bg-3) r g b / 1);",
			"}",
			".sf-dock[data-surface='plugin.bosquejo.explorer'] {",
			"\tbackground: rgb(from var(--bg-2) r g b / 1);",
			"}",
		}, "\n"),
	},
}

local DRAWER_STYLES: { StyleOption } = {
	{
		id = "solid",
		label = "Solid (Default)",
		detail = "Opaque preview drawer, 0 MB backdrop VRAM",
		css = table.concat({
			".sf-layer[data-surface='plugin.bosquejo.explorer'] .sf-overlay.at-side .sf-ov-card {",
			"\tbackdrop-filter: none;",
			"\tbackground: rgb(from var(--bg-3) r g b / 1);",
			"}",
		}, "\n"),
	},
	{
		id = "translucent",
		label = "Translucent",
		detail = "Semi-transparent without blur, 0 MB backdrop VRAM",
		css = table.concat({
			".sf-layer[data-surface='plugin.bosquejo.explorer'] .sf-overlay.at-side .sf-ov-card {",
			"\tbackdrop-filter: none;",
			"\tbackground: color-mix(in srgb, rgb(from var(--bg-3) r g b / 1) 84%, transparent);",
			"}",
		}, "\n"),
	},
	{
		id = "frosted",
		label = "Frosted Blur",
		detail = "CSS blur(12px) frosted drawer (+8 MB VRAM)",
		css = table.concat({
			".sf-layer[data-surface='plugin.bosquejo.explorer'] .sf-overlay.at-side .sf-ov-card {",
			"\tbackdrop-filter: blur(12px);",
			"\tbackground: color-mix(in srgb, rgb(from var(--bg-3) r g b / 1) 74%, transparent);",
			"}",
		}, "\n"),
	},
	{
		id = "liquid-glass",
		label = "Liquid Glass",
		detail = "Tern native glass() refraction over cards (+12 MB VRAM)",
		css = table.concat({
			".sf-layer[data-surface='plugin.bosquejo.explorer'] .sf-overlay.at-side .sf-ov-card {",
			"\tbackdrop-filter: var(--modal-filter);",
			"\tbackground: var(--modal-fill);",
			"}",
		}, "\n"),
	},
}

local VALID_HOW: { [string]: How } = {
	default = "default",
	beside = "beside",
	below = "below",
	split = "split",
	tab = "tab",
	replace = "replace",
	over = "over",
	preview = "preview",
	glimpse = "glimpse",
}

local function trim(text: string?): string
	if type(text) ~= "string" then
		return ""
	end
	return (text:match("^%s*(.-)%s*$")) or ""
end

local function validate_entry_name(name: string): string?
	if name == "" then
		return "Name cannot be empty."
	end
	if name == "." or name == ".." or name:lower() == ".git" then
		return "Name cannot be '.', '..', or '.git'."
	end
	if name:find("[/\\]") ~= nil then
		return "Name cannot contain path separators."
	end
	return nil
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

local function url_decode(text: string): string
	return (text:gsub("%%(%x%x)", function(hex: string)
		local byte = tonumber(hex, 16)
		return if byte then string.char(byte) else ""
	end))
end

local function b64url_encode(raw: string): string
	return tern.base64.encode(raw, { url = true })
end

local function b64url_decode(encoded: string): string?
	local ok, decoded = pcall(tern.base64.decode, url_decode(encoded))
	if ok and type(decoded) == "string" then
		return decoded
	end
	return nil
end

local function decode_link(url: string): (string, { [string]: any })
	local rest = url:sub(#LINK_SCHEME + 1)
	local op, query = rest:match("^([^?]+)%??(.*)$")
	op = op or ""
	query = query or ""
	local p_b64 = query:match("^p=([^&]+)") or query:match("&p=([^&]+)")
	if p_b64 and p_b64 ~= "" then
		local raw = b64url_decode(p_b64)
		if raw then
			local okj, data = pcall(tern.json.decode, raw)
			if okj and type(data) == "table" then
				return op, data
			end
		end
	end
	return op, {}
end

local function is_local_host(cx: WindowCx, host_name: string?): boolean
	local ok_cur, cur = pcall(function()
		return cx.hosts:current()
	end)
	local current_is_local = ok_cur and cur ~= nil and cur.kind == "local"
	if host_name == nil or host_name == "" then
		return current_is_local
	end
	if host_name:lower() == "local" then
		return true
	end
	local ok_list, list = pcall(function()
		return cx.hosts:list()
	end)
	if ok_list and type(list) == "table" then
		for _, host in ipairs(list) do
			if host.name == host_name then
				return host.kind == "local"
			end
		end
	end
	return false
end

local function resolve_pane_dir(info: PaneInfo?): string
	if info == nil then
		return ""
	end
	if type(info.cwd) == "string" and trim(info.cwd) ~= "" then
		return trim(info.cwd)
	end
	if type(info.path) == "string" and trim(info.path) ~= "" then
		local clean_path = trim(info.path)
		if info.kind == "files" then
			return clean_path
		end
		return dirname(clean_path)
	end
	return ""
end

local function resolve_cwd(cx: WindowCx): string
	local focused_id = cx.session:focused()
	if focused_id then
		local info = cx.session:pane(focused_id)
		local dir = resolve_pane_dir(info)
		if dir ~= "" then
			return dir
		end
	end
	for _, pane in ipairs(cx.session:panes()) do
		if type(pane.cwd) == "string" and trim(pane.cwd) ~= "" then
			return trim(pane.cwd)
		end
	end
	for _, pane in ipairs(cx.session:panes()) do
		local dir = resolve_pane_dir(pane)
		if dir ~= "" then
			return dir
		end
	end
	return ""
end

local function clamp_text(text: string, max_len: number): string
	if #text <= max_len then
		return text
	end
	if max_len <= 3 then
		return text:sub(1, max_len)
	end
	local cut = max_len - 3
	while cut > 0 do
		local b = string.byte(text, cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		cut -= 1
	end
	return text:sub(1, cut) .. "…"
end

local function normalize_fav_path(p: string?): string
	local s = trim(p)
	if s == "" then
		return ""
	end
	s = (s:gsub("\\", "/"))
	if s:match("^/+$") then
		return "/"
	end
	if s:match("^[A-Za-z]:/+$") then
		return s:sub(1, 1):upper() .. ":/"
	end
	s = (s:gsub("/+$", ""))
	if s:match("^[A-Za-z]:$") then
		return s:sub(1, 1):upper() .. ":/"
	end
	if s:match("^[a-z]:/") then
		return s:sub(1, 1):upper() .. s:sub(2)
	end
	return s
end

local function fav_path_key(p: string?): string
	local norm = normalize_fav_path(p)
	if norm == "" then
		return ""
	end
	if tern.runtime.os == "windows" then
		return norm:lower()
	end
	return norm
end

local function same_fav_path(a: string?, b: string?): boolean
	local ka = fav_path_key(a)
	if ka == "" then
		return false
	end
	return ka == fav_path_key(b)
end

local function to_os_path(p: string): string
	if tern.runtime.os == "windows" then
		return (p:gsub("/", "\\"))
	end
	return p
end

local function is_abs_path(p: string): boolean
	if p == "" then
		return false
	end
	if p:sub(1, 2) == "//" then
		return p:match("^//[^/]+/[^/]+") ~= nil
	end
	return p:sub(1, 1) == "/" or p:match("^[A-Za-z]:/") ~= nil
end

local function is_valid_local_dir(p: string): (boolean, string)
	local norm = normalize_fav_path(p)
	if norm == "" or not is_abs_path(norm) then
		return false, ""
	end
	local os_p = to_os_path(norm)
	local ok_exists, exists = pcall(tern.fs.exists, os_p)
	if not ok_exists or not exists then
		return false, ""
	end
	local ok_list = pcall(tern.fs.list, os_p)
	if not ok_list then
		return false, ""
	end
	return true, norm
end

local function basename_of(p: string?): string
	local norm = normalize_fav_path(p)
	if norm == "" then
		return ""
	end
	if norm == "/" or norm:match("^[A-Za-z]:/$") then
		return norm
	end
	local base = norm:match("([^/]+)$")
	return base or norm
end

local function fav_label_key(label: string): string
	if tern.runtime.os == "windows" then
		return label:lower()
	end
	return label
end

local function parent_segment_of(p: string): string
	local norm = normalize_fav_path(p)
	if norm == "" or norm == "/" or norm:match("^[A-Za-z]:/$") then
		return ""
	end
	local parent = norm:match("^(.*)/[^/]+$")
	if parent == nil or parent == "" then
		return ""
	end
	if parent:match("^[A-Za-z]:$") then
		return parent
	end
	local seg = parent:match("([^/]+)$")
	return seg or ""
end

local function compact_path(p: string?): string
	local norm = normalize_fav_path(p)
	if norm == "" or #norm <= 56 then
		return norm
	end
	local prefix = ""
	local rest = norm
	local unc = norm:match("^(//[^/]+/[^/]+)/")
	if unc then
		prefix = unc .. "/"
		rest = norm:sub(#prefix + 1)
	elseif norm:match("^[A-Za-z]:/") then
		prefix = norm:sub(1, 3)
		rest = norm:sub(4)
	elseif norm:sub(1, 1) == "/" then
		prefix = "/"
		rest = norm:sub(2)
	end
	local segs: { string } = {}
	for seg in rest:gmatch("[^/]+") do
		segs[#segs + 1] = seg
	end
	if #segs >= 2 then
		local tail = segs[#segs - 1] .. "/" .. segs[#segs]
		if #prefix + 4 + #tail <= 64 then
			return prefix .. "…/" .. tail
		end
	end
	if #segs >= 1 then
		return prefix .. "…/" .. clamp_text(segs[#segs], 44)
	end
	return clamp_text(norm, 56)
end

local function fav_display_label(fav: FavoriteFolder): string
	if type(fav.label) == "string" then
		local lbl = trim(fav.label)
		if lbl ~= "" then
			return lbl
		end
	end
	local base = basename_of(fav.path)
	return if base ~= "" then base else fav.path
end

local function find_fav_index(list: { FavoriteFolder }, path: string?): number?
	local key = fav_path_key(path)
	if key == "" then
		return nil
	end
	for i, fav in ipairs(list) do
		if fav_path_key(fav.path) == key then
			return i
		end
	end
	return nil
end

local function sanitize_favorites(raw: any): { FavoriteFolder }
	local clean: { FavoriteFolder } = {}
	local seen: { [string]: boolean } = {}
	if type(raw) ~= "table" then
		return clean
	end
	for _, entry in ipairs(raw) do
		if type(entry) == "table" and type(entry.path) == "string" then
			local norm = normalize_fav_path(entry.path)
			if norm ~= "" and is_abs_path(norm) then
				local key = fav_path_key(norm)
				if key ~= "" and not seen[key] then
					seen[key] = true
					local lbl: string? = nil
					if type(entry.label) == "string" then
						local t = trim(entry.label)
						if t ~= "" and t ~= basename_of(norm) then
							lbl = t
						end
					end
					if lbl ~= nil then
						clean[#clean + 1] = { path = norm, label = lbl }
					else
						clean[#clean + 1] = { path = norm }
					end
				end
			end
		end
	end
	return clean
end

local function load_favorites(): { FavoriteFolder }
	local ok, stored = pcall(tern.kv.get, KV_FAVORITES_KEY)
	if not ok then
		return {}
	end
	return sanitize_favorites(stored)
end

local favorites_cache: { FavoriteFolder } = load_favorites()
local active_dir_cache: string = ""

local function open_bosquejo(cx: WindowCx, dir: string?, how: How?)
	if not is_local_host(cx, nil) then
		cx:toast("error", "Bosquejo only supports local folders")
		return
	end
	local target = trim(dir)
	local args: { string } = if target ~= "" then { target } else {}
	local pane = if how ~= nil then cx:new_block(KIND, args, how) else cx:new_block(KIND, args)
	if pane == nil then
		cx:toast("error", "Bosquejo", "Bosquejo isn't loaded on this host.")
	end
end

local function send_block_action(cx: WindowCx, pane_id: number, act: string, value: any)
	pcall(function()
		cx.session:event(pane_id, { ev = "action", act = act, value = value })
	end)
end

local function broadcast_sync_favorites(cx: WindowCx, list: { FavoriteFolder })
	local encoded = b64url_encode(tern.json.encode(tern.json.array(list)))
	for _, p in ipairs(cx.session:panes()) do
		if p.block == KIND then
			send_block_action(cx, p.pane, "sync-favorites", encoded)
		end
	end
end

local function save_favorites(cx: WindowCx?, list: { FavoriteFolder }): (boolean, string?)
	local clean = sanitize_favorites(list)
	local ok, err = pcall(tern.kv.set, KV_FAVORITES_KEY, tern.json.array(clean))
	favorites_cache = clean
	pcall(tern.chrome.refresh)
	if cx ~= nil then
		broadcast_sync_favorites(cx, clean)
	end
	if ok then
		return true, nil
	end
	return false, tostring(err)
end

local function open_terminal_tab(cx: WindowCx, dir: string)
	local clean = trim(dir)
	local spec: TabSpec = if clean ~= "" then { cwd = clean } else {}
	local ok, tab_id, err = pcall(function()
		return cx.layout:tab(spec)
	end)
	if not ok then
		cx:toast("error", "Could not open terminal", tostring(tab_id):sub(1, 200))
	elseif not tab_id then
		cx:toast("error", "Could not open terminal", tostring(err or "unknown error"):sub(1, 200))
	end
end

local function open_in_files(cx: WindowCx, dir: string)
	if not is_local_host(cx, nil) then
		cx:toast("error", "Bosquejo only supports local folders")
		return
	end
	local ok_dir, norm = is_valid_local_dir(dir)
	if not ok_dir then
		cx:toast("error", "Folder not found", if trim(dir) ~= "" then trim(dir) else "Invalid folder path.")
		return
	end
	cx:open(to_os_path(norm))
end

local function open_favorite_shell(cx: WindowCx, dir: string)
	if not is_local_host(cx, nil) then
		cx:toast("error", "Bosquejo only supports local folders")
		return
	end
	local ok_dir, norm = is_valid_local_dir(dir)
	if not ok_dir then
		cx:toast("error", "Folder not found", if trim(dir) ~= "" then trim(dir) else "Invalid folder path.")
		return
	end
	open_terminal_tab(cx, to_os_path(norm))
end

local function open_or_focus_bosquejo(cx: WindowCx, dir: string)
	if not is_local_host(cx, nil) then
		cx:toast("error", "Bosquejo only supports local folders")
		return
	end
	local ok_dir, norm = is_valid_local_dir(dir)
	if not ok_dir then
		cx:toast("error", "Folder not found", if trim(dir) ~= "" then trim(dir) else "Invalid folder path.")
		return
	end
	local focused_id = cx.session:focused()
	local focused_info = if focused_id ~= nil then cx.session:pane(focused_id) else nil
	local focused_tab = if focused_info ~= nil then focused_info.tab else nil
	local target_pane: number? = nil
	for _, p in ipairs(cx.session:panes()) do
		if p.block == KIND and not p.parked then
			if focused_tab ~= nil then
				if p.tab == focused_tab then
					target_pane = p.pane
					break
				end
			else
				target_pane = p.pane
				break
			end
		end
	end
	if target_pane ~= nil then
		send_block_action(cx, target_pane, "set-root", norm)
		pcall(function()
			cx.layout:focus(target_pane)
		end)
	else
		open_bosquejo(cx, to_os_path(norm), "beside")
	end
end

local function toggle_favorite_folder(cx: WindowCx, dir: string, host_name: string?): boolean
	if not is_local_host(cx, host_name) then
		cx:toast("error", "Bosquejo only supports local folders")
		return false
	end
	local raw = trim(dir)
	if raw == "" then
		cx:toast("info", "Bosquejo", "No local folder focused.")
		return false
	end
	local list = load_favorites()
	local idx = find_fav_index(list, raw)
	if idx ~= nil then
		local removed = table.remove(list, idx)
		local ok_save, save_err = save_favorites(cx, list)
		local name = if removed ~= nil then fav_display_label(removed) else basename_of(raw)
		if ok_save then
			cx:toast("info", "Removed from Favorites", name)
		else
			cx:toast("warning", "Bosquejo", "Removed from Favorites (failed to save: " .. tostring(save_err) .. ")")
		end
		return true
	end
	local ok_dir, norm = is_valid_local_dir(raw)
	if not ok_dir then
		cx:toast("error", "Folder not found", raw)
		return false
	end
	list[#list + 1] = { path = norm }
	local ok_save, save_err = save_favorites(cx, list)
	if ok_save then
		cx:toast("info", "Added to Favorites", basename_of(norm))
	else
		cx:toast("warning", "Bosquejo", "Added to Favorites (failed to save: " .. tostring(save_err) .. ")")
	end
	return true
end

local function add_favorite_folder(cx: WindowCx, dir: string): boolean
	if not is_local_host(cx, nil) then
		cx:toast("error", "Bosquejo only supports local folders")
		return false
	end
	local raw = trim(dir)
	local ok_dir, norm = is_valid_local_dir(raw)
	if not ok_dir then
		cx:toast("error", "Folder not found", if raw ~= "" then raw else "Invalid folder path.")
		return false
	end
	local list = load_favorites()
	if find_fav_index(list, norm) ~= nil then
		cx:toast("info", "Already in Favorites", basename_of(norm))
		return false
	end
	list[#list + 1] = { path = norm }
	local ok_save, save_err = save_favorites(cx, list)
	if ok_save then
		cx:toast("info", "Added to Favorites", basename_of(norm))
	else
		cx:toast("warning", "Bosquejo", "Added to Favorites (failed to save: " .. tostring(save_err) .. ")")
	end
	return true
end

local function remove_favorite_folder(cx: WindowCx, path: string)
	local list = load_favorites()
	local idx = find_fav_index(list, path)
	if idx == nil then
		return
	end
	local removed = table.remove(list, idx)
	local ok_save, save_err = save_favorites(cx, list)
	local name = if removed ~= nil then fav_display_label(removed) else basename_of(path)
	if ok_save then
		cx:toast("info", "Removed from Favorites", name)
	else
		cx:toast("warning", "Bosquejo", "Removed from Favorites (failed to save: " .. tostring(save_err) .. ")")
	end
end

local function move_favorite_to_top(cx: WindowCx, path: string)
	local list = load_favorites()
	local idx = find_fav_index(list, path)
	if idx == nil then
		return
	end
	if idx == 1 then
		cx:toast("info", "Favorites", fav_display_label(list[1]) .. " is already at the top.")
		return
	end
	local item = table.remove(list, idx)
	if item ~= nil then
		table.insert(list, 1, item)
		local ok_save, save_err = save_favorites(cx, list)
		if ok_save then
			cx:toast("info", "Moved to top", fav_display_label(item))
		else
			cx:toast("warning", "Bosquejo", "Moved to top (failed to save: " .. tostring(save_err) .. ")")
		end
	end
end

local function prompt_rename_favorite(cx: WindowCx, path: string)
	local list = load_favorites()
	local idx = find_fav_index(list, path)
	if idx == nil then
		return
	end
	local fav = list[idx]
	local current_label = if type(fav.label) == "string" then fav.label else ""
	cx:prompt({
		value = current_label,
		placeholder = "Alias (leave empty to use folder name)…",
		icon = "pen",
		action = "Save",
	}):next(function(val: string?, _err: string?, cx2: WindowCx?)
		if val == nil or cx2 == nil then
			return
		end
		local list2 = load_favorites()
		local idx2 = find_fav_index(list2, fav.path)
		if idx2 == nil then
			return
		end
		local trimmed = trim(val)
		local base = basename_of(list2[idx2].path)
		if trimmed == "" or trimmed == base then
			list2[idx2].label = nil
		else
			list2[idx2].label = trimmed
		end
		local ok_save, save_err = save_favorites(cx2, list2)
		if ok_save then
			cx2:toast("info", "Favorite renamed", fav_display_label(list2[idx2]))
		else
			cx2:toast("warning", "Bosquejo", "Favorite renamed (failed to save: " .. tostring(save_err) .. ")")
		end
	end)
end

local function prompt_add_favorite_by_path(cx: WindowCx, default_path: string?)
	cx:prompt({
		value = trim(default_path),
		placeholder = "Absolute folder path…",
		icon = "folder-plus",
		action = "Add",
	}):next(function(val: string?, _err: string?, cx2: WindowCx?)
		if val == nil or cx2 == nil then
			return
		end
		local raw = trim(val)
		if raw == "" then
			return
		end
		add_favorite_folder(cx2, raw)
	end)
end

local function open_favorite_actions_picker(cx: WindowCx, fav: FavoriteFolder, manage_mode: boolean)
	local label = fav_display_label(fav)
	local os_path = to_os_path(fav.path)
	local items: { PickItem }
	if manage_mode then
		items = {
			{ id = "rename", label = "Rename alias…", detail = label, icon = "pen" },
			{ id = "top", label = "Move to top", detail = "Pin first in Places and pickers", icon = "arrow-up" },
			{ id = "files", label = "Open in Files", detail = compact_path(fav.path), icon = "folder-open" },
			{ id = "bosquejo", label = "Open in Bosquejo", detail = compact_path(fav.path), icon = "layers" },
			{ id = "shell", label = "Open Shell Tab", detail = compact_path(fav.path), icon = "terminal" },
			{ id = "remove", label = "Remove from Favorites", detail = compact_path(fav.path), icon = "trash" },
		}
	else
		items = {
			{ id = "files", label = "Open in Files", detail = compact_path(fav.path), icon = "folder-open" },
			{ id = "bosquejo", label = "Open in Bosquejo", detail = compact_path(fav.path), icon = "layers" },
			{ id = "shell", label = "Open Shell Tab", detail = compact_path(fav.path), icon = "terminal" },
			{ id = "copy", label = "Copy path", detail = os_path, icon = "copy" },
			{ id = "rename", label = "Rename alias…", detail = label, icon = "pen" },
			{ id = "top", label = "Move to top", detail = "Pin first in Places and pickers", icon = "arrow-up" },
			{ id = "remove", label = "Remove from Favorites", detail = compact_path(fav.path), icon = "trash" },
		}
	end
	cx:pick({
		items = items,
		placeholder = if manage_mode then (label .. " — Manage…") else (label .. " — Open in…"),
		icon = "compass",
		action = "Run",
	}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
		if picked == nil or cx2 == nil then
			return
		end
		local act = if type(picked.id) == "string" then picked.id else ""
		if act == "files" then
			open_in_files(cx2, fav.path)
		elseif act == "bosquejo" then
			open_or_focus_bosquejo(cx2, fav.path)
		elseif act == "shell" then
			open_favorite_shell(cx2, fav.path)
		elseif act == "copy" then
			cx2:copy(os_path)
			cx2:toast("info", "Copied path", os_path)
		elseif act == "rename" then
			prompt_rename_favorite(cx2, fav.path)
		elseif act == "top" then
			move_favorite_to_top(cx2, fav.path)
		elseif act == "remove" then
			remove_favorite_folder(cx2, fav.path)
		end
	end)
end

local function open_manage_favorites_picker(cx: WindowCx, current_dir: string?)
	favorites_cache = load_favorites()
	local cur_dir = normalize_fav_path(current_dir)
	if cur_dir == "" then
		cur_dir = normalize_fav_path(resolve_cwd(cx))
	end
	if cur_dir == "" then
		cur_dir = active_dir_cache
	end
	local items: { PickItem } = {}
	if cur_dir ~= "" and find_fav_index(favorites_cache, cur_dir) == nil then
		items[#items + 1] = {
			id = "__add_current__",
			label = "Add current folder…",
			detail = compact_path(cur_dir),
			icon = "folder-plus",
			group = "Add",
		}
	end
	items[#items + 1] = {
		id = "__add_path__",
		label = "Add folder by path…",
		detail = "Enter an absolute local folder path",
		icon = "folder-plus",
		group = "Add",
	}
	for _, fav in ipairs(favorites_cache) do
		items[#items + 1] = {
			id = "__fav__:" .. fav.path,
			label = fav_display_label(fav),
			detail = compact_path(fav.path),
			icon = "sparkle",
			group = "Favorites",
			current = if cur_dir ~= "" and same_fav_path(fav.path, cur_dir) then true else nil,
		}
	end
	cx:pick({
		items = items,
		placeholder = "Manage favorite folders…",
		icon = "compass",
		action = "Select",
	}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
		if picked == nil or cx2 == nil then
			return
		end
		local picked_id = if type(picked.id) == "string" then picked.id else ""
		if picked_id == "__add_current__" then
			add_favorite_folder(cx2, cur_dir)
		elseif picked_id == "__add_path__" then
			prompt_add_favorite_by_path(cx2, nil)
		elseif picked_id:sub(1, 8) == "__fav__:" then
			local target_path = picked_id:sub(9)
			local list = load_favorites()
			local idx = find_fav_index(list, target_path)
			local fav: FavoriteFolder = if idx ~= nil then list[idx] else { path = target_path }
			open_favorite_actions_picker(cx2, fav, true)
		end
	end)
end

local function open_favorites_launcher_picker(cx: WindowCx)
	favorites_cache = load_favorites()
	local cur_dir = normalize_fav_path(resolve_cwd(cx))
	if cur_dir == "" then
		cur_dir = active_dir_cache
	end
	local items: { PickItem } = {}
	for _, fav in ipairs(favorites_cache) do
		items[#items + 1] = {
			id = "__fav__:" .. fav.path,
			label = fav_display_label(fav),
			detail = compact_path(fav.path),
			icon = "sparkle",
			group = "Favorites",
			current = if cur_dir ~= "" and same_fav_path(fav.path, cur_dir) then true else nil,
		}
	end
	if cur_dir ~= "" then
		local is_fav = find_fav_index(favorites_cache, cur_dir) ~= nil
		items[#items + 1] = {
			id = "__toggle_current__",
			label = if is_fav
				then ('Remove "' .. basename_of(cur_dir) .. '" from Favorites')
				else ('Add "' .. basename_of(cur_dir) .. '" to Favorites'),
			detail = compact_path(cur_dir),
			icon = if is_fav then "sparkle" else "folder-plus",
			group = "Current folder",
		}
	end
	if #favorites_cache == 0 then
		items[#items + 1] = {
			id = "__add_path__",
			label = "Add folder by path…",
			detail = "Enter an absolute local folder path",
			icon = "folder-plus",
			group = "Actions",
		}
	end
	items[#items + 1] = {
		id = "__manage__",
		label = "Manage favorite folders…",
		detail = "Add path, rename alias, reorder, or remove",
		icon = "compass",
		group = "Actions",
	}
	cx:pick({
		items = items,
		placeholder = "Favorite folders…",
		icon = "compass",
		action = "Select",
	}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
		if picked == nil or cx2 == nil then
			return
		end
		local picked_id = if type(picked.id) == "string" then picked.id else ""
		if picked_id:sub(1, 8) == "__fav__:" then
			local target_path = picked_id:sub(9)
			local list = load_favorites()
			local idx = find_fav_index(list, target_path)
			local fav: FavoriteFolder = if idx ~= nil then list[idx] else { path = target_path }
			open_favorite_actions_picker(cx2, fav, false)
		elseif picked_id == "__toggle_current__" then
			toggle_favorite_folder(cx2, cur_dir, nil)
		elseif picked_id == "__add_path__" then
			prompt_add_favorite_by_path(cx2, nil)
		elseif picked_id == "__manage__" then
			open_manage_favorites_picker(cx2, cur_dir)
		end
	end)
end

local refresh_timer: TimerHandle? = nil
local pending_refresh: PendingRefresh? = nil
local follow_timer: TimerHandle? = nil
local pending_follow: PendingFollow? = nil

local function cancel_refresh_timer()
	if refresh_timer ~= nil then
		local handle = refresh_timer
		refresh_timer = nil
		pcall(function()
			handle:cancel()
		end)
	end
end

local function cancel_follow_timer()
	if follow_timer ~= nil then
		local handle = follow_timer
		follow_timer = nil
		pcall(function()
			handle:cancel()
		end)
	end
end

local function schedule_follow(tab_id: number, dir: string)
	local clean = trim(dir)
	if clean == "" then
		return
	end
	cancel_follow_timer()
	pending_follow = { tab = tab_id, dir = clean }
	follow_timer = tern.timer(FOLLOW_DEBOUNCE_MS, function(cx: WindowCx?)
		follow_timer = nil
		local req = pending_follow
		pending_follow = nil
		if req == nil or cx == nil then
			return
		end
		for _, p in ipairs(cx.session:panes()) do
			if p.block == KIND and p.tab == req.tab and not p.parked then
				send_block_action(cx, p.pane, "follow-dir", req.dir)
			end
		end
	end)
end

local function schedule_auto_refresh(target_pane: number?, reason: string)
	local req: PendingRefresh
	if pending_refresh == nil then
		req = { all = false, panes = {}, reason = reason }
		pending_refresh = req
	else
		req = pending_refresh
		if reason ~= "focus" or req.reason == "focus" then
			req.reason = reason
		end
	end

	if target_pane == nil then
		req.all = true
	else
		req.panes[target_pane] = true
	end

	cancel_refresh_timer()
	refresh_timer = tern.timer(AUTO_REFRESH_DEBOUNCE_MS, function(cx: WindowCx?)
		refresh_timer = nil
		local current = pending_refresh
		pending_refresh = nil
		if current == nil or cx == nil then
			return
		end
		for _, p in ipairs(cx.session:panes()) do
			if p.block == KIND and (current.all or current.panes[p.pane]) then
				send_block_action(cx, p.pane, "auto-refresh", current.reason)
			end
		end
	end)
end

local function find_style(options: { StyleOption }, id: string?, fallback_id: string): StyleOption
	if type(id) == "string" then
		for _, opt in ipairs(options) do
			if opt.id == id then
				return opt
			end
		end
	end
	for _, opt in ipairs(options) do
		if opt.id == fallback_id then
			return opt
		end
	end
	return options[1]
end

local function load_appearance(): AppearancePrefs
	local bg_id: string? = nil
	local drawer_id: string? = nil
	local ok, stored = pcall(tern.kv.get, KV_APPEARANCE_KEY)
	if ok and type(stored) == "table" then
		if type(stored.bg_style) == "string" then
			bg_id = stored.bg_style
		end
		if type(stored.drawer_style) == "string" then
			drawer_id = stored.drawer_style
		end
	end
	return {
		bg_style = find_style(BG_STYLES, bg_id, DEFAULT_BG_STYLE).id,
		drawer_style = find_style(DRAWER_STYLES, drawer_id, DEFAULT_DRAWER_STYLE).id,
	}
end

local function apply_appearance(prefs: AppearancePrefs)
	local bg = find_style(BG_STYLES, prefs.bg_style, DEFAULT_BG_STYLE)
	local drawer = find_style(DRAWER_STYLES, prefs.drawer_style, DEFAULT_DRAWER_STYLE)
	local parts: { string } = {}
	if bg.css ~= "" then
		parts[#parts + 1] = bg.css
	end
	if drawer.css ~= "" then
		parts[#parts + 1] = drawer.css
	end
	pcall(tern.css, "appearance", table.concat(parts, "\n"))
end

local function broadcast_sync_appearance(cx: WindowCx, prefs: AppearancePrefs)
	local payload = prefs.bg_style .. "|" .. prefs.drawer_style
	for _, p in ipairs(cx.session:panes()) do
		if p.block == KIND then
			send_block_action(cx, p.pane, "sync-appearance", payload)
		end
	end
end

local function open_style_picker(
	cx: WindowCx,
	title: string,
	options: { StyleOption },
	current_id: string,
	on_pick: (prefs: AppearancePrefs, opt: StyleOption) -> string
)
	local items: { PickItem } = {}
	for _, opt in ipairs(options) do
		items[#items + 1] = {
			id = opt.id,
			label = opt.label,
			detail = opt.detail,
			icon = "layers",
			current = opt.id == current_id,
		}
	end
	cx:pick({
		items = items,
		placeholder = title,
		icon = "layers",
		action = "Apply",
	}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
		if picked == nil or cx2 == nil then
			return
		end
		local picked_id = if type(picked.id) == "string" then picked.id else nil
		if picked_id == nil then
			return
		end
		for _, opt in ipairs(options) do
			if opt.id == picked_id then
				local prefs = load_appearance()
				local message = on_pick(prefs, opt)
				local ok_save, save_err = pcall(tern.kv.set, KV_APPEARANCE_KEY, prefs)
				apply_appearance(prefs)
				broadcast_sync_appearance(cx2, prefs)
				if ok_save then
					cx2:toast("info", "Bosquejo", message)
				else
					cx2:toast("warning", "Bosquejo", message .. " (failed to save: " .. tostring(save_err) .. ")")
				end
				return
			end
		end
	end)
end

local function open_bg_style_picker(cx: WindowCx)
	local prefs = load_appearance()
	open_style_picker(cx, "Bosquejo: Background Style…", BG_STYLES, prefs.bg_style, function(next_prefs: AppearancePrefs, opt: StyleOption): string
		next_prefs.bg_style = opt.id
		return "Background style: " .. opt.label
	end)
end

local function open_drawer_style_picker(cx: WindowCx)
	local prefs = load_appearance()
	open_style_picker(cx, "Bosquejo: Preview Drawer Style…", DRAWER_STYLES, prefs.drawer_style, function(next_prefs: AppearancePrefs, opt: StyleOption): string
		next_prefs.drawer_style = opt.id
		return "Preview drawer style: " .. opt.label
	end)
end

apply_appearance(load_appearance())

tern.command({
	id = "open",
	title = "Open Bosquejo",
	icon = "layers",
	group = "Files",
	run = function(cx: WindowCx)
		open_bosquejo(cx, resolve_cwd(cx), nil)
	end,
})

tern.command({
	id = "open-beside",
	title = "Open Bosquejo Beside",
	icon = "layers",
	group = "Files",
	run = function(cx: WindowCx)
		open_bosquejo(cx, resolve_cwd(cx), "beside")
	end,
})

tern.command({
	id = "background-style",
	title = "Bosquejo: Background Style…",
	icon = "layers",
	group = "Bosquejo",
	run = open_bg_style_picker,
})

tern.command({
	id = "drawer-style",
	title = "Bosquejo: Preview Drawer Style…",
	icon = "layers",
	group = "Bosquejo",
	run = open_drawer_style_picker,
})

tern.command({
	id = "favorites",
	title = "Bosquejo: Favorite Folders…",
	icon = "compass",
	group = "Bosquejo",
	keys = { "ctrl+alt+p" },
	run = open_favorites_launcher_picker,
})

tern.command({
	id = "toggle-favorite",
	title = "Bosquejo: Toggle Favorite Current Folder",
	icon = "sparkle",
	group = "Bosquejo",
	run = function(cx: WindowCx)
		if not is_local_host(cx, nil) then
			cx:toast("error", "Bosquejo only supports local folders")
			return
		end
		local cur_dir = resolve_cwd(cx)
		if cur_dir == "" then
			cur_dir = active_dir_cache
		end
		toggle_favorite_folder(cx, cur_dir, nil)
	end,
})

tern.command({
	id = "manage-favorites",
	title = "Bosquejo: Manage Favorite Folders…",
	icon = "compass",
	group = "Bosquejo",
	run = function(cx: WindowCx)
		open_manage_favorites_picker(cx, resolve_cwd(cx))
	end,
})

tern.files.button({
	id = "bosquejo-open",
	title = "Open in Bosquejo",
	icon = "layers",
	run = function(files: FilesInfo, cx: WindowCx)
		if not is_local_host(cx, files.host) then
			cx:toast("error", "Bosquejo only supports local folders")
			return
		end
		local root = trim(files.root)
		if root == "" then
			cx:toast("info", "Bosquejo", "Open a folder in Files first.")
			return
		end
		open_bosquejo(cx, root, "beside")
	end,
})

tern.files.button({
	id = "bosquejo-favorites",
	title = "Favorite folders",
	icon = "sparkle",
	run = function(files: FilesInfo, cx: WindowCx)
		if not is_local_host(cx, files.host) then
			cx:toast("error", "Bosquejo only supports local folders")
			return
		end
		favorites_cache = load_favorites()
		local root = trim(files.root)
		local items: { PickItem } = {}
		if root ~= "" then
			local is_fav = find_fav_index(favorites_cache, root) ~= nil
			items[#items + 1] = {
				id = "__toggle_current__",
				label = if is_fav
					then ('Remove "' .. basename_of(root) .. '" from Favorites')
					else ('Add "' .. basename_of(root) .. '" to Favorites'),
				detail = compact_path(root),
				icon = if is_fav then "sparkle" else "folder-plus",
				group = "Current folder",
			}
		end
		for _, fav in ipairs(favorites_cache) do
			items[#items + 1] = {
				id = "__fav__:" .. fav.path,
				label = fav_display_label(fav),
				detail = compact_path(fav.path),
				icon = "sparkle",
				group = "Favorites",
				current = if root ~= "" and same_fav_path(fav.path, root) then true else nil,
			}
		end
		items[#items + 1] = {
			id = "__manage__",
			label = "Manage favorite folders…",
			detail = "Add path, rename alias, reorder, or remove",
			icon = "compass",
			group = "Actions",
		}
		cx:pick({
			items = items,
			placeholder = "Favorite folders…",
			icon = "sparkle",
			action = "Open",
		}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
			if picked == nil or cx2 == nil then
				return
			end
			local picked_id = if type(picked.id) == "string" then picked.id else ""
			if picked_id == "__toggle_current__" then
				toggle_favorite_folder(cx2, root, files.host)
			elseif picked_id:sub(1, 8) == "__fav__:" then
				open_in_files(cx2, picked_id:sub(9))
			elseif picked_id == "__manage__" then
				open_manage_favorites_picker(cx2, root)
			end
		end)
	end,
})

tern.chrome.widget("places", {
	name = "Places",
	description = "Favorite folders for Files, Shell, and Bosquejo",
	icon = "compass",
	render = function(pane: StatusPaneInfo?): WidgetView?
		local cur_raw = ""
		if pane ~= nil and type(pane.cwd) == "string" and trim(pane.cwd) ~= "" then
			cur_raw = pane.cwd
		elseif pane ~= nil then
			cur_raw = resolve_pane_dir(pane)
		end
		if cur_raw == "" then
			cur_raw = active_dir_cache
		end
		local cur_dir = normalize_fav_path(cur_raw)
		local rows: { WidgetCardRow } = {}
		if cur_dir ~= "" then
			local cur_is_fav = find_fav_index(favorites_cache, cur_dir) ~= nil
			local cur_base = basename_of(cur_dir)
			if cur_base == "" then
				cur_base = cur_dir
			end
			rows[#rows + 1] = {
				id = "current",
				label = "Current",
				text = clamp_text(cur_base, 18),
				actions = {
					{
						id = if cur_is_fav then "unfavorite" else "favorite",
						label = if cur_is_fav then "Unfavorite" else "Favorite",
						selected = cur_is_fav,
					},
				},
			}
		else
			rows[#rows + 1] = {
				id = "current",
				label = "Current",
				text = "No local folder focused",
				tone = "muted",
			}
		end

		local count = #favorites_cache
		rows[#rows + 1] = {
			heading = true,
			text = "Favorites",
			label = if count > 0 then tostring(count) else nil,
		}

		if count == 0 then
			rows[#rows + 1] = {
				id = "empty",
				text = "No favorite folders yet",
				tone = "muted",
			}
		else
			local label_counts: { [string]: number } = {}
			for _, fav in ipairs(favorites_cache) do
				local k = fav_label_key(fav_display_label(fav))
				label_counts[k] = (label_counts[k] or 0) + 1
			end
			local cap = math.min(count, MAX_WIDGET_FAVORITES)
			for i = 1, cap do
				local fav = favorites_cache[i]
				local base_label = fav_display_label(fav)
				local display = base_label
				local has_alias = type(fav.label) == "string" and trim(fav.label) ~= ""
				if not has_alias and (label_counts[fav_label_key(base_label)] or 0) > 1 then
					local parent = parent_segment_of(fav.path)
					if parent ~= "" then
						display = parent .. "/" .. base_label
					end
				end
				local row_text = clamp_text(display, 18)
				if row_text == "" then
					row_text = clamp_text(fav.path, 18)
				end
				rows[#rows + 1] = {
					id = "fav:" .. tostring(i),
					text = row_text,
					tone = if cur_dir ~= "" and same_fav_path(fav.path, cur_dir) then "accent" else nil,
					actions = {
						{ id = "files", label = "Files" },
						{ id = "shell", label = "Shell" },
						{ id = "bosquejo", label = "Bosquejo" },
					},
				}
			end
			if count > MAX_WIDGET_FAVORITES then
				rows[#rows + 1] = {
					id = "more",
					text = "+" .. tostring(count - MAX_WIDGET_FAVORITES) .. " more in palette",
					tone = "muted",
				}
			end
		end

		rows[#rows + 1] = {
			id = "manage",
			text = "Add, alias, reorder",
			tone = "muted",
			actions = {
				{ id = "open-manage", label = "Manage…" },
			},
		}

		return {
			text = if count > 0 then ("Places " .. tostring(count)) else "Places",
			icon = "compass",
			card = rows,
		}
	end,
})

tern.on("widget_action", function(ev: any, cx: WindowCx): boolean?
	if type(ev) ~= "table" or ev.widget ~= "places" then
		return nil
	end
	if ev.row == "current" then
		if ev.act == "favorite" or ev.act == "unfavorite" then
			local cur_dir = resolve_cwd(cx)
			if cur_dir == "" then
				cur_dir = active_dir_cache
			end
			toggle_favorite_folder(cx, cur_dir, nil)
		end
		return true
	end
	if ev.row == "manage" then
		if ev.act == "open-manage" then
			open_manage_favorites_picker(cx, resolve_cwd(cx))
		end
		return true
	end
	local idx_str = if type(ev.row) == "string" then ev.row:match("^fav:(%d+)$") else nil
	if idx_str ~= nil then
		local idx = tonumber(idx_str)
		local fav = if idx ~= nil then favorites_cache[idx] else nil
		if fav == nil then
			pcall(tern.chrome.refresh)
			return true
		end
		if ev.act == "files" then
			open_in_files(cx, fav.path)
		elseif ev.act == "shell" then
			open_favorite_shell(cx, fav.path)
		elseif ev.act == "bosquejo" then
			open_or_focus_bosquejo(cx, fav.path)
		end
		return true
	end
	return true
end)

tern.route.link(function(link: LinkRequest, cx: WindowCx): RouteDecision?
	if link.url:sub(1, #LINK_SCHEME) ~= LINK_SCHEME then
		return nil
	end

	local op, data = decode_link(link.url)
	local pane_id = if type(data.block_pane) == "number" then data.block_pane else link.pane

	if op == "open_file" then
		local path = trim(data.path)
		if path ~= "" then
			local how: How = if type(data.how) == "string" and VALID_HOW[data.how] then VALID_HOW[data.how] else "beside"
			cx:open(path, how)
		end
	elseif op == "open_terminal" then
		open_terminal_tab(cx, trim(data.dir))
	elseif op == "prompt_rename" then
		local rel_path = if type(data.rel_path) == "string" then data.rel_path else ""
		if rel_path == "" then
			return { handled = true }
		end
		local current_name = if type(data.name) == "string" then data.name else ""
		cx:prompt({
			value = current_name,
			placeholder = "New name…",
			icon = "pen",
			action = "Rename",
		}):next(function(val: string?, _err: string?, cx2: WindowCx?)
			if val == nil or cx2 == nil then
				return
			end
			local trimmed = trim(val)
			if trimmed == "" or trimmed == current_name then
				return
			end
			if trimmed == "." or trimmed == ".." or trimmed:find("[/\\]") ~= nil then
				cx2:toast("error", "Invalid name", "Name cannot contain path separators.")
				return
			end
			local encoded = b64url_encode(tern.json.encode({
				rel_path = rel_path,
				new_name = trimmed,
			}))
			send_block_action(cx2, pane_id, "apply-rename", encoded)
		end)
	elseif op == "prompt_create_file" then
		local dir = if type(data.dir) == "string" then data.dir else ""
		cx:prompt({
			value = "",
			placeholder = "New file name…",
			icon = "file-plus",
			action = "Create",
		}):next(function(val: string?, _err: string?, cx2: WindowCx?)
			if val == nil or cx2 == nil then
				return
			end
			local trimmed = trim(val)
			local err_msg = validate_entry_name(trimmed)
			if err_msg ~= nil then
				cx2:toast("error", "Invalid name", err_msg)
				return
			end
			local encoded = b64url_encode(tern.json.encode({
				dir = dir,
				name = trimmed,
			}))
			send_block_action(cx2, pane_id, "apply-create-file", encoded)
		end)
	elseif op == "prompt_create_dir" then
		local dir = if type(data.dir) == "string" then data.dir else ""
		cx:prompt({
			value = "",
			placeholder = "New folder name…",
			icon = "folder-plus",
			action = "Create",
		}):next(function(val: string?, _err: string?, cx2: WindowCx?)
			if val == nil or cx2 == nil then
				return
			end
			local trimmed = trim(val)
			local err_msg = validate_entry_name(trimmed)
			if err_msg ~= nil then
				cx2:toast("error", "Invalid name", err_msg)
				return
			end
			local encoded = b64url_encode(tern.json.encode({
				dir = dir,
				name = trimmed,
			}))
			send_block_action(cx2, pane_id, "apply-create-dir", encoded)
		end)
	elseif op == "pick_folder" then
		favorites_cache = load_favorites()
		local dirs = if type(data.dirs) == "table" then data.dirs else {}
		local parents = if type(data.parents) == "table" then data.parents else {}
		local root_path = trim(data.root)
		local root_name = trim(data.root_name)
		if root_name == "" then
			root_name = "root"
		end
		local current = if type(data.current) == "string" then data.current else nil
		local items: { PickItem } = {}
		local function append_dir_item(entry: any, group_name: string)
			local dpath = entry.path
			local label = if dpath == "" then (root_name .. " (root)") else dpath
			local parts: { string } = {}
			if type(entry.totalFiles) == "number" then
				local unit = if entry.totalFiles == 1 then "file" else "files"
				parts[#parts + 1] = tostring(entry.totalFiles) .. " " .. unit
			end
			if type(entry.dirtyCount) == "number" and entry.dirtyCount > 0 then
				parts[#parts + 1] = tostring(entry.dirtyCount) .. " changed"
			end
			items[#items + 1] = {
				id = dpath,
				label = label,
				detail = if #parts > 0 then table.concat(parts, " · ") else nil,
				icon = "folder",
				group = group_name,
				current = if current ~= nil then dpath == current else nil,
			}
		end
		for _, entry in ipairs(dirs) do
			if type(entry) == "table" and entry.path == "" then
				append_dir_item(entry, "Current")
			end
		end
		for _, fav in ipairs(favorites_cache) do
			items[#items + 1] = {
				id = "__root__:" .. fav.path,
				label = fav_display_label(fav),
				detail = compact_path(fav.path),
				icon = "sparkle",
				group = "Favorites",
				current = if root_path ~= "" and same_fav_path(fav.path, root_path) then true else nil,
			}
		end
		for _, p in ipairs(parents) do
			if type(p) == "table" and type(p.path) == "string" and p.path ~= "" then
				local up = if type(p.up) == "number" and p.up >= 1 then math.floor(p.up) else 1
				local pname = if type(p.name) == "string" and p.name ~= "" then p.name else p.path
				items[#items + 1] = {
					id = "__root__:" .. p.path,
					label = string.rep("../", up):sub(1, -2) .. "  " .. pname,
					detail = "Parent folder · " .. p.path,
					icon = "arrow-left",
					group = "Parent folders",
				}
			end
		end
		for _, entry in ipairs(dirs) do
			if type(entry) == "table" and type(entry.path) == "string" and entry.path ~= "" then
				append_dir_item(entry, "Folders")
			end
		end
		items[#items + 1] = {
			id = "__manage_favorites__",
			label = "Manage favorite folders…",
			detail = "Add, rename, reorder, or remove",
			icon = "compass",
			group = "Actions",
		}
		cx:pick({
			items = items,
			placeholder = "Jump to folder…",
			icon = "folder",
			action = "Jump",
		}):next(function(picked: PickItem?, _err: string?, cx2: WindowCx?)
			if picked == nil or cx2 == nil then
				return
			end
			local picked_id = if type(picked.id) == "string" then picked.id else ""
			if picked_id == "__manage_favorites__" then
				open_manage_favorites_picker(cx2, root_path)
			elseif picked_id:sub(1, 9) == "__root__:" then
				send_block_action(cx2, pane_id, "set-root", picked_id:sub(10))
			else
				send_block_action(cx2, pane_id, "drill-to", picked_id)
			end
		end)
	elseif op == "toggle_favorite" then
		toggle_favorite_folder(cx, trim(data.path), nil)
	elseif op == "manage_favorites" then
		open_manage_favorites_picker(cx, trim(data.path))
	elseif op == "open_in_files" then
		open_in_files(cx, trim(data.path))
	elseif op == "prompt_root" then
		local current_root = if type(data.root) == "string" then data.root else ""
		cx:prompt({
			value = current_root,
			placeholder = "Directory path…",
			icon = "folder",
			action = "Open",
		}):next(function(val: string?, _err: string?, cx2: WindowCx?)
			if val == nil or cx2 == nil then
				return
			end
			local trimmed = trim(val)
			if trimmed == "" then
				return
			end
			send_block_action(cx2, pane_id, "set-root", trimmed)
		end)
	elseif op == "pick_bg" then
		open_bg_style_picker(cx)
	elseif op == "pick_drawer" then
		open_drawer_style_picker(cx)
	end

	return { handled = true }
end)

tern.on("agent_finished", function(_ev: any, _cx: WindowCx)
	schedule_auto_refresh(nil, "agent")
end)

tern.on("command_finished", function(_ev: any, _cx: WindowCx)
	schedule_auto_refresh(nil, "command")
end)

tern.on("window_start", function(cx: WindowCx)
	local dir = normalize_fav_path(resolve_cwd(cx))
	if dir ~= "" and fav_path_key(dir) ~= fav_path_key(active_dir_cache) then
		active_dir_cache = dir
		pcall(tern.chrome.refresh)
	end
end)

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	if ev == nil or type(ev.pane) ~= "number" then
		return
	end
	local info = cx.session:pane(ev.pane)
	if info == nil then
		return
	end
	local dir = resolve_pane_dir(info)
	if dir ~= "" then
		local norm = normalize_fav_path(dir)
		if norm ~= "" and fav_path_key(norm) ~= fav_path_key(active_dir_cache) then
			active_dir_cache = norm
			pcall(tern.chrome.refresh)
		end
	end
	if info.block == KIND then
		schedule_auto_refresh(ev.pane, "focus")
	elseif type(ev.tab) == "number" then
		if dir ~= "" then
			schedule_follow(ev.tab, dir)
		end
	end
end)

tern.on("cwd", function(ev: CwdEvent, cx: WindowCx)
	if ev == nil or type(ev.pane) ~= "number" then
		return
	end
	local info = cx.session:pane(ev.pane)
	if info == nil or info.focused ~= true then
		return
	end
	local dir = trim(ev.path)
	if dir == "" then
		dir = resolve_pane_dir(info)
	end
	if dir ~= "" then
		local norm = normalize_fav_path(dir)
		if norm ~= "" and fav_path_key(norm) ~= fav_path_key(active_dir_cache) then
			active_dir_cache = norm
			pcall(tern.chrome.refresh)
		end
		if info.block ~= KIND and type(info.tab) == "number" then
			schedule_follow(info.tab, dir)
		end
	end
end)

tern.on("unload", function(_cx: any)
	cancel_refresh_timer()
	pending_refresh = nil
	cancel_follow_timer()
	pending_follow = nil
end)
