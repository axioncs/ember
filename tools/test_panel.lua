-- Fixture test for the control panel's host commands. Runs without Steam:
--   XDG_CONFIG_HOME=<scratch> EMBER_CLI_LIBRARY_ONLY=1 lua tools/test_panel.lua packages/cli/ember.lua

local cli = arg[1] or "packages/cli/ember.lua"
local lib = assert(loadfile(cli))()

local failures = 0
local function check(name, got, want)
	if got ~= want then
		failures = failures + 1
		io.stderr:write(("FAIL %s\n  got:  %s\n  want: %s\n"):format(name, tostring(got), tostring(want)))
	else
		print(("ok   %s"):format(name))
	end
end

local cfg = lib.panel_command("config.get", "", "stable")
check("config.get returns Cloud", cfg:find('"Cloud"') ~= nil, true)

local set = lib.panel_command("config.set", '{"key":"Cloud","value":"no"}', "stable")
check("config.set succeeds", set:find('"ok":true') ~= nil, true)

local again = lib.panel_command("config.get", "", "stable")
check("config.set is visible", again:find('"Cloud":"no"') ~= nil, true)

local bad = lib.panel_command("config.set", '{"key":"Bad Key","value":"x"}', "stable")
check("invalid key refused", bad:find('"ok":false') ~= nil, true)

local status = lib.panel_command("status", "", "stable")
check("status returns the doctor schema", status:find('"doctor"') ~= nil and status:find('"checks"') ~= nil, true)

local themes = lib.panel_command("themes", "", "stable")
check("themes returns a list", themes:find('"themes":%[') ~= nil, true)

local unknown = lib.panel_command("rm -rf /", "", "stable")
check("unknown command refused", unknown:find('"ok":false') ~= nil, true)

local imported = lib.panel_command("games.import",
	'{"name":"test.lua","data":"YWRkYXBwaWQoMTIzNDUpCg=="}', "stable")
check("games.import succeeds", imported:find('"ok":true') ~= nil, true)
local listed = lib.panel_command("games.list", "", "stable")
check("games.list sees the import", listed:find('"12345"') ~= nil, true)
local removed = lib.panel_command("games.remove", '{"appid":"12345"}', "stable")
check("games.remove succeeds", removed:find('"ok":true') ~= nil, true)
local after = lib.panel_command("games.list", "", "stable")
check("games.list is empty after remove", after:find('"games":%[%]') ~= nil, true)

