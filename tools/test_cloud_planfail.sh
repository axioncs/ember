#!/bin/sh
# Fixture test for fail-closed sync planning (Stage 7.1) and guard
# revalidation under the lock. Two regimes in one script:
#   Part A — a stub rclone drives planning failures deterministically.
#   Part B — real rclone on a local-backend scratch remote races a guard
#            mutation between the approved preview and the execution.
# Never touches a configured cloud remote.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-planfail-$$
stub="$work/stub-bin"
orig_path="$PATH"

trap 'rm -rf "$work"' EXIT
mkdir -p "$stub"

# parseCloudManifest keeps only 64-char hex shas; short fakes parse to an
# empty manifest and silently disable the manifest-based guards.
SHA_A=$(printf 'a%.0s' $(seq 1 64))
SHA_B=$(printf 'b%.0s' $(seq 1 64))
SHA_C=$(printf 'c%.0s' $(seq 1 64))
SHA_D=$(printf 'd%.0s' $(seq 1 64))

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"
export EMBER_CLOUD=1
export EMBER_CLOUD_REMOTE=test
export EMBER_CLOUD_FOLDER=ember-cloud
export EMBER_CLI="$cli"

# --- Shared fake store -------------------------------------------------------
localstore="$work/config/ember/cloud/710463858/504230"
mkdir -p "$localstore/blobs"
printf 'saveA-bytes' > "$localstore/blobs/sha-a"
printf '7' > "$localstore/cn"
printf '%s\t10\t1000000000\tsaveA\n%s\t11\t1000000001\tsaveB\n' "$SHA_A" "$SHA_B" > "$localstore/manifest"

# --- The stub rclone ----------------------------------------------------------
# lsf/cat serve healthy guard data; sync --dry-run obeys EMBER_STUB_PLAN_MODE;
# a real sync only ever marks a file the fixture can inspect.
cat > "$stub/rclone" <<'STUB'
#!/bin/sh
set -eu
case "$1" in
  lsf)
    if [ "${2:-}" = "--dirs-only" ]; then
      printf '%s\n' '710463858/'
    else
      printf '%s\n' '710463858/504230/cn' '710463858/504230/manifest'
    fi
    ;;
  cat)
    case "$2" in
      */cn) printf '%s\n' '7' ;;
      */manifest) printf 'sha-c\t9\t999999999\tsaveC\n' ;;
      *) exit 1 ;;
    esac
    ;;
  sync)
    if [ "${2:-}" = "--dry-run" ]; then
      if [ "${EMBER_STUB_PLAN_FIRST_OK:-}" = "1" ]; then
        n=$(cat "$EMBER_STUB_COUNTER" 2>/dev/null || printf '0')
        printf '%s' "$((n + 1))" > "$EMBER_STUB_COUNTER"
        if [ "$n" != "0" ]; then
          printf 'CRITICAL: stubbed late planning failure\n' >&2
          exit 1
        fi
      fi
      case "${EMBER_STUB_PLAN_MODE:-ok}" in
        fail)
          printf 'CRITICAL: Failed to create file system: stubbed failure\n' >&2
          exit 1
          ;;
        errors)
          printf 'ERROR : something went wrong reading the remote\n'
          exit 0
          ;;
        destructive)
          printf 'NOTICE: 710463858/504230/blobs/sha-z: Skipped delete as --dry-run is set (size 1)\n'
          printf 'NOTICE:           1 B / 1 B, 100%%, 1 B/s, ETA -\n'
          ;;
        *)
          printf 'NOTICE:           0 B / 0 B, -, 0 B/s, ETA -\n'
          ;;
      esac
    else
      printf 'synced\n' >> "$EMBER_STUB_MARKERS"
    fi
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$stub/rclone"

export PATH="$stub:$orig_path"
export EMBER_STUB_MARKERS="$work/markers"
export EMBER_STUB_COUNTER="$work/counter"

