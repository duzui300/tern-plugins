--!strict
-- Sends HTTP and HTTPS requests with the system's `curl`, run through
-- `tern.process.run` with an argv and no shell. Both halves use this module.
--
-- send(method, url, headers, body, done) calls `done(response, cx?)` exactly
-- once and always asynchronously, validation failures included. The response
-- has these fields:
--
--   status   The final response's "<code> <reason>", such as "200 OK" or
--            "404 Not Found". It is "200" when the server sends no reason,
--            as HTTP/2 servers do, and "" on a transport error.
--   headers  The final response's header lines as "Name: value", joined by
--            "\n", without the status line or a trailing newline. "" on a
--            transport error.
--   body     The raw response body bytes. "" on a transport error.
--   error    "" whenever a response arrived, whatever its status. A 404 or
--            500 is a response. Otherwise the reason no response arrived,
--            such as invalid input, missing curl, a DNS, connect or TLS
--            failure, a timeout, or a body over the size limit.
--
-- Request fields:
--   method   Sent as given. "" means GET. HEAD uses `--head` and takes no body.
--   url      An absolute http:// or https:// URL, sent as is with no globbing
--            and no dot-segment squashing. curl does not follow redirects, so
--            a 3xx is the response.
--   headers  One "Name: value" per line. Blank lines are skipped. Each header
--            is sent literally and replaces curl's default of the same name.
--            "X-Empty:" sends X-Empty with an empty value.
--   body     Sent byte for byte through stdin when non-empty. curl adds no
--            Content-Type or Expect header, so set them in `headers`.

export type Response = {
	status: string,
	headers: string,
	body: string,
	error: string,
}

local MAX_TIME_S = 30
local CONNECT_TIMEOUT_S = 10
-- Kills curl if it hangs past its own --max-time.
local PROCESS_TIMEOUT_MS = (MAX_TIME_S + 5) * 1000
local MAX_BODY_BYTES = 8 * 1024 * 1024

-- Tries `curl` on PATH first, then common install paths, because a daemon
-- started by launchd or systemd may have a short PATH.
local CURL = {
	"curl",
	"/usr/bin/curl",
	"/opt/homebrew/opt/curl/bin/curl",
	"/opt/homebrew/bin/curl",
	"/usr/local/bin/curl",
}

local function failure(message: string): Response
	return { status = "", headers = "", body = "", error = message }
end

local function trim(s: string): string
	local out = string.gsub(s, "^%s+", "")
	out = string.gsub(out, "%s+$", "")
	return out
end

local function has_control(s: string, allow_tab: boolean): boolean
	for i = 1, #s do
		local b = string.byte(s, i)
		if (b < 32 and not (allow_tab and b == 9)) or b == 127 then
			return true
		end
	end
	return false
end

-- Reports whether `s` is an RFC 9110 token, the syntax of a method or header name.
local function is_token(s: string): boolean
	return s ~= "" and string.find(s, "^[%w!#%$%%&'%*%+%-%.%^_`|~]+$") ~= nil
end

-- Returns the `-H` arguments for the header lines and the set of lowercase
-- names, or nil and the reason the text is invalid.
local function header_args(text: string): ({ string }?, { [string]: boolean } | string)
	local args: { string } = {}
	local names: { [string]: boolean } = {}
	local n = 0
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		n += 1
		line = string.gsub(line, "\r$", "")
		if trim(line) ~= "" then
			local name, value = string.match(line, "^([^:]*):(.*)$")
			if not name or not value then
				return nil, "Header line " .. n .. " is not \"Name: value\": " .. line
			end
			if not is_token(name) then
				return nil, "Header line " .. n .. " has an invalid name: " .. line
			end
			if has_control(value, true) then
				return nil, "Header line " .. n .. " has a control character in its value"
			end
			value = trim(value)
			-- curl reads "Name:" as removing the header and "Name;" as sending it empty.
			table.insert(args, "-H")
			table.insert(args, if value == "" then name .. ";" else name .. ": " .. value)
			names[string.lower(name)] = true
		end
	end
	return args, names
end