local function b64encode(data)
	local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local out = {}
	local acc = 0
	local bits = 0
	for i = 1, #data do
		acc = (acc << 8) | data:byte(i)
		bits = bits + 8
		while bits >= 6 do
			bits = bits - 6
			local v = (acc >> bits) & 63
			out[#out + 1] = chars:sub(v + 1, v + 1)
		end
	end
	if bits == 2 then
		local v = (acc << 4) & 63
		out[#out + 1] = chars:sub(v + 1, v + 1)
		out[#out + 1] = "=="
	elseif bits == 4 then
		local v = (acc << 2) & 63
		out[#out + 1] = chars:sub(v + 1, v + 1)
		out[#out + 1] = "="
	end
	return table.concat(out)
end

check("test b64 encoder vector", b64encode("addappid(12345)\n"), "YWRkYXBwaWQoMTIzNDUpCg==")

local function okTrue(text)
	return text:find('"ok":true', 1, true) ~= nil
end

local bigPayload = "addappid(67890)\n" .. string.rep("-- padding padding padding\n", 45000)
check("chunked fixture exceeds 1 MiB", #bigPayload > 1048576, true)
local bigBegin = lib.panel_command("games.import.begin",
	string.format('{"name":"big.lua","size":%d}', #bigPayload), "stable")
check("chunked begin ok", okTrue(bigBegin), true)
check("chunked begin chunk size", bigBegin:find('"chunk":65536', 1, true) ~= nil, true)
local bigUpload = bigBegin:match('"upload":"([^"]+)"')
check("chunked begin returns upload", bigUpload ~= nil, true)
local bigOffset, bigLast, bigOk = 0, 0, true
while bigOffset < #bigPayload do
	local piece = bigPayload:sub(bigOffset + 1, bigOffset + 65536)
	local res = lib.panel_command("games.import.chunk",
		string.format('{"upload":"%s","offset":%d,"data":"%s"}', bigUpload, bigOffset, b64encode(piece)), "stable")
	if not okTrue(res) then
		bigOk = false
		break
	end
	bigLast = tonumber(res:match('"received":(%d+)'))
	bigOffset = bigOffset + #piece
end
check("chunked chunks accepted", bigOk, true)
check("chunked final received", bigLast, #bigPayload)
local bigCommit = lib.panel_command("games.import.commit",
	string.format('{"upload":"%s","name":"big.lua","size":%d}', bigUpload, #bigPayload), "stable")
check("chunked commit ok", okTrue(bigCommit), true)
local bigList = lib.panel_command("games.list", "", "stable")
check("chunked import listed", bigList:find('"67890"', 1, true) ~= nil, true)
check("chunked import removable", okTrue(lib.panel_command("games.remove", '{"appid":"67890"}', "stable")), true)

local smallPayload = "addappid(13579)\n-- tail\n"
local smallBegin = lib.panel_command("games.import.begin",
	string.format('{"name":"resume.lua","size":%d}', #smallPayload), "stable")
local smallUpload = smallBegin:match('"upload":"([^"]+)"')
local pieceA = smallPayload:sub(1, 10)
local pieceB = smallPayload:sub(11)
local function smallChunk(offset, piece)
	return lib.panel_command("games.import.chunk",
		string.format('{"upload":"%s","offset":%d,"data":"%s"}', smallUpload, offset, b64encode(piece)), "stable")
end
check("resume first chunk", tonumber(smallChunk(0, pieceA):match('"received":(%d+)')), 10)
check("resume duplicate chunk rewritten", okTrue(smallChunk(0, pieceA)), true)
check("chunk gap refused", okTrue(smallChunk(999, pieceB)), false)
check("resume second chunk", okTrue(smallChunk(10, pieceB)), true)
local shortCommit = lib.panel_command("games.import.commit",
	string.format('{"upload":"%s","name":"resume.lua","size":%d}', smallUpload, #smallPayload + 5), "stable")
check("incomplete commit refused", okTrue(shortCommit), false)
local smallCommit = lib.panel_command("games.import.commit",
	string.format('{"upload":"%s","name":"resume.lua","size":%d}', smallUpload, #smallPayload), "stable")
check("resume commit ok", okTrue(smallCommit), true)
local smallList = lib.panel_command("games.list", "", "stable")
check("resumed import listed", smallList:find('"13579"', 1, true) ~= nil, true)
check("resumed import removable", okTrue(lib.panel_command("games.remove", '{"appid":"13579"}', "stable")), true)

local goneBegin = lib.panel_command("games.import.begin", '{"name":"gone.lua","size":4}', "stable")
local goneUpload = goneBegin:match('"upload":"([^"]+)"')
check("abort ok", okTrue(lib.panel_command("games.import.abort",
	string.format('{"upload":"%s"}', goneUpload), "stable")), true)
check("commit after abort refused", okTrue(lib.panel_command("games.import.commit",
	string.format('{"upload":"%s","name":"gone.lua","size":4}', goneUpload), "stable")), false)
check("oversize begin refused", okTrue(lib.panel_command("games.import.begin",
	'{"name":"big.lua","size":67108865}', "stable")), false)
check("bad extension begin refused", okTrue(lib.panel_command("games.import.begin",
	'{"name":"evil.exe","size":4}', "stable")), false)
check("traversal upload refused", okTrue(lib.panel_command("games.import.chunk",
	'{"upload":"../evil","offset":0,"data":"QQ=="}', "stable")), false)

check("bool config value validated", okTrue(lib.panel_command("config.set",
	'{"key":"Achievements","value":"maybe"}', "stable")), false)
check("LogLevel above range refused", okTrue(lib.panel_command("config.set",
	'{"key":"LogLevel","value":"7"}', "stable")), false)
check("LogLevel in range accepted", okTrue(lib.panel_command("config.set",
	'{"key":"LogLevel","value":"5"}', "stable")), true)
check("inert key refused", okTrue(lib.panel_command("config.set",
	'{"key":"SafeMode","value":"yes"}', "stable")), false)
check("text config value accepted", okTrue(lib.panel_command("config.set",
	'{"key":"CloudRemote","value":"testremote"}', "stable")), true)
check("core toggle accepted", okTrue(lib.panel_command("config.set",
	'{"key":"ExtendedLogging","value":"yes"}', "stable")), true)
check("core toggle validated", okTrue(lib.panel_command("config.set",
	'{"key":"InjectAllAdvertisedDlc","value":"maybe"}', "stable")), false)

local grouped = lib.panel_command("status", "", "stable")
check("doctor rows grouped client", grouped:find('"group":"Client"', 1, true) ~= nil, true)
check("doctor rows grouped cloud", grouped:find('"group":"Cloud"', 1, true) ~= nil, true)
check("doctor group inside check object", grouped:find('"group":"Client"}', 1, true) ~= nil and grouped:find('},"group"', 1, true) == nil, true)

local split = lib.panel_queue_split('{"a":"x}y"},{"b":2}')
check("queue split count", #split, 2)
check("queue split keeps brace in string", split[1]:find("x}y", 1, true) ~= nil, true)

check("cloud gcApply wired", okTrue(lib.panel_command("cloud.gcApply", "", "stable")), true)

local themeList = lib.panel_command("themes", "", "stable")
check("bundled example theme listed", themeList:find('"example"', 1, true) ~= nil, true)
local themeGet = lib.panel_command("theme.get", '{"name":"example"}', "stable")
check("bundled example theme readable", okTrue(themeGet) and themeGet:find(".ember-win", 1, true) ~= nil, true)
check("theme traversal refused", okTrue(lib.panel_command("theme.get", '{"name":"../panel"}', "stable")), false)
if failures > 0 then
	io.stderr:write(("%d test(s) failed\n"):format(failures))
	os.exit(1)
end
print("all panel command tests passed")
