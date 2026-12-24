#!/bin/sh
# Fixture test for the cloud sync lock: a live lock refuses a second sync, a
# stale lock (its writer gone) is taken over, and sequential syncs release it
# so the next one runs. Stub rclone — deterministic, no remote.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-sync-lock-$$
localstore="$work/config/ember/cloud/710463858/504230"
lock="$work/config/ember/.sync-lock"

trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$localstore"

cat > "$work/bin/rclone" <<'STUB'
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
      */cn) printf '7\n' ;;
      */manifest) printf 'sha-a\t10\t1000000000\tsaveA\n' ;;
      *) exit 1 ;;
    esac
    ;;
  sync)
    # The confirmation flow plans with a dry-run first; only the real sync
    # belongs in the log.
    if [ "${2:-}" != "--dry-run" ]; then
      printf 'synced\n' >> "$EMBER_STUB_LOG"
    fi
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$work/bin/rclone"

printf '7' > "$localstore/cn"
printf 'sha-a\t10\t1000000000\tsaveA\n' > "$localstore/manifest"

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"
export EMBER_CLOUD=1
export EMBER_CLOUD_REMOTE=test
export EMBER_CLOUD_FOLDER=ember-cloud
export EMBER_STUB_LOG="$work/syncs.log"
export PATH="$work/bin:$PATH"

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

# 1. A live lock refuses the sync.
sleep 30 &
holder=$!
printf '%s\n' "$holder" > "$lock"
out=$(lua "$cli" cloud push 2>&1) || push_code=$?
push_code=${push_code:-0}
check "live lock refuses the push" "test $push_code -ne 0"
check "refusal names the holder" "printf '%s' \"\$out\" | grep -q 'another sync is running'"
check "nothing synced under the lock" "test ! -f '$work/syncs.log'"
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true

# 2. A stale lock — the writer it names is the dead holder from step 1 — is
# taken over, and released once the sync finishes.
printf '%s\n' "$holder" > "$lock"
out2=$(lua "$cli" cloud push 2>&1) || stale_code=$?
stale_code=${stale_code:-0}
check "stale lock does not refuse" "test $stale_code -eq 0"
check "sync ran despite the stale lock" "test -f '$work/syncs.log'"
check "lock released after the sync" "test ! -f '$lock'"

# 3. Sequential syncs both run: the lock is released between them.
rm -f "$work/syncs.log"
lua "$cli" cloud push >/dev/null 2>&1 || true
lua "$cli" cloud push >/dev/null 2>&1 || true
count=$(grep -c synced "$work/syncs.log" 2>/dev/null || printf '0')
check "sequential syncs both ran" "test '$count' -eq 2"

# 4. The lock protects pull too.
sleep 30 &
holder2=$!
printf '%s\n' "$holder2" > "$lock"
out4=$(lua "$cli" cloud pull 2>&1) || pull_code=$?
pull_code=${pull_code:-0}
check "live lock refuses the pull" "test $pull_code -ne 0"
check "pull refusal names the holder" "printf '%s' \"\$out4\" | grep -q 'another sync is running'"
kill "$holder2" 2>/dev/null || true
wait "$holder2" 2>/dev/null || true

if [ "$failures" -gt 0 ]; then
  printf '%d test(s) failed\n' "$failures"
  exit 1
fi
printf 'all sync lock tests passed\n'