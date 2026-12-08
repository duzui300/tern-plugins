--!strict

local netease = {}

export type PlayerState = {
	running: boolean,
	playing: boolean,
	title: string,
	artist: string,
	track: string,
	volume: number?,
	muted: boolean?,
	peak: number,
	problem: string?,
}

export type Snapshot = {
	running: boolean,
	playing: boolean,
	title: string,
	artist: string,
	album: string?,
	duration: number?,
	song_id: number?,
	volume: number?,
	muted: boolean?,
	updated_at: number,
}

export type PipPref = {
	corner: Corner?,
	docked: boolean?,
}

export type BinaryCallback = (exe: string?, err: string?, cx: WindowCx?) -> ()
export type CmdCallback = (ok: boolean, err: string?, cx: WindowCx?) -> ()

netease.KV_NOW_PLAYING = "now_playing"
netease.KV_PIP_PREF = "pip_pref"
netease.KV_META_CACHE = "meta_cache"

local SEP = if string.find(tern.plugin.dir, "\\", 1, true) then "\\" else "/"
local BIN_DIR = tern.plugin.data .. SEP .. "bin"
local CS_PATH = table.concat({ tern.plugin.dir, "helpers", "windows", "netease.cs" }, SEP)
local MAX_CS_BYTES = 256 * 1024

local cached_exe: string? = nil
local building = false
local build_seq = 0
local build_waiters: { BinaryCallback } = {}

local function trim(s: string): string
	return string.match(s, "^%s*(.-)%s*$") or ""
end

local function find_csc(): string?
	local root = tern.getenv("SystemRoot") or "C:\\Windows"
	local candidates = {
		root .. "\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe",
		root .. "\\Microsoft.NET\\Framework\\v4.0.30319\\csc.exe",
	}
	for _, candidate in candidates do
		if tern.fs.exists(candidate) then
			return candidate
		end
	end
	return nil
end

local function prune_stale_binaries(keep_name: string, current_hash12: string)
	local ok, entries = pcall(tern.fs.list, BIN_DIR)
	if not ok or type(entries) ~= "table" then
		return
	end
	local current_tmp_prefix = "tern-netease-" .. current_hash12 .. "."
	for _, name in entries do
		local is_current_tmp = string.sub(name, 1, #current_tmp_prefix) == current_tmp_prefix
		local is_old_exe = string.sub(name, 1, 13) == "tern-netease-"
			and name ~= keep_name
			and not is_current_tmp
			and (string.sub(name, -4) == ".exe" or string.sub(name, -6) == ".stage")
		local is_legacy_dll = string.sub(name, 1, 11) == "TernNetease" and string.sub(name, -4) == ".dll"
		if is_old_exe or is_legacy_dll then
			pcall(tern.fs.remove, BIN_DIR .. SEP .. name)
		end
	end
end

local function resolve_target(): (string?, string?, string?, string?)
	local ok, source = pcall(tern.fs.read, CS_PATH, MAX_CS_BYTES)
	if not ok or type(source) ~= "string" or source == "" then
		return nil, nil, nil, "Could not read NetEase helper source: " .. tostring(source)
	end
	local hash12 = string.sub(tern.sha256(source), 1, 12)
	local name = "tern-netease-" .. hash12 .. ".exe"
	return BIN_DIR .. SEP .. name, name, hash12, nil
end

local function finish_build(exe: string?, err: string?, cx: WindowCx?)
	building = false
	local waiters = build_waiters
	build_waiters = {}
	for _, cb in waiters do
		cb(exe, err, cx)
	end
end

function netease.ensure_binary(cb: BinaryCallback, caller_cx: WindowCx?)
	if tern.runtime.os ~= "windows" then
		cb(nil, "NetEase Cloud Music control is only available on Windows.", caller_cx)
		return
	end

	if cached_exe and tern.fs.exists(cached_exe) then
		cb(cached_exe, nil, caller_cx)
		return
	end

	local exe_path, exe_name, hash12, resolve_err = resolve_target()
	if not exe_path or not exe_name or not hash12 then
		cb(nil, resolve_err or "Could not resolve helper binary path.", caller_cx)
		return
	end

	if tern.fs.exists(exe_path) then
		cached_exe = exe_path
		cb(exe_path, nil, caller_cx)
		return
	end

	table.insert(build_waiters, cb)
	if building then
		return
	end
	building = true

	local csc = find_csc()
	if not csc then
		finish_build(nil, "Microsoft .NET Framework 4.x csc.exe was not found.", caller_cx)
		return
	end

	pcall(tern.fs.mkdir, tern.plugin.data)
	pcall(tern.fs.mkdir, BIN_DIR)
	prune_stale_binaries(exe_name, hash12)

	build_seq += 1
	local uniq = string.sub(
		tern.sha256(tostring({}) .. ":" .. tostring(tern.now()) .. ":" .. tostring(build_seq) .. ":" .. tostring(math.random(1000000))),
		1,
		8
	)
	local tmp_exe = BIN_DIR .. SEP .. "tern-netease-" .. hash12 .. "." .. uniq .. ".tmp.exe"

	local argv = {
		csc,
		"/nologo",
		"/target:winexe",
		"/optimize+",
		"/out:" .. tmp_exe,
		CS_PATH,
	}

	local ok, spawn_err = pcall(function()
		tern.process.run(argv, { timeout_ms = 30000 }, function(res: ProcessResult, csc_cx: WindowCx?)
			if res.status ~= 0 or not tern.fs.exists(tmp_exe) then
				pcall(tern.fs.remove, tmp_exe)
				local detail = trim(if res.stderr ~= "" then res.stderr else res.stdout)
				local msg = "Failed to compile NetEase helper (exit " .. tostring(res.status) .. ")."
				if detail ~= "" then
					msg ..= "\n" .. detail
				end
				finish_build(nil, msg, csc_cx)
				return
			end

			local install_ok, install_err = pcall(function()
				tern.process.run({ tmp_exe, "--install", exe_path }, { timeout_ms = 10000 }, function(inst: ProcessResult, inst_cx: WindowCx?)
					pcall(tern.fs.remove, tmp_exe)
					if inst.status == 0 and tern.fs.exists(exe_path) then
						cached_exe = exe_path
						finish_build(exe_path, nil, inst_cx)
						return
					end
					local detail = trim(if inst.stderr ~= "" then inst.stderr else inst.stdout)
					local msg = "Failed to install NetEase helper (exit " .. tostring(inst.status) .. ")."
					if detail ~= "" then
						msg ..= "\n" .. detail
					end
					finish_build(nil, msg, inst_cx)
				end)
			end)

			if not install_ok then
				pcall(tern.fs.remove, tmp_exe)
				finish_build(nil, "Could not install NetEase helper: " .. tostring(install_err), csc_cx)
			end
		end)
	end)

	if not ok then
		pcall(tern.fs.remove, tmp_exe)
		finish_build(nil, "Could not start csc.exe: " .. tostring(spawn_err), caller_cx)
	end
end

function netease.run_cmd(op: string, value: number?, cb: CmdCallback, caller_cx: WindowCx?)
	netease.ensure_binary(function(exe: string?, build_err: string?, build_cx: WindowCx?)
		if not exe then
			cb(false, build_err or "NetEase helper is unavailable.", build_cx)
			return
		end
		local argv = { exe, "--cmd", op }
		if value ~= nil then
			table.insert(argv, tostring(value))
		end
		local ok, spawn_err = pcall(function()
			tern.process.run(argv, { timeout_ms = 5000 }, function(res: ProcessResult, cx: WindowCx?)
				if res.status == 0 then
					cb(true, nil, cx)
					return
				end
				local err = trim(res.stderr)
				if err == "" and res.stdout ~= "" then
					local dec_ok, parsed = pcall(tern.json.decode, trim(res.stdout))
					if dec_ok and type(parsed) == "table" and type(parsed.error) == "string" and parsed.error ~= "" then
						err = parsed.error
					end
				end
				if err == "" then
					err = if res.timed_out then "NetEase helper timed out." else "NetEase helper failed (exit " .. tostring(res.status) .. ")."
				end
				cb(false, err, cx)
			end)
		end)
		if not ok then
			cb(false, "Could not run NetEase helper: " .. tostring(spawn_err), build_cx)
		end
	end, caller_cx)
end

function netease.read_snapshot(): Snapshot?
	local ok, value = pcall(tern.kv.get, netease.KV_NOW_PLAYING)
	if not ok or type(value) ~= "table" then
		return nil
	end
	return value :: Snapshot
end

function netease.write_snapshot(snap: Snapshot)
	pcall(tern.kv.set, netease.KV_NOW_PLAYING, snap)
end

function netease.read_pip_pref(): PipPref
	local ok, value = pcall(tern.kv.get, netease.KV_PIP_PREF)
	if not ok or type(value) ~= "table" then
		return {}
	end
	local pref: PipPref = {}
	if value.corner == "tl" or value.corner == "tr" or value.corner == "bl" or value.corner == "br" then
		pref.corner = value.corner
	end
	if type(value.docked) == "boolean" then
		pref.docked = value.docked
	end
	return pref
end

function netease.write_pip_pref(pref: PipPref)
	pcall(tern.kv.set, netease.KV_PIP_PREF, pref)
end

function netease.track_key(title: string, artist: string): string
	if title == "" then
		return ""
	end
	return title .. "|" .. artist
end

function netease.clock(ms: number?): string
	if ms == nil then
		return "-:--"
	end
	local total_seconds = math.max(0, ms // 1000)
	if total_seconds >= 3600 then
		return string.format("%d:%02d:%02d", total_seconds // 3600, (total_seconds // 60) % 60, total_seconds % 60)
	end
	return string.format("%d:%02d", total_seconds // 60, total_seconds % 60)
end

function netease.cut(text: string, width: number): string
	local length = utf8.len(text)
	if length == nil or length <= width then
		return text
	end
	local stop = utf8.offset(text, width) or #text
	return string.sub(text, 1, stop - 1) .. "…"
end

return netease