-- Splits `-i` output into the final response's status, header lines and body,
-- skipping interim 1xx responses.
local function parse(out: string): Response
	local rest = out
	while true do
		local line_end = string.find(rest, "\n", 1, true)
		local status_line = string.gsub(string.sub(rest, 1, (line_end or #rest + 1) - 1), "\r$", "")
		local code, reason = string.match(status_line, "^HTTP/[%d%.]+%s+(%d%d%d)%s*(.-)%s*$")
		if not code or not reason then
			return failure("curl printed no HTTP status line")
		end
		-- The head ends at the first blank line, CRLF or bare LF.
		local s1, e1 = string.find(rest, "\r\n\r\n", 1, true)
		local s2, e2 = string.find(rest, "\n\n", 1, true)
		local head_end: number?, body_start: number? = nil, nil
		if s1 and (not s2 or s1 <= s2) then
			head_end, body_start = s1, (e1 :: number) + 1
		elseif s2 then
			head_end, body_start = s2, (e2 :: number) + 1
		end
		local head = if head_end then string.sub(rest, 1, head_end - 1) else rest
		local body = if body_start then string.sub(rest, body_start) else ""
		if string.sub(code, 1, 1) == "1" and code ~= "101" and body_start then
			rest = body
		else
			local lines: { string } = {}
			local first = true
			for l in string.gmatch(head .. "\n", "([^\n]*)\n") do
				if first then
					first = false
				else
					l = string.gsub(l, "\r$", "")
					if l ~= "" then
						table.insert(lines, l)
					end
				end
			end
			if #body > MAX_BODY_BYTES then
				return failure("Response body is larger than " .. MAX_BODY_BYTES // (1024 * 1024) .. " MiB")
			end
			return {
				status = if reason ~= "" then code .. " " .. reason else code,
				headers = table.concat(lines, "\n"),
				body = body,
				error = "",
			}
		end
	end
end

local function curl_error(result: ProcessResult): string
	if result.timed_out then
		return "Request timed out after " .. MAX_TIME_S .. " s"
	end
	local text = trim(result.stderr)
	if text ~= "" then
		return text
	end
	return "curl exited with status " .. result.status
end

-- Returns the curl argv after the program name, or nil and the reason the
-- request is invalid.
local function build(method: string, url: string, headers: string, body: string): ({ string }?, string?)
	if method == "" then
		method = "GET"
	end
	if not is_token(method) then
		return nil, "Invalid method: " .. method
	end
	if not string.find(string.lower(url), "^https?://[^/?#]") then
		return nil, "URL must start with http:// or https:// and name a host"
	end
	if string.find(url, " ", 1, true) or has_control(url, false) then
		return nil, "URL must not contain spaces or control characters"
	end
	local hargs, names_or_err = header_args(headers)
	if not hargs then
		return nil, names_or_err :: string
	end
	local names = names_or_err :: { [string]: boolean }

	local args: { string } = {
		"-q", -- must come first to skip ~/.curlrc
		"--silent",
		"--show-error",
		"--include",
		"--suppress-connect-headers",
		"--globoff",
		"--path-as-is",
		"--proto",
		"=http,https",
		"--proto-redir",
		"=http,https",
		"--max-time",
		tostring(MAX_TIME_S),
		"--connect-timeout",
		tostring(CONNECT_TIMEOUT_S),
		"--max-filesize",
		tostring(MAX_BODY_BYTES),
	}
	if string.upper(method) == "HEAD" then
		if body ~= "" then
			return nil, "A HEAD request cannot carry a body"
		end
		table.insert(args, "--head")
	else
		table.insert(args, "--request")
		table.insert(args, method)
	end
	for _, a in hargs do
		table.insert(args, a)
	end
	if body ~= "" then
		-- Stop curl from adding its implied Content-Type and Expect headers.
		if not names["content-type"] then
			table.insert(args, "-H")
			table.insert(args, "Content-Type:")
		end
		if not names["expect"] then
			table.insert(args, "-H")
			table.insert(args, "Expect:")
		end
		table.insert(args, "--data-binary")
		table.insert(args, "@-")
	end
	table.insert(args, "--url")
	table.insert(args, url)
	return args, nil
end

local function send(method: string, url: string, headers: string, body: string, done: (Response, any) -> ())
	local function finish_later(response: Response)
		tern.timer(0, function(cx: any)
			done(response, cx)
		end)
	end

	local args, invalid = build(method, url, headers, body)
	if not args then
		finish_later(failure(invalid or "Invalid request"))
		return
	end

	local opts: ProcessOptions = {
		timeout_ms = PROCESS_TIMEOUT_MS,
		stdin = if body ~= "" then body else nil,
	}
	local last = "curl is not installed on this machine"
	for _, curl in CURL do
		if curl == "curl" or tern.fs.exists(curl) then
			local argv: { string } = { curl }
			for _, a in args do
				table.insert(argv, a)
			end
			local ok, err = pcall(function()
				tern.process.run(argv, opts, function(result: ProcessResult, cx: any)
					if result.timed_out or result.status ~= 0 then
						done(failure(curl_error(result)), cx)
					else
						done(parse(result.stdout), cx)
					end
				end)
			end)
			if ok then
				return
			end
			last = tostring(err)
		end
	end
	finish_later(failure("Could not start curl: " .. last))
end

return {
	send = send,
}
