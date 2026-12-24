#!/bin/sh
# Fixture test for destructive-sync protection: the confirmation gate, the
# stale-plan refusal, and the guarantees around them. Real rclone against a
# local-backend scratch remote — never a configured cloud remote. Every CLI
# invocation redirects stdin from /dev/null unless a scenario explicitly wants
# a pseudo-terminal (via script(1)), so "non-interactive" is deterministic.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-cloud-confirm-$$
remote="$work/remote/ember-cloud"
remoteapp="$remote/710463858/504230"
localstore="$work/config/ember/cloud/710463858/504230"
lock="$work/config/ember/.sync-lock"

trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$remoteapp/blobs" "$localstore/blobs" "$work/config/ember"

printf '[test]\ntype = local\n' > "$work/rclone.conf"

# Local: sha-a is new, sha-b modified. Remote: sha-b old, sha-c extra (so a
# push would delete it). Manifests share no paths, so no divergence.
printf 'saveA-bytes' > "$localstore/blobs/sha-a"
printf 'saveB-local' > "$localstore/blobs/sha-b"
printf '7' > "$localstore/cn"
printf 'sha-a\t10\t1000000000\tsaveA\nsha-b\t11\t1000000001\tsaveB\n' > "$localstore/manifest"
printf 'saveB-old' > "$remoteapp/blobs/sha-b"
printf 'saveC-bytes' > "$remoteapp/blobs/sha-c"
printf '7' > "$remoteapp/cn"
printf 'sha-c\t9\t999999999\tsaveC\n' > "$remoteapp/manifest"

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"
export RCLONE_CONFIG="$work/rclone.conf"
export EMBER_CLOUD=1
export EMBER_CLOUD_REMOTE="test:$work/remote"
export EMBER_CLOUD_FOLDER=ember-cloud
export EMBER_CLI="$cli"

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

# --- 1. A destructive push refuses without explicit opt-in -------------------
out=$(lua "$cli" cloud push </dev/null 2>&1) && code=0 || code=$?
check "destructive push refuses non-interactively" "test $code -ne 0"
check "refusal points at --yes" "printf '%s' \"\$out\" | grep -q 'pass --yes'"
check "nothing synced on refusal" "test -f '$remoteapp/blobs/sha-c'"

