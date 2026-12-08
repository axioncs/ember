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

if failures > 0 then
	io.stderr:write(("%d test(s) failed\n"):format(failures))
	os.exit(1)
end
print("all panel command tests passed")
