--- @since 25.12.29

---@class ClipboardJobArgs
---@field action string
---@field notify_unknown_display_server? boolean

---@class ClipboardJob
---@field args ClipboardJobArgs

---@class ClipboardRunCommandOpts
---@field capture_output? boolean
---@field stdout? Stdio
---@field stderr? Stdio
---@field allow_failure? boolean

---@alias ClipboardDisplayServer "x11"|"wayland"|"unknown"
---@alias ClipboardConflictChoice "overwrite"|"rename"|"skip"

---@return string[]
local get_selected_paths = ya.sync(function()
	-- Yazi >= 25.x keeps the selection on the tab (`cx.active.selected`);
	-- the old `cx.active.current.selected` field no longer exists.
	local tab = cx.active
	local paths = {}
	for _, file in pairs(tab.selected) do
		paths[#paths + 1] = tostring(file.url)
	end

	-- If no files are selected, use the hovered file
	if #paths == 0 then
		local h = tab.current.hovered
		if h then
			paths[1] = tostring(h.url)
		end
	end

	return paths
end)

---@param state table
---@return string
local get_cwd = ya.sync(function(state)
	return tostring(cx.active.current.cwd)
end)

---@class ClipboardPlugin
---@field notify_unknown_display_server boolean
-- Debug output goes to Yazi's own log (enable with YAZI_LOG=debug).
local function log_debug(msg)
	ya.dbg("Clipboard", tostring(msg))
end

---@param value string
---@return string
local function base64_encode(value)
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local out = {}
	for i = 1, #value, 3 do
		local a, b, c = value:byte(i, i + 2)
		local triple = (a << 16) | ((b or 0) << 8) | (c or 0)
		local n = #value - i + 1
		out[#out + 1] = alphabet:sub(((triple >> 18) & 0x3f) + 1, ((triple >> 18) & 0x3f) + 1)
		out[#out + 1] = alphabet:sub(((triple >> 12) & 0x3f) + 1, ((triple >> 12) & 0x3f) + 1)
		out[#out + 1] = n > 1 and alphabet:sub(((triple >> 6) & 0x3f) + 1, ((triple >> 6) & 0x3f) + 1) or "="
		out[#out + 1] = n > 2 and alphabet:sub((triple & 0x3f) + 1, (triple & 0x3f) + 1) or "="
	end
	return table.concat(out)
end

local function is_wsl()
	local f = io.open("/proc/version", "r")
	if not f then return false end
	local content = f:read("*all")
	f:close()
	local res = content:lower():find("microsoft") ~= nil
	log_debug("is_wsl check result: " .. tostring(res))
	return res
end

local function wsl_to_windows_paths(paths)
	local win_paths = {}
	for _, p in ipairs(paths) do
		log_debug("Converting path: " .. tostring(p))
		local output = Command("wslpath"):arg("-w"):arg(p):output()
		if output and output.status.success then
			local win_path = output.stdout:gsub("%s+$", "")
			log_debug("Converted path result: " .. tostring(win_path))
			table.insert(win_paths, win_path)
		else
			log_debug("wslpath failed for path: " .. tostring(p))
		end
	end
	return win_paths
end

local function windows_to_wsl_paths(paths)
	local wsl_paths = {}
	for _, p in ipairs(paths) do
		log_debug("Converting windows path: " .. tostring(p))
		local output = Command("wslpath"):arg("-u"):arg(p):output()
		if output and output.status.success then
			local wsl_path = output.stdout:gsub("%s+$", "")
			log_debug("Converted path result: " .. tostring(wsl_path))
			table.insert(wsl_paths, wsl_path)
		else
			log_debug("wslpath failed for windows path: " .. tostring(p))
		end
	end
	return wsl_paths
end

local M = {
	notify_unknown_display_server = false,
}

function M:paste_wsl()
	log_debug("paste_wsl() called")
	local output, err = self:run_command("powershell.exe", {
		"-NoProfile",
		"-NonInteractive",
		"-Sta",
		"-Command",
		"Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Clipboard]::GetFileDropList()",
	})
	if err then
		log_debug("paste_wsl run_command failed: " .. tostring(err))
		return nil, err
	end

	local stdout = (output and output.stdout or ""):gsub("%s+$", "")
	log_debug("Powershell paste output: " .. stdout)
	if stdout == "" then
		return {}, nil
	end
	local win_paths = {}
	for line in stdout:gmatch("[^\r\n]+") do
		if line ~= "" then
			table.insert(win_paths, line)
		end
	end
	return windows_to_wsl_paths(win_paths), nil
end

---@param job ClipboardJob
---@return nil
function M:entry(job)
	ya.dbg("Clipboard", "args", job.args)
	self.notify_unknown_display_server = job.args.notify_unknown_display_server or false

	if job.args.action == "copy" then
		return self:copy()
	elseif job.args.action == "copy-path-osc52" then
		return self:copy_path_osc52()
	elseif job.args.action == "paste" then
		return self:paste()
	else
		return self:notify_error("Unknown action: " .. tostring(job.args.action))
	end
end

---@return nil
function M:copy_path_osc52()
	if ya.target_os() ~= "windows" then
		return self:notify_error("OSC 52 path copy is configured for Windows SSH sessions")
	end

	local paths = get_selected_paths()
	if #paths == 0 then
		return self:notify_error("No file to copy")
	end
	table.sort(paths)

	local osc52 = "\27]52;c;" .. base64_encode(table.concat(paths, "\n")) .. "\7"
	local encoded = base64_encode(osc52)
	local script = string.format(
		"$b=[Convert]::FromBase64String('%s');$s=[Console]::OpenStandardOutput();$s.Write($b,0,$b.Length);$s.Flush()",
		encoded
	)
	local _, err = self:run_command("powershell.exe", { "-NoProfile", "-NonInteractive", "-Command", script }, {
		capture_output = false,
		stdout = Command.INHERIT,
		stderr = Command.NULL,
	})
	if err then
		return self:notify_error("OSC 52 copy failed: " .. err)
	end
	ya.notify({ title = "Clipboard", content = "Path copied to local clipboard", timeout = 2, level = "info" })
end

---@return nil
function M:copy()
	local paths = get_selected_paths()
	log_debug("copy() called, selected paths count: " .. #paths)
	ya.dbg("Clipboard", "files", paths)
	if #paths == 0 then
		return self:notify_error("No files to copy")
	end

	if is_wsl() then
		local win_paths = wsl_to_windows_paths(paths)
		local add_files = {}
		for _, p in ipairs(win_paths) do
			local escaped = p:gsub("'", "''")
			table.insert(add_files, string.format("[void]$col.Add('%s')", escaped))
		end
		local cmd = string.format(
			"Add-Type -AssemblyName System.Windows.Forms; $col = New-Object System.Collections.Specialized.StringCollection; %s; [System.Windows.Forms.Clipboard]::SetFileDropList($col)",
			table.concat(add_files, "; ")
		)
		log_debug("Powershell copy command: " .. cmd)
		local _, err = self:run_command("powershell.exe", { "-NoProfile", "-NonInteractive", "-Sta", "-Command", cmd })
		if err then
			log_debug("Powershell copy run_command failed: " .. tostring(err))
			return self:notify_error(err)
		end
		log_debug("Powershell copy command executed successfully")
		ya.emit("yank", {})
		return
	end

	local cmd, err = nil, nil
	local args = paths
	if ya.target_os() == "linux" then
		cmd, err = self:copy_linux_cmd()
		if cmd then
			args = {}
			for _, p in ipairs(paths) do
				table.insert(args, self:path_to_file_uri(p))
			end
		end
	elseif ya.target_os() == "macos" then
		cmd, err = self:copy_macos_cmd()
	elseif ya.target_os() == "windows" then
		cmd, err = self:copy_windows_cmd(args)
	else
		err = "Unsupported OS: " .. ya.target_os()
	end
	if not self.notify_unknown_display_server and err == "Unknown display server" then
		return
	end
	if err then
		return self:notify_error("Copy failed: " .. err)
	end

	ya.dbg("Clipboard", "cmd", cmd)

	if ya.target_os() == "windows" then
		local _, err = self:run_command("powershell.exe", { "-NoProfile", "-NonInteractive", "-Sta", "-Command", cmd })
		if err then
			return self:notify_error(err)
		end
		ya.emit("yank", {})
		return
	end

	local sh_args = { "-c", cmd, "--" }
	for _, arg in ipairs(args) do
		table.insert(sh_args, arg)
	end

	-- On Wayland, wl-copy forks to background but keeps stderr open,
	-- causing output() to block until the forked process exits. Command:output()
	-- always pipes stdout/stderr, so use spawn()/wait() instead.
	local run_opts = nil
	if ya.target_os() == "linux" and self:linux_display_server() == "wayland" then
		run_opts = {
			capture_output = false,
			stdout = Command.NULL,
			stderr = Command.NULL,
		}
	end
	local _, err = self:run_command("sh", sh_args, run_opts)
	if err then
		return self:notify_error(err)
	end
	ya.emit("yank", {})
end

---@return string? cmd
---@return string? err
function M:copy_linux_cmd()
	if self:linux_display_server() == "x11" then
		return self:copy_x11_cmd()
	elseif self:linux_display_server() == "wayland" then
		return self:copy_wayland_cmd()
	else
		return nil, "Unknown display server"
	end
end

---@return string cmd
---@return nil err
function M:copy_macos_cmd()
	-- Generated by GPT-5-Codex
	local cmd = [[osascript - "$@" <<END_SCRIPT
use framework "Foundation"
use framework "AppKit"
use scripting additions

on run argv
  set pasteboard to (current application's NSPasteboard's generalPasteboard())
  pasteboard's clearContents()

  set urlArray to (current application's NSMutableArray's array())
  repeat with path in argv
    set nsPath to (current application's NSString's stringWithString_(path))
    set nsURL to (current application's |NSURL|'s fileURLWithPath_(nsPath))
    (urlArray's addObject_(nsURL))
  end repeat
  pasteboard's writeObjects_(urlArray)

  set previousDelimiters to AppleScript's text item delimiters
  set AppleScript's text item delimiters to linefeed
  set joinedPaths to (argv as text)
  set AppleScript's text item delimiters to previousDelimiters

  set joinedString to (current application's NSString's stringWithString_(joinedPaths))
  pasteboard's setString_forType_(joinedString, current application's NSPasteboardTypeString)
end run
END_SCRIPT]]
	return cmd, nil
end

---@return ClipboardDisplayServer
function M:linux_display_server()
	local xdg_session_type = os.getenv("XDG_SESSION_TYPE")
	if xdg_session_type == "wayland" or xdg_session_type == "x11" then
		return xdg_session_type
	end
	if os.getenv("WAYLAND_DISPLAY") then
		return "wayland"
	end
	if os.getenv("DISPLAY") then
		return "x11"
	end

	return "unknown"
end

---@param program string
---@param args? string|string[]
---@param opts? ClipboardRunCommandOpts
---@return Output? output
---@return string? err
function M:run_command(program, args, opts)
	opts = opts or {}
	local cmd = Command(program):stdin(Command.NULL)
	if args then
		cmd = cmd:arg(args)
	end

	local output, err
	if opts.capture_output == false then
		if opts.stdout then
			cmd = cmd:stdout(opts.stdout)
		end
		if opts.stderr then
			cmd = cmd:stderr(opts.stderr)
		end

		local child
		child, err = cmd:spawn()
		if not err then
			local status
			status, err = child:wait()
			if not err then
				output = { status = status, stdout = "", stderr = "" }
			end
		end
	else
		output, err = cmd:output()
	end

	if err then
		ya.err("Clipboard", program .. " failed", err)
		return nil, "Run command failed: " .. tostring(err)
	end

	local status = output and output.status
	if status and status.success then
		return output, nil
	end
	if opts.allow_failure then
		return output, nil
	end
	if output then
		ya.err("Clipboard", program .. " failed", status and status.code, output.stdout, output.stderr)
	end
	return nil, "Run command failed: " .. program .. " exited with code " .. tostring(status and status.code)
end

---@return string? cmd
---@return string? err
function M:copy_x11_cmd()
	return [[printf '%s\r\n' "$@" | xclip -i -selection clipboard -t text/uri-list]], nil
end

---@return string? cmd
---@return string? err
function M:copy_wayland_cmd()
	return [[printf '%s\r\n' "$@" | wl-copy -t text/uri-list]], nil
end

---@param paths string[]
---@return string? cmd
---@return string? err
function M:copy_windows_cmd(paths)
	local temp_dir = os.getenv("TEMP") or os.getenv("TMP")
	if not temp_dir then
		return nil, "TEMP is not set"
	end
	local tmp = temp_dir .. "\\clipboard_yazi_" .. os.time() .. ".txt"
	local f = io.open(tmp, "w")
	if not f then
		return nil, "Failed to create temp file: " .. tmp
	end
	f:write(table.concat(paths, "\n"))
	f:close()

	local tmp_ps = tmp:gsub("'", "''")
	local cmd = string.format(
		[[
Add-Type -AssemblyName System.Windows.Forms
$col = [System.Collections.Specialized.StringCollection]::new()
Get-Content '%s' | ForEach-Object {
  if ($_.Length -gt 0) {
    $null = $col.Add($_)
  }
}
Remove-Item '%s' -ErrorAction SilentlyContinue
[System.Windows.Forms.Clipboard]::SetFileDropList($col)
]],
		tmp_ps,
		tmp_ps
	)
	return cmd, nil
end

---@return nil
function M:paste()
	local paths, err = nil, nil
	log_debug("paste() called")
	if is_wsl() then
		paths, err = self:paste_wsl()
	elseif ya.target_os() == "linux" then
		paths, err = self:paste_linux()
	elseif ya.target_os() == "macos" then
		paths, err = self:paste_macos()
	elseif ya.target_os() == "windows" then
		paths, err = self:paste_windows()
	else
		err = "Unsupported OS: " .. ya.target_os()
	end
	if not self.notify_unknown_display_server and err == "Unknown display server" then
		return
	end
	if err then
		return self:notify_error("Paste failed: " .. err)
	end
	if not paths or #paths == 0 then
		return self:notify_error("No files in clipboard")
	end

	ya.dbg("Clipboard", "paste paths", paths)

	local cwd_url = Url(get_cwd())
	local copied = 0
	local skipped = 0
	local errors = {}
	local apply_all = nil
	for _, src in ipairs(paths) do
		-- Match the last path component, accepting both / (Unix) and \ (Windows).
		local name = src:match("[^\\/]+$")
		if name then
			local dest_url = cwd_url:join(name)
			local dest = tostring(dest_url)

			local existing = fs.cha(dest_url)
			if existing then
				local choice = apply_all
				if not choice then
					choice, apply_all = self:ask_conflict(name, #paths > 1)
				end
				-- Pasting into the file's own directory: "overwrite" would copy the
				-- file onto itself (which can truncate it), so treat it as skip.
				if choice == "overwrite" and tostring(Url(src)) == dest then
					choice = "skip"
				end
				if choice == "skip" then
					skipped = skipped + 1
					goto continue
				elseif choice == "rename" then
					dest = self:unique_name(cwd_url, name)
				end
			end

			local ok, copy_err = self:copy_path(src, dest)
			if ok then
				copied = copied + 1
			else
				ya.err("Clipboard", "copy failed", src, tostring(copy_err))
				table.insert(errors, name .. ": " .. tostring(copy_err))
			end
			::continue::
		end
	end

	if copied > 0 or skipped > 0 then
		local parts = {}
		if copied > 0 then
			table.insert(parts, "Pasted " .. copied .. " file(s)")
		end
		if skipped > 0 then
			table.insert(parts, "Skipped " .. skipped .. " file(s)")
		end
		ya.notify({
			title = "Clipboard",
			content = table.concat(parts, ", "),
			timeout = 3,
			level = "info",
		})
	end
	if #errors > 0 then
		self:notify_error("Failed to paste:\n" .. table.concat(errors, "\n"))
	end
end

---@param name string
---@param multiple boolean
---@return ClipboardConflictChoice choice
---@return ClipboardConflictChoice? apply_all
function M:ask_conflict(name, multiple)
	local prompt = name .. " exists: (o)verwrite (r)ename (s)kip"
	if multiple then
		prompt = prompt .. " (O/R/S=apply to all)"
	end
	local value, event = ya.input({
		title = prompt,
		pos = { "center", w = #prompt + 4 },
	})
	if event ~= 1 or not value or value == "" then
		return "skip", nil
	end
	local c = value:sub(1, 1)
	local apply_all = nil
	if multiple and c == c:upper() then
		c = c:lower()
		if c == "o" then
			apply_all = "overwrite"
		elseif c == "r" then
			apply_all = "rename"
		elseif c == "s" then
			apply_all = "skip"
		end
	end
	if c == "o" then
		return "overwrite", apply_all
	elseif c == "r" then
		return "rename", apply_all
	else
		return "skip", apply_all
	end
end

---@param cwd_url Url
---@param name string
---@return string
function M:unique_name(cwd_url, name)
	local base, ext = name:match("^(.+)(%.[^.]+)$")
	if not base then
		base = name
		ext = ""
	end
	local i = 1
	while true do
		local candidate = base .. " (" .. i .. ")" .. ext
		local candidate_url = cwd_url:join(candidate)
		if not fs.cha(candidate_url) then
			return tostring(candidate_url)
		end
		i = i + 1
	end
end

---@param src string
---@param dest string
---@return boolean ok
---@return string? err
function M:copy_path(src, dest)
	local src_url = Url(src)
	local dest_url = Url(dest)
	local cha, err = fs.cha(src_url)
	if not cha then
		return false, "cannot stat: " .. tostring(err)
	end

	if cha.is_dir then
		return self:copy_dir(src_url, dest_url)
	else
		local ok, copy_err = fs.copy(src_url, dest_url)
		if ok then
			return true, nil
		else
			return false, tostring(copy_err)
		end
	end
end

---@param src_url Url
---@param dest_url Url
---@return boolean ok
---@return string? err
function M:copy_dir(src_url, dest_url)
	local ok, err = fs.create("dir_all", dest_url)
	if not ok then
		return false, "mkdir failed: " .. tostring(err)
	end

	local entries, read_err = fs.read_dir(src_url, {})
	if not entries then
		return false, "read_dir failed: " .. tostring(read_err)
	end

	for _, entry in ipairs(entries) do
		local child_dest = dest_url:join(entry.name)
		if entry.cha.is_dir then
			local ok, dir_err = self:copy_dir(entry.url, child_dest)
			if not ok then
				return false, dir_err
			end
		else
			local ok, copy_err = fs.copy(entry.url, child_dest)
			if not ok then
				return false, tostring(copy_err)
			end
		end
	end

	return true, nil
end

---@return string[]? paths
---@return string? err
function M:paste_macos()
	local output, err = self:run_command("osascript", {
		"-e",
		[[
use framework "Foundation"
use framework "AppKit"
use scripting additions

set pasteboard to (current application's NSPasteboard's generalPasteboard())
set urlArray to (pasteboard's readObjectsForClasses_options_({current application's |NSURL|}, missing value))

if urlArray is missing value then return ""

set pathList to {}
repeat with u in urlArray
  set end of pathList to (u's |path|() as text)
end repeat

set AppleScript's text item delimiters to (character id 0)
return pathList as text
]],
	})
	if err then
		return nil, err
	end

	local stdout = (output and output.stdout or ""):gsub("%s+$", "")
	if stdout == "" then
		return {}, nil
	end
	local paths = {}
	for path in stdout:gmatch("[^%z]+") do
		local path = path:gsub("%s+$", "")
		if path ~= "" then
			table.insert(paths, path)
		end
	end
	return paths, nil
end

---@return string[]? paths
---@return string? err
function M:paste_linux()
	if self:linux_display_server() == "x11" then
		return self:paste_x11()
	elseif self:linux_display_server() == "wayland" then
		return self:paste_wayland()
	else
		return nil, "Unknown display server"
	end
end

---@return string[]? paths
---@return string? err
function M:paste_x11()
	local output, err = self:run_command(
		"xclip",
		{ "-o", "-selection", "clipboard", "-t", "text/uri-list" },
		{ allow_failure = true }
	)
	if err then
		return nil, err
	end
	if not (output and output.status.success) then
		return {}, nil
	end
	return self:parse_uri_list(output.stdout), nil
end

---@return string[]? paths
---@return string? err
function M:paste_wayland()
	local output, err = self:run_command("wl-paste", { "-t", "text/uri-list" }, { allow_failure = true })
	if err then
		return nil, err
	end
	if not (output and output.status.success) then
		return {}, nil
	end
	return self:parse_uri_list(output.stdout), nil
end

---@return string[]? paths
---@return string? err
function M:paste_windows()
	local output, err = self:run_command("powershell.exe", {
		"-NoProfile",
		"-NonInteractive",
		"-Sta",
		"-Command",
		[[
Add-Type -AssemblyName System.Windows.Forms
$files = [System.Windows.Forms.Clipboard]::GetFileDropList()
if ($files.Count -gt 0) {
  @($files) -join [char]10
}
]],
	})
	if err then
		return nil, err
	end

	local stdout = (output and output.stdout or ""):gsub("%s+$", "")
	if stdout == "" then
		return {}, nil
	end
	local paths = {}
	for line in stdout:gmatch("[^\r\n]+") do
		if line ~= "" then
			table.insert(paths, line)
		end
	end
	return paths, nil
end

---@param text? string
---@return string[]
function M:parse_uri_list(text)
	if not text or text == "" then
		return {}
	end
	local paths = {}
	for line in text:gmatch("[^\r\n]+") do
		if line:sub(1, 1) ~= "#" then
			local path = line:match("^file://[^/]*(/.+)")
			if path then
				path = path:gsub("%%(%x%x)", function(hex)
					return string.char(tonumber(hex, 16))
				end)
				table.insert(paths, path)
			end
		end
	end
	return paths
end

---@param path string
---@return string
function M:path_to_file_uri(path)
	local encoded = path:gsub("([^A-Za-z0-9/_.~-])", function(c)
		return string.format("%%%02X", string.byte(c))
	end)
	return "file://" .. encoded
end

---@param msg string
---@return nil
function M:notify_error(msg)
	ya.err("Clipboard", tostring(msg))
	ya.notify({ title = "Clipboard", content = msg, timeout = 6.5, level = "error" })
end

return M