# --- 2. --yes accepts and the sync runs; the lock is released ----------------
out=$(lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "--yes push exits zero" "test $code -eq 0"
check "new save uploaded" "test -f '$remoteapp/blobs/sha-a'"
check "modified save overwritten" "grep -q 'saveB-local' '$remoteapp/blobs/sha-b'"
check "remote-only file deleted" "test ! -f '$remoteapp/blobs/sha-c'"
check "lock released after success" "test ! -f '$lock'"

# --- 3. Pull destructiveness gated the same way ------------------------------
printf 'local-only' > "$localstore/blobs/sha-d"
out=$(lua "$cli" cloud pull </dev/null 2>&1) && code=0 || code=$?
check "destructive pull refuses non-interactively" "test $code -ne 0"
check "local file survives the refusal" "test -f '$localstore/blobs/sha-d'"
out=$(lua "$cli" cloud pull --yes </dev/null 2>&1) && code=0 || code=$?
check "--yes pull exits zero" "test $code -eq 0"
check "local-only file deleted by the pull" "test ! -f '$localstore/blobs/sha-d'"

# --- 4. A non-destructive sync needs no confirmation -------------------------
printf 'upload-only' > "$localstore/blobs/sha-e"
out=$(lua "$cli" cloud push </dev/null 2>&1) && code=0 || code=$?
check "non-destructive push runs unattended" "test $code -eq 0"
check "upload landed on the remote" "test -f '$remoteapp/blobs/sha-e'"
check "no refusal text on the clean sync" "! printf '%s' \"\$out\" | grep -q 'refusing'"

# --- 5. Stale plans are refused; the panel flow re-previews ------------------
cat > "$work/probe.lua" <<'LUA'
local lib = assert(loadfile(os.getenv("EMBER_CLI")))()
local mutate = arg[1] or ""
local prev = lib.panel_command("cloud.pushPreview", "", "stable")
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
if mutate ~= "" then
	os.execute("mkdir -p '" .. mutate:match("^(.*)/[^/]*$") .. "' && printf 'late-arrival' > '" .. mutate .. "'")
end
io.write(lib.panel_command("cloud.pushExecute", '{"approve":"' .. unesc(raw) .. '"}', "stable"))
LUA

out=$(EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" "$remoteapp/blobs/sha-f" </dev/null 2>&1) || code=$?
check "execute with a stale approval fails" "printf '%s' \"\$out\" | grep -q '\"ok\":false'"
check "failure is reported as plan-changed" "printf '%s' \"\$out\" | grep -q '\"planChanged\":true'"
check "stale execute synced nothing" "test -f '$remoteapp/blobs/sha-f'"
check "lock released after a refused execute" "test ! -f '$lock'"
out=$(EMBER_CLI_LIBRARY_ONLY=1 lua "$work/probe.lua" "" </dev/null 2>&1) || code=$?
check "execute with the fresh approval succeeds" "printf '%s' \"\$out\" | grep -q '\"ok\":true'"
check "the late arrival is now part of the plan and ran" "test ! -f '$remoteapp/blobs/sha-f'"

# --- 6. A live lock refuses even --yes; a stale lock is taken over ------------
sleep 30 &
holder=$!
printf '%s\n' "$holder" > "$lock"
printf 'lock-probe' > "$localstore/blobs/sha-g"
out=$(lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "live lock refuses even with --yes" "test $code -ne 0"
check "refusal names the running sync" "printf '%s' \"\$out\" | grep -q 'another sync is running'"
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
out=$(lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "stale lock taken over after the writer died" "test $code -eq 0"
check "the held-back upload synced" "test -f '$remoteapp/blobs/sha-g'"
check "lock released again" "test ! -f '$lock'"

# --- 7. The existing guards still fire ahead of any confirmation -------------
mkdir -p "$remote/999999999"
printf 'x' > "$remote/999999999/cn"
out=$(lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "foreign account refused even with --yes" "test $code -ne 0"
check "refusal names the foreign account" "printf '%s' \"\$out\" | grep -q '999999999'"
rm -rf "$remote/999999999"

printf '8' > "$remoteapp/cn"
out=$(lua "$cli" cloud push --yes </dev/null 2>&1) && code=0 || code=$?
check "change-number regression refused even with --yes" "test $code -ne 0"
check "refusal names the regression" "printf '%s' \"\$out\" | grep -q 'go backwards'"
printf '7' > "$remoteapp/cn"

# --- 8. Labels exist in both languages; the Stage 6 wording is corrected -----
for str in "Sync review" "Confirm and sync" "Continue" "DANGER" \
           "Revisão da sincronização" "Confirmar e sincronizar" "Continuar" "PERIGO" \
           "The sync plan changed since the review" "O plano de sincronização mudou desde a revisão"; do
  check "panel carries: $str" "grep -qF -- \"\$str\" '$repo/packages/cdp/panel.js'"
done
check "old verified wording is gone from the CLI" "! grep -q '\"verified:' '$repo/packages/cli/ember.lua'"
check "corrected wording present in the CLI" "grep -q 'backup source checked' '$repo/packages/cli/ember.lua'"

# --- 9. The interactive prompt itself, under a pseudo-terminal ----------------
if command -v script >/dev/null 2>&1; then
  printf 'prompt-arrivals' > "$remoteapp/blobs/sha-h"
  out=$(printf 'no\n' | timeout 60 script -qec "lua '$cli' cloud push" /dev/null 2>&1) && code=0 || code=$?
  check "answering no cancels the destructive push" "test $code -ne 0"
  check "cancelled push synced nothing" "test -f '$remoteapp/blobs/sha-h'"
  out=$(printf 'yes\n' | timeout 60 script -qec "lua '$cli' cloud push" /dev/null 2>&1) && code=0 || code=$?
  check "answering yes confirms the destructive push" "test $code -eq 0"
  check "confirmed push deleted the remote file" "test ! -f '$remoteapp/blobs/sha-h'"
else
  printf 'note: script(1) unavailable; interactive prompt scenarios skipped\n'
fi

if [ "$failures" -gt 0 ]; then
  printf '%d test(s) failed\n' "$failures"
  exit 1
fi
printf 'all sync confirmation tests passed\n'