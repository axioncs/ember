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
check("verified build absent by default", release and release.verified_build, nil)
local pinned = lib.parse_release_manifest('{"tag":"v0.10.0-beta","version":"0.10.0-beta","steam_client_verified_build":1797911173}')
check("verified build numeric", pinned and pinned.verified_build, "1797911173")
local quoted = lib.parse_release_manifest('{"tag":"x","version":"x","steam_client_verified_build":"123"}')
check("verified build quoted", quoted and quoted.verified_build, "123")

-- flavorOfCmdline: the two sandbox shapes, and Steam's own wrappers that must
-- never match them.
check("flavor flatpak", lib.flavor_of_cmdline("/usr/bin/flatpak run com.valvesoftware.Steam"), "flatpak")
check("flavor app-extra", lib.flavor_of_cmdline("bwrap --args /app/extra/steam -pipeway"), "flatpak")
check("flavor snap", lib.flavor_of_cmdline("/snap/steam/123/usr/bin/steam"), "snap")
check("flavor plain client", lib.flavor_of_cmdline("/home/u/.local/share/Steam/steamrt64/steam"), nil)
check("flavor pressure-vessel wrapper", lib.flavor_of_cmdline("srt-bwrap --ld-audit=/nix/store/x/ember-core.so"), nil)
check("flavor webhelper", lib.flavor_of_cmdline("/home/u/.local/share/Steam/steamrt64/steamwebhelper"), nil)

-- buildFromLogText: the last updater line wins; absent stays nil.
check("build last wins", lib.build_from_log_text(
	"steam_client_steamrt64 version 111, installed version 111\nsteam_client_steamrt64 version 222, installed version 222"), "222")
check("build single", lib.build_from_log_text("Downloaded new manifest: /steam_client_steamrt64 version 999"), "999")
check("build absent", lib.build_from_log_text("no updater lines here"), nil)
check("build nil input", lib.build_from_log_text(nil), nil)

-- classFromOd: e_ident magic then the class byte (offset 4). A header without
-- the magic is unknown, not 32 or 64.
check("class 64-bit", lib.class_from_od(" 7f 45 4c 46 02 00 01 00"), 64)
check("class 32-bit", lib.class_from_od(" 7f 45 4c 46 01 01 01 03"), 32)
check("class garbage", lib.class_from_od(""), nil)
check("class nil input", lib.class_from_od(nil), nil)
check("class no magic", lib.class_from_od(" 02 00 01 00 00 00 00 00"), nil)
check("class short", lib.class_from_od(" 7f 45 4c 46 02"), nil)

-- patternsVerdict: an append-only log orders, presence-testing convicts.
check("verdict empty", lib.patterns_verdict(""), "unknown")
check("verdict nil", lib.patterns_verdict(nil), "unknown")
check("verdict clean log", lib.patterns_verdict("[Info] Config: x\n[Info] Cloud: listening"), "ok")
check("verdict abort alone", lib.patterns_verdict("[Warn] Failed to find all patterns! Aborting..."), "failed")
check("verdict aborted then clean start", lib.patterns_verdict(
	"[Warn] Failed to find all patterns! Aborting...\n[Info] load: claimed hooking pass\n[Info] Config: x"), "superseded")
check("verdict later failure wins", lib.patterns_verdict(
	"[Info] load: claimed hooking pass\n[Warn] Pattern not found: Foo\n[Warn] Failed to find all patterns! Aborting..."), "failed")
check("verdict start marker required", lib.patterns_verdict(
	"[Warn] Failed to find all patterns! Aborting...\n[Info] Config: x"), "failed")

-- saveGamesFromPreview: the "<Name> [<size>] [+/-]:" headers of ludusavi's
-- preview output, and nothing else — not the file lines, not the footer.
local previewText = table.concat({
	"ARC Raiders [13.23 MiB] [+]:",
	"  - [+] /home/u/.local/share/Steam/steamapps/compatdata/1808500/pfx/drive_c/users/steamuser/AppData/Local/PioneerGame/Saved/SaveGames/a.sav",
	"",
	"Celeste [22.91 KiB] [+]:",
	"  - [+] /home/u/.local/share/Steam/steamapps/common/Celeste/Saves/0.celeste",
	"",
	"Overall:",
	"  Games: 2 [+2]",
	"  Size: 13.25 MiB",
	"  Location: /home/u/ludusavi-backup",
}, "\n")
local pg = lib.save_games_from_preview(previewText)
check("preview game count", #pg, 2)
check("preview first name", pg[1].name, "ARC Raiders")
check("preview first size", pg[1].size, "13.23 MiB")
check("preview second name", pg[2].name, "Celeste")
check("preview second size", pg[2].size, "22.91 KiB")
check("preview empty text", #lib.save_games_from_preview(""), 0)
check("preview nil input", #lib.save_games_from_preview(nil), 0)

-- backupGameCount: the "Games: <n>" summary line, nil when absent.
check("game count one", lib.backup_game_count("Overall:\n  Games: 1 [+1]\n  Size: 22.91 KiB"), 1)
check("game count zero", lib.backup_game_count("  Games: 0 [+0]"), 0)
check("game count absent", lib.backup_game_count("no summary here"), nil)
check("game count nil input", lib.backup_game_count(nil), nil)

-- cloud_dry_run: the rclone sync --dry-run log. "Skipped copy" lines are
-- uploads, "Skipped delete" lines are removals; directory removals and the
-- stats block are not operations of either kind.
local dryLog = [[2026-12-25 02:54:01 NOTICE: save1: Skipped copy as --dry-run is set (size 1)
2026-12-25 02:54:01 NOTICE: 710463858/504230/blobs/sha-x: Skipped delete as --dry-run is set (size 3)
2026-12-25 02:54:01 NOTICE: 710463858/504230: Skipped remove directory as --dry-run is set
2026-12-25 02:54:01 NOTICE: Transferred:   1 B / 1 B, 100%]]
local dryUp, dryDel = lib.cloud_dry_run(dryLog)
check("dry run upload count", #dryUp, 1)
check("dry run upload path", dryUp[1], "save1")
check("dry run delete count", #dryDel, 1)
check("dry run delete path", dryDel[1], "710463858/504230/blobs/sha-x")
local dryNoneUp, dryNoneDel = lib.cloud_dry_run("")
check("dry run empty uploads", #dryNoneUp, 0)
check("dry run empty deletes", #dryNoneDel, 0)
local dryNilUp, dryNilDel = lib.cloud_dry_run(nil)
check("dry run nil uploads", #dryNilUp, 0)
check("dry run nil deletes", #dryNilDel, 0)

-- parse_operation_log: TAB-separated records; malformed lines are skipped.
local oplog = "1700000000\tbackup\tCeleste\tok\t\n"
	.. "1700000001\trestore\tSome Game\tfailed\tpre-restore snapshot failed\n"
	.. "broken line\n"
local rows = lib.parse_operation_log(oplog)
check("oplog row count", #rows, 2)
check("oplog first op", rows[1].op, "backup")
check("oplog first title", rows[1].title, "Celeste")
check("oplog first outcome", rows[1].outcome, "ok")
check("oplog empty detail is nil", rows[1].detail, nil)
check("oplog second op", rows[2].op, "restore")
check("oplog second detail", rows[2].detail, "pre-restore snapshot failed")
check("oplog skips malformed", #lib.parse_operation_log("no tabs here"), 0)
check("oplog empty input", #lib.parse_operation_log(""), 0)
check("oplog nil input", #lib.parse_operation_log(nil), 0)

if failures > 0 then
	io.stderr:write(("%d test(s) failed\n"):format(failures))
	os.exit(1)
end
print("all ui parser tests passed")
