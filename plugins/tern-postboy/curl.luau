--!strict
-- Turns a pasted curl command into a Postboy draft. Returns nil when the
-- text is not a curl command, or when reading it would guess: a shell
-- expansion, a file (`@file`, `-K`, a cookie jar), or a flag this importer
-- does not know. Never runs a shell.
--
-- Flags that do not change the method, URL, headers, or body are skipped.
-- `-G` appends the data to the URL. `--json` adds JSON headers unless the
-- command already set or removed them. `-d` and `--json` imply POST.

export type Draft = {
	method: string,
	url: string,
	headers: string,
	body: string,
}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- Boolean flags. Skipping one does not change the request we can send.
local IGNORE_BOOL: { [string]: boolean } = {
	silent = true,
	["show-error"] = true,
	verbose = true,
	include = true,
	fail = true,
	["fail-early"] = true,
	["fail-with-body"] = true,
	location = true,
	["location-trusted"] = true,
	insecure = true,
	["no-buffer"] = true,
	globoff = true,
	["progress-bar"] = true,
	["http1.0"] = true,
	["http1.1"] = true,
	http2 = true,
	["http2-prior-knowledge"] = true,
	http3 = true,
	["http3-only"] = true,
	tlsv1 = true,
	["tlsv1.0"] = true,
	["tlsv1.1"] = true,
	["tlsv1.2"] = true,
	["tlsv1.3"] = true,
	ipv4 = true,
	ipv6 = true,
	["remote-name"] = true,
	["remote-name-all"] = true,
	["remote-header-name"] = true,
	["remote-time"] = true,
	proxytunnel = true,
	["path-as-is"] = true,
	raw = true,
	compressed = true,
	post301 = true,
	post302 = true,
	post303 = true,
	["no-progress-meter"] = true,
	["retry-all-errors"] = true,
	["retry-connrefused"] = true,
	["create-dirs"] = true,
	parallel = true,
	disable = true,
	append = true,
	["list-only"] = true,
	["junk-session-cookies"] = true,
}

-- Flags with an argument that do not change the request we can send.
local SKIP_ARG: { [string]: boolean } = {
	["max-time"] = true,
	["connect-timeout"] = true,
	retry = true,
	["retry-delay"] = true,
	["retry-max-time"] = true,
	output = true,
	["output-dir"] = true,
	["write-out"] = true,
	["cookie-jar"] = true,
	["dump-header"] = true,
	trace = true,
	["trace-ascii"] = true,
	["limit-rate"] = true,
	["keepalive-time"] = true,
	["max-redirs"] = true,
	["max-filesize"] = true,
	proto = true,
	["proto-redir"] = true,
	["proto-default"] = true,
	["expect100-timeout"] = true,
	["speed-limit"] = true,
	["speed-time"] = true,
	["local-port"] = true,
	stderr = true,
	libcurl = true,
	["continue-at"] = true,
	["happy-eyeballs-timeout-ms"] = true,
}

-- Short letter to long name, for flags we accept. Any other letter declines.
local SHORT: { [string]: string } = {
	s = "silent",
	S = "show-error",
	v = "verbose",
	i = "include",
	f = "fail",
	L = "location",
	k = "insecure",
	N = "no-buffer",
	g = "globoff",
	q = "disable",
	["#"] = "progress-bar",
	["0"] = "http1.0",
	["1"] = "tlsv1",
	["4"] = "ipv4",
	["6"] = "ipv6",
	O = "remote-name",
	J = "remote-header-name",
	p = "proxytunnel",
	R = "remote-time",
	a = "append",
	l = "list-only",
	j = "junk-session-cookies",
	Z = "parallel",
	I = "head",
	G = "get",
	X = "request",
	H = "header",
	d = "data",
	m = "max-time",
	o = "output",
	w = "write-out",
	c = "cookie-jar",
	D = "dump-header",
	C = "continue-at",
	Y = "speed-limit",
	y = "speed-time",
	b = "cookie",
	A = "user-agent",
	e = "referer",
	u = "user",
}

local function trim(s: string): string
	local out = string.gsub(s, "^%s+", "")
	out = string.gsub(out, "%s+$", "")
	return out
end

local function is_token(s: string): boolean
	return s ~= "" and string.find(s, "^[%w!#%$%%&'%*%+%-%.%^_`|~]+$") ~= nil
end

