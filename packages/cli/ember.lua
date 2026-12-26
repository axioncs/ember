#!/usr/bin/env lua
-- ember CLI

local function sh(cmd)
	local pipe = io.popen(cmd)
	if not pipe then return "" end
	local out = pipe:read("a")
	pipe:close()
	return out or ""
end

-- Lua 5.4 returns true/nil from os.execute, not an exit code.
local function ok(cmd)
	return os.execute(cmd) == true
end

-- Single safe-quoting helper for every shell invocation built from a path:
-- names may contain spaces, quotes or newlines, and naive '...' wrapping
-- changes the command's meaning instead of protecting it.
local function quoteArg(value)
	return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function pathKind(path)
	local f = io.open(path, "r")
	if not f then return nil end
	local first, err = f:read(1)
	f:close()
	if first == nil and err ~= nil then return "dir" end
	return "file"
end

local function isDir(path) return pathKind(path) == "dir" end
local function isFile(path) return pathKind(path) == "file" end

local function home()
	return os.getenv("HOME") or error("HOME is not set")
end

-- Directory holding this CLI file. Assets shipped beside it (the CDP client, the
-- badge script) are found relative to it, which is the only lookup that still
-- works when the agent runs inside Steam's container: no session variables there.
local function scriptDir()
	local self = (arg and arg[0]) or ""
	local dir = self:match("^(.*)/[^/]+$")
	return dir or "."
end

local steamRootCache
local function steamRoot()
	if steamRootCache then return steamRootCache end
	local h = home()
	for _, candidate in ipairs({ h .. "/.steam/steam", h .. "/.local/share/Steam" }) do
		if isDir(candidate .. "/config") then steamRootCache = candidate; return candidate end
	end
	steamRootCache = h .. "/.local/share/Steam"
	return steamRootCache
end

local function configDir()
	local xdg = os.getenv("XDG_CONFIG_HOME")
	return (xdg and xdg ~= "" and xdg or (home() .. "/.config")) .. "/ember"
end

-- The two directories scripts/install.sh owns: the shim directory on PATH and
-- the user-level applications directory that shadows the packaged desktop
-- entry. Defined this early because both the doctor and the uninstaller read
-- them, and a `local function` below its caller is invisible to it.
local function binDir()
	local xdg = os.getenv("XDG_BIN_HOME")
	return (xdg and xdg ~= "" and xdg or (home() .. "/.local/bin"))
end

local function appsDir()
	local xdg = os.getenv("XDG_DATA_HOME")
	return (xdg and xdg ~= "" and xdg or (home() .. "/.local/share")) .. "/applications"
end

local function pacmanManaged()
	return ok("command -v pacman >/dev/null 2>&1")
		and ok("pacman -Q ember >/dev/null 2>&1")
end

local function stplugDir() return steamRoot() .. "/config/stplug-in" end
local function storeDir() return configDir() .. "/manifests" end
local function depotCacheDir() return steamRoot() .. "/depotcache" end

local function mkdirp(path) ok("mkdir -p " .. quoteArg(path)) end