# probe.lua: preview, or preview -> mutate -> execute, reporting the result.
cat > "$work/probe.lua" <<'LUA'
local lib = assert(loadfile(os.getenv("EMBER_CLI")))()
local mode = arg[1]
if mode == "preview" then
	print(lib.panel_command(arg[2], "", "stable"))
elseif mode == "race" then
	local direction = arg[2] == "pull" and "pull" or "push"
	local previewFn = direction == "push" and "cloud.pushPreview" or "cloud.pullPreview"
	local executeFn = direction == "push" and "cloud.pushExecute" or "cloud.pullExecute"
	local prev = lib.panel_command(previewFn, "", "stable")
	io.stderr:write("preview-ok:" .. tostring(prev:find('"ok":true') ~= nil) .. "\n")
	local raw = prev:match('"planId":"([^"]*)"') or ""
	local function unesc(s)
		return (s:gsub("\\(.)", function(c)
			if c == "n" then return "\n"
			elseif c == "t" then return "\t"
			elseif c == "r" then return "\r"
			elseif c == '"' then return '"'
			elseif c == "\\" then return "\\"
			else return c end
		end))
	end
	if arg[3] and arg[3] ~= "" then os.execute(arg[3]) end
	print(lib.panel_command(executeFn, '{"approve":"' .. unesc(raw) .. '"}', "stable"))
else
	io.stderr:write("probe: unknown mode\n")
	os.exit(2)
end
LUA

# ============================ Part A: planning failures =======================
lock="$work/config/ember/.sync-lock"

# F1. A failing planning dry-run fails the push preview; no sync runs.
rm -f "$work/markers" "$lock"
out=$(EMBER_STUB_PLAN_MODE=fail lua "$cli" cloud push --dry-run </dev/null 2>&1) && code=0 || code=$?
check "push --dry-run refuses a failed plan" "test $code -ne 0"
check "failure names planning" "printf '%s' \"\$out\" | grep -q 'sync planning failed'"
check "no sync ran after failed planning" "test ! -f '$work/markers'"

# F2. Same for pull.
rm -f "$work/markers"
out=$(EMBER_STUB_PLAN_MODE=fail lua "$cli" cloud pull --dry-run </dev/null 2>&1) && code=0 || code=$?
check "pull --dry-run refuses a failed plan" "test $code -ne 0"
check "pull failure names planning" "printf '%s' \"\$out\" | grep -q 'sync planning failed'"
check "no pull sync ran" "test ! -f '$work/markers'"

