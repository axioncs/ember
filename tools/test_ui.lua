-- Fixture tests for the CLI's UI parsers. Runs on the host, no Steam needed:
--
--   EMBER_CLI_LIBRARY_ONLY=1 lua tools/test_ui.lua
--
-- The CLI returns its parsers instead of running a command when that variable is
-- set, so this loads the real file rather than a copy of the logic.

local cli = arg[1] or "packages/cli/ember.lua"
local chunk = assert(loadfile(cli))
local lib = chunk()
assert(type(lib) == "table", "EMBER_CLI_LIBRARY_ONLY must be set for the CLI to expose its parsers")

local failures = 0
local function check(name, got, want)
	if got ~= want then
		failures = failures + 1
		io.stderr:write(("FAIL %s\n  got:  %s\n  want: %s\n"):format(name, tostring(got), tostring(want)))
	else
		print(("ok   %s"):format(name))
	end
end

-- parse_debug_port: both flag spellings, and the shapes that must not resolve.
check("port = form", lib.parse_debug_port("./steamwebhelper --remote-debugging-port=9222 --x"), 9222)
check("port space form", lib.parse_debug_port("./steamwebhelper --remote-debugging-port 9333"), 9333)
check("port absent", lib.parse_debug_port("./steamwebhelper -lang=en_US"), nil)
check("port out of range", lib.parse_debug_port("--remote-debugging-port=80"), nil)
check("port not a number", lib.parse_debug_port("--remote-debugging-port=abc"), nil)
check("port nil input", lib.parse_debug_port(nil), nil)

-- parse_targets: a real /json/list shape, plus noise that must be ignored.
local body = [==[ {
   "description": "",
   "devtoolsFrontendUrl": "/devtools/inspector.html?ws=127.0.0.1:8080/devtools/page/1",
   "id": "1",
   "title": "SharedJSContext",
   "type": "page",
   "url": "https://steamloopback.host/index.html",
   "webSocketDebuggerUrl": "ws://127.0.0.1:8080/devtools/page/1"
}, {
   "id": "2",
   "title": "Steam Store",
   "type": "page",
   "url": "https://store.steampowered.com/app/1091500/",
   "webSocketDebuggerUrl": "ws://127.0.0.1:8080/devtools/page/2"
} ]
]==]

local targets = lib.parse_targets(body)
check("target count", #targets, 2)
check("target 1 title", targets[1].title, "SharedJSContext")
check("target 1 kind", targets[1].kind, "page")
check("target 1 ws", targets[1].ws, "ws://127.0.0.1:8080/devtools/page/1")
check("target 2 url", targets[2].url, "https://store.steampowered.com/app/1091500/")

check("empty body", #lib.parse_targets(""), 0)
check("error body", #lib.parse_targets('{"error":"not found"}'), 0)
check("nil body", #lib.parse_targets(nil), 0)

-- ui watch argument parsing: both flag positions, and the interval in either.
local function watchArgs(a, b)
	local seconds, quiet = lib.parse_ui_args(a, b)
	return tostring(seconds) .. "	" .. tostring(quiet)
end
check("watch interval then quiet", watchArgs("5", "--quiet"), "5\ttrue")
check("watch quiet then interval", watchArgs("--quiet", "5"), "5\ttrue")
check("watch quiet only", watchArgs("--quiet", nil), "nil\ttrue")
check("watch interval only", watchArgs("5", nil), "5\tfalse")
check("watch no args", watchArgs(nil, nil), "nil\tfalse")
check("watch bad interval", watchArgs("abc", nil), "nil\tfalse")
check("watch expires after idle grace", lib.watch_expired(false, 121, 0, false), true)
check("watch alive inside idle grace", lib.watch_expired(false, 120, 0, false), false)
check("watch under service never idle-expires", lib.watch_expired(false, 99999, 0, true), false)
check("watch expires after gone grace", lib.watch_expired(true, 0, 601, false), true)
check("watch alive inside gone grace", lib.watch_expired(true, 0, 600, false), false)
check("watch under service survives long quit", lib.watch_expired(true, 0, 99999, true), false)

-- doctor --json: escaping, counts and a stable schema for the control panel.
local doc, docFails = lib.doctor_json({
	{ label = "steam root", value = "/home/x", state = "ok" },
	{ label = 'quote " and \\ slash', value = "line1\nline2\tend", state = "warn" },
	{ label = "core", value = "not loaded", state = "fail" },
})
check("doctor fail count", docFails, 1)
local wantDoc = [==[{"schema":1,"fails":1,"warns":1,"checks":[{"label":"steam root","value":"/home/x","state":"ok"},{"label":"quote \" and \\ slash","value":"line1\nline2\tend","state":"warn"},{"label":"core","value":"not loaded","state":"fail"}]}]==]
check("doctor json escaping", doc, wantDoc)
check("doctor empty", lib.doctor_json({}), '{"schema":1,"fails":0,"warns":0,"checks":[]}')

-- A sync must not publish an older change number on either side.
local function cnList(t) return table.concat(t, "|") end
local oldLocal = { ["10/20"] = 5, ["10/21"] = 7, ["11/20"] = 3 }
local newRemote = { ["10/20"] = 8, ["10/21"] = 7, ["99/20"] = 99 }
check("push refuses a newer remote", cnList(lib.cn_regressions(oldLocal, newRemote, "push")),
	"10/20 local=5 remote=8")
check("pull allows a newer remote", cnList(lib.cn_regressions(oldLocal, newRemote, "pull")), "")
check("pull refuses a newer local", cnList(lib.cn_regressions(newRemote, oldLocal, "pull")),
	"10/20 local=8 remote=5")
check("push allows a newer local", cnList(lib.cn_regressions(newRemote, oldLocal, "push")), "")
check("missing cn on one side is not a comparison", cnList(lib.cn_regressions({ ["1/2"] = 9 }, {}, "push")), "")

-- Cloud manifest parsing and same-CN divergence.
local shaA, shaB = string.rep("a", 64), string.rep("b", 64)
local manifest = lib.cloud_parse_manifest(shaA .. "\t10\t100\tsave1\n"
	.. shaB .. "\t5\t101\tsave2\n" .. "not-a-manifest-line\n")
check("manifest parsed", manifest.save1 and manifest.save1.sha, shaA)
check("manifest second entry", manifest.save2 and manifest.save2.size, "5")
local other = { save1 = { sha = shaB }, save2 = { sha = shaB } }
check("same-CN divergence", table.concat(lib.cloud_divergences(manifest, other, 7, 7), ","), "save1")
check("different CN is the CN guard's case", table.concat(lib.cloud_divergences(manifest, other, 7, 8), ","), "")

local release = lib.parse_release_manifest('{"schema":1,"tag":"v0.8.5","version":"0.8.5","sha256":"ab12cd"}')
check("release tag parsed", release and release.tag, "v0.8.5")
check("release version parsed", release and release.version, "0.8.5")
check("release hash parsed", release and release.sha256, "ab12cd")
check("garbage manifest rejected", lib.parse_release_manifest("not json"), nil)
check("stable channel defaults", release and release.channel, "stable")
local beta = lib.parse_release_manifest('{"tag":"v0.9.0-beta.1","version":"0.9.0-beta.1","channel":"beta","sha256":"ab12"}')
check("beta channel parsed", beta and beta.channel, "beta")

if failures > 0 then
	io.stderr:write(("%d test(s) failed\n"):format(failures))
	os.exit(1)
end
print("all ui parser tests passed")