local function listFiles(dir, suffix)
	local out = {}
	if not isDir(dir) then return out end
	for name in sh("ls -1 " .. quoteArg(dir) .. " 2>/dev/null"):gmatch("[^\n]+") do
		if not suffix or name:sub(-#suffix) == suffix then
			table.insert(out, name)
		end
	end
	table.sort(out)
	return out
end

-- Subdirectory names, full paths. Used where a per-account or per-app
-- directory has to be matched without knowing the level above it.
local function listDirs(dir)
	local out = {}
	if not isDir(dir) then return out end
	for name in sh("ls -1 " .. quoteArg(dir) .. " 2>/dev/null"):gmatch("[^\n]+") do
		local path = dir .. "/" .. name
		if isDir(path) then table.insert(out, path) end
	end
	table.sort(out)
	return out
end

local function readFile(path)
	local f = io.open(path, "r")
	if not f then return nil end
	local content = f:read("a")
	f:close()
	return content
end

local function trim(value)
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Collects the directives a stplug-in script contributes, keyed by app/depot
-- so duplicates across files collapse the same way the core's maps do.
local function scanScript(path)
	local out = { apps = {}, keys = {}, pins = {}, pinGid = {} }
	local content = readFile(path)
	if not content then return out end

	-- The script is named after the app it unlocks; some generators only put the
	-- app id inside a depot-key line, so the filename is authoritative.
	local stem = path:match("([^/]+)%.lua$")
	if stem and stem:match("^%d+$") then
		out.apps[stem] = true
	end

	for raw in content:gmatch("[^\n]+") do
		-- The for control variable is const in Lua 5.4; never assign to it.
		local line = trim(raw:gsub("%-%-.*$", ""))
		local name, args = line:match("^(%w+)%s*%((.*)%)$")
		if name then
			name = name:lower()
			local parts = {}
			for part in (args .. ","):gmatch("([^,]*),") do
				table.insert(parts, (trim(part):gsub('"', "")))
			end
			if name == "addappid" then
				if #parts == 1 then
					out.apps[parts[1]] = true
				elseif #parts == 3 then
					out.keys[parts[1]] = true
				end
			elseif name == "setmanifestid" and (#parts == 2 or #parts == 3) then
				out.pins[parts[1]] = true
				out.pinGid[parts[1]] = parts[2]
			end
		end
	end
	return out
end

local function count(t)
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

local function isManifestName(name)
	local depot, gid = name:match("^(%d+)_(%d+)%.manifest$")
	return depot ~= nil and gid ~= nil
end

-- Steam's content manifest starts with the 32-bit magic 0x71F617D0.
local function looksLikeManifest(path)
	local f = io.open(path, "rb")
	if not f then return false end
	local magic = f:read(4)
	f:close()
	return magic == "\208\23\246\113"
end

local function cmdImport(path)
	if not path or not isFile(path) then
		io.stderr:write("ember: no such file: " .. tostring(path) .. "\n")
		return 1
	end

	local lower = path:lower()
	local base = path:match("([^/]+)$")

	if lower:sub(-4) == ".lua" then
		mkdirp(stplugDir())
		local counts = scanScript(path)
		if not ok("cp -f " .. quoteArg(path) .. " " .. quoteArg(stplugDir() .. "/" .. base)) then
			io.stderr:write("ember: cannot copy " .. path .. " into " .. stplugDir() .. "\n")
			return 1
		end
		print(string.format("imported %s: %d app id(s), %d depot key(s), %d manifest pin(s)",
			base, count(counts.apps), count(counts.keys), count(counts.pins)))
		if count(counts.apps) == 0 and count(counts.keys) == 0 and count(counts.pins) == 0 then
			print("warning: no addappid, depot keys, or manifest pins were recognized in this file; Steam will treat it as empty")
		end
		print("Steam picks it up on the next config reload; no restart needed.")
		return 0
	end

	if lower:sub(-4) == ".zip" then
		-- Reject archives that would write outside the extraction directory
		-- before unzip gets a chance to do it.
		for entry in sh("unzip -Z1 " .. quoteArg(path) .. " 2>/dev/null"):gmatch("[^\n]+") do
			if entry:match("^/") or entry:match("^%.%.") or entry:match("/%.%./") or entry:match("^%a:") then
				io.stderr:write("ember: refusing " .. path .. ": unsafe entry '" .. entry .. "'\n")
				return 1
			end
		end

		local tmp = trim(sh("mktemp -d"))
		local extractPipe = io.popen("unzip -o -q " .. quoteArg(path) .. " -d " .. quoteArg(tmp) .. " 2>&1")
		local extractOut = (extractPipe and extractPipe:read("a")) or ""
		local extractRan = extractPipe and extractPipe:close() or false
		if not extractRan then
			ok("rm -rf " .. quoteArg(tmp))
			local lastLine = trim(extractOut:match("([^\n]*)\n*$") or "")
			io.stderr:write("ember: cannot extract " .. path .. (lastLine ~= "" and (": " .. lastLine) or "") .. "\n")
			return 1
		end

		mkdirp(storeDir())
		mkdirp(stplugDir())

		-- Two passes: manifests first, scripts last. The stplug-in directory is
		-- watched, so copying a script triggers a reload — the store has to be
		-- complete by then or the reload publishes nothing.
		local sources = {}
		for source in sh("find " .. quoteArg(tmp) .. " -type f"):gmatch("[^\n]+") do
			table.insert(sources, source)
		end

		local manifests, scripts, rejected, ignored, failed = 0, 0, 0, 0, 0
		for _, source in ipairs(sources) do
			local name = source:match("([^/]+)$")
			if isManifestName(name) then
				if looksLikeManifest(source) then
					if ok("cp -f " .. quoteArg(source) .. " " .. quoteArg(storeDir() .. "/" .. name)) then
						manifests = manifests + 1
					else
						failed = failed + 1
					end
				else
					rejected = rejected + 1
				end
			elseif name:sub(-4) ~= ".lua" then
				ignored = ignored + 1
			end
		end
		for _, source in ipairs(sources) do
			local name = source:match("([^/]+)$")
			if name:sub(-4) == ".lua" and not isManifestName(name) then
				if ok("cp -f " .. quoteArg(source) .. " " .. quoteArg(stplugDir() .. "/" .. name)) then
					scripts = scripts + 1
				else
					failed = failed + 1
				end
			end
		end

		ok("rm -rf " .. quoteArg(tmp))

		-- A manifest-only archive touches nothing the watcher watches, so force
		-- the reload explicitly.
		if manifests > 0 then
			ok("touch '" .. configDir() .. "/config.yaml'")
		end
		print(string.format("imported %s: %d manifest(s), %d script(s)", base, manifests, scripts))
		if failed > 0 then
			io.stderr:write(string.format("ember: %d file(s) could not be copied into ember's store\n", failed))
		end
		if rejected > 0 then
			print(string.format("skipped %d file(s) that are not Steam manifests", rejected))
		end
		if ignored > 0 then
			print(string.format("ignored %d file(s) that are neither manifests nor scripts", ignored))
		end
		if manifests > 0 then
			print("Manifests are published to depotcache on the next config reload.")
		end
		return failed > 0 and 1 or 0
	end

	io.stderr:write("ember: unsupported file type: " .. path .. " (expected .lua or .zip)\n")
	return 1
end

local function cmdList()
	local scripts = listFiles(stplugDir(), ".lua")
	local apps, keys, pins = {}, {}, {}
	for _, name in ipairs(scripts) do
		local counts = scanScript(stplugDir() .. "/" .. name)
		for id in pairs(counts.apps) do apps[id] = true end
		for id in pairs(counts.keys) do keys[id] = true end
		for id in pairs(counts.pins) do pins[id] = true end
	end

	print(string.format("stplug-in: %d script(s), %d app id(s), %d depot key(s), %d manifest pin(s)",
		#scripts, count(apps), count(keys), count(pins)))
	for _, name in ipairs(scripts) do
		print("  " .. name)
	end

	print(string.format("manifest store: %d file(s)", #listFiles(storeDir(), ".manifest")))
	return 0
end

-- The Steam process tree, classified. The client is the process named exactly
-- "steam"; the others are pressure-vessel (srt-bwrap, pv-adverb) and helper
-- children whose cmdline also contains steamrt64/steam.
--
-- The core's setup() returns before creating its log unless the process name is
-- "steam", so a library mapped into a helper is mapped and inert: no log, no
-- hooks, no marker. "Is the core in some pid's maps" is therefore the wrong
-- question, and it is what made `ember status` and `ember doctor` disagree.
local function procPids()
	local pids = {}
	for name in sh("ls -1 /proc 2>/dev/null"):gmatch("[^\n]+") do
		if name:match("^%d+$") then table.insert(pids, name) end
	end
	table.sort(pids, function(a, b) return tonumber(a) < tonumber(b) end)
	return pids
end

local function cmdlineOf(pid)
	local raw = readFile("/proc/" .. pid .. "/cmdline")
	if not raw then return "" end
	return (raw:gsub(string.char(0), " "))
end

local function commOf(pid)
	return trim(readFile("/proc/" .. pid .. "/comm") or "")
end

local function mapsCore(pid)
	local maps = readFile("/proc/" .. pid .. "/maps")
	if not maps then return nil end
	return maps:match("(/[^%s]*ember%-core[^%s]*)")
end

local function environValue(pid, key)
	local raw = readFile("/proc/" .. pid .. "/environ")
	if not raw then return "" end
	local pos = 1
	while pos <= #raw do
		local stop = raw:find(string.char(0), pos, true) or (#raw + 1)
		local value = raw:sub(pos, stop - 1):match("^" .. key .. "=(.*)$")
		if value then return value end
		pos = stop + 1
	end
	return ""
end

local function steamProcesses()
	local pids = {}
	for _, pid in ipairs(procPids()) do
		if cmdlineOf(pid):find("steamrt64/steam", 1, true) then
			table.insert(pids, pid)
		end
	end

	local clientPid, clientSeen, helperCorePid, helperCorePath, clientCorePath
	for _, pid in ipairs(pids) do
		if commOf(pid) == "steam" then
			clientSeen = true
			local hit = mapsCore(pid)
			if hit then clientPid, clientCorePath = pid, hit end
		elseif not helperCorePath then
			local hit = mapsCore(pid)
			if hit then helperCorePid, helperCorePath = pid, hit end
		end
	end

	return {
		pids = pids,
		clientSeen = clientSeen,
		clientPid = clientPid,
		helperCorePid = helperCorePid,
		helperCorePath = helperCorePath,
		corePath = clientCorePath,
		comm = commOf,
	}
end

-- Which sandbox shape a process list belongs to. Steam's own wrapper chain
-- (pressure-vessel, srt-bwrap) is normal and never matches; flatpak and snap
-- installs are the shapes where the audit library cannot load into the client.
local function flavorOfCmdline(cl)
	if cl:find("flatpak", 1, true) or cl:find("/app/extra/", 1, true) then
		return "flatpak"
	end
	if cl:find("/snap/", 1, true) then
		return "snap"
	end
	return nil
end

local function sandboxFlavor(pids)
	for _, pid in ipairs(pids or {}) do
		local flavor = flavorOfCmdline(cmdlineOf(pid))
		if flavor then return flavor end
	end
	return nil
end

-- The newest steam_client_steamrt64 build the updater reported installing.
-- Pure over the log text so the fixture tests can drive it.
local function buildFromLogText(text)
	local last
	for build in (text or ""):gmatch("steam_client_steamrt64 version (%d+)") do
		last = build
	end
	return last
end

local function clientBuild()
	return buildFromLogText(readFile(steamRoot() .. "/logs/console-linux.txt"))
end

-- Byte 5 of the ELF header (e_ident[4]) is the class: 01 = 32-bit, 02 =
-- 64-bit; bytes 1-4 are the 7f 'E' 'L' 'F' magic. od ships with coreutils,
-- which every ember PATH already carries; readelf does not.
local function classFromOd(out)
	local toks = {}
	for tok in (out or ""):gmatch("%x%x") do toks[#toks + 1] = tok end
	-- Without the magic this is not an ELF header, and the answer is unknown
	-- rather than 32 or 64.
	if #toks < 8 or toks[1] ~= "7f" or toks[2] ~= "45" then return nil end
	if toks[5] == "01" then return 32 end
	if toks[5] == "02" then return 64 end
	return nil
end

local function elfClass(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local head = f:read(8) or ""
	f:close()
	local toks = {}
	for byte in head:gmatch(".") do toks[#toks + 1] = string.format("%02x", byte:byte()) end
	return classFromOd(table.concat(toks, " "))
end

-- The pattern verdict of an append-only log. An abort stays in the log
-- forever, so plain presence-testing convicts a fixed build. Order decides:
-- a start marker after the last abort, with no pattern-failure line after
-- that one, means the latest injection attempt resolved the catalog. The
-- core logs no success-only line, so absence-after-a-start is the evidence.
local function patternsVerdict(log)
	if not log or log == "" then return "unknown" end
	if not log:find("Failed to find all patterns", 1, true) then
		return "ok"
	end
	local lastFail, from = 0, 1
	while true do
		local a, b = log:find("Failed to find all patterns", from, true)
		if not a then break end
		lastFail, from = b, b + 1
	end
	local tail = log:sub(lastFail)
	local started = tail:find("claimed hooking pass", 1, true)
		or tail:find("already claimed", 1, true)
	if started and not tail:find("Pattern not found", 1, true) then
		return "superseded"
	end
	return "failed"
end

-- Ludusavi's preview output, parsed into the title list the Saves tab shows:
-- one "<Name> [<size>] [+/-]:" header per detected game, save paths indented
-- below, and an "Overall:" footer. Pure over the text so fixtures drive it.
local function saveGamesFromPreview(text)
	local games = {}
	for name, size in (text or ""):gmatch("([^%\n]+) %[([^%]]+)%] %[[+-]%]:") do
		games[#games + 1] = { name = trim(name), size = trim(size) }
	end
	return games
end

-- Ludusavi's summary lines report "Games: <n>" after an operation. Pure over
-- the text so fixtures drive it; nil when the line is absent.
local function backupGameCount(text)
	return tonumber((text or ""):match("Games:%s*(%d+)"))
end

-- A preview scan writes nothing; --force-free and read-only by design. The
-- timeout keeps a hung filesystem scan from blocking the panel host forever.
local function savesScan()
	local have = trim(sh("command -v ludusavi 2>/dev/null"))
	if have == "" then return nil, "ludusavi not found on PATH" end
	local out = sh("timeout 180 '" .. have .. "' backup --preview </dev/null 2>&1")
	local games = saveGamesFromPreview(out)
	if #games == 0 then
		local last = trim(out:match("([^\n]*)\n*$") or "")
		return nil, (last ~= "" and last) or "no saves detected"
	end
	return games, nil
end

local function cmdStatus()
	print("steam root:     " .. steamRoot())

	local p = steamProcesses()

	if #p.pids == 0 then
		print("client:         not running")
		print("core loaded:    no")
	elseif not p.clientSeen then
		print(string.format("client:         %d process(es), none named steam", #p.pids))
		print("core loaded:    no")
	elseif p.corePath then
		print(string.format("client:         running (%d process(es))", #p.pids))
		print("core loaded:    yes")
	elseif p.helperCorePath then
		print(string.format("client:         running (%d process(es))", #p.pids))
		print(string.format("core loaded:    no - only in %s (pid %d)",
			p.comm(p.helperCorePid), p.helperCorePid))
	else
		print(string.format("client:         running (%d process(es))", #p.pids))
		print("core loaded:    no")
	end

	print(string.format("stplug-in:      %d script(s)", #listFiles(stplugDir(), ".lua")))
	print(string.format("manifest store: %d file(s)", #listFiles(storeDir(), ".manifest")))
	print(string.format("depotcache:     %d manifest(s)", #listFiles(depotCacheDir(), ".manifest")))
	return 0
end

-- The rclone remote (e.g. "gdrive", "onedrive") the user configured, and the
-- folder inside it. Both are read here rather than shelled out: the CLI must
-- work with only lua and rclone on PATH, and these are the only keys it needs.
--
-- The folder inside it. Namespaced to ember on purpose: another save-sync tool
-- uses a different folder name, and its files look nothing like ember's, so
-- sharing one would make each tool treat the other's data as stale and delete
-- it. It is a separate key because rclone remotes are written both as a bare
-- name ("gdrive") and with a path ("gdrive:backups/ember"), and appending to
-- either form cannot work for both.
local function cloudConfig(key)
	-- Environment wins over the file: the NixOS module sets these, and a
	-- declarative option has to beat a value left in config.yaml.
	local env = os.getenv("EMBER_CLOUD_" .. key:sub(6):upper())
	if env and env ~= "" then return env end

	local content = readFile(configDir() .. "/config.yaml")
	if not content then return nil end
	for line in content:gmatch("([^\n]+)") do
		local value = line:match("^%s*" .. key .. "%s*:%s*(.-)%s*$")
		if value and value ~= "" then return value end
	end
	return nil
end

local function cloudRemote()
	return cloudConfig("CloudRemote") or ""
end

-- Cloud is on unless the config or the NixOS option says otherwise. Mirrors
-- the core's own rule, so `status` and the library agree.
local function cloudEnabled()
	local env = os.getenv("EMBER_CLOUD")
	if env ~= nil and env ~= "" then
		local v = env:lower()
		return not (v == "0" or v == "no" or v == "false")
	end

	local content = readFile(configDir() .. "/config.yaml")
	if content then
		for line in content:gmatch("([^\n]+)") do
			local value = line:match("^%s*Cloud%s*:%s*(.-)%s*$")
			if value then
				local v = value:lower()
				return not (v == "0" or v == "no" or v == "false")
			end
		end
	end
	return true
end

local function cloudRemoteFolder()
	return cloudConfig("CloudFolder") or "ember-cloud"
end

local function cloudRoot()
	return configDir() .. "/cloud"
end

-- A bare remote name is "name:"; a remote that already carries a path is used
-- as written. Either way the trailing slash makes rclone copy contents, not
-- the directory itself.
local function cloudRemotePath()
	local remote = cloudRemote()
	if remote == "" then return "" end
	-- A bare name ("gdrive") takes the folder at its root; a remote written
	-- with a path ("gdrive:backups") gets the folder appended below it.
	local prefix = remote:match(":") and (remote .. "/") or (remote .. ":")
	return prefix .. cloudRemoteFolder()
end

local function collectDoctor(noNet)
	local rows = {}
	local group = "Client"
	local function line(label, value, state)
		table.insert(rows, { label = label, value = value, state = state or "info", group = group })
	end

	local root = steamRoot()
	if isDir(root .. "/config") then
		line("steam root", root, "ok")
	else
		line("steam root", "not found", "fail")
	end

	-- Which client branch the updater runs, its build, and whether the core's
	-- ELF class matches it. A class mismatch makes ld.so refuse the library
	-- before any hook runs, and every symptom downstream looks like an
	-- installer fault.
	do
		local sentinel = isFile(root .. "/.steam-disable-steamrt64-client")
		local bin = sentinel and (root .. "/ubuntu12_32/steam") or (root .. "/steamrt64/steam")
		local value = sentinel and "32-bit client forced" or "steamrt64"
		local build = clientBuild()
		if build then value = value .. ", build " .. build end
		local state = "info"
		if isFile(bin) then
			local class = elfClass(bin)
			local want = sentinel and 32 or 64
			if class == want then
				value = value .. ", " .. (class == 64 and "64-bit" or "32-bit") .. " (matches core)"
				state = "ok"
			elseif class then
				value = value .. ", " .. class .. "-bit client - the core cannot load"
				state = "fail"
			else
				value = value .. ", unreadable ELF header"
				state = "warn"
			end
		else
			value = value .. ", binary not present yet"
		end
		line("client binary", value, state)
	end

	local p = steamProcesses()
	local pids = p.pids

	local corePath = p.corePath or ""
	if #pids == 0 then
		line("client", "not running", "fail")
		line("core", "-", "fail")
	elseif not p.clientSeen then
		-- His case: eight processes match the steam cmdline and none is named
		-- "steam". Say what they are rather than only that nothing matched —
		-- the comm names are what distinguish a snap/flatpak client, a renamed
		-- one, or a client that is not actually running.
		line("client", string.format("%d process(es), none named steam", #pids), "fail")
		local names = {}
		for _, pid in ipairs(pids) do
			local c = p.comm(pid)
			if c ~= "" then names[c] = (names[c] or 0) + 1 end
		end
		local parts = {}
		for name, n in pairs(names) do
			table.insert(parts, string.format("%s x%d", name, n))
		end
		table.sort(parts)
		if #parts > 0 then
			line("processes", table.concat(parts, ", "), "info")
		end
		local flavor = sandboxFlavor(pids)
		if flavor then
			line("sandbox", flavor .. "-installed client - ember cannot inject: the audit library must load into the client process, and the sandbox is not that process", "fail")
		end
		line("core", "-", "fail")
	else
		line("client", string.format("running (%d process(es))", #pids), "ok")
		if corePath ~= "" then
			line("core", corePath:match("([^/]+/[^/]+/[^/]+)$") or corePath, "ok")
		elseif p.helperCorePath then
			-- The strongest single signal in this stack: mapped somewhere that
			-- is not the client, therefore never initialised.
			line("core", "loaded in " .. p.comm(p.helperCorePid) .. " (pid " .. p.helperCorePid
				.. "), not the client", "fail")
		else
			-- Distinguish "never asked to load" from "asked and failed".
			local audit = ""
			for _, pid in ipairs(pids) do
				audit = environValue(pid, "LD_AUDIT")
				if audit ~= "" then
					break
				end
			end
			if audit == "" then
				local flavor = sandboxFlavor(pids)
				if flavor then
					line("core", flavor .. "-wrapped client - ember cannot inject into a sandboxed client", "fail")
				else
					line("core", "client started without ember - launch it with steam-ember", "fail")
				end
			else
				line("core", "LD_AUDIT set but not loaded - see the terminal output", "fail")
			end
		end
	end

	if isFile(configDir() .. "/.boot-in-progress") then
		line("boot marker", "present - last start died, next start runs vanilla", "warn")
	else
		line("boot marker", "absent", "ok")
	end

	group = "Library"
	local config = readFile(configDir() .. "/config.yaml")
	if config then
		local lang = config:match("\nDepotLanguages:%s*\"?([^\"\n]*)")
		if lang == nil or trim(lang) == "" then
			line("config", "ok, depot language follows the client", "ok")
		else
			line("config", "ok, depot languages [" .. trim(lang) .. "]", "ok")
		end
		-- A world-readable config.yaml exposes app tokens and CD keys to every
		-- local account. Tighten it here so an install predating the core fix
		-- repairs itself on the next doctor run.
		local cfgPath = configDir() .. "/config.yaml"
		local mode = trim(sh("stat -c %a '" .. cfgPath .. "' 2>/dev/null"))
		if mode ~= "" and mode ~= "600" then
			if ok("chmod 600 '" .. cfgPath .. "'") then
				line("config perms", "was " .. mode .. ", tightened to 600", "ok")
			else
				line("config perms", "was " .. mode .. " and could not be tightened - chmod 600 it", "warn")
			end
		end
	else
		line("config", configDir() .. "/config.yaml missing", "warn")
	end

	local scripts = listFiles(stplugDir(), ".lua")
	local apps, keys, pins = {}, {}, {}
	local scans = {}
	for _, name in ipairs(scripts) do
		local sc = scanScript(stplugDir() .. "/" .. name)
		scans[name] = sc
		for id in pairs(sc.apps) do apps[id] = true end
		for id in pairs(sc.keys) do keys[id] = true end
		for id in pairs(sc.pins) do pins[id] = true end
	end
	line("stplug-in", string.format("%d script(s), %d app(s), %d key(s), %d pin(s)",
		#scripts, count(apps), count(keys), count(pins)), #scripts > 0 and "ok" or "info")

	-- depotcache is a staging area: Steam consumes an entry when it mounts the
	-- depot, so "not in depotcache" is expected and is not a health signal. The
	-- store is the durable copy.
	local stored = listFiles(storeDir(), ".manifest")
	local cached = listFiles(depotCacheDir(), ".manifest")
	line("manifest store", string.format("%d file(s)", #stored), #stored > 0 and "ok" or "info")
	line("depotcache", string.format("%d manifest(s), staged on demand", #cached), "info")

	group = "Cloud"
	-- Cloud saves for added games are served from the local store by the core;
	-- moving them off the machine is the CLI's job, and it needs rclone.
	if isDir(configDir() .. "/cloud") then
		local hasRclone = trim(sh("command -v rclone 2>/dev/null")) ~= ""
		local remote = cloudRemote()
		if not hasRclone then
			line("cloud", "rclone not installed - saves stay local", "warn")
		elseif remote == "" then
			line("cloud", "no CloudRemote set - saves stay local", "warn")
		else
			line("cloud", string.format("%s (%s)", remote, cloudRemotePath() .. "/"), "ok")
			-- An expired provider token otherwise reads as "cloud broken" only
			-- when a push fails minutes later. Probe now; EMBER_DOCTOR_NO_NET=1
			-- skips it for offline runs.
			if not noNet and os.getenv("EMBER_DOCTOR_NO_NET") ~= "1" then
				local rc = trim(sh("timeout 5 rclone lsf " .. quoteArg(cloudRemotePath()) .. " >/dev/null 2>&1; echo $?"))
				if rc == "0" then
					line("cloud remote", "reachable", "ok")
				elseif rc == "124" then
					line("cloud remote", "probe timed out after 5s", "warn")
				else
					line("cloud remote", "not reachable (exit " .. rc .. ") - token expired, quota, or network", "warn")
				end
			end
		end
	else
		line("cloud", "no store yet", "info")
	end

	group = "Coverage"
	-- Every pin has to have its manifest in the store, or the install fails with
	-- "No connection" when Steam asks the server for a manifest request code.
	local storeSet = {}
	for _, name in ipairs(stored) do storeSet[name] = true end
	local totalPins, missingPins = 0, 0
	local missingByApp = {}
	for _, name in ipairs(scripts) do
		local sc = scans[name]
		local appMissing = 0
		for depot, gid in pairs(sc.pinGid) do
			totalPins = totalPins + 1
			if not storeSet[depot .. "_" .. gid .. ".manifest"] then
				missingPins = missingPins + 1
				appMissing = appMissing + 1
			end
		end
		if appMissing > 0 then
			table.insert(missingByApp, string.format("%s (%d)", name:gsub("%.lua$", ""), appMissing))
		end
	end
	line("coverage", string.format("%d of %d pin(s) have a manifest",
		totalPins - missingPins, totalPins), missingPins == 0 and "ok" or "warn")
	if missingPins > 0 then
		line("", "incomplete: " .. table.concat(missingByApp, ", "), "info")
	end

	group = "Client"
	local log = (readFile(home() .. "/.ember.log") or ""):gsub(string.char(0), "")
	if log == "" then
		-- setup() creates this log before it does anything else, so an empty
		-- one with a client running means the core never initialised. It is
		-- the same fault the core line reports; say it once, as a failure.
		local state = p.clientSeen and "fail" or "info"
		line("log", "empty - the core never initialised", state)
	else
		local verdict = patternsVerdict(log)
		if verdict == "superseded" then
			line("patterns", "resolved (last abort superseded by a clean start)", "ok")
		elseif verdict == "ok" then
			line("patterns", "resolved", "ok")
		else
			local names = {}
			for name in log:gmatch("Pattern not found: ([^\n]+)") do
				table.insert(names, name)
			end
			line("patterns", "FAILED: " .. (#names > 0 and table.concat(names, ", ") or "see log"), "fail")
		end

		if log:find("did not finish; running vanilla", 1, true) then
			line("last start", "boot guard tripped - ran vanilla", "warn")
		end
		if log:find("Captured SteamID", 1, true) then
			line("ownership", "SteamID captured", "ok")
		else
			line("ownership", "no SteamID captured yet (not logged in?)", "warn")
		end
	end

	-- The library loads only into a client started through ember. Two launch
	-- paths exist and neither shadows the other: `steam`/"Steam" (vanilla) and
	-- `steam-ember`/"Wired Steam" (ember). So the check is that the launcher is
	-- reachable and its entry exists -- never that `steam` was hijacked. A shim
	-- or a patched steam.desktop is now a fault, not a success: it means an
	-- older install is still redirecting the vanilla client.
	do
		local isNixos = isFile("/etc/NIXOS")
		local isPacman = pacmanManaged()
		local bin = binDir()
		local wired = appsDir() .. "/wired-steam.desktop"
		local steamEntry = appsDir() .. "/steam.desktop"
		local launcher = trim(sh("command -v steam-ember 2>/dev/null"))
		local source
		if launcher ~= "" then
			source = isNixos and "nixos module" or (isPacman and "pacman" or "script installer")
		end

		if source then
			line("launcher", "steam-ember present (" .. source .. ")", "ok")
		elseif isNixos then
			line("launcher", "steam-ember not on PATH - is programs.ember.enable set?", "warn")
		elseif isPacman then
			line("launcher", "steam-ember not on PATH - reinstall with pacman -S ember", "warn")
		else
			line("launcher", "steam-ember not on PATH - re-run the installer", "warn")
		end

		if not isNixos then
			if isFile(wired) or (isPacman and isFile("/usr/share/applications/wired-steam.desktop")) then
				line("desktop entry", "Wired Steam present", "ok")
			else
				line("desktop entry", "Wired Steam missing - menu launches cannot start ember", "warn")
			end

			-- Legacy residue: an old installer's shim or a patched Steam entry.
			local legacyShim = isFile(bin .. "/steam")
				and trim(sh(("grep -c 'ember' '%s' 2>/dev/null || true"):format(bin .. "/steam"))) ~= "0"
			local legacyEntry = isFile(steamEntry)
				and trim(sh(("grep -c 'X-Ember' '%s' 2>/dev/null || true"):format(steamEntry))) ~= "0"
			if legacyShim or legacyEntry then
				line("steam", "an older install still redirects vanilla Steam - re-run the installer", "warn")
			else
				line("steam", "vanilla (untouched)", "ok")
			end
		end
	end

	return rows
end

local function jsonString(value)
	local bs = string.char(92)
	local s = tostring(value or "")
	s = s:gsub(bs, bs .. bs):gsub('"', bs .. '"'):gsub("\n", bs .. "n"):gsub("\r", bs .. "r"):gsub("	", bs .. "t")
	return '"' .. s .. '"'
end

local function doctorJson(rows)
	local fails, warns = 0, 0
	local parts = {}
	for _, row in ipairs(rows) do
		if row.state == "fail" then fails = fails + 1
		elseif row.state == "warn" then warns = warns + 1 end
		local groupText = row.group and row.group ~= "" and (',"group":' .. jsonString(row.group)) or ""
		parts[#parts + 1] = string.format('{"label":%s,"value":%s,"state":%s%s}',
			jsonString(row.label), jsonString(row.value), jsonString(row.state or "info"), groupText)
	end
	return string.format('{"schema":1,"fails":%d,"warns":%d,"checks":[%s]}',
		fails, warns, table.concat(parts, ",")), fails
end

local function cmdDoctor(jsonMode)
	local rows = collectDoctor()
	local json = doctorJson(rows)

	if jsonMode then
		print(json)
		return json:find('"fails":0', 1, true) and 0 or 1
	end

	local fails, warns = 0, 0
	for _, row in ipairs(rows) do
		if row.state == "fail" then fails = fails + 1
		elseif row.state == "warn" then warns = warns + 1 end
	end

	local tags = { ok = "ok", warn = "WARN", fail = "FAIL", info = "" }
	print("ember doctor\n")
	for _, row in ipairs(rows) do
		print(string.format("  %-17s %-46s %s", row.label, row.value, tags[row.state] or ""))
	end
	print("")
	if fails > 0 then
		print(string.format("%d failure(s), %d warning(s)", fails, warns))
		return 1
	end
	if warns > 0 then
		print(string.format("%d warning(s)", warns))
		return 0
	end
	print("all checks passed")
	return 0
end

-- Everything a single imported app leaves outside its own script: the depot
-- manifests it pinned, its cached ownership tickets, its staged depotcache
-- blobs, and its cloud saves. Both `remove` and `remove all` go through here so
-- a bulk removal is not a weaker version of the single one.
--
-- Deliberately NOT touched: config.yaml (ember keeps working, just with fewer
-- apps), the Steam client itself, and any app the account actually owns.
local function forgetApp(appid, keepManifests)
	local script = stplugDir() .. "/" .. appid .. ".lua"
	if not isFile(script) then
		return false, "nothing imported for " .. appid
	end

	local sc = scanScript(script)
	local removedManifests, removedTickets, removedDepots = 0, 0, 0

	for depot, gid in pairs(sc.pinGid) do
		local name = depot .. "_" .. gid .. ".manifest"
		local pinned = storeDir() .. "/" .. name
		if (not keepManifests or not keepManifests[name]) and isFile(pinned) then
			ok("rm -f '" .. pinned .. "'")
			removedManifests = removedManifests + 1
		end
		-- The client purges depotcache entries for an app whose update it
		-- cancels, so these are cache, not data: safe to drop.
		local staged = depotCacheDir() .. "/" .. name
		if isFile(staged) then
			ok("rm -f '" .. staged .. "'")
			removedDepots = removedDepots + 1
		end
	end

	for _, name in ipairs({ "ticket_", "encryptedTicket_" }) do
		local path = configDir() .. "/cache/" .. name .. appid .. ".yaml"
		if isFile(path) then
			ok("rm -f '" .. path .. "'")
			removedTickets = removedTickets + 1
		end
	end

	-- Cloud saves live per account, and the account id is not known here: match
	-- the app directory under any account rather than guessing one.
	local cloudRoot = configDir() .. "/cloud"
	for _, account in ipairs(listDirs(cloudRoot)) do
		local path = account .. "/" .. appid
		if isDir(path) then
			ok("rm -rf '" .. path .. "'")
		end
	end

	ok("rm -f '" .. script .. "'")
	return true, {
		manifests = removedManifests,
		tickets = removedTickets,
		depots = removedDepots,
	}
end

local function cmdRemove(appid)
	if not appid or not appid:match("^%d+$") then
		io.stderr:write("ember: usage: ember remove <appid>\n")
		return 2
	end

	-- A depot manifest can be pinned by more than one app, so keep whatever the
	-- remaining scripts still reference.
	local keep = {}
	for _, name in ipairs(listFiles(stplugDir(), ".lua")) do
		if name ~= appid .. ".lua" then
			local other = scanScript(stplugDir() .. "/" .. name)
			for depot, gid in pairs(other.pinGid) do
				keep[depot .. "_" .. gid .. ".manifest"] = true
			end
		end
	end

	local done, detail = forgetApp(appid, keep)
	if not done then
		io.stderr:write("ember: " .. tostring(detail) .. "\n")
		return 1
	end

	-- Touch the config so the watcher reloads without waiting for a change.
	ok("touch '" .. configDir() .. "/config.yaml'")

	print(string.format("removed %s: 1 script, %d manifest(s), %d ticket(s), %d depotcache entr(ies)",
		appid, detail.manifests, detail.tickets, detail.depots))
	return 0
end

-- Every imported app id, taken from the stplug-in scripts themselves rather than
-- from `ember list` output, so the answer is the same whether or not a client
-- is running.
local function importedAppIds()
	local scripts = listFiles(stplugDir(), ".lua")
	table.sort(scripts, function(a, b)
		local na = tonumber(a:match("^(%d+)")) or 0
		local nb = tonumber(b:match("^(%d+)")) or 0
		if na ~= nb then return na < nb end
		return a < b
	end)
	local ids = {}
	for _, name in ipairs(scripts) do
		local appid = name:match("^(%d+)")
		if appid then table.insert(ids, appid) end
	end
	return ids
end

-- Removes every imported app. Apps the account owns are not touched, and
-- neither is ember itself: `ember uninstall` is the teardown.
--
-- Manifests are swept after the apps, because a depot can be pinned by several
-- of them: with the scripts gone, anything still in the store is unreferenced.
-- That is a bounded fix-up, not a retry loop.
local function cmdRemoveAll()
	local ids = importedAppIds()
	if #ids == 0 then
		print("no imported apps to remove")
		return 0
	end

	local scripts, manifests, tickets, depots, failed = 0, 0, 0, 0, 0
	for _, appid in ipairs(ids) do
		io.write(("remove %s ... "):format(appid))
		io.flush()
		local done, detail = forgetApp(appid, nil)
		if done then
			scripts = scripts + 1
			manifests = manifests + detail.manifests
			tickets = tickets + detail.tickets
			depots = depots + detail.depots
			print("ok")
		else
			failed = failed + 1
			print("failed (" .. tostring(detail) .. ")")
		end
	end

	for _, name in ipairs(listFiles(storeDir(), ".manifest")) do
		ok("rm -f '" .. storeDir() .. "/" .. name .. "'")
		manifests = manifests + 1
	end

	-- Touch the config so the watcher reloads whether or not every app went.
	ok("touch '" .. configDir() .. "/config.yaml'")

	print(string.format("removed %d app(s): %d manifest(s), %d ticket(s), %d depotcache entr(ies)",
		scripts, manifests, tickets, depots))
	if failed > 0 then
		print(string.format("%d app(s) could not be removed", failed))
		return 1
	end
	return 0
end

local function dataDir()
	local xdg = os.getenv("XDG_DATA_HOME")
	return (xdg and xdg ~= "" and xdg or (home() .. "/.local/share")) .. "/ember"
end

local function installedVersion()
	local text = readFile(dataDir() .. "/VERSION")
	if text and trim(text) ~= "" then return trim(text) end
	-- A NixOS install has no data-dir VERSION; the CLI package path carries it.
	local fromStore = scriptDir():match("ember%-cli%-([^/]+)/share/ember")
	if fromStore then return fromStore end
	if pacmanManaged() then
		local ver = trim(sh("pacman -Q ember 2>/dev/null")):match("^ember%s+(%S+)")
		if ver then return (ver:gsub("-%d+$", "")) end
	end
	return ""
end

local function parseReleaseManifest(text)
	if not text then return nil end
	local tag = text:match('"tag"%s*:%s*"([^"]+)"')
	local version = text:match('"version"%s*:%s*"([^"]+)"')
	local sha = text:match('"sha256"%s*:%s*"([0-9a-f]+)"')
	local channel = text:match('"channel"%s*:%s*"([^"]+)"')
	-- Optional: the Steam client build this release's pattern catalog was
	-- verified against. Numeric or quoted; absent on older releases.
	local verified = text:match('"steam_client_verified_build"%s*:%s*"?([0-9]+)')
	if not tag or not version then return nil end
	return { tag = tag, version = version, sha256 = sha, channel = channel or "stable",
		verified_build = verified }
end

-- The release publishes ember-manifest.json with a stable latest/ URL. Fall
-- back to the GitHub API for older releases that predate the manifest. Beta
-- is the newest tag with a -beta suffix; GitHub's "latest" excludes those.
local function latestStableRelease()
	local body = sh("curl -fsSL --connect-timeout 5 --max-time 15 https://github.com/axioncs/ember/releases/latest/download/ember-manifest.json 2>/dev/null")
	local manifest = parseReleaseManifest(body)
	if manifest then return manifest end
	local api = sh("curl -fsSL --connect-timeout 5 --max-time 15 https://api.github.com/repos/axioncs/ember/releases/latest 2>/dev/null")
	local tag = api:match('"tag_name"%s*:%s*"([^"]+)"')
	if tag then return { tag = tag, version = (tag:gsub("^v", "")), channel = "stable" } end
	return nil
end

local function latestBetaRelease()
	local body = sh("curl -fsSL --connect-timeout 5 --max-time 15 'https://api.github.com/repos/axioncs/ember/releases?per_page=20' 2>/dev/null")
	local tag = body:match('"tag_name"%s*:%s*"([^"]*%-beta[^"]*)"')
	if not tag then return nil end
	local manifestBody = sh("curl -fsSL --connect-timeout 5 --max-time 15 'https://github.com/axioncs/ember/releases/download/"
		.. tag .. "/ember-manifest.json' 2>/dev/null")
	local manifest = parseReleaseManifest(manifestBody)
	if manifest then return manifest end
	return { tag = tag, version = (tag:gsub("^v", "")), channel = "beta" }
end

local function latestRelease(channel)
	if channel == "beta" then return latestBetaRelease() end
	return latestStableRelease()
end

-- The launcher files belong to the installer, not to ember's state, so the
-- teardown has to know which installer wrote them. Two exist and they use
-- different markers:
--
--   scripts/install.sh   Arch/Fedora, user-level. Writes ~/.local/bin/{ember,
--                        steam-ember} and ~/.local/share/applications/
--                        wired-steam.desktop. Steam's own launchers are never
--                        touched. It never installs a setup.sh.
--   setup.sh             the release tarball. Writes the wrapper and its own
--                        steam-ember launcher, and owns its own uninstall.
--
-- Telling an install.sh machine to run setup.sh is what leaves Steam launching
-- through a shim whose target has already been deleted.
local function refreshDesktopDatabase()
	if trim(sh("command -v update-desktop-database 2>/dev/null")) ~= "" then
		ok("update-desktop-database '" .. appsDir() .. "' >/dev/null 2>&1")
	end
end

-- Restores the file the installer moved aside, or deletes the one it wrote.
-- A file without the marker is the user's own and is left alone.
local function restoreOrRemove(path, marker)
	if not isFile(path) then return nil end
	if marker ~= "" and trim(sh(("grep -c '%s' '%s' 2>/dev/null || true"):format(marker, path))) == "0" then
		return nil
	end
	local backup = path .. ".pre-ember"
	if isFile(backup) then
		ok(("mv -f '%s' '%s'"):format(backup, path))
	else
		ok(("rm -f '%s'"):format(path))
	end
	return path
end

-- Undoes scripts/install.sh's launcher files: the steam-ember launcher and the
-- `ember` wrapper, the Wired Steam entry, and anything an older version left
-- redirecting vanilla Steam (a ~/.local/bin/steam shim and a patched
-- steam.desktop, both restored from their .pre-ember backups). Nothing here
-- needs root, which is the point of that installer — it never touches a
-- package-owned file.
local function unpatchScriptInstall()
	local changed = false
	local bin = binDir()

	if restoreOrRemove(bin .. "/steam", "ember") then changed = true end

	for _, name in ipairs({ "steam-ember", "ember" }) do
		local path = bin .. "/" .. name
		if isFile(path) then
			ok(("rm -f '%s'"):format(path))
			changed = true
		end
	end

	-- The entry this installer writes today. It is ember's own file, so no
	-- marker test is needed: the name is the marker.
	if isFile(appsDir() .. "/wired-steam.desktop") then
		ok(("rm -f '%s'"):format(appsDir() .. "/wired-steam.desktop"))
		changed = true
		refreshDesktopDatabase()
	end

	-- Legacy residue from an older install: vanilla Steam was shadowed by a
	-- user-level steam.desktop and a shim. Both are restored, not left behind,
	-- or `steam` would keep starting ember after the launcher is gone.
	if restoreOrRemove(appsDir() .. "/steam.desktop", "X-Ember") then
		changed = true
		refreshDesktopDatabase()
	end

	return changed
end

-- Which installer owns this machine, by what it left behind. A tarball install
-- also has an ember-core.so and a VERSION in the data dir, so the script
-- installer's own marker has to be checked first.
local function scriptInstallPresent()
	if isFile(dataDir() .. "/install-flags") then return true end
	if isFile(binDir() .. "/steam-ember") then return true end
	if isFile(dataDir() .. "/ember.lua") and isFile(dataDir() .. "/ember-core.so") then return true end
	return false
end

local function removeUserUnits()
	local xdg = os.getenv("XDG_CONFIG_HOME")
	local unitDir = (xdg and xdg ~= "" and xdg or (home() .. "/.config")) .. "/systemd/user"
	local changed = false
	for _, name in ipairs({ "ember-ui-watch.service", "ember-cloud-push.service", "ember-cloud-push.timer" }) do
		local path = unitDir .. "/" .. name
		if isFile(path) then
			ok(("rm -f '%s'"):format(path))
			changed = true
		end
	end
	if changed then
		sh("systemctl --user daemon-reload >/dev/null 2>&1 || true")
		print("removed ember's user units; re-enable them after reinstalling")
	end
	return changed
end

-- Default uninstall removes the program files only: launchers, user units and
-- the payload in the data dir. Imported apps, config, the manifest store and
-- cloud saves stay; purge removes those too. NixOS/pacman installs are owned
-- by their package manager, so both paths refuse there.
local function cmdUninstall(purge)
	if isFile("/etc/NIXOS") then
		print("ember is managed by the NixOS module here; it cannot uninstall itself.")
		print("")
		print("  remove imported apps:  ember remove all")
		print("  disable the module:    programs.ember.enable = false wherever your")
		print("                         system defines it, then rebuild")
		print("")
		print("  ember remove all is still safe to run first: it clears the apps")
		print("  the module's rebuild will not touch.")
		return 1
	end

	if pacmanManaged() then
		print("ember is managed by pacman here; it cannot uninstall itself.")
		print("")
		print("  remove imported apps:  ember remove all")
		print("  then:                  sudo pacman -R ember")
		print("")
		print("  config and manifests in ~/.config/ember survive a pacman")
		print("  removal; only the packaged files under /usr go away.")
		return 1
	end

	if purge then
		print("ember purge deletes everything ember owns, including:")
		print("  - every imported app")
		print("  - config, manifest store and cloud saves in " .. configDir())
		print("  - all state in " .. dataDir())
		io.write("type 'purge' to continue: ")
		io.flush()
		local answer = io.read()
		if not answer or trim(answer) ~= "purge" then
			print("aborted; nothing removed")
			return 1
		end
		print("removing imported apps first ...")
		cmdRemoveAll()
		print("")
	end

	-- Tarball layout: setup.sh owns the wrapper, the desktop entries and the
	-- shell rc edits, and its uninstaller is the only thing that knows how to
	-- undo all three. Hand off rather than keep a second copy of that logic.
	-- It removes the payload dir but never imported apps or ~/.config/ember,
	-- which also keeps the default (non-purge) contract on this path.
	local setup = nil
	for _, candidate in ipairs({
		dataDir() .. "/setup.sh",
		scriptDir() .. "/setup.sh",
		home() .. "/.local/share/ember/setup.sh",
	}) do
		if isFile(candidate) then setup = candidate break end
	end

	if setup then
		-- os.execute, not sh(): the installer's own report is the user's only
		-- account of what it restored, and capturing it shows nothing at all.
		local ok_run, how, code = os.execute(("bash '%s' uninstall"):format(setup))
		if ok_run == true then
			if purge then
				if isDir(dataDir() .. "/system-launcher-backup") then
					print("kept " .. dataDir() .. "/system-launcher-backup: a launcher")
					print("restore is still pending; finish it with setup.sh uninstall")
				else
					ok(("rm -rf '%s'"):format(dataDir()))
				end
				ok(("rm -rf '%s'"):format(configDir()))
				print("ember purged. Restart Steam so a running client drops the library.")
			else
				print("")
				print("imported apps, config, manifests and cloud saves were kept.")
				print("remove them too with: ember purge")
			end
			return 0
		end
		if how == "exit" and type(code) == "number" then return code end
		return 1
	end

	if scriptInstallPresent() then
		if unpatchScriptInstall() then
			print("removed ember's launchers; Steam's own are untouched")
		else
			print("no ember launcher found to remove")
		end
	else
		print("no ember launcher found (looked for ~/.local/bin/steam-ember")
		print("and wired-steam.desktop)")
	end

	removeUserUnits()

	local data = dataDir()
	if purge then
		ok(("rm -rf '%s'"):format(data))
		ok(("rm -rf '%s'"):format(configDir()))
	else
		for _, name in ipairs({
			"ember-core.so", "ember-library-inject.so", "ember.lua", "VERSION",
			"install-flags", "ember-cdpd", "badge.js", "panel.js",
		}) do
			ok(("rm -rf '%s/%s'"):format(data, name))
		end
		ok(("rmdir '%s' 2>/dev/null"):format(data))
	end

	print("")
	if purge then
		print("ember purged. Restart Steam so a running client drops the library.")
	else
		print("ember removed; imported apps, config, manifests and cloud saves were kept.")
		print("remove those too with: ember purge")
		print("Restart Steam so a running client drops the library.")
	end
	return 0
end

local function cmdUpdate(checkOnly, channel)
	channel = channel or "stable"
	-- On NixOS the library comes from the flake; installing over it would be
	-- overwritten on the next rebuild anyway.
	if isFile("/etc/NIXOS") then
		print("ember is managed by the NixOS module here.")
		print("  Bump the ember input in whatever defines programs.ember")
		print("  (a flake input or your configuration), then rebuild as usual.")
		return 1
	end

	if pacmanManaged() then
		print("ember is managed by pacman here.")
		print("  sudo pacman -Syu")
		return 1
	end

	local installed = installedVersion()
	local release = latestRelease(channel)
	local latest = release and release.tag or ""
	if latest == "" then
		io.stderr:write("ember: cannot reach github.com to check for releases\n")
		return 1
	end

	print(string.format("channel    %s", channel))
	print(string.format("installed  %s", installed ~= "" and installed or "unknown"))
	print(string.format("latest     %s", latest))

	-- The manifest may name the client build this release's catalog was
	-- verified against. A mismatch is early warning, not a verdict: doctor is
	-- what says whether patterns actually resolved on the running client.
	if release and release.verified_build then
		local build = clientBuild()
		if build and build ~= release.verified_build then
			print(string.format(
				"note       catalog verified against client build %s; installed build is %s",
				release.verified_build, build))
			print("           after a client update run `ember doctor` to confirm patterns still resolve")
		end
	end

	-- A source install is stamped <tag>+source-<sha>: it must never compare
	-- equal to the release tag, or `ember update` calls it current while it
	-- runs different code.
	local fromSource = installed:find("+source-", 1, true) ~= nil
	local installedTag = installed:gsub("%+source%-.*$", "")

	if not fromSource and installedTag == latest then
		print("up to date")
		return 0
	end
	if fromSource then
		print("built from source; a release install replaces it")
	end

	if checkOnly then
		print("a newer release is available: ember update")
		return 0
	end

	print("")
	local flags = ""
	local chosen = readFile(dataDir() .. "/install-flags")
	if chosen then flags = trim(chosen) end
	local cmd = string.format(
		"curl -fsSL https://raw.githubusercontent.com/axioncs/ember/%s/scripts/install.sh | sh",
		latest ~= "" and latest or "main")
	if flags ~= "" then cmd = string.format("%s -s -- %s", cmd, flags) end
	local ok_run = os.execute(cmd)
	return ok_run == true and 0 or 1
end

local function humanSize(n)
	local units = { "B", "KiB", "MiB", "GiB", "TiB" }
	local value, unit = tonumber(n) or 0, 1
	while value >= 1024 and unit < #units do
		value = value / 1024
		unit = unit + 1
	end
	if unit == 1 then return string.format("%d %s", value, units[unit]) end
	return string.format("%.1f %s", value, units[unit])
end

-- ---------------------------------------------------------------------------
-- Cloud saves: rclone-backed sync of the added-app save store
--
-- The core serves Cloud.* RPCs from <config>/cloud for apps the account does
-- not own, so saves accumulate as plain files there. Nothing in this file
-- touches the network: every command is one rclone invocation, which keeps
-- OAuth, token refresh, retry and every provider rclone supports out of the
-- client and out of ember. The layout on the remote mirrors the local one,
-- <account>/<app>/…, so the remote stays readable without ember.
-- ---------------------------------------------------------------------------

local function cloudReady(needStore)
	if not cloudEnabled() then
		io.stderr:write("ember: cloud saves are off (Cloud: no)\n")
		io.stderr:write("ember: set Cloud: yes in " .. configDir() .. "/config.yaml first\n")
		return false
	end
	if trim(sh("command -v rclone 2>/dev/null")) == "" then
		io.stderr:write("ember: rclone is not installed\n")
		io.stderr:write("ember: install it, then: rclone config\n")
		return false
	end
	if cloudRemote() == "" then
		io.stderr:write("ember: no CloudRemote in " .. configDir() .. "/config.yaml\n")
		io.stderr:write("ember: add  CloudRemote: <name>  naming a remote from 'rclone listremotes'\n")
		return false
	end
	-- A pull creates the store; only a push needs one to exist already.
	if needStore and not isDir(cloudRoot()) then
		io.stderr:write("ember: no save store yet at " .. cloudRoot() .. "\n")
		io.stderr:write("ember: launch an added game once, then sync\n")
		return false
	end
	return true
end

-- Change numbers are per (account, app). A plain rclone sync makes one side
-- identical to the other, including a *lower* `cn` when the other machine has
-- already published a newer batch. Compare before syncing; the core's own
-- guarded setter cannot see the remote.
local function cloudCNMapLocal()
	local map = {}
	local root = cloudRoot()
	for account in sh("ls -1 '" .. root .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		if account:match("^%d+$") then
			local accountPath = root .. "/" .. account
			for app in sh("ls -1 '" .. accountPath .. "' 2>/dev/null"):gmatch("([^\n]+)") do
				if app:match("^%d+$") then
					local key = account .. "/" .. app
					local raw = readFile(accountPath .. "/" .. app .. "/cn")
					local n = raw and trim(raw):match("^%d+$")
					map[key] = tonumber(n or "0") or 0
				end
			end
		end
	end
	return map
end


-- Pure so it can be tested without rclone: only apps present on both sides can
-- regress. The direction names the side that would be overwritten.
local function cnRegressions(localMap, remoteMap, direction)
	local bad = {}
	for key, localCN in pairs(localMap) do
		local remoteCN = remoteMap[key]
		if remoteCN ~= nil then
			local badPush = direction == "push" and remoteCN > localCN
			local badPull = direction == "pull" and localCN > remoteCN
			if badPush or badPull then
				table.insert(bad, string.format("%s local=%d remote=%d", key, localCN, remoteCN))
			end
		end
	end
	table.sort(bad)
	return bad
end

local function refuseCNRegression(bad, direction)
	if #bad == 0 then return false end
	io.stderr:write("ember: refusing cloud " .. direction .. ": the change number would go backwards\n")
	for _, item in ipairs(bad) do io.stderr:write("ember:   " .. item .. "\n") end
	if direction == "push" then
		io.stderr:write("ember: the remote is newer for these apps - run `ember cloud pull` first\n")
	else
		io.stderr:write("ember: this machine is newer for these apps - run `ember cloud push` first\n")
	end
	return true
end

-- Two sides with the same change number but different blobs have diverged.
-- The CN guard owns the case where one side is simply older; this one needs a
-- human choice, and neither sync direction may silently pick one.
local function parseCloudManifest(text)
	local map = {}
	if not text then return map end
	for line in text:gmatch("([^\n]+)") do
		local sha, size, timestamp, path = line:match("^(%x+)%s+(%d+)%s+(%d+)%s+(.+)$")
		if sha and #sha == 64 and path ~= "" then
			map[path] = { sha = sha, size = size, timestamp = timestamp }
		end
	end
	return map
end

local function cloudDivergences(localMap, remoteMap, localCN, remoteCN)
	local bad = {}
	if localCN ~= remoteCN then return bad end
	for path, left in pairs(localMap) do
		local right = remoteMap[path]
		if right and right.sha ~= left.sha then table.insert(bad, path) end
	end
	table.sort(bad)
	return bad
end

local function cloudRemoteSnapshot(dst)
	local wrapped = sh("rclone lsf -R --files-only --format p " .. quoteArg(dst) .. " 2>&1; echo EMBER-EXIT:$?")
	local rc = tonumber(wrapped:match("EMBER%-EXIT:(%d+)%s*$") or "")
	local listing = wrapped:gsub("EMBER%-EXIT:%d+%s*$", "")
	local function tailLines(text, count)
		local lines = {}
		for line in text:gmatch("[^\n]+") do table.insert(lines, line) end
		local kept = {}
		for i = math.max(1, #lines - count + 1), #lines do table.insert(kept, lines[i]) end
		return table.concat(kept, "; ")
	end
	if not rc or rc ~= 0 then
		return nil, "could not list the remote " .. dst .. ": " .. tailLines(listing, 3)
	end
	local accounts, keys, seenKey = {}, {}, {}
	for line in listing:gmatch("[^\n]+") do
		local account = line:match("^(%d+)/")
		if account then accounts[account] = true end
		local a, app = line:match("^(%d+)/(%d+)/cn$")
		if a then
			local key = a .. "/" .. app
			if not seenKey[key] then seenKey[key] = true; table.insert(keys, key) end
		end
	end
	table.sort(keys)
	local snap = { accounts = accounts, keys = keys, cn = {}, manifest = {} }
	if #keys == 0 then return snap end
	local tmp = trim(sh("mktemp -d"))
	if tmp == "" then return nil, "could not create a temporary directory to read the remote snapshot" end
	local copied = sh("rclone copy " .. quoteArg(dst) .. " " .. quoteArg(tmp) .. " --include '*/cn' --include '*/manifest' 2>&1; echo EMBER-EXIT:$?")
	local copyRc = tonumber(copied:match("EMBER%-EXIT:(%d+)%s*$") or "")
	if not copyRc or copyRc ~= 0 then
		ok("rm -rf " .. quoteArg(tmp))
		return nil, "could not read the remote change numbers: " .. tailLines(copied:gsub("EMBER%-EXIT:%d+%s*$", ""), 3)
	end
	for _, key in ipairs(keys) do
		local cnRaw = readFile(tmp .. "/" .. key .. "/cn")
		local manifestRaw = readFile(tmp .. "/" .. key .. "/manifest") or ""
		local cn = tonumber(trim(cnRaw or ""):match("^%d+$") or "0") or 0
		snap.cn[key] = cn
		snap.manifest[key] = { cn = cn, manifest = parseCloudManifest(manifestRaw), raw = manifestRaw }
	end
	ok("rm -rf " .. quoteArg(tmp))
	return snap
end

local function cloudSnapshotLocal()
	local out = {}
	local root = cloudRoot()
	for account in sh("ls -1 '" .. root .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		if account:match("^%d+$") then
			for app in sh("ls -1 '" .. root .. "/" .. account .. "' 2>/dev/null"):gmatch("([^\n]+)") do
				if app:match("^%d+$") then
					local base = root .. "/" .. account .. "/" .. app
					local raw = readFile(base .. "/cn")
					local cn = tonumber(trim(raw or ""):match("^%d+$") or "0") or 0
					out[account .. "/" .. app] = {
						cn = cn,
						manifest = parseCloudManifest(readFile(base .. "/manifest")),
					}
				end
			end
		end
	end
	return out
end

local function cloudSnapshotRemote(dst)
	local snap, err = cloudRemoteSnapshot(dst)
	if not snap then return {}, err end
	return snap.manifest
end

local function conflictsDir(account, app)
	return cloudRoot() .. "/" .. account .. "/" .. app .. "/conflicts"
end

local function resolutionKey(path, localSha, remoteSha)
	return path .. "\t" .. localSha .. "\t" .. remoteSha
end

local function loadResolutions(account, app)
	local set = {}
	local raw = readFile(conflictsDir(account, app) .. "/resolutions")
	if raw then
		for line in raw:gmatch("([^\n]+)") do
			local path, left, right, choice, stamp =
				line:match("^([^	]+)	(%x+)	(%x+)	(%a+)	(%d+)$")
			if path and (choice == "local" or choice == "remote") then
				set[resolutionKey(path, left, right)] = { choice = choice, stamp = stamp }
			end
		end
	end
	return set
end

local function pruneConflicts(account, app)
	local dir = conflictsDir(account, app)
	local cutoff = tonumber(os.date("%Y%m%d%H%M%S", os.time() - 30 * 86400))
	for name in sh("ls -1 " .. quoteArg(dir) .. " 2>/dev/null"):gmatch("([^\n]+)") do
		local stamp = name:match("%.(%d+)%.local$")
		if stamp and tonumber(stamp) and tonumber(stamp) < cutoff then
			sh("rm -f '" .. dir .. "/" .. name .. "'")
		end
	end
end

local function unresolvedDivergences(localSnap, remoteSnap)
	local out = {}
	for key, left in pairs(localSnap) do
		local right = remoteSnap[key]
		if right then
			local account, app = key:match("^(%d+)/(%d+)$")
			if account then
				local resolved = loadResolutions(account, app)
				for _, path in ipairs(cloudDivergences(left.manifest, right.manifest, left.cn, right.cn)) do
					local a, b = left.manifest[path].sha, right.manifest[path].sha
					if not resolved[resolutionKey(path, a, b)] then
						table.insert(out, { key = key, path = path, localSha = a, remoteSha = b })
					end
				end
			end
		end
	end
	table.sort(out, function(a, b) return a.key .. a.path < b.key .. b.path end)
	return out
end

local function refuseDivergence(bad)
	if #bad == 0 then return false end
	io.stderr:write("ember: " .. #bad .. " cloud save(s) diverge; resolve before syncing\n")
	for _, item in ipairs(bad) do
		io.stderr:write(string.format("ember:   %s/%s local=%s remote=%s\n",
			item.key, item.path, item.localSha:sub(1, 12), item.remoteSha:sub(1, 12)))
	end
	io.stderr:write("ember: see `ember cloud conflicts`, then `ember cloud resolve <account>/<app>/<path> local|remote`\n")
	return true
end

local function readBinary(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local data = file:read("a")
	file:close()
	return data
end

local function writeBinary(path, data)
	mkdirp(path:match("^(.*)/[^/]+$"))
	local file = io.open(path, "wb")
	if not file then return false end
	file:write(data)
	file:close()
	return true
end

local function fileSize(path)
	local file = io.open(path, "rb")
	if not file then return 0 end
	local size = file:seek("end") or 0
	file:close()
	return size
end

-- Blobs referenced by a published manifest or by an in-flight staged batch.
-- Returns the referenced set plus any app whose manifest is non-empty and
-- unparseable: GC must refuse rather than delete live save bytes.
local function cloudReferencedBlobs()
	local referenced, corrupt = {}, {}
	local root = cloudRoot()
	for account in sh("ls -1 '" .. root .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		if account:match("^%d+$") then
			for app in sh("ls -1 '" .. root .. "/" .. account .. "' 2>/dev/null"):gmatch("([^\n]+)") do
				if app:match("^%d+$") then
					local base = root .. "/" .. account .. "/" .. app
					local raw = readFile(base .. "/manifest")
					if raw then
						local entries = parseCloudManifest(raw)
						if trim(raw) ~= "" and next(entries) == nil then
							table.insert(corrupt, account .. "/" .. app)
						end
						for _, entry in pairs(entries) do referenced[entry.sha] = true end
					end
					local staged = readFile(base .. "/.ember/staging/manifest")
					if staged then
						for _, entry in pairs(parseCloudManifest(staged)) do referenced[entry.sha] = true end
					end
				end
			end
		end
	end
	return referenced, corrupt
end

local function cloudUnreferencedBlobs(referenced)
	local victims = {}
	local root = cloudRoot()
	for account in sh("ls -1 '" .. root .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		if account:match("^%d+$") then
			for app in sh("ls -1 '" .. root .. "/" .. account .. "' 2>/dev/null"):gmatch("([^\n]+)") do
				if app:match("^%d+$") then
					local dir = root .. "/" .. account .. "/" .. app .. "/blobs"
					for name in sh("ls -1 " .. quoteArg(dir) .. " 2>/dev/null"):gmatch("([^\n]+)") do
						if #name == 64 and name:match("^%x+$") and not referenced[name] then
							table.insert(victims, { path = dir .. "/" .. name, size = fileSize(dir .. "/" .. name) })
						end
					end
				end
			end
		end
	end
	table.sort(victims, function(a, b) return a.path < b.path end)
	return victims
end

-- Pure over the captured rclone dry-run log: the operations sync would have
-- performed, split by direction. "Skipped copy" lines are uploads (new or
-- modified); "Skipped delete" lines are removals on the far side. Directory
-- removals are a consequence of file removals and are not listed.
local function parseDryRun(text)
	local uploads, deletes = {}, {}
	for line in (text or ""):gmatch("([^\n]+)") do
		local path = line:match("NOTICE: (.-): Skipped copy as %-%-dry%-run is set")
		if path then
			table.insert(uploads, path)
		else
			path = line:match("NOTICE: (.-): Skipped delete as %-%-dry%-run is set")
			if path then table.insert(deletes, path) end
		end
	end
	return uploads, deletes
end

local function renderDryRun(label, src, dst, uploads, deletes, uploadName, deleteName)
	print("dry run: " .. label .. " " .. src .. " -> " .. dst)
	if #uploads == 0 and #deletes == 0 then
		print("the two sides already match; nothing to do")
		print("nothing was changed")
		return
	end
	-- Complete lists: a review showing a count plus "more" is not the exact
	-- plan the user is about to approve.
	local function list(name, items)
		print(string.format("%s %d", name, #items))
		for i = 1, #items do print("  " .. items[i]) end
	end
	list(uploadName .. ":", uploads)
	list(deleteName .. ":", deletes)
	print("nothing was changed")
end

-- One sync at a time: the panel and the CLI can trigger the same rclone run
-- against the same remote, and two concurrent syncs interleave deletes and
-- uploads. The lock lives outside the synced tree so sync never carries it.
-- Acquisition is a plain mkdir: atomic on Linux, so two racing acquirers see
-- either an empty slot or a held one and never both enter. The owner writes a
-- unique token into the lock directory and verifies it after writing; a dead
-- or ownerless lock is recovered by renaming it aside before recreating, so
-- concurrent recoveries cannot both proceed; release removes the lock only
-- while this process's own token is still inside. Plain-file locks left by
-- earlier versions are migrated or refused like any other holder.
local function syncLockPath()
	return configDir() .. "/.sync-lock"
end

local function ownPid()
	local stat = readFile("/proc/self/stat")
	if not stat then return nil end
	return tonumber(stat:match("^(%d+) %("))
end

local lockSeq = 0
local heldLockToken = nil

local function lockOwnerIsLive(holder, selfPid)
	return holder and holder ~= selfPid and ok("kill -0 " .. holder .. " 2>/dev/null")
end

local function acquireSyncLock()
	local path = syncLockPath()
	local pid = ownPid()
	if not pid then return false, "cannot determine this process's pid" end
	mkdirp(configDir())
	for _ = 1, 5 do
		-- Legacy plain-file lock: refuse while its writer lives, else migrate.
		if isFile(path) then
			local holder = tonumber((readFile(path) or ""):match("^(%d+)"))
			if lockOwnerIsLive(holder, pid) then
				return false, "another sync is running (pid " .. holder .. ", lock " .. path .. ")"
			end
			ok("rm -f " .. quoteArg(path))
		end
		if ok("mkdir " .. quoteArg(path) .. " 2>/dev/null") then
			lockSeq = lockSeq + 1
			local token = pid .. "-" .. os.time() .. "-" .. lockSeq
			local f = io.open(path .. "/owner", "w")
			if not f then
				ok("rmdir " .. quoteArg(path))
				return false, "cannot write the sync lock (" .. path .. ")"
			end
			f:write(token .. "\n")
			f:close()
			-- Verify ownership after writing: if the directory was renamed
			-- aside mid-acquisition, this process does not hold it.
			if (readFile(path .. "/owner") or ""):gsub("%s+$", "") ~= token then
				return false, "the sync lock changed hands during acquisition (" .. path .. ")"
			end
			heldLockToken = token
			return true
		end
		-- Held. A live owner refuses; a dead or ownerless lock is recovered by
		-- renaming it aside atomically, then looping onto fresh state. Whoever
		-- wins the rename owns the recovery; the loser loops and sees the new
		-- holder. A legitimate creator whose directory was taken over verifies
		-- its token afterwards and backs off, so this cannot strand two holders.
		local ownerRaw = readFile(path .. "/owner")
		local holder = ownerRaw and tonumber(ownerRaw:match("^(%d+)-"))
		if lockOwnerIsLive(holder, pid) then
			return false, "another sync is running (pid " .. holder .. ", lock " .. path .. ")"
		end
		local aside = path .. ".dead." .. pid
		if ok("mv " .. quoteArg(path) .. " " .. quoteArg(aside) .. " 2>/dev/null") then
			ok("rm -rf " .. quoteArg(aside) .. " 2>/dev/null")
		end
	end
	return false, "the sync lock could not be acquired safely (" .. path .. ")"
end

local function releaseSyncLock()
	local path = syncLockPath()
	local token = heldLockToken
	heldLockToken = nil
	if not token then return end
	-- Only remove the lock while our own token is still inside: one that has
	-- changed hands belongs to whoever holds it now.
	local owner = (readFile(path .. "/owner") or ""):gsub("%s+$", "")
	if owner == token then
		ok("rm -rf " .. quoteArg(path) .. " 2>/dev/null")
	end
end

-- The push/pull guards verbatim, extracted so the CLI, the panel preview and
-- the panel execute surfaces run exactly the same checks. Refusals keep
-- writing their own explanations to stderr.
local function cloudPushGuards(dst)
	if not cloudReady(true) then return false end
	io.stderr:write("ember cloud: checking the remote...\n")

	local snap, snapErr = cloudRemoteSnapshot(dst)
	if not snap then
		io.stderr:write("ember: " .. snapErr .. "\n")
		io.stderr:write("ember: refusing to push without a readable remote snapshot\n")
		return false
	end

	-- sync makes the remote match the local store, so anything already there
	-- that ember did not put there is deleted. Refuse when the remote belongs to
	-- a different account: that is either someone else's saves or another
	-- tool's, and neither is recoverable.
	local mine = {}
	for account in sh("ls -1 '" .. cloudRoot() .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		if account:match("^%d+$") then mine[account] = true end
	end
	local foreign = {}
	for id in pairs(snap.accounts) do
		if not mine[id] then table.insert(foreign, id) end
	end
	table.sort(foreign)
	if #foreign > 0 then
		io.stderr:write("ember: " .. dst .. " holds saves for another account: " ..
			table.concat(foreign, ", ") .. "\n")
		io.stderr:write("ember: pushing would delete them, because sync makes the remote\n")
		io.stderr:write("ember: match this machine. Move them aside first:\n")
		io.stderr:write("ember:   rclone move " .. dst .. " " .. dst .. "old\n")
		io.stderr:write("ember: or set CloudFolder to an empty folder of its own.\n")
		return false
	end

	if refuseCNRegression(cnRegressions(cloudCNMapLocal(), snap.cn, "push"), "push") then
		return false
	end
	if refuseDivergence(unresolvedDivergences(cloudSnapshotLocal(), snap.manifest)) then
		return false
	end
	return true
end

local function cloudPullGuards(src)
	if not cloudReady(false) then return false end
	io.stderr:write("ember cloud: checking the remote...\n")
	local snap, snapErr = cloudRemoteSnapshot(src)
	if not snap then
		io.stderr:write("ember: " .. snapErr .. "\n")
		io.stderr:write("ember: refusing to pull without a readable remote snapshot\n")
		return false
	end
	if refuseCNRegression(cnRegressions(cloudCNMapLocal(), snap.cn, "pull"), "pull") then
		return false
	end
	if refuseDivergence(unresolvedDivergences(cloudSnapshotLocal(), snap.manifest)) then
		return false
	end
	return true
end

-- What a sync would do right now: the same rclone invocation shape the real
-- sync uses (same excludes), parsed into sorted upload/download and delete
-- lists. Preview and revalidation both go through here, so what was reviewed
-- and what is compared are computed identically.
--
-- Planning captures the dry-run's exit status and fails closed: sh() alone
-- discards it, and a failed dry-run then looks exactly like an empty plan —
-- and an empty plan needs no confirmation. A nonzero exit or any
-- ERROR/CRITICAL line aborts planning instead. An unknown plan is never a
-- safe plan; only a clean rc 0 with no error lines yields a plan, empty or
-- not. Returns plan, or nil plus the reason.
local function syncPlan(src, dst)
	local wrapped = sh("rclone sync --dry-run --stats-one-line --exclude '.ember/**' --exclude /operations.log "
		.. quoteArg(src) .. " " .. quoteArg(dst) .. " 2>&1; echo EMBER-EXIT:$?")
	local rcText = wrapped:match("EMBER%-EXIT:(%d+)%s*$")
	local full = (wrapped:gsub("EMBER%-EXIT:%d+%s*$", "")):gsub("%s+$", "")
	-- Exit status, error markers, parsing and the fingerprint all see the
	-- COMPLETE output. Only the human-readable diagnostic is capped: a
	-- truncated tail would silently shrink the very plan being reviewed.
	local function diagnostic(text)
		if text == "" then return "" end
		if #text <= 800 then return ": " .. text end
		return ": ...(truncated)... " .. text:sub(-800)
	end
	if not rcText or tonumber(rcText) ~= 0 then
		return nil, "sync planning failed (rclone exit " .. (rcText or "?") .. ")" .. diagnostic(full)
	end
	if full:find("ERROR :", 1, true) or full:find("CRITICAL:", 1, true) then
		return nil, "sync planning reported errors" .. diagnostic(full)
	end
	local uploads, deletes = parseDryRun(full)
	table.sort(uploads)
	table.sort(deletes)
	return { uploads = uploads, deletes = deletes }
end

-- Identifies an approved plan. Any difference in direction, transferred paths
-- or deleted paths changes it: what the user reviewed is what must run.
local function planFingerprint(direction, uploads, deletes)
	return direction .. "|" .. table.concat(uploads, "\n") .. "|" .. table.concat(deletes, "\n")
end

-- Confirmation rule, shared by every surface: a sync that would delete files
-- needs explicit approval. --yes supplies it; an interactive terminal is
-- asked; anything else refuses rather than deleting unreviewed. Non-
-- destructive syncs never reach here.
local function confirmDestructive(label, src, dst, plan, opt, uploadName, deleteName)
	renderDryRun(label, src, dst, plan.uploads, plan.deletes, uploadName, deleteName)
	if opt.yes then return true end
	if opt.noPrompt or not ok("test -t 0") then
		io.stderr:write("ember: this sync would delete files; refusing without explicit ")
		io.stderr:write("confirmation. Review it with --dry-run, or pass --yes.\n")
		return false
	end
	io.stdout:write("delete the listed file(s)? type 'yes' to continue: ")
	io.stdout:flush()
	local answer = trim(io.read("*l") or "")
	if answer ~= "y" and answer ~= "yes" then
		print("cancelled")
		return false
	end
	return true
end

-- The body of a locked execution. Every outcome returns an rc; anything it
-- raises is caught by the caller, which releases the lock regardless.
local function guardedSyncBody(direction, src, dst, approve)
	if direction == "push" then
		if not cloudPushGuards(dst) then return 1 end
	else
		if not cloudPullGuards(src) then return 1 end
	end
	local plan, planErr = syncPlan(src, dst)
	if not plan then
		io.stderr:write("ember: " .. planErr .. "\n")
		io.stderr:write("ember: nothing synced; the plan could not be established\n")
		return 1
	end
	if planFingerprint(direction, plan.uploads, plan.deletes) ~= tostring(approve or "") then
		io.stderr:write("ember: the sync plan changed since it was approved; nothing executed\n")
		if direction == "push" then
			renderDryRun("pushing", src, dst, plan.uploads, plan.deletes,
				"would upload (new or modified)", "would delete from remote")
		else
			renderDryRun("pulling", src, dst, plan.uploads, plan.deletes,
				"would download (new or modified)", "would delete locally")
		end
		return 2
	end
	print((direction == "push" and "pushing " or "pulling ") .. src .. " -> " .. dst)
	local pipe = io.popen("rclone sync --stats-one-line --exclude '.ember/**' --exclude /operations.log "
		.. quoteArg(src) .. " " .. quoteArg(dst) .. " 2>&1")
	if not pipe then
		io.stderr:write("ember: could not start the sync process; nothing synced\n")
		return 1
	end
	local out = pipe:read("a")
	local code = pipe:close()
	print(trim(out or ""))
	return code and 0 or 1
end

-- The final execution sequence every surface shares: take the lock, re-run
-- the guards under it, regenerate the plan, verify planning succeeded, and
-- compare against the approved fingerprint. Only a plan that still matches
-- executes. The body runs under pcall and the lock is released on every exit
-- path — guard refusal, planning failure, stale approval, process-creation
-- failure, sync failure, success — because an unexpected error inside the
-- lock must not strand it. Returns 0 synced, 1 refused (stderr explains),
-- 2 plan changed.
local function executeUnderLock(direction, src, dst, approve)
	local locked, lockErr = acquireSyncLock()
	if not locked then
		io.stderr:write("ember: " .. lockErr .. "\n")
		return 1
	end
	local okCall, rcOrErr = pcall(guardedSyncBody, direction, src, dst, approve)
	releaseSyncLock()
	if not okCall then
		io.stderr:write("ember: sync aborted unexpectedly: " .. tostring(rcOrErr) .. "\n")
		return 1
	end
	return rcOrErr
end


local function cmdCloudPush(opt)
	opt = opt or {}
	local src, dst = cloudRoot() .. "/", cloudRemotePath() .. "/"
	if not cloudPushGuards(dst) then return 1 end
	print("planning sync...")
	io.stdout:flush()
	local plan, planErr = syncPlan(src, dst)
	if not plan then
		io.stderr:write("ember: " .. planErr .. "\n")
		io.stderr:write("ember: nothing synced; the plan could not be established\n")
		return 1
	end
	if opt.dryRun then
		renderDryRun("pushing", src, dst, plan.uploads, plan.deletes,
			"would upload (new or modified)", "would delete from remote")
		return 0
	end
	if #plan.deletes > 0 and not confirmDestructive("pushing", src, dst, plan, opt,
			"would upload (new or modified)", "would delete from remote") then
		return 1
	end
	return executeUnderLock("push", src, dst,
		planFingerprint("push", plan.uploads, plan.deletes))
end

-- The execute half of the panel flow: see executeUnderLock. rc 2 means the
-- plan changed: the UI re-previews and asks again; a different plan is never
-- executed against an old approval.
local function cmdCloudPushExecute(approve)
	return executeUnderLock("push", cloudRoot() .. "/", cloudRemotePath() .. "/", approve)
end

local function cmdCloudPull(opt)
	opt = opt or {}
	local src, dst = cloudRemotePath() .. "/", cloudRoot() .. "/"
	if not cloudPullGuards(src) then return 1 end
	print("planning sync...")
	io.stdout:flush()
	local plan, planErr = syncPlan(src, dst)
	if not plan then
		io.stderr:write("ember: " .. planErr .. "\n")
		io.stderr:write("ember: nothing synced; the plan could not be established\n")
		return 1
	end
	if opt.dryRun then
		renderDryRun("pulling", src, dst, plan.uploads, plan.deletes,
			"would download (new or modified)", "would delete locally")
		return 0
	end
	if #plan.deletes > 0 and not confirmDestructive("pulling", src, dst, plan, opt,
			"would download (new or modified)", "would delete locally") then
		return 1
	end
	return executeUnderLock("pull", src, dst,
		planFingerprint("pull", plan.uploads, plan.deletes))
end

-- The pull half of the panel execute flow; see executeUnderLock.
local function cmdCloudPullExecute(approve)
	return executeUnderLock("pull", cloudRemotePath() .. "/", cloudRoot() .. "/", approve)
end

local function cmdCloudStatus()
	if not cloudEnabled() then
		print("cloud saves:   off (Cloud: no)")
		return 0
	end

	local store = cloudRoot()
	if not isDir(store) then
		print("cloud store:   none yet")
		local remote = cloudRemote()
		if remote ~= "" then
			print(string.format("  remote:      %s (%s)", remote, cloudRemotePath() .. "/"))
		else
			print("  remote:      not configured (CloudRemote)")
		end
		return 0
	end

	-- Walked in Lua: the CLI may have only lua and rclone on PATH, and a
	-- `find` that is not there silently reports zero blobs.
	local apps, blobs, bytes = 0, 0, 0
	for account in sh("ls -1 '" .. store .. "' 2>/dev/null"):gmatch("([^\n]+)") do
		local accountPath = store .. "/" .. account
		-- The ludusavi backup trees live in the store for syncing (backups and
		-- their pre-restore snapshots); they are not accounts of saves and must
		-- not be counted as one. The prefix is ember's reserved namespace.
		if account:sub(1, 8) ~= "ludusavi" and isDir(accountPath) then
			for app in sh("ls -1 '" .. accountPath .. "' 2>/dev/null"):gmatch("([^\n]+)") do
				local appPath = accountPath .. "/" .. app
				if isDir(appPath) then
					apps = apps + 1
					local manifest = readFile(appPath .. "/manifest")
					if manifest then bytes = bytes + #manifest end
					local cn = readFile(appPath .. "/cn")
					if cn then bytes = bytes + #cn end
					blobs = blobs + 2
					for blob in sh("ls -1 '" .. appPath .. "/blobs' 2>/dev/null"):gmatch("([^\n]+)") do
						local path = appPath .. "/blobs/" .. blob
						local f = io.open(path, "rb")
						if f then
							bytes = bytes + (f:seek("end") or 0)
							f:close()
							blobs = blobs + 1
						end
					end
				end
			end
		end
	end

	print(string.format("cloud store:   %s", store))
	print(string.format("  apps:        %d", apps))
	print(string.format("  blobs:       %d (%s)", blobs, humanSize(bytes)))

	local remote = cloudRemote()
	if remote == "" then
		print("  remote:      not configured (CloudRemote)")
		return 0
	end
	local dst = cloudRemotePath() .. "/"
	io.stdout:flush()
	local wrapped = sh("rclone lsf -R --files-only --format sp " .. quoteArg(dst) .. " 2>&1; echo EMBER-EXIT:$?")
	local listRc = tonumber(wrapped:match("EMBER%-EXIT:(%d+)%s*$") or "")
	local listing = wrapped:gsub("EMBER%-EXIT:%d+%s*$", "")
	if not listRc or listRc ~= 0 then
		local tail = {}
		for line in listing:gmatch("[^\n]+") do table.insert(tail, line) end
		local shown = {}
		for i = math.max(1, #tail - 2), #tail do table.insert(shown, tail[i]) end
		print(string.format("  remote:      %s (%s) unreachable: %s", remote, dst, table.concat(shown, "; ")))
		return 0
	end
	local remoteCount, remoteBytes = 0, 0
	local remoteAccounts = {}
	if listing ~= "" then
		for line in listing:gmatch("([^\n]+)") do
			local size = line:match("^([%d]+);")
			local relPath = line:match("^%d+;(.*)$") or ""
			local account = relPath:match("^(%d+)/")
			if account then remoteAccounts[account] = true end
			if size and not relPath:match("^ludusavi[/%-]") then
				remoteBytes = remoteBytes + tonumber(size)
				remoteCount = remoteCount + 1
			end
		end
	end
	if remoteCount == 0 then
		print(string.format("  remote:      %s (%s) empty", remote, dst))
	else
		print(string.format("  remote:      %s (%s), %d blob(s)", remote, dst, remoteCount))
		print(string.format("  compare:     %s local, %s remote", humanSize(bytes), humanSize(remoteBytes)))

		local mine = {}
		for account in sh("ls -1 '" .. cloudRoot() .. "' 2>/dev/null"):gmatch("([^\n]+)") do
			mine[account] = true
		end
		local foreign = {}
		for id in pairs(remoteAccounts) do
			if not mine[id] then table.insert(foreign, id) end
		end
		table.sort(foreign)
		if #foreign > 0 then
			print(string.format("  WARNING:     holds saves for another account (%s)",
				table.concat(foreign, ", ")))
			print("               push would delete them. Move them aside first.")
		end
	end
	return 0
end

local function cmdCloudConflicts()
	if not cloudReady(false) then return 1 end
	local dst = cloudRemotePath() .. "/"
	local localSnap = cloudSnapshotLocal()
	local remoteSnap, remoteErr = cloudSnapshotRemote(dst)
	if remoteErr then
		io.stderr:write("ember: " .. remoteErr .. "\n")
		return 1
	end
	local rows = {}

	for key, left in pairs(localSnap) do
		local right = remoteSnap[key]
		if right then
			local account, app = key:match("^(%d+)/(%d+)$")
			if account then
				pruneConflicts(account, app)
				local resolved = loadResolutions(account, app)
				for _, path in ipairs(cloudDivergences(left.manifest, right.manifest, left.cn, right.cn)) do
					local entry = left.manifest[path]
					local a, b = entry.sha, right.manifest[path].sha
					local choice = resolved[resolutionKey(path, a, b)]
					table.insert(rows, string.format("%s/%s  %s  local=%s remote=%s  %s",
						key, path, os.date("!%Y-%m-%d", tonumber(entry.timestamp) or os.time()),
						a:sub(1, 12), b:sub(1, 12), choice and choice.choice or "unresolved"))
				end
			end
		end
	end

	table.sort(rows)
	if #rows == 0 then
		print("no cloud save conflicts")
	else
		table.insert(rows, 1, "account/app/path            saved       local/remote shas                 choice")
		for _, row in ipairs(rows) do print(row) end
	end
	return 0
end

local function cmdCloudResolve(target, choice)
	if not cloudReady(false) then return 1 end
	local account, app, path
	if target then
		account, app, path = target:match("^(%d+)/(%d+)/(.+)$")
	end
	if not account or not path then
		io.stderr:write("usage: ember cloud resolve <account>/<app>/<path> <local|remote>\n")
		return 1
	end
	if choice ~= "local" and choice ~= "remote" then
		io.stderr:write("ember: choice must be local or remote\n")
		return 1
	end

	local dst = cloudRemotePath() .. "/"
	local key = account .. "/" .. app
	local localSnap = cloudSnapshotLocal()
	local remoteSnap, remoteErr = cloudSnapshotRemote(dst)
	if remoteErr then
		io.stderr:write("ember: " .. remoteErr .. "\n")
		return 1
	end
	local left, right = localSnap[key], remoteSnap[key]
	if not left or not right then
		io.stderr:write("ember: no divergent saves for " .. key .. "\n")
		return 1
	end

	local found = false
	for _, candidate in ipairs(cloudDivergences(left.manifest, right.manifest, left.cn, right.cn)) do
		if candidate == path then found = true end
	end
	if not found then
		io.stderr:write("ember: " .. key .. "/" .. path .. " is not divergent\n")
		return 1
	end

	local localSha, remoteSha = left.manifest[path].sha, right.manifest[path].sha
	local stamp = os.date("%Y%m%d%H%M%S")
	local dir = conflictsDir(account, app)
	mkdirp(dir)
	local copyName = (path:gsub("[^%w%.%-]", "_")) .. "." .. stamp .. ".local"
	local source
	if choice == "local" then
		source = dst .. key .. "/blobs/" .. remoteSha
	else
		source = cloudRoot() .. "/" .. key .. "/blobs/" .. localSha
	end

	local bytes
	if choice == "local" then
		bytes = sh("rclone cat " .. quoteArg(source) .. " 2>/dev/null")
	else
		bytes = readBinary(source)
	end
	if not bytes or bytes == "" then
		io.stderr:write("ember: could not read the save bytes to preserve\n")
		return 1
	end
	if not writeBinary(dir .. "/" .. copyName, bytes) then
		io.stderr:write("ember: could not write the conflict copy\n")
		return 1
	end

	if choice == "remote" then
		local remoteBytes = sh("rclone cat '" .. dst .. key .. "/blobs/" .. remoteSha .. "' 2>/dev/null")
		if not remoteBytes or remoteBytes == "" then
			io.stderr:write("ember: could not fetch the remote save\n")
			return 1
		end
		if not writeBinary(cloudRoot() .. "/" .. key .. "/blobs/" .. remoteSha, remoteBytes) then
			io.stderr:write("ember: could not store the remote save locally\n")
			return 1
		end
		writeBinary(cloudRoot() .. "/" .. key .. "/manifest", right.raw)
	end

	local record = io.open(dir .. "/resolutions", "a")
	if not record then
		io.stderr:write("ember: could not record the resolution\n")
		return 1
	end
	record:write(string.format("%s\t%s\t%s\t%s\t%s\n", path, localSha, remoteSha, choice, stamp))
	record:close()

	print(string.format("resolved %s/%s: kept %s in %s", key, path, choice, copyName))
	return 0
end

local function cmdCloudGC(apply)
	local store = cloudRoot()
	if not isDir(store) then
		print("no cloud store yet at " .. store)
		return 0
	end

	local referenced, corrupt = cloudReferencedBlobs()
	if #corrupt > 0 then
		io.stderr:write("ember: refusing gc, unreadable manifest(s): " .. table.concat(corrupt, ", ") .. "\n")
		return 1
	end

	local victims = cloudUnreferencedBlobs(referenced)
	if #victims == 0 then
		print("no unreferenced blobs")
		return 0
	end

	local bytes = 0
	for _, victim in ipairs(victims) do bytes = bytes + victim.size end
	print(string.format("%d unreferenced blob(s), %s", #victims, humanSize(bytes)))
	for _, victim in ipairs(victims) do print("  " .. victim.path) end

	if not apply then
		print("dry run; pass --apply to remove")
		return 0
	end

	local removed, failed = 0, 0
	for _, victim in ipairs(victims) do
		if os.remove(victim.path) then removed = removed + 1 else failed = failed + 1 end
	end
	print(string.format("removed %d blob(s)", removed))
	return failed == 0 and 0 or 1
end

local function scrubLog(text)
	local homePath = home():gsub("%p", "%%%0")
	local out = {}
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local low = line:lower()
		if low:find("token", 1, true) or low:find("bearer", 1, true)
			or low:find("session", 1, true) or low:find("oauth", 1, true)
			or low:find("password", 1, true) or low:find("secret", 1, true) then
			table.insert(out, "<redacted: sensitive line>")
		else
			local clean = line:gsub(homePath, "~")
			clean = clean:gsub("76561%d+", "<steamid64>")
			clean = clean:gsub("[%w%.%_%+%-]+@[%w%.%-]+%.%a%a+", "<email>")
			clean = clean:gsub("%d+%.%d+%.%d+%.%d+", "<ip>")
			clean = clean:gsub("cloud/%d+/", "cloud/<account>/")
			clean = clean:gsub("account[=:]%s*%d+", "account=<account>")
			table.insert(out, clean)
		end
	end
	return table.concat(out, "\n") .. "\n"
end

local function cmdLogsSave(target)
	local stage = configDir() .. "/logs-staging-" .. tostring(os.time())
	mkdirp(stage)

	local sources = {
		{ path = home() .. "/.ember.log", name = "ember.log" },
		{ path = configDir() .. "/ui-agent.log", name = "ui-agent.log" },
		{ path = steamRoot() .. "/logs/console-linux.txt", name = "steam-console-linux.txt" },
		{ path = steamRoot() .. "/logs/content_log.txt", name = "steam-content_log.txt" },
		{ path = steamRoot() .. "/logs/cloud_log.txt", name = "steam-cloud_log.txt" },
	}

	local included = {}
	for _, source in ipairs(sources) do
		local data = readFile(source.path)
		if data then
			local file = io.open(stage .. "/" .. source.name, "wb")
			if file then
				file:write(scrubLog(data))
				file:close()
				table.insert(included, source.name)
			end
		end
	end

	if #included == 0 then
		sh("rm -rf '" .. stage .. "'")
		io.stderr:write("ember: no logs found\n")
		return 1
	end

	local out = target or (home() .. "/ember-logs-" .. os.date("%Y%m%d-%H%M%S") .. ".tar.gz")
	if trim(sh("command -v tar 2>/dev/null")) == "" then
		sh("rm -rf '" .. stage .. "'")
		io.stderr:write("ember: tar is not installed\n")
		return 1
	end

	local archived = ok("tar -czf '" .. out .. "' -C '" .. stage .. "' .")
	sh("rm -rf '" .. stage .. "'")
	if not archived then
		io.stderr:write("ember: could not write " .. out .. "\n")
		return 1
	end

	print(string.format("saved %d log(s) to %s (%s)", #included, out, humanSize(fileSize(out))))
	return 0
end

local function cmdCloudSetup()
	if trim(sh("command -v rclone 2>/dev/null")) == "" then
		io.stderr:write("ember: rclone is not installed\n")
		io.stderr:write("ember: install it, then: rclone config\n")
		return 1
	end

	local listing = trim(sh("rclone listremotes 2>/dev/null"))
	if listing == "" then
		print("No rclone remotes are configured yet.")
		print("")
		print("  1. rclone config      - add one; the login happens in your browser")
		print("  2. ember cloud setup  - pick it here")
		return 0
	end

	print("Configured rclone remotes:")
	local names = {}
	for name in listing:gmatch("([^\n]+)") do
		table.insert(names, (name:gsub(":$", "")))
		print(string.format("  %d) %s", #names, names[#names]))
	end

	io.write("\nSelect [skip]: ")
	local choice = io.read("*l") or ""
	choice = trim(choice)
	if choice == "" then
		print("Skipped.")
		return 0
	end
	local index = tonumber(choice)
	if not index or not names[index] then
		io.stderr:write("ember: no such remote: " .. choice .. "\n")
		return 1
	end

	local chosen = names[index]
	local path = configDir() .. "/config.yaml"
	local content = readFile(path) or ""

	-- Rewrite the key rather than append: two CloudRemote lines leave the
	-- first one winning, which reads as "the setting did nothing".
	if content:match("^\n?CloudRemote:.*$") then
		content = content:gsub("(^|\n)CloudRemote:.*\n?", "%1CloudRemote: " .. chosen .. "\n", 1)
	else
		content = content .. "\n# rclone remote ember cloud syncs saves with\nCloudRemote: " .. chosen .. "\n"
	end

	mkdirp(configDir())
	local f = io.open(path, "w")
	if not f then
		io.stderr:write("ember: cannot write " .. path .. "\n")
		return 1
	end
	f:write(content)
	f:close()

	print("cloud remote: " .. chosen)
	print("upload with:  ember cloud push")
	return 0
end

local function cmdCloud()
	print([[
ember cloud <command>

  setup           choose which rclone remote saves sync to
  push [--dry-run] [--yes]
                  upload the save store to the configured rclone remote
  pull [--dry-run] [--yes]
                  download the remote over the local store
  status          show local and remote save counts
  conflicts       list accounts/apps/paths whose change numbers diverged
  gc [--apply]    list (or reclaim) orphaned blobs in the local store
  resolve <account>/<app>/<path> <local|remote>
                  settle one conflicted file in the chosen direction
  history [n]     show recorded backup/restore operations, newest first
  backup [name]   back up a title's saves via ludusavi (--all for every title)
  restore [name]  snapshot current saves, then restore a backup via ludusavi

Configure: rclone config, then add CloudRemote: <name> to
~/.config/ember/config.yaml
]])
	return 0
end

-- ---------------------------------------------------------------------------
-- UI layer: endpoint discovery
--
-- Store pages, settings panels and themes are rendered by steamwebhelper, not by
-- the client process, so anything that changes them needs a Chromium DevTools
-- (CDP) connection to that process. The endpoint only exists when remote
-- debugging is enabled; this section finds it and says what is missing, and the
-- injector is built on the connection it returns.
-- ---------------------------------------------------------------------------

-- Pulls the port out of a webhelper command line. Pure so the fixture test can
-- drive it; both spellings occur (`--flag=N` and `--flag N`).
local function parseDebugPort(raw)
	if type(raw) ~= "string" then return nil end
	local value = raw:match("%-%-remote%-debugging%-port=(%d+)")
	if not value then value = raw:match("%-%-remote%-debugging%-port%s+(%d+)") end
	if not value then return nil end
	local port = tonumber(value)
	if not port or port < 1024 or port > 65535 then return nil end
	return port
end

-- Extracts the string fields of every object in a `/json/list` response. A full
-- JSON decoder for one fixed response shape would be more code than this and no
-- safer: the only consumer is a status listing.
local function parseTargets(body)
	local targets = {}
	if type(body) ~= "string" then return targets end
	for object in body:gmatch("{.-}") do
		local function field(name)
			return object:match('"' .. name .. '"%s*:%s*"([^"]*)"')
		end
		local title = field("title")
		local url = field("url")
		if title or url then
			table.insert(targets, {
				title = title,
				url = url,
				kind = field("type"),
				ws = field("webSocketDebuggerUrl"),
			})
		end
	end
	return targets
end

local function webhelpers()
	local helpers = {}
	for _, pid in ipairs(procPids()) do
		local cmdline = cmdlineOf(pid)
		if cmdline:find("steamwebhelper", 1, true) then
			table.insert(helpers, { pid = pid, port = parseDebugPort(cmdline) })
		end
	end
	return helpers
end

-- The shim publishes the endpoint it opened, with the owner pid and the kernel's
-- start ticks (field 22 of /proc/<pid>/stat) so a file left behind by a previous
-- session cannot be mistaken for a live one.
local function readContract()
	local text = readFile(configDir() .. "/cef_port")
	if not text then return nil end
	local port = tonumber(text:match("^%s*(%d+)"))
	if not port or port < 1024 or port > 65535 then return nil end

	local pid, ticks = text:match("owner%s+(%d+)%s+(%d+)")
	if pid then
		local stat = readFile("/proc/" .. pid .. "/stat")
		if not stat then return nil end
		local rest = stat:match("%)%s+(.*)$")
		if rest then
			-- The state field is 3, so field 22 is the 20th token after the comm.
			local index, live = 1, nil
			for value in rest:gmatch("%S+") do
				if index == 20 then
					live = value
					break
				end
				index = index + 1
			end
			if live ~= nil and live ~= ticks then return nil end
		end
	end

	local how = "contract " .. configDir() .. "/cef_port"
	if pid then how = how .. " (pid " .. pid .. ")" end
	return port, how
end

-- Forward declaration: the store-page helpers below sit above cdpEndpoint but
-- need the port it resolves. Declaring it here keeps one source of truth for
-- the endpoint instead of the literal 8080 the badge used to assume.
local cdpEndpoint

-- The endpoint the client actually published, and how we know. Without a flag
-- on some webhelper there is nothing to go on but Steam's default port, which
-- this reports as an assumption rather than a fact.
function cdpEndpoint()
	local port, how = readContract()
	if port then return port, how end

	local helpers = webhelpers()
	for _, helper in ipairs(helpers) do
		if helper.port then
			return helper.port, "passed to webhelper pid " .. helper.pid
		end
	end
	return 8080, "assumed, no webhelper carries --remote-debugging-port"
end

-- Where the pieces of the UI layer live. The release artifact puts the CDP
-- client and the badge script beside the CLI; a source checkout has them under
-- packages/. Neither is required for the rest of the CLI to work.
local function cdpTool()
	local override = os.getenv("EMBER_CDPD")
	if override and override ~= "" and isFile(override) then return override end
	for _, candidate in ipairs({
		scriptDir() .. "/ember-cdpd",
		dataDir() .. "/ember-cdpd",
		home() .. "/.local/share/ember/ember-cdpd",
	}) do
		if isFile(candidate) then return candidate end
	end
	local found = trim(sh("command -v ember-cdpd 2>/dev/null"))
	return found ~= "" and found or nil
end

local function badgeAsset()
	local override = os.getenv("EMBER_BADGE")
	if override and override ~= "" and isFile(override) then return override end
	for _, candidate in ipairs({
		scriptDir() .. "/badge.js",
		dataDir() .. "/badge.js",
		home() .. "/.local/share/ember/badge.js",
		"packages/cdp/badge.js",
	}) do
		if isFile(candidate) then return candidate end
	end
	return nil
end

-- The store page ember can draw on. Steam keeps one webview per page it has
-- visited, so several may match; the last one in the list is the newest.
local function storeTarget(appid)
	local port = cdpEndpoint()
	local body = sh(("curl -sS --max-time 2 'http://127.0.0.1:%d/json/list' 2>/dev/null"):format(port))
	local chosen
	for _, target in ipairs(parseTargets(body)) do
		local id = (target.url or ""):match("^https://store%.steampowered%.com/app/(%d+)")
		if id and target.ws and (not appid or id == appid) then
			chosen = { appid = id, ws = target.ws, url = target.url }
		end
	end
	return chosen
end

-- Runs the CDP client against a JS file and returns what the page returned.
local function evaluateFile(ws, path)
	local binary = cdpTool()
	if not binary then return nil, "ember-cdpd is not installed" end

	local out = os.tmpname()
	local saved = os.tmpname()
	local captured = io.open(saved, "w")
	if captured then captured:close() end

	local ran = ok(
		("'%s' --ws '%s' --eval-file '%s' --timeout-ms 5000 > '%s' 2>'%s'"):format(binary, ws, path, out, saved)
	)
	local text = trim(readFile(out) or "")
	local err = trim(readFile(saved) or "")
	os.remove(out)
	os.remove(saved)
	if not ran and text == "" then return nil, err ~= "" and err or "no response from the page" end
	return text
end

-- The tier, fetched here rather than in the page: the store page's CSP refuses
-- the request (verified: `fetch(protondb)` fails, `fetch(api.steampowered.com)`
-- passes), and a host-side fetch has no such restriction.
local function protondbTier(appid)
	local body = sh(("curl -fsS --max-time 6 'https://www.protondb.com/api/v1/reports/summaries/%s.json' 2>/dev/null"):format(appid))
	if body == "" then return nil end
	local tier = body:match('"tier"%s*:%s*"([%w_]+)"')
	if not tier then return nil end
	return tier, (body:gsub("[\r\n]+", " "))
end

local function selfPid()
	local stat = readFile("/proc/self/stat")
	return stat and stat:match("^(%d+)") or nil
end

-- One agent per user. mkdir is atomic; a lock whose pid is gone is stale.
local function claimAgent()
	local dir = configDir() .. "/ui-agent.lock"
	local pidfile = dir .. "/pid"
	mkdirp(configDir())
	-- mkdir is the lock: it fails when another agent holds it. mkdir -p would
	-- succeed over an existing lock and let two agents run. Retry once around
	-- the window where the holder has the directory but has not written its pid.
	local acquired = false
	for _ = 1, 3 do
		if ok("mkdir '" .. dir .. "' 2>/dev/null") then
			acquired = true
			break
		end
		local existing = trim(readFile(pidfile) or "")
		if existing ~= "" and isDir("/proc/" .. existing) then return nil end
		os.execute("sleep 1")
	end
	if not acquired then
		local existing = trim(readFile(pidfile) or "")
		if existing == "" or not isDir("/proc/" .. existing) then
			ok("rm -rf '" .. dir .. "'")
			acquired = ok("mkdir '" .. dir .. "' 2>/dev/null")
		end
	end
	if not acquired then return nil end
	local handle = io.open(pidfile, "w")
	if handle then
		handle:write((selfPid() or "0") .. "\n")
		handle:close()
	end
	return dir
end

local function releaseAgent(dir) ok("rm -rf '" .. dir .. "'") end

local function panelAsset()
	local override = os.getenv("EMBER_PANEL")
	if override and override ~= "" and isFile(override) then return override end
	for _, candidate in ipairs({
		scriptDir() .. "/panel.js",
		dataDir() .. "/panel.js",
		home() .. "/.local/share/ember/panel.js",
		"packages/cdp/panel.js",
	}) do
		if isFile(candidate) then return candidate end
	end
	return nil
end

local function uiToken()
	local raw = trim(sh("od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \\n'"))
	if #raw == 32 and raw:match("^[0-9a-f]+$") then return raw end
	return string.format("%08x%08x", os.time(), math.random(0x7fffffff))
end

local function panelField(raw, name)
	return (raw or ""):match('"' .. name .. '"%s*:%s*"([^"]*)"')
end

local function readConfigMap()
	local map = {}
	local content = readFile(configDir() .. "/config.yaml")
	if not content then return map end
	for line in content:gmatch("([^\n]+)") do
		local key, value = line:match("^(%w[%w_]*):%s*(.-)%s*$")
		if key then map[key] = value end
	end
	return map
end

local function writeConfigValue(key, value)
	if not key or not key:match("^%w[%w_]*$") then return false, "invalid key" end
	if not value then return false, "missing value" end
	if value:find("[\r\n]") then return false, "invalid value" end
	local path = configDir() .. "/config.yaml"
	local content = readFile(path)
	if not content then return false, "config.yaml is missing" end

	local found, out = false, {}
	for line in (content .. "\n"):gmatch("([^\n]*)\n") do
		if line:match("^" .. key .. ":") then
			found = true
			table.insert(out, key .. ": " .. value)
		else
			table.insert(out, line)
		end
	end
	if not found then table.insert(out, key .. ": " .. value) end

	local f = io.open(path, "w")
	if not f then return false, "cannot write config.yaml" end
	f:write(table.concat(out, "\n"))
	f:close()
	return true
end

local function encodeConfig(map)
	local parts = {}
	local keys = {}
	for key in pairs(map) do table.insert(keys, key) end
	table.sort(keys)
	for _, key in ipairs(keys) do
		table.insert(parts, jsonString(key) .. ":" .. jsonString(map[key]))
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function selfCli()
	local candidate = scriptDir() .. "/../../bin/ember"
	if isFile(candidate) then return candidate end
	return "ember"
end

local function b64decode(text)
	local map, chars = {}, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	for i = 1, #chars do map[chars:sub(i, i)] = i - 1 end
	text = (text or ""):gsub("[^%w%+/=]", "")
	local out, acc, bits = {}, 0, 0
	for i = 1, #text do
		local c = text:sub(i, i)
		if c == "=" then break end
		local v = map[c]
		if v then
			acc = (acc << 6) | v
			bits = bits + 6
			if bits >= 8 then
				bits = bits - 8
				table.insert(out, string.char((acc >> bits) & 0xff))
			end
		end
	end
	return table.concat(out)
end

local function gamesArrayJson()
	local rows = {}
	for _, name in ipairs(listFiles(stplugDir(), ".lua")) do
		local appid = name:match("^(%d+)")
		if appid then
			local sc = scanScript(stplugDir() .. "/" .. name)
			table.insert(rows, string.format(
				'{"appid":%s,"script":%s,"apps":%d,"pins":%d}',
				jsonString(appid), jsonString(name), count(sc.apps), count(sc.pins)))
		end
	end
	return "[" .. table.concat(rows, ",") .. "]"
end

local function listGamesJson()
	return '{"ok":true,"games":' .. gamesArrayJson() .. "}"
end

local function captureCall(fn, ...)
	local tmp = os.tmpname()
	local handle = io.open(tmp, "w+")
	if not handle then return nil, "capture unavailable" end
	local realOut, realErr, realPrint = io.stdout, io.stderr, _G.print
	io.stdout = handle
	io.stderr = handle
	_G.print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[i] = tostring(select(i, ...))
		end
		handle:write(table.concat(parts, "\t") .. "\n")
	end
	local res = table.pack(pcall(fn, ...))
	_G.print = realPrint
	io.stdout = realOut
	io.stderr = realErr
	handle:flush()
	handle:seek("set", 0)
	local text = handle:read("a") or ""
	handle:close()
	os.remove(tmp)
	text = trim(text)
	if #text > 1500 then text = text:sub(1, 1500) end
	if not res[1] then
		return nil, tostring(res[2]) .. (text ~= "" and ("\n" .. text) or "")
	end
	return res[2], text
end

local function panelNumber(raw, name)
	local value = (raw or ""):match('"' .. name .. '"%s*:%s*"?(%d+)"?')
	return value and tonumber(value) or nil
end

local function sanitizeImportName(name)
	if not name then return nil end
	local clean = name:gsub(".*/", ""):gsub("[^%w%._%-]", "_")
	if clean:match("%.lua$") or clean:match("%.zip$") then return clean end
	return nil
end

local function validUploadId(upload)
	return upload ~= nil and #upload >= 8 and #upload <= 80 and upload:match("^[%w%-]+$") ~= nil
end

local function importStagingPath(upload)
	return configDir() .. "/imports/" .. upload .. ".part"
end

local function fileSizeOf(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local size = f:seek("end")
	f:close()
	return size
end

local function runImportFile(path)
	local rc, text = captureCall(cmdImport, path)
	local done = rc == 0
	if text == "" then text = done and "imported" or "import failed" end
	return done, text
end

local function splitQueueObjects(text)
	local out = {}
	local depth = 0
	local start = nil
	local quoted = false
	local escaped = false
	for i = 1, #text do
		local c = text:sub(i, i)
		if quoted then
			if escaped then
				escaped = false
			elseif c == "\\" then
				escaped = true
			elseif c == '"' then
				quoted = false
			end
		elseif c == '"' then
			quoted = true
		elseif c == "{" then
			depth = depth + 1
			if depth == 1 then start = i end
		elseif c == "}" then
			depth = depth - 1
			if depth == 0 and start then
				table.insert(out, text:sub(start, i))
				start = nil
			end
		end
	end
	return out
end

local function themeDirs()
	return {
		configDir() .. "/themes",
		scriptDir() .. "/themes",
		dataDir() .. "/themes",
		"packages/cdp/themes",
	}
end

local panelConfigKinds = {
	Cloud = "bool",
	CloudRemote = "text",
	CloudFolder = "text",
	Achievements = "bool",
	AutoUpdateApps = "bool",
	DisableFamilyShareLock = "bool",
	DisableParentalRestrictions = "bool",
	Notifications = "bool",
	ExtendedLogging = "bool",
	PatternCache = "bool",
	AsyncProvision = "bool",
	InjectAllAdvertisedDlc = "bool",
	NotifyInit = "bool",
	WarnHashMissmatch = "bool",
	LogLevel = "level",
}

local importSeq = 0

-- Save operations shared by the CLI commands and the panel's host commands.
-- One ludusavi invocation shape, one snapshot decision, one restore sequence,
-- so the two surfaces cannot drift: the snapshot protection introduced for
-- the panel used to exist only there, while `ember cloud restore` restored
-- unprotected.
local SAVE_OP_TIMEOUT = 600

local function ludusaviBin()
	return trim(sh("command -v ludusavi 2>/dev/null"))
end

-- Captured ludusavi run: exit status plus output, timeout-bound. Returns
-- {rc=, out=} or nil plus a reason.
local function runLudusavi(op, args, dest)
	local have = ludusaviBin()
	if have == "" then return nil, "ludusavi not found on PATH" end
	if dest then mkdirp(dest) end
	local cmd = "timeout " .. SAVE_OP_TIMEOUT .. " " .. quoteArg(have) .. " " .. op
	if dest then cmd = cmd .. " --path " .. quoteArg(dest) end
	for _, a in ipairs(args or {}) do cmd = cmd .. " " .. quoteArg(a) end
	local wrapped = sh(cmd .. " </dev/null 2>&1; echo EMBER-EXIT:$?")
	local rcText = wrapped:match("EMBER%-EXIT:(%d+)%s*$") or "1"
	local out = (wrapped:gsub("EMBER%-EXIT:%d+%s*$", "")):gsub("%s+$", "")
	if #out > 4000 then out = out:sub(1, 4000) end
	return { rc = tonumber(rcText), out = out }
end

-- The one decision the restore path must not get wrong, extracted so the
-- fixture tests drive it without a ludusavi process: a snapshot that failed
-- while saves existed must abort the restore; zero detected saves has
-- nothing to protect either way.
local function snapshotGate(snapRc, snapCount)
	if snapRc == 0 then return true end
	return snapCount == 0
end

-- The snapshot goes to a SIBLING directory, not the backup store: ludusavi
-- folds repeated backups of a title into one "." entry, so snapshotting into
-- the store would destroy the very backup the restore is about to apply.
local function snapshotBeforeRestore(title)
	local safety = cloudRoot() .. "/ludusavi-pre-restore"
	local res, reason = runLudusavi("backup", { "--force", title }, safety)
	if not res then return { error = reason } end
	return {
		allowed = snapshotGate(res.rc, backupGameCount(res.out)),
		rc = res.rc,
		count = backupGameCount(res.out),
		out = res.out,
		path = safety,
	}
end

-- Pure over the operations log: <epoch> TAB <op> TAB <title> TAB <outcome>
-- TAB <detail>. Malformed lines are skipped, not guessed at.
local function parseOperationLog(text)
	local rows = {}
	for line in (text or ""):gmatch("([^\n]+)") do
		local time, op, title, outcome, detail =
			line:match("^(%d+)\t(%a+)\t([^\t]*)\t(%a+)\t([^\n]*)$")
		if time then
			rows[#rows + 1] = {
				time = tonumber(time),
				op = op,
				title = title,
				outcome = outcome,
				detail = detail ~= "" and detail or nil,
			}
		end
	end
	return rows
end

-- How many records operations.log keeps. The log is rewritten only once it
-- outgrows the cap, keeping the newest records; the rewrite drops malformed
-- lines too, so the file heals itself over time.
local OPERATIONS_RETENTION = 1000

-- Operation history: one TAB-separated record per line, appended to
-- operations.log at the store root. Backups, restores and their snapshots are
-- the operations worth auditing; a restore's record names its snapshot, so
-- undo is one --path away. The log is excluded from sync: two machines
-- mirroring one append-only file would last-write-wins each other's history,
-- and a machine's own operations are local truth.
local function recordOperation(op, title, outcome, detail)
	local root = cloudRoot()
	if not isDir(root) then return end
	local path = root .. "/operations.log"
	local function flat(s)
		return ((s or ""):gsub("[\t\r\n]", " ")):gsub("%s+$", "")
	end
	local now = os.time()
	local flatTitle, flatDetail = flat(title), flat(detail):sub(1, 200)
	local rows = parseOperationLog(readFile(path))
	rows[#rows + 1] = { time = now, op = op, title = flatTitle, outcome = outcome, detail = flatDetail }
	if #rows <= OPERATIONS_RETENTION then
		local f = io.open(path, "a")
		if not f then return end
		f:write(string.format("%d\t%s\t%s\t%s\t%s\n", now, op, flatTitle, outcome, flatDetail))
		f:close()
		return
	end
	local out = {}
	for i = #rows - OPERATIONS_RETENTION + 1, #rows do
		local r = rows[i]
		out[#out + 1] = string.format("%d\t%s\t%s\t%s\t%s\n",
			r.time, r.op, r.title, r.outcome, r.detail or "")
	end
	local wf = io.open(path, "w")
	if not wf then return end
	wf:write(table.concat(out))
	wf:close()
end

local function backupTitle(title)
	if type(title) ~= "string" or title == "" or #title > 120 or title:find("\n") then
		return { ok = false, stage = "validating", text = "invalid title" }
	end
	local res, reason = runLudusavi("backup", { "--force", title }, cloudRoot() .. "/ludusavi")
	if not res then
		recordOperation("backup", title, "failed", reason)
		return { ok = false, stage = "validating", text = reason }
	end
	local done = res.rc == 0
	recordOperation("backup", title, done and "ok" or "failed", done and nil or res.out)
	return { ok = done, stage = done and "completed" or "backup", text = res.out }
end

-- What the backup-source check reported, in the wording both surfaces use.
local function backupCheckSummary(info)
	if not info.exists then return "no backup directory found for this title" end
	local s = string.format("%d file(s), %s", info.files, humanSize(info.bytes))
	if info.empty > 0 then s = s .. string.format(", %d zero-byte", info.empty) end
	if #info.symlinks > 0 then s = s .. string.format(", %d symlink(s) skipped", #info.symlinks) end
	return s
end

-- Filesystem facts about a title's backup tree, no ludusavi semantics: what
-- is there, how much, and what cannot be read. Unreadable files are an
-- unambiguous corruption signal — a restore from them writes garbage back
-- into game directories — so they refuse the restore. A failed enumeration
-- is likewise refused: an uninspectable source is never mistaken for an
-- empty healthy one. A genuinely missing title directory only warns: the
-- directory name matching the title is an assumption, and ludusavi's own
-- state decides what a restore can use.
--
-- Enumeration is NUL-delimited with explicit entry types: names may contain
-- spaces, quotes or even newlines, and newline-splitting misreads them. find
-- without -L never follows a symlink, so nothing outside the tree is opened;
-- symlink entries are counted and skipped, regular files are inspected.
local function inspectBackupTree(dir)
	local info = { exists = isDir(dir), files = 0, bytes = 0, empty = 0,
		unreadable = {}, symlinks = {}, inspected = true }
	if not info.exists then return info end
	local wrapped = sh("find " .. quoteArg(dir) .. " -printf '%y\\0%p\\0' 2>/dev/null; echo FIND-RC:$?")
	local rcText = wrapped:match("FIND%-RC:(%d+)%s*$")
	if not rcText or tonumber(rcText) ~= 0 then
		info.inspected = false
		return info
	end
	local body = wrapped:gsub("FIND%-RC:%d+%s*$", "")
	local nul = string.char(0)
	local parts = {}
	local start = 1
	while true do
		local z = body:find(nul, start, true)
		if not z then break end
		parts[#parts + 1] = body:sub(start, z - 1)
		start = z + 1
	end
	for i = 1, #parts - 1, 2 do
		local kind, name = parts[i], parts[i + 1]
		if kind == "f" then
			info.files = info.files + 1
			local f = io.open(name, "rb")
			if not f then
				table.insert(info.unreadable, name)
			else
				local size = f:seek("end") or 0
				f:close()
				info.bytes = info.bytes + size
				if size == 0 then info.empty = info.empty + 1 end
			end
		elseif kind == "l" then
			table.insert(info.symlinks, name)
		end
	end
	return info
end


local function restoreTitle(title)

	if type(title) ~= "string" or title == "" or #title > 120 or title:find("\n") then
		return { ok = false, stage = "validating", text = "invalid title" }
	end
	local dest = cloudRoot() .. "/ludusavi"
	if not isDir(dest) then
		return { ok = false, stage = "validating", text = "no backups in the cloud store yet" }
	end
	local backup = inspectBackupTree(dest .. "/" .. title)
	if backup.exists and not backup.inspected then
		recordOperation("restore", title, "failed", "backup source could not be inspected")
		return { ok = false, stage = "checking",
			text = "backup source could not be inspected; refusing to restore "
				.. "from an unverified source" }
	end
	if #backup.unreadable > 0 then
		local names = {}
		for i = 1, math.min(#backup.unreadable, 5) do
			table.insert(names, backup.unreadable[i])
		end
		if #backup.unreadable > #names then table.insert(names, "...") end
		return { ok = false, stage = "checking",
			text = "backup contains unreadable file(s), nothing restored: "
				.. table.concat(names, ", ")
				.. "\nre-back up the title first: ember cloud backup \"" .. title .. "\"" }
	end
	local snap = snapshotBeforeRestore(title)
	if snap.error then
		recordOperation("restore", title, "failed", snap.error)
		return { ok = false, stage = "snapshot", text = snap.error }
	end
	if not snap.allowed then
		local out = snap.out
		if #out > 1500 then out = out:sub(1, 1500) end
		recordOperation("restore", title, "failed", "pre-restore snapshot failed")
		return { ok = false, stage = "snapshot",
			text = "pre-restore snapshot failed, nothing restored:\n" .. out }
	end
	local res, reason = runLudusavi("restore", { "--force", title }, dest)
	if not res then
		recordOperation("restore", title, "failed", reason)
		return { ok = false, stage = "restore", text = reason }
	end
	local done = res.rc == 0
	local out = res.out
	local verify = backupCheckSummary(backup)
	out = out .. "\n\nbackup source checked: " .. verify
	local detail
	if snap.count and snap.count > 0 then
		out = out .. "\n\npre-restore snapshot: " .. snap.path .. "/" .. title
		detail = "snapshot: " .. snap.path .. "/" .. title
	else
		out = out .. "\n\n(no current saves were snapshotted)"
		detail = "no saves snapshotted"
	end
	detail = detail .. " | backup source checked: " .. verify
	if backup.files == 0 and backup.exists then
		out = out .. "\n(the backup tree held no files)"
	elseif not backup.exists then
		out = out .. "\n(ludusavi decided what it could restore)"
	end
	recordOperation("restore", title, done and "ok" or "failed", detail)
	return { ok = done, stage = done and "completed" or "restore", text = out }
end

local function cmdCloudHistory(limit)
	limit = math.max(1, math.floor(tonumber(limit) or 20))
	local content = readFile(cloudRoot() .. "/operations.log")
	if not content or trim(content) == "" then
		print("no operations recorded yet")
		return 0
	end
	local rows = parseOperationLog(content)
	if #rows == 0 then
		print("no operations recorded yet")
		return 0
	end
	for i = #rows, math.max(1, #rows - (limit or 20) + 1), -1 do
		local r = rows[i]
		print(string.format("%s  %-8s %-24s %-6s %s",
			os.date("!%Y-%m-%d %H:%M", r.time), r.op, r.title, r.outcome, r.detail or ""))
	end
	return 0
end

-- Batch backup: every title the save scan detects, one captured ludusavi run
-- per title, each recorded individually. A failure does not abort the rest —
-- the report says which titles failed, and the history log names them too.
local function cmdCloudBackupAll()
	local have = ludusaviBin()
	if have == "" then
		io.stderr:write("ember: ludusavi not found on PATH.\n")
		io.stderr:write("  NixOS: the ember CLI package ships it after a rebuild.\n")
		io.stderr:write("  Other distros: install ludusavi and re-run.\n")
		return 1
	end
	print("scanning for saves...")
	io.stdout:flush()
	local games, err = savesScan()
	if not games then
		io.stderr:write("ember: " .. (err or "save scan failed") .. "\n")
		return 1
	end
	if #games == 0 then
		print("no saves detected; nothing to back up")
		return 0
	end
	local dest = cloudRoot() .. "/ludusavi"
	mkdirp(dest)
	print("backing up " .. #games .. " detected title(s)")
	local okCount, failCount = 0, 0
	for _, g in ipairs(games) do
		local res, reason = runLudusavi("backup", { "--force", g.name }, dest)
		if res and res.rc == 0 then
			okCount = okCount + 1
			recordOperation("backup", g.name, "ok", nil)
			print("ok:      " .. g.name)
		else
			failCount = failCount + 1
			recordOperation("backup", g.name, "failed", res and res.out or reason)
			print("FAILED:  " .. g.name)
		end
	end
	print(string.format("%d backed up, %d failed", okCount, failCount))
	return failCount == 0 and 0 or 1
end

-- Structured plan for the panel review flow: the same guards and the same
-- sync invocation the CLI uses, returned as data. Path lists are capped so a
-- huge store cannot bloat the page's queue; counts stay exact.
-- Complete path arrays: the review must show the whole destructive plan,
-- not a capped subset described as the review.
local function jsonArray(items)
	local parts = {}
	for i = 1, #items do
		parts[#parts + 1] = jsonString(items[i])
	end
	return "[" .. table.concat(parts, ",") .. "]"
end

local function cloudPlanJson(direction)
	local src, dst, passed, guardText
	if direction == "push" then
		src, dst = cloudRoot() .. "/", cloudRemotePath() .. "/"
		passed, guardText = captureCall(cloudPushGuards, dst)
	else
		src, dst = cloudRemotePath() .. "/", cloudRoot() .. "/"
		passed, guardText = captureCall(cloudPullGuards, src)
	end
	if not passed then
		return string.format('{"ok":false,"stage":"validating","text":%s}',
			jsonString(guardText ~= "" and guardText or "cloud sync is not ready"))
	end
	local plan, planErr = syncPlan(src, dst)
	if not plan then
		return string.format('{"ok":false,"stage":"planning","text":%s}',
			jsonString(planErr))
	end
	return string.format(
		'{"ok":true,"direction":%s,"destructive":%s,"copies":%d,"deletes":%d,'
		.. '"copyPaths":%s,"deletePaths":%s,"planId":%s}',
		jsonString(direction), #plan.deletes > 0 and "true" or "false",
		#plan.uploads, #plan.deletes,
		jsonArray(plan.uploads), jsonArray(plan.deletes),
		jsonString(planFingerprint(direction, plan.uploads, plan.deletes)))
end

-- Commands the page is allowed to ask for. Everything is executed by the CLI
-- on the host; the page never gets a shell, a path or a token.
local function handlePanelCommand(fn, raw, channel)
	if fn == "games.list" then
		return listGamesJson()
	elseif fn == "games.remove" then
		local appid = panelField(raw, "appid")
		if not appid or not appid:match("^%d+$") then
			return '{"ok":false,"text":"invalid app id"}'
		end
		local rc, text = captureCall(cmdRemove, appid)
		local done = rc == 0
		if text == "" then text = done and "removed" or "remove failed" end
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "games.import" then
		local name = sanitizeImportName(panelField(raw, "name"))
		local data = panelField(raw, "data")
		if not name or not data then
			return '{"ok":false,"text":"missing file"}'
		end
		local bytes = b64decode(data)
		if bytes == "" then return '{"ok":false,"text":"empty file"}' end
		if name:match("%.lua$") then
			local first = bytes:match("addappid%s*%(%s*(%d+)")
			if first then name = first .. ".lua" end
		end
		local dir = configDir() .. "/imports"
		mkdirp(dir)
		local path = dir .. "/" .. name
		local file = io.open(path, "wb")
		if not file then return '{"ok":false,"text":"cannot write import"}' end
		file:write(bytes)
		file:close()
		local done, text = runImportFile(path)
		os.remove(path)
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "games.import.begin" then
		local name = sanitizeImportName(panelField(raw, "name"))
		local size = panelNumber(raw, "size")
		if not name then return '{"ok":false,"text":"only .lua or .zip"}' end
		if not size or size < 1 or size > 67108864 then
			return '{"ok":false,"text":"file too large (64 MB)"}'
		end
		local dir = configDir() .. "/imports"
		mkdirp(dir)
		sh("find '" .. dir .. "' -name '*.part' -mmin +60 -delete 2>/dev/null")
		importSeq = importSeq + 1
		local upload = string.format("up-%d-%d-%06x", os.time(), importSeq, math.random(0, 16777215))
		local file = io.open(importStagingPath(upload), "wb")
		if not file then return '{"ok":false,"text":"cannot stage import"}' end
		file:close()
		return string.format('{"ok":true,"upload":%s,"chunk":65536,"max":67108864}', jsonString(upload))
	elseif fn == "games.import.chunk" then
		local upload = panelField(raw, "upload")
		local offset = panelNumber(raw, "offset")
		local data = panelField(raw, "data")
		if not validUploadId(upload) or not offset or not data then
			return '{"ok":false,"text":"bad chunk"}'
		end
		local bytes = b64decode(data)
		if #bytes == 0 or #bytes > 65536 then return '{"ok":false,"text":"bad chunk"}' end
		local path = importStagingPath(upload)
		local received = fileSizeOf(path)
		if not received then return '{"ok":false,"text":"upload expired or unknown"}' end
		if offset > received then return '{"ok":false,"text":"chunk offset beyond received data"}' end
		local file = io.open(path, "r+b")
		if not file then return '{"ok":false,"text":"cannot stage import"}' end
		file:seek("set", offset)
		file:write(bytes)
		file:close()
		sh("truncate -s " .. (offset + #bytes) .. " '" .. path .. "'")
		return string.format('{"ok":true,"received":%d}', offset + #bytes)
	elseif fn == "games.import.commit" then
		local upload = panelField(raw, "upload")
		local name = sanitizeImportName(panelField(raw, "name"))
		local size = panelNumber(raw, "size")
		if not validUploadId(upload) or not name or not size then
			return '{"ok":false,"text":"bad commit"}'
		end
		local staged = importStagingPath(upload)
		local received = fileSizeOf(staged)
		if not received then return '{"ok":false,"text":"upload expired or unknown"}' end
		if received ~= size then
			return string.format('{"ok":false,"text":%s}', jsonString(string.format("incomplete upload (%d of %d bytes)", received, size)))
		end
		if name:match("%.lua$") then
			local content = readFile(staged) or ""
			local first = content:match("addappid%s*%(%s*(%d+)")
			if first then name = first .. ".lua" end
		end
		local dir = configDir() .. "/imports"
		mkdirp(dir)
		local path = dir .. "/" .. name
		if not os.rename(staged, path) then return '{"ok":false,"text":"cannot finish import"}' end
		local done, text = runImportFile(path)
		os.remove(path)
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "games.import.abort" then
		local upload = panelField(raw, "upload")
		if not validUploadId(upload) then return '{"ok":false,"text":"bad upload"}' end
		os.remove(importStagingPath(upload))
		return '{"ok":true,"text":"upload cancelled"}'
	end
	if fn == "status" then
		local json = doctorJson(collectDoctor())
		return string.format('{"ok":true,"doctor":%s}', json)
	elseif fn == "config.get" then
		return '{"ok":true,"config":' .. encodeConfig(readConfigMap()) .. "}"
	elseif fn == "config.set" then
		local key = panelField(raw, "key")
		local value = panelField(raw, "value")
		local kind = key and panelConfigKinds[key]
		if not kind then
			return '{"ok":false,"text":"unknown setting"}'
		end
		if not value then
			return '{"ok":false,"text":"missing value"}'
		end
		if kind == "bool" and value ~= "yes" and value ~= "no" then
			return '{"ok":false,"text":"expected yes or no"}'
		end
		if kind == "level" and (not value:match("^%d+$") or tonumber(value) > 6) then
			return '{"ok":false,"text":"LogLevel must be 0-6"}'
		end
		local done, err = writeConfigValue(key, value)
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(err or "saved"))
	elseif fn == "cloud.status" then
		local _, text = captureCall(cmdCloudStatus)
		return string.format('{"ok":true,"text":%s}', jsonString(text))
	elseif fn == "cloud.conflicts" then
		local rc, text = captureCall(cmdCloudConflicts)
		return string.format('{"ok":%s,"text":%s}', rc == 0 and "true" or "false", jsonString(text))
	elseif fn == "cloud.gc" then
		local rc, text = captureCall(cmdCloudGC, false)
		return string.format('{"ok":%s,"text":%s}', rc == 0 and "true" or "false", jsonString(text))
	elseif fn == "cloud.gcApply" then
		local rc, text = captureCall(cmdCloudGC, true)
		local done = rc == 0
		if text == "" then text = done and "done" or "gc failed" end
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "saves.scan" then
		local games, err = savesScan()
		if not games then
			return string.format('{"ok":false,"text":%s}', jsonString(err or "scan failed"))
		end
		local parts = {}
		for _, g in ipairs(games) do
			parts[#parts + 1] = string.format('{"name":%s,"size":%s}',
				jsonString(g.name), jsonString(g.size))
		end
		return string.format('{"ok":true,"count":%d,"games":[%s]}', #games, table.concat(parts, ","))
	elseif fn == "saves.backup" then
		local r = backupTitle(panelField(raw, "title"))
		return string.format('{"ok":%s,"stage":%s,"text":%s}', r.ok and "true" or "false",
			jsonString(r.stage), jsonString(r.text))
	elseif fn == "saves.restore" then
		local r = restoreTitle(panelField(raw, "title"))
		return string.format('{"ok":%s,"stage":%s,"text":%s}', r.ok and "true" or "false",
			jsonString(r.stage), jsonString(r.text))
	elseif fn == "cloud.push" then
		-- The raw command refuses destructive syncs without approval; the
		-- panel drives previews and approvals through the structured flow.
		local rc, text = captureCall(cmdCloudPush, { noPrompt = true })
		local done = rc == 0
		if text == "" then text = done and "synced" or "push failed" end
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "cloud.pull" then
		local rc, text = captureCall(cmdCloudPull, { noPrompt = true })
		local done = rc == 0
		if text == "" then text = done and "synced" or "pull failed" end
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "cloud.pushDryRun" then
		local rc, text = captureCall(cmdCloudPush, { dryRun = true })
		return string.format('{"ok":%s,"text":%s}', rc == 0 and "true" or "false", jsonString(text))
	elseif fn == "cloud.pullDryRun" then
		local rc, text = captureCall(cmdCloudPull, { dryRun = true })
		return string.format('{"ok":%s,"text":%s}', rc == 0 and "true" or "false", jsonString(text))
	elseif fn == "cloud.pushPreview" or fn == "cloud.pullPreview" then
		return cloudPlanJson(fn == "cloud.pushPreview" and "push" or "pull")
	elseif fn == "cloud.pushExecute" or fn == "cloud.pullExecute" then
		local direction = fn == "cloud.pushExecute" and "push" or "pull"
		local approve = panelField(raw, "approve")
		local execute = direction == "push" and cmdCloudPushExecute or cmdCloudPullExecute
		local rc, text = captureCall(execute, approve)
		local done = rc == 0
		if text == "" then text = done and "synced" or (direction .. " failed") end
		return string.format('{"ok":%s,"planChanged":%s,"text":%s}',
			done and "true" or "false", rc == 2 and "true" or "false", jsonString(text))
	elseif fn == "cloud.history" then
		local rc, text = captureCall(cmdCloudHistory, 20)
		return string.format('{"ok":%s,"text":%s}', rc == 0 and "true" or "false", jsonString(text))
	elseif fn == "logs.save" then
		local rc, text = captureCall(cmdLogsSave)
		local done = rc == 0
		if text == "" then text = done and "saved" or "log export failed" end
		return string.format('{"ok":%s,"text":%s}', done and "true" or "false", jsonString(text))
	elseif fn == "themes" then
		local seen, names = {}, {}
		for _, dir in ipairs(themeDirs()) do
			for _, name in ipairs(listFiles(dir, ".css")) do
				local clean = name:gsub("%.css$", "")
				if not seen[clean] then
					seen[clean] = true
					table.insert(names, clean)
				end
			end
		end
		table.sort(names)
		local parts = {}
		for _, name in ipairs(names) do table.insert(parts, jsonString(name)) end
		return '{"ok":true,"themes":[' .. table.concat(parts, ",") .. "]}"
	elseif fn == "theme.get" then
		local name = panelField(raw, "name")
		if not name or not name:match("^[%w%-_]+$") then
			return '{"ok":false,"text":"invalid theme"}'
		end
		local css = nil
		for _, dir in ipairs(themeDirs()) do
			css = readFile(dir .. "/" .. name .. ".css")
			if css then break end
		end
		if not css then return '{"ok":false,"text":"theme not found"}' end
		if #css > 65536 then return '{"ok":false,"text":"theme too large"}' end
		return string.format('{"ok":true,"css":%s}', jsonString(css))
	elseif fn == "update.check" then
		local chosen = channel == "beta" and "beta" or "stable"
		local release = latestRelease(chosen)
		return string.format('{"ok":true,"installed":%s,"latest":%s,"channel":%s}',
			jsonString(installedVersion()), jsonString(release and release.tag or ""), jsonString(chosen))
	end
	return '{"ok":false,"text":"unknown command"}'
end

local function panelQueueSource(token)
	return string.format([[(function(){try{localStorage.setItem("ember_host_token",%s)}catch(e){}
var q=[];try{q=JSON.parse(localStorage.getItem('ember_queue')||'[]')}catch(e){}
var take=q.slice(0,16);localStorage.setItem('ember_queue',JSON.stringify(q.slice(16)));return JSON.stringify(take)})()]], jsonString(token))
end

local function panelTickSource(token, dataJson)
	return string.format([[(function(){if(window.__emberPanelToken!==%s)return "needfull";var push=%s;if(push&&window.__emberPush)window.__emberPush(push);try{localStorage.setItem("ember_host_token",%s)}catch(e){}var q=[];try{q=JSON.parse(localStorage.getItem('ember_queue')||'[]')}catch(e){}var take=q.slice(0,16);try{localStorage.setItem('ember_queue',JSON.stringify(q.slice(16)))}catch(e){}return JSON.stringify(take)})()]],
		jsonString(token), dataJson or "null", jsonString(token))
end

local function panelResultSource(id, payload)
	return string.format(
		[[(function(){var m={};try{m=JSON.parse(localStorage.getItem('ember_results')||'{}')}catch(e){}
m[%s]=%s;localStorage.setItem('ember_results',JSON.stringify(m));return 'ok'})()]],
		jsonString(id), payload)
end

local function buildPanelSource(asset, token)
	local template = readFile(asset)
	if not template then return nil end
	return (template:gsub("__EMBER_TOKEN__", token))
end

-- Read-only data for the panel, pushed once per tick rather than requested
-- through the page queue. Doctor and cloud are cached so the loop stays cheap.
local panelCache = { at = 0, json = nil, doctor = nil, doctorAt = 0, releaseStable = nil, stableAt = 0, releaseBeta = nil, betaAt = 0, cloud = "", cloudAt = 0 }
local panelJobs = {}

local function panelJobStart(key, cmd)
	if panelJobs[key] then return end
	local tmp = configDir() .. "/.panel-" .. key .. ".tmp"
	local fin = configDir() .. "/.panel-" .. key .. ".txt"
	panelJobs[key] = { tmp = tmp, fin = fin, at = os.time() }
	sh("rm -f " .. quoteArg(tmp) .. " " .. quoteArg(fin))
	sh("( " .. cmd .. " > " .. quoteArg(tmp) .. " 2>&1; mv -f " .. quoteArg(tmp) .. " " .. quoteArg(fin) .. " ) >/dev/null 2>&1 &")
end

local function panelJobRead(key)
	local job = panelJobs[key]
	if not job then return nil end
	local text = readFile(job.fin)
	if text then panelJobs[key] = nil; return text end
	if os.time() - job.at > 180 then panelJobs[key] = nil end
	return nil
end

local function panelData(channel)
	local now = os.time()
	local changed = false

	local cloudNow = panelJobRead("cloud")
	if cloudNow then panelCache.cloud = trim(cloudNow); panelCache.cloudAt = now; changed = true end
	if not panelJobs.cloud and now - panelCache.cloudAt > 300 then
		panelJobStart("cloud", "timeout 90 " .. quoteArg(selfCli()) .. " cloud status")
	end

	local stableBody = panelJobRead("stable")
	if stableBody then
		panelCache.releaseStable = parseReleaseManifest(stableBody)
		if not panelCache.releaseStable then
			local tag = stableBody:match('"tag_name"%s*:%s*"([^"]+)"')
			if tag then panelCache.releaseStable = { tag = tag } end
		end
		panelCache.stableAt = now; changed = true
	end
	if not panelJobs.stable and now - panelCache.stableAt > 300 then
		panelJobStart("stable", "curl -fsSL --connect-timeout 5 --max-time 15 https://github.com/axioncs/ember/releases/latest/download/ember-manifest.json || curl -fsSL --connect-timeout 5 --max-time 15 https://api.github.com/repos/axioncs/ember/releases/latest")
	end

	local betaBody = panelJobRead("beta")
	if betaBody then
		local tag = betaBody:match('"tag_name"%s*:%s*"([^"]*%-beta[^"]*)"')
		panelCache.releaseBeta = tag and { tag = tag } or nil
		panelCache.betaAt = now; changed = true
	end
	if not panelJobs.beta and now - panelCache.betaAt > 300 then
		panelJobStart("beta", "curl -fsSL --connect-timeout 5 --max-time 15 'https://api.github.com/repos/axioncs/ember/releases?per_page=20'")
	end

	if not panelCache.doctor or now - panelCache.doctorAt > 30 then
		panelCache.doctor = doctorJson(collectDoctor(true))
		panelCache.doctorAt = now
		changed = true
	end

	if not panelCache.json or changed or now - panelCache.at > 5 then
		local release = channel == "beta" and panelCache.releaseBeta or panelCache.releaseStable
		panelCache.json = string.format(
		'{"doctor":%s,"config":%s,"installed":%s,"latest":%s,"latestStable":%s,"latestBeta":%s,"channel":%s,"cloud":%s,"games":%s}',
		panelCache.doctor, encodeConfig(readConfigMap()),
		jsonString(installedVersion()),
		jsonString(release and release.tag or ""),
		jsonString(panelCache.releaseStable and panelCache.releaseStable.tag or ""),
		jsonString(panelCache.releaseBeta and panelCache.releaseBeta.tag or ""),
		jsonString(channel), jsonString(panelCache.cloud), gamesArrayJson())
		panelCache.at = now
	end
	return panelCache.json
end

local function buildBadgeSource(asset, appid, tierJson)
	local template = readFile(asset)
	if not template then return nil end
	local source = (template:gsub("__EMBER_APPID__", appid))
	return (source:gsub("__EMBER_TIER_JSON__", function() return tierJson or "null" end))
end

local function evaluateSource(ws, source)
	local path = os.tmpname()
	local handle = io.open(path, "w")
	if not handle then return nil, "cannot write a temporary script" end
	handle:write(source)
	handle:close()
	local result, err = evaluateFile(ws, path)
	os.remove(path)
	return result, err
end

local function renderBadge(target)
	local asset = badgeAsset()
	if not asset then return nil, "badge.js is not installed" end
	local _, json = protondbTier(target.appid)
	local source = buildBadgeSource(asset, target.appid, json)
	if not source then return nil, "cannot read " .. asset end
	return evaluateSource(target.ws, source)
end

local function cmdUIAttach(appid)
	local target = storeTarget(appid)
	if not target then
		io.stderr:write("ember ui: no store app page is open in Steam; open one and retry\n")
		return 1
	end
	local result, err = renderBadge(target)
	if not result then
		io.stderr:write("ember ui: " .. tostring(err) .. "\n")
		return 1
	end
	print(("app %s: %s"):format(target.appid, result))
	return result:match("^ok") and 0 or 1
end

-- The agent runs detached, inside Steam's container, with stdout on /dev/null.
-- Without a file there is no way to tell "never started" from "started and
-- exited", which is exactly the question its own launcher raises.
local function agentLog(message)
	local path = configDir() .. "/ui-agent.log"
	local handle = io.open(path, "a")
	if handle then
		handle:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. message .. "\n")
		handle:close()
	end
end

-- Draws on every store page that is open, for as long as the client lives. This
-- is what makes the badge appear by itself: the launcher starts the agent with
-- Steam, it re-attaches when a page is created and redraws after a navigation
-- replaces the header. Exits when the client is gone, so nothing lingers.
local function watchExpired(seenClient, idleSeconds, goneSeconds, underService)
	if underService then return false end
	if seenClient then return goneSeconds > 600 end
	return idleSeconds > 120
end

local function cmdUIWatch(interval, quiet)
	interval = interval or 2
	local lock = claimAgent()
	if not lock then
		if not quiet then print("ember ui: an agent is already running") end
		return 0
	end

	local asset = badgeAsset()
	if not asset then
		agentLog("badge.js missing; scriptDir=" .. scriptDir() .. " dataDir=" .. dataDir())
		io.stderr:write("ember ui: badge.js is not installed\n")
		releaseAgent(lock)
		return 1
	end
	local panel = panelAsset()
	local token = uiToken()
	local panelSource = panel and buildPanelSource(panel, token)
	local channel = os.getenv("EMBER_CHANNEL") or "stable"
	local flags = readFile(dataDir() .. "/install-flags")
	if flags and flags:find("--channel beta", 1, true) then channel = "beta" end
	if panelSource then
		agentLog("panel.js loaded from " .. panel)
	else
		agentLog("panel.js missing; control panel disabled")
	end
	agentLog("started pid " .. (selfPid() or "?") .. ", every " .. interval .. "s")
	if not quiet then print("ember ui: watching store pages every " .. interval .. "s") end

	local tiers = {}
	local drawn = {}
	local lastPushed, panelPushedOnce = nil, false
	local underService = os.getenv("INVOCATION_ID") ~= nil and os.getenv("INVOCATION_ID") ~= ""
	local seen_client, idle, gone = false, 0, 0
	while true do
		local tickStart = os.clock()
		local clientUp = ok("pgrep -f 'steamrt64/stea[m]' >/dev/null 2>&1")
		if clientUp then
			if gone > 0 then agentLog("client returned"); drawn = {}; lastPushed, panelPushedOnce = nil, false end
			seen_client = true
			idle, gone = 0, 0
		elseif seen_client then
			gone = gone + 1
			if gone == 1 then agentLog("client gone; waiting for it to return") end
			if watchExpired(seen_client, idle * interval, gone * interval, underService) then break end
		else
			idle = idle + 1
			if watchExpired(seen_client, idle * interval, gone * interval, underService) then break end
		end

		if clientUp then
			local port = cdpEndpoint()
			local body = sh(("curl -sS --max-time 2 'http://127.0.0.1:%d/json/list' 2>/dev/null"):format(port))
			local targets = parseTargets(body)

			if panelSource then
				for _, target in ipairs(targets) do
					if target.title == "Steam" and target.ws then
						local data = panelData(channel)
						local pushData = data ~= lastPushed and data or nil
						local queued = evaluateSource(target.ws, panelTickSource(token, pushData))
						if queued == "needfull" then
							evaluateSource(target.ws, panelSource)
							queued = evaluateSource(target.ws, panelTickSource(token, data))
						end
						if queued and queued ~= "needfull" then
							lastPushed = data
							if not panelPushedOnce then panelPushedOnce = true; agentLog("panel first push") end
						end
						if queued and queued ~= "" and queued ~= "[]" and queued ~= "needfull" then
							for _, object in ipairs(splitQueueObjects(queued)) do
								local id = panelField(object, "id")
								local fn = panelField(object, "fn")
								if id and panelField(object, "token") == token then
									local payload = handlePanelCommand(fn, object, channel)
									evaluateSource(target.ws, panelResultSource(id, payload))
								end
							end
						end
					end
				end
			end

			for _, target in ipairs(targets) do
				local appid = (target.url or ""):match("^https://store%.steampowered%.com/app/(%d+)")
				if appid and target.ws then
					local cached = tiers[appid]
					if not cached then
						local seen, json = protondbTier(appid)
						cached = { json = json, tier = seen }
						tiers[appid] = cached
					end
					local key = target.ws .. "|" .. (target.url or "") .. "|" .. appid .. "|" .. (cached.tier or "")
					local drawnAt = drawn[key]
					if not drawnAt or os.time() - drawnAt > 60 then
						local source = buildBadgeSource(asset, appid, cached.json)
						if source then
							local result = evaluateSource(target.ws, source)
							if result and (result:match("^keep") or result:match("^ok")) then drawn[key] = os.time() end
							if result and not result:match("^keep") and not quiet then
								print(("app %s: %s"):format(appid, result))
							end
						end
					end
				end
			end
		end

		local elapsed = os.clock() - tickStart
		if elapsed > 5 then agentLog(string.format("slow tick %.1fs", elapsed)) end
		local remaining = interval - elapsed
		if remaining > 0 then os.execute(("sleep %.2f"):format(remaining)) end
	end

	releaseAgent(lock)
	agentLog("client gone, exiting")
	return 0
end

-- Parsed separately so both the agent and the CLI test can exercise it: the
-- old form read an undefined global `arg3`, so `ember ui watch 5 --quiet`
-- silently dropped the quiet flag.
local function parseWatchArgs(arg2, arg3)
	local quiet = (arg2 == "--quiet") or (arg3 == "--quiet")
	local seconds = tonumber(arg2) or (arg3 and tonumber(arg3))
	return seconds, quiet
end

local function cmdUI(sub, arg2, arg3)
	if sub == "attach" then return cmdUIAttach(arg2) end
	if sub == "watch" then
		local seconds, quiet = parseWatchArgs(arg2, arg3)
		return cmdUIWatch(seconds, quiet)
	end
	if sub ~= nil and sub ~= "status" then
		io.stderr:write("ember ui: unknown subcommand: " .. tostring(sub) .. "\n")
		return 2
	end

	local marker = steamRoot() .. "/.cef-enable-remote-debugging"
	print(string.format("%-18s%s", "marker", isFile(marker) and marker or "absent (" .. marker .. ")"))

	local helpers = webhelpers()
	local withPort = {}
	for _, helper in ipairs(helpers) do
		if helper.port then table.insert(withPort, helper) end
	end
	if #helpers == 0 then
		print(string.format("%-18s%s", "webhelper", "not running"))
	elseif #withPort == 0 then
		print(string.format("%-18s%s", "webhelper", #helpers .. " process(es), none carries --remote-debugging-port"))
	else
		for _, helper in ipairs(withPort) do
			print(string.format("%-18s%s", "webhelper",
				"pid " .. helper.pid .. ", port " .. helper.port))
		end
	end

	local port, how = cdpEndpoint()
	print(string.format("%-18s%s", "endpoint", port .. " (" .. how .. ")"))

	local body = sh("curl -sS --max-time 2 'http://127.0.0.1:" .. port .. "/json/list' 2>/dev/null")
	local targets = parseTargets(body)
	if #targets == 0 then
		print(string.format("%-18s%s", "targets", "none, the endpoint is not answering"))
		print("")
		if not isFile(marker) then
			print("The core creates this marker on every start, so its absence means the")
			print("library is not loading into the client - check `ember status` and")
			print("~/.ember.log. Steam reads the marker only at startup.")
		elseif #helpers == 0 then
			print("The marker is in place but no webhelper is running: start Steam.")
		else
			print("The marker is in place, but the running client did not see it.")
			print("Steam reads it only at startup, so restart Steam.")
		end
		print("")
		print("A closed endpoint is not the badge being off: 'ember ui watch' is what")
		print("draws it, and it needs the endpoint to exist.")
		return 1
	end

	print(string.format("%-18s%s", "targets", tostring(#targets)))
	for _, target in ipairs(targets) do
		if not (target.url or ""):match("^data:") then
			print(string.format("  %-9s %s", target.kind or "?", target.title or target.url or "?"))
		end
	end
	return 0
end

local function usage()
	print([=[
ember — Steam library tooling

  ember import <file.lua|file.zip>   import a script or a manifest archive
  ember remove <appid>               drop an imported app and its manifests
  ember remove all                   drop every imported app (keeps ember)
  ember list                         show imported scripts and stored manifests
  ember status                       show client, store and depotcache state
  ember ui [status|attach|watch [seconds] [--quiet]]  CDP endpoint and agent
  ember cloud <setup|push|pull|status|conflicts|gc [--apply]|resolve <account>/<app>/<path> local|remote>
                                      sync saves, inspect conflicts, reclaim blobs
  ember cloud push|pull --dry-run    preview a sync: what would upload, download or delete
  ember cloud history [n]           show recorded backup/restore operations, newest first
  ember cloud backup [name]          find a title's saves via ludusavi and back them up
  ember cloud backup --all           back up every title the save scan detects
  ember cloud restore [name]         snapshot current saves first, then restore via ludusavi
  ember doctor [--json]             check the whole stack (JSON for tooling)
  ember logs save [path]            write a scrubbed log bundle for support
  ember update [--check] [--channel stable|beta]  update to the latest release
  ember uninstall [--purge]          remove ember; imported apps, config and saves stay
  ember purge                        nuke everything, apps/config/saves included

  Apps the account owns are never touched by remove or remove all.
]=])
end

-- Tests load this file for its parsers instead of running a command.
if os.getenv("EMBER_CLI_LIBRARY_ONLY") then
	return {
		parse_debug_port = parseDebugPort,
		parse_targets = parseTargets,
		parse_ui_args = parseWatchArgs,
		doctor_json = doctorJson,
		cn_regressions = cnRegressions,
		cloud_parse_manifest = parseCloudManifest,
		cloud_divergences = cloudDivergences,
		cloud_dry_run = parseDryRun,
		parse_operation_log = parseOperationLog,
		parse_release_manifest = parseReleaseManifest,
		flavor_of_cmdline = flavorOfCmdline,
		build_from_log_text = buildFromLogText,
		class_from_od = classFromOd,
		patterns_verdict = patternsVerdict,
		save_games_from_preview = saveGamesFromPreview,
		backup_game_count = backupGameCount,
		snapshot_gate = snapshotGate,
		panel_command = handlePanelCommand,
		panel_queue_split = splitQueueObjects,
		watch_expired = watchExpired,
		panel_data = panelData,
		panel_tick_source = panelTickSource,
	}
end

-- Save discovery through Ludusavi: it knows where hundreds of titles keep
-- saves, across Steam, Lutris, Heroic and non-Steam launchers. ember shells
-- out rather than reimplementing its manifest database, the same way cloud
-- sync shells out to rclone instead of owning provider credentials. Selection
-- and confirmation happen inside ludusavi; this only puts it on the PATH and
-- passes the query through.
--
-- Backups land inside ember's cloud store (cloudRoot()/ludusavi) so an
-- existing `cloud push` carries them; an explicit --path in the arguments
-- wins, because a caller who names a directory means that directory.
local function cmdCloudSaveOp(op, ...)
	local have = ludusaviBin()
	if have == "" then
		io.stderr:write("ember: ludusavi not found on PATH.\n")
		io.stderr:write("  NixOS: the ember CLI package ships it after a rebuild.\n")
		io.stderr:write("  Other distros: install ludusavi and re-run.\n")
		return 1
	end
	-- Restoring by title snapshots the current saves first, the same
	-- protection the panel applies: ludusavi folds repeated backups of a
	-- title into one entry, so a failed restore would otherwise leave no
	-- copy of what it overwrote. An interactive restore names no title, so
	-- there is nothing to snapshot; say so instead of implying coverage.
	local title
	local restoreDetail
	local backupInfo
	for _, a in ipairs({ ... }) do
		if not tostring(a):match("^%-%-") then
			title = tostring(a)
			break
		end
	end
	if op == "restore" and title then
		backupInfo = inspectBackupTree(cloudRoot() .. "/ludusavi/" .. title)
		if backupInfo.exists and not backupInfo.inspected then
			recordOperation("restore", title, "failed", "backup source could not be inspected")
			io.stderr:write("ember: backup source could not be inspected; refusing to ")
			io.stderr:write("restore from an unverified source\n")
			return 1
		end
		if #backupInfo.unreadable > 0 then
			recordOperation("restore", title, "failed", "unreadable backup files")
			io.stderr:write("ember: backup contains unreadable file(s), nothing restored:\n")
			for i = 1, math.min(#backupInfo.unreadable, 5) do
				io.stderr:write("ember:   " .. backupInfo.unreadable[i] .. "\n")
			end
			io.stderr:write("ember: re-back up the title first: ember cloud backup \"")
			io.stderr:write(title .. "\"\n")
			return 1
		end
		if not backupInfo.exists then
			io.stderr:write("ember: no backup directory found for this title; ")
			io.stderr:write("ludusavi decides what it can restore.\n")
		end
		local snap = snapshotBeforeRestore(title)
		if snap.error then
			recordOperation("restore", title, "failed", snap.error)
			io.stderr:write("ember: " .. snap.error .. "\n")
			return 1
		end
		if not snap.allowed then
			recordOperation("restore", title, "failed", "pre-restore snapshot failed")
			io.stderr:write("ember: pre-restore snapshot failed, nothing restored:\n")
			if snap.out and snap.out ~= "" then io.stderr:write(snap.out .. "\n") end
			return 1
		end
		if snap.count and snap.count > 0 then
			print("pre-restore snapshot: " .. snap.path .. "/" .. title)
			restoreDetail = "snapshot: " .. snap.path .. "/" .. title
		else
			print("(no current saves were snapshotted)")
			restoreDetail = "no saves snapshotted"
		end
	elseif op == "restore" then
		io.stderr:write("ember: interactive restore takes no pre-restore snapshot; ")
		io.stderr:write("name a title (ember cloud restore \"<Title>\") to snapshot it first.\n")
	end
	-- Each argument is quoted on its own: titles contain spaces, and ludusavi
	-- flags (--preview, --force) must stay flags instead of dissolving into
	-- one quoted query string.
	local args = { ... }
	local hasPath = false
	for _, a in ipairs(args) do
		if a == "--path" then
			hasPath = true
			break
		end
	end
	local cmd = "'" .. have .. "' " .. op
	if not hasPath then
		local dest = cloudRoot() .. "/ludusavi"
		mkdirp(dest)
		cmd = cmd .. " --path '" .. dest .. "'"
	end
	for i = 1, #args do
		cmd = cmd .. " '" .. tostring(args[i]):gsub("'", "'\\''") .. "'"
	end
	print("ember: selection and confirmation happen inside ludusavi.")
	local ok_run = os.execute(cmd)
	local done = ok_run == true
	if op == "restore" and title and backupInfo then
		print("backup source checked: " .. backupCheckSummary(backupInfo))
	end
	if title then
		local detail = restoreDetail or ""
		if op == "restore" and backupInfo then
			detail = detail .. " | backup source checked: " .. backupCheckSummary(backupInfo)
		end
		recordOperation(op, title, done and "ok" or "failed",
			done and detail or ("ludusavi " .. op .. " failed"))
	end
	return done and 0 or 1
end

local command = arg[1]
if command == "import" then
	os.exit(cmdImport(arg[2]))
elseif command == "remove" then
	if arg[2] == "all" then
		os.exit(cmdRemoveAll())
	end
	os.exit(cmdRemove(arg[2]))
elseif command == "list" then
	os.exit(cmdList())
elseif command == "status" then
	os.exit(cmdStatus())
elseif command == "doctor" then
	if (arg[2] ~= nil and arg[2] ~= "--json") or arg[3] ~= nil then
		io.stderr:write("ember doctor: unknown argument: " .. tostring(arg[2] or arg[3]) .. " (expected --json)\n")
		os.exit(2)
	end
	os.exit(cmdDoctor(arg[2] == "--json"))
elseif command == "update" then
	local check, channel = false, "stable"
	local i = 2
	while i <= #arg do
		if arg[i] == "--check" then
			check = true
		elseif arg[i] == "--channel" then
			channel = arg[i + 1] or "stable"
			i = i + 1
		else
			io.stderr:write("ember update: unknown argument: " .. tostring(arg[i]) .. "\n")
			os.exit(2)
		end
		i = i + 1
	end
	os.exit(cmdUpdate(check, channel))
elseif command == "ui" then
	os.exit(cmdUI(arg[2], arg[3], arg[4]))
elseif command == "cloud" then
	local sub = arg[2]
	if sub == "setup" then os.exit(cmdCloudSetup())
	elseif sub == "push" or sub == "pull" then
		local opt = {}
		for i = 3, #arg do
			if arg[i] == "--dry-run" then opt.dryRun = true
			elseif arg[i] == "--yes" then opt.yes = true
			else
				io.stderr:write("ember cloud " .. sub .. ": unknown argument: " .. tostring(arg[i]) .. "\n")
				os.exit(2)
			end
		end
		os.exit(sub == "push" and cmdCloudPush(opt) or cmdCloudPull(opt))
	elseif sub == "status" then os.exit(cmdCloudStatus())
	elseif sub == "conflicts" then os.exit(cmdCloudConflicts())
	elseif sub == "resolve" then os.exit(cmdCloudResolve(arg[3], arg[4]))
	elseif sub == "gc" then os.exit(cmdCloudGC(arg[3] == "--apply"))
	elseif sub == "history" then os.exit(cmdCloudHistory(tonumber(arg[3]) or 20))
	elseif sub == "backup" then
		if arg[3] == "--all" then
			os.exit(cmdCloudBackupAll())
		end
		os.exit(cmdCloudSaveOp("backup", table.unpack(arg, 3)))
	elseif sub == "restore" then
		os.exit(cmdCloudSaveOp("restore", table.unpack(arg, 3)))
	elseif sub == nil then os.exit(cmdCloud())
	else
		io.stderr:write("ember cloud: unknown subcommand: " .. tostring(sub) .. "\n\n")
		cmdCloud()
		os.exit(2)
	end
elseif command == "logs" then
	if arg[2] == "save" then
		os.exit(cmdLogsSave(arg[3]))
	end
	io.stderr:write("ember logs: unknown subcommand: " .. tostring(arg[2]) .. " (expected: save [path])\n")
	usage()
	os.exit(2)
elseif command == "uninstall" then
	os.exit(cmdUninstall(arg[2] == "--purge"))
elseif command == "purge" then
	os.exit(cmdUninstall(true))
elseif command == "--help" or command == "-h" or command == "help" then
	usage()
	os.exit(0)
else
	if command ~= nil then
		io.stderr:write("ember: unknown command: " .. tostring(command) .. "\n\n")
	end
	usage()
	os.exit(command == nil and 0 or 2)
end