local function base64(data: string): string
	local out: { string } = {}
	local n = #data
	for i = 1, n, 3 do
		local a = string.byte(data, i) :: number
		local b = string.byte(data, i + 1)
		local c = string.byte(data, i + 2)
		local n1 = a // 4
		local n2 = (a % 4) * 16 + (if b then (b :: number) // 16 else 0)
		local n3 = if b then ((b :: number) % 16) * 4 + (if c then (c :: number) // 64 else 0) else nil
		local n4 = if c then (c :: number) % 64 else nil
		table.insert(out, string.sub(B64, n1 + 1, n1 + 1))
		table.insert(out, string.sub(B64, n2 + 1, n2 + 1))
		table.insert(out, if n3 then string.sub(B64, n3 + 1, n3 + 1) else "=")
		table.insert(out, if n4 then string.sub(B64, n4 + 1, n4 + 1) else "=")
	end
	return table.concat(out)
end

-- Shell words. Nil on an unclosed quote or a `$` / backtick expansion.
local function words(text: string): { string }?
	local out: { string } = {}
	local n = #text
	local i = 1
	local function at(off: number): number?
		return string.byte(text, i + off)
	end
	while i <= n do
		local b = string.byte(text, i)
		if b == 32 or b == 9 or b == 10 or b == 13 then
			i += 1
			continue
		end
		-- A backslash-newline between words is a line continuation, not a word.
		if b == 92 and (at(1) == 10 or at(1) == 13) then
			i += 2
			if at(-1) == 13 and at(0) == 10 then
				i += 1
			end
			continue
		end
		if b == 35 then
			while i <= n do
				local c = string.byte(text, i)
				if c == 10 or c == 13 then
					break
				end
				i += 1
			end
			continue
		end
		local parts: { string } = {}
		while i <= n do
			b = string.byte(text, i)
			if b == 32 or b == 9 or b == 10 or b == 13 then
				break
			end
			if b == 92 then
				local n1 = at(1)
				if not n1 then
					return nil
				end
				if n1 == 10 or n1 == 13 then
					i += 2
					if n1 == 13 and at(0) == 10 then
						i += 1
					end
					continue
				end
				table.insert(parts, string.sub(text, i + 1, i + 1))
				i += 2
				continue
			end
			if b == 39 then
				local close = string.find(text, "'", i + 1, true)
				if not close then
					return nil
				end
				table.insert(parts, string.sub(text, i + 1, close - 1))
				i = close + 1
				continue
			end
			if b == 34 then
				i += 1
				local buf: { string } = {}
				local closed = false
				while i <= n do
					local c = string.byte(text, i)
					if c == 34 then
						closed = true
						i += 1
						break
					end
					if c == 36 or c == 96 then
						return nil
					end
					if c == 92 then
						local n1 = at(1)
						if not n1 then
							return nil
						end
						if n1 == 36 or n1 == 96 or n1 == 34 or n1 == 92 then
							table.insert(buf, string.char(n1))
							i += 2
							continue
						end
						if n1 == 10 or n1 == 13 then
							i += 2
							if n1 == 13 and at(0) == 10 then
								i += 1
							end
							continue
						end
						table.insert(buf, "\\")
						table.insert(buf, string.sub(text, i + 1, i + 1))
						i += 2
						continue
					end
					table.insert(buf, string.sub(text, i, i))
					i += 1
				end
				if not closed then
					return nil
				end
				table.insert(parts, table.concat(buf))
				continue
			end
			if b == 36 or b == 96 then
				return nil
			end
			local start = i
			while i <= n do
				local c = string.byte(text, i)
				if c == 32 or c == 9 or c == 10 or c == 13 or c == 39 or c == 34 or c == 92 or c == 36 or c == 96 then
					break
				end
				i += 1
			end
			table.insert(parts, string.sub(text, start, i - 1))
		end
		table.insert(out, table.concat(parts))
	end
	return out
end

local function basename(path: string): string
	return string.match(path, "([^/\\]+)$") or path
end

local function parse(text: string): Draft?
	-- A shell prompt copied from a doc: `$ curl ...`.
	text = string.gsub(text, "^%s*$%s+", "", 1)
	local argv = words(text)
	if not argv or #argv == 0 then
		return nil
	end
	if string.lower(basename(argv[1])) ~= "curl" then
		return nil
	end

	local method: string? = nil
	local url: string? = nil
	local head = false
	local get = false
	local json = false
	local saw_data = false
	local data_parts: { string } = {}
	local headers: { string } = {}
	local removed: { [string]: boolean } = {}

	local function drop_header(name: string)
		local want = string.lower(name)
		local kept: { string } = {}
		for _, line in headers do
			local h = string.match(line, "^([^:]+)")
			if not h or string.lower(trim(h)) ~= want then
				table.insert(kept, line)
			end
		end
		headers = kept
	end

	local function has_header(name: string): boolean
		local want = string.lower(name)
		for _, line in headers do
			local h = string.match(line, "^([^:]+)")
			if h and string.lower(trim(h)) == want then
				return true
			end
		end
		return false
	end

	local function add_header(line: string): boolean
		if string.sub(line, 1, 1) == "@" then
			return false
		end
		local name, rest = string.match(line, "^([^:]+):(.*)$")
		if name then
			local n = trim(name)
			if not is_token(n) then
				return false
			end
			if string.match(rest, "^%s*$") then
				removed[string.lower(n)] = true
				drop_header(n)
				return true
			end
			removed[string.lower(n)] = nil
			table.insert(headers, n .. ": " .. trim(rest))
			return true
		end
		local empty_name = string.match(line, "^([^:;]+);%s*$")
		if empty_name and is_token(trim(empty_name)) then
			local n = trim(empty_name)
			removed[string.lower(n)] = nil
			table.insert(headers, n .. ":")
			return true
		end
		return false
	end

	local function set_header(name: string, value: string)
		drop_header(name)
		removed[string.lower(name)] = nil
		table.insert(headers, name .. ": " .. value)
	end

	local function add_data(value: string, literal_at: boolean): boolean
		if not literal_at and string.sub(value, 1, 1) == "@" then
			return false
		end
		table.insert(data_parts, value)
		saw_data = true
		return true
	end

	local function apply(long: string, arg: string?): boolean
		if IGNORE_BOOL[long] then
			return arg == nil
		end
		if SKIP_ARG[long] then
			return arg ~= nil
		end
		if arg == nil and long ~= "head" and long ~= "get" then
			return false
		end
		if long == "head" then
			if arg ~= nil then
				return false
			end
			head = true
		elseif long == "get" then
			if arg ~= nil then
				return false
			end
			get = true
		elseif long == "request" then
			if not arg or not is_token(arg) then
				return false
			end
			method = string.upper(arg)
		elseif long == "header" then
			return arg ~= nil and add_header(arg)
		elseif long == "data" or long == "data-ascii" then
			return arg ~= nil and add_data(arg, false)
		elseif long == "data-raw" then
			return arg ~= nil and add_data(arg, true)
		elseif long == "data-binary" or long == "json" then
			if arg == nil or not add_data(arg, false) then
				return false
			end
			if long == "json" then
				json = true
			end
		elseif long == "url" then
			if not arg or arg == "" or url ~= nil then
				return false
			end
			url = arg
		elseif long == "cookie" then
			if not arg or string.sub(arg, 1, 1) == "@" or not string.find(arg, "=", 1, true) then
				return false
			end
			set_header("Cookie", arg)
		elseif long == "user-agent" then
			if not arg then
				return false
			end
			set_header("User-Agent", arg)
		elseif long == "referer" then
			if not arg then
				return false
			end
			set_header("Referer", arg)
		elseif long == "user" then
			if not arg then
				return false
			end
			local user, pass = string.match(arg, "^([^:]*):(.*)$")
			if not user or not pass then
				return false
			end
			set_header("Authorization", "Basic " .. base64(user .. ":" .. pass))
		elseif long == "oauth2-bearer" then
			if not arg or arg == "" then
				return false
			end
			set_header("Authorization", "Bearer " .. arg)
		else
			return false
		end
		return true
	end

	local i = 2
	while i <= #argv do
		local w = argv[i]
		if w == "--" then
			local next_url = argv[i + 1]
			if not next_url or url ~= nil then
				return nil
			end
			url = next_url
			i += 2
			if i <= #argv then
				return nil
			end
			break
		end
		if string.sub(w, 1, 2) == "--" then
			local body = string.sub(w, 3)
			local name, attached = string.match(body, "^([^=]+)=(.*)$")
			local has_attached = name ~= nil
			if not name then
				name = body
			end
			local takes_arg = not IGNORE_BOOL[name] and name ~= "head" and name ~= "get"
			local arg = if has_attached then attached elseif takes_arg then argv[i + 1] else nil
			if takes_arg and arg == nil then
				return nil
			end
			if not apply(name, arg) then
				return nil
			end
			i += if takes_arg and not has_attached then 2 else 1
			continue
		end
		if string.sub(w, 1, 1) == "-" and w ~= "-" then
			local cluster = string.sub(w, 2)
			local k = 1
			while k <= #cluster do
				local letter = string.sub(cluster, k, k)
				local long = SHORT[letter]
				if not long then
					return nil
				end
				local takes_arg = not IGNORE_BOOL[long] and long ~= "head" and long ~= "get"
				if takes_arg then
					local attached = string.sub(cluster, k + 1)
					local arg = if attached ~= "" then attached else argv[i + 1]
					if arg == nil or not apply(long, arg) then
						return nil
					end
					if attached == "" then
						i += 1
					end
					k = #cluster + 1
				else
					if not apply(long, nil) then
						return nil
					end
					k += 1
				end
			end
			i += 1
			continue
		end
		if url ~= nil then
			return nil
		end
		url = w
		i += 1
	end

	if not url or url == "" then
		return nil
	end
	if not string.find(url, "://", 1, true) then
		url = "http://" .. url
	end
	if get and saw_data then
		local q = table.concat(data_parts, "&")
		if q ~= "" then
			url ..= if string.find(url, "?", 1, true) then "&" .. q else "?" .. q
		end
		data_parts = {}
		saw_data = false
	end
	if json then
		if not removed["content-type"] and not has_header("Content-Type") then
			table.insert(headers, "Content-Type: application/json")
		end
		if not removed["accept"] and not has_header("Accept") then
			table.insert(headers, "Accept: application/json")
		end
	end
	local chosen = method
	if not chosen then
		if head then
			chosen = "HEAD"
		elseif saw_data then
			chosen = "POST"
		else
			chosen = "GET"
		end
	end
	return {
		method = chosen,
		url = url,
		headers = table.concat(headers, "\n"),
		body = table.concat(data_parts, "&"),
	}
end

return {
	parse = parse,
}