# F3. --yes never bypasses a planning failure.
rm -f "$work/markers" "$lock"
out=$(EMBER_STUB_PLAN_MODE=fail lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "--yes cannot bypass a planning failure" "test $code -ne 0"
check "no sync ran under --yes after failed planning" "test ! -f '$work/markers'"
check "lock released after the planning failure" "test ! -f '$lock'"

# F4. Output that resembles an empty plan but carries errors is not a plan.
rm -f "$work/markers"
out=$(EMBER_STUB_PLAN_MODE=errors lua "$cli" cloud push --dry-run </dev/null 2>&1) && code=0 || code=$?
check "error-bearing output is not an empty plan" "test $code -ne 0"
check "failure reports the errors" "printf '%s' \"\$out\" | grep -q 'reported errors'"
rm -f "$work/markers"
out=$(EMBER_STUB_PLAN_MODE=errors lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "an empty-looking plan never executes with --yes" "test $code -ne 0"
check "still no sync" "test ! -f '$work/markers'"

# F5/F6. Panel surfaces: preview reports the failure; execution refuses a
# failed revalidation even though the preview succeeded moments earlier.
rm -f "$work/markers" "$lock" "$work/counter"
out=$(EMBER_STUB_PLAN_MODE=fail EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" preview cloud.pushPreview </dev/null 2>&1) || true
check "panel preview reports the planning failure" "printf '%s' \"\$out\" | grep -q '\"ok\":false'"
check "preview failure carries the planning stage" "printf '%s' \"\$out\" | grep -q '\"stage\":\"planning\"'"
rm -f "$work/markers" "$lock" "$work/counter"
pcode=0
out=$(EMBER_STUB_PLAN_FIRST_OK=1 EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" race push "" </dev/null 2>&1) || pcode=$?
if [ "$pcode" -ne 0 ]; then printf 'probe failed: %s\n' "$out"; fi
check "execution refuses a failed revalidation" "printf '%s' \"\$out\" | grep -q '\"ok\":false'"
check "refusal explains the planning failure" "printf '%s' \"\$out\" | grep -q 'planning'"
check "no sync followed the failed revalidation" "test ! -f '$work/markers'"
check "lock released after the failed revalidation" "test ! -f '$lock'"

# ==================== Part B: guards revalidate under the lock ================
# Real rclone, local-backend scratch remote. Each scenario approves a preview,
# mutates the remote (or the local change number), then executes: the guards
# must refuse under the lock, release it, and sync nothing.
remote="$work/remote/ember-cloud"
remoteapp="$remote/710463858/504230"
mkdir -p "$remoteapp/blobs"
printf 'saveB-old' > "$remoteapp/blobs/sha-b"
printf '7' > "$remoteapp/cn"
printf '%s\t9\t999999999\tsaveC\n' "$SHA_C" > "$remoteapp/manifest"
printf '[test]\ntype = local\n' > "$work/rclone.conf"
export RCLONE_CONFIG="$work/rclone.conf"
export EMBER_CLOUD_REMOTE="test:$work/remote"
export PATH="$orig_path"

lock="$work/config/ember/.sync-lock"

# G1. A foreign account appearing between preview and execution is caught.
out=$(EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" race push \
	"mkdir -p '$remote/999999999' && printf x > '$remote/999999999/cn'" </dev/null 2>&1)
check "race preview itself succeeds" "printf '%s' \"\$out\" | grep -q 'preview-ok:true'"
check "under-lock guards catch the foreign account" "printf '%s' \"\$out\" | grep -q '999999999'"
check "guard refusal is not a plan-changed result" "! printf '%s' \"\$out\" | grep -q 'planChanged\":true'"
check "lock released after the guard refusal" "test ! -f '$lock'"
rm -rf "$remote/999999999"

# G2. A pull whose local change number moved past the remote is caught: the
# mutation lands between the approved preview and the execution.
out=$(EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" race pull \
	"printf '9' > '$localstore/cn'" </dev/null 2>&1)
check "race preview itself succeeds" "printf '%s' \"\$out\" | grep -q 'preview-ok:true'"
check "pull revalidates under the lock" "printf '%s' \"\$out\" | grep -q 'go backwards'"
check "pull guard refusal released the lock" "test ! -f '$lock'"
printf '7' > "$localstore/cn"

# G3. Divergence appearing between preview and execution is caught.
out=$(EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" race push \
	"printf '%s\\t10\\t1000000000\\tsaveA\\n' '$SHA_D' > '$remoteapp/manifest'" </dev/null 2>&1)
check "divergence race preview itself succeeds" "printf '%s' \"\$out\" | grep -q 'preview-ok:true'"
check "under-lock guards catch the divergence" "printf '%s' \"\$out\" | grep -qi 'diverge'"
check "lock released after the divergence refusal" "test ! -f '$lock'"
printf '%s\t9\t999999999\tsaveC\n' "$SHA_C" > "$remoteapp/manifest"

# --- Static consistency: planning and execution share the exclusions ---------
excl=$(grep -c "exclude /operations.log" "$repo/packages/cli/ember.lua")
check "planning and execution carry the operations.log exclusion ($excl)" "test $excl -eq 2"

if [ "$failures" -gt 0 ]; then
	printf '%d test(s) failed\n' "$failures"
	exit 1
fi
printf 'all plan-fail tests passed\n'