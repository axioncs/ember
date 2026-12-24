#!/bin/sh
# Fixture test for the save restore safety path. No real ludusavi: the stub
# records every invocation and its behaviour is driven by env vars, so the
# pre-restore snapshot gate runs end to end without touching real saves.
#
#   sh tools/test_save_restore.sh
#
# The CLI restore and the panel host command share one implementation, so
# this covers both surfaces' snapshot decision.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-save-restore-$$
stub="$work/bin/ludusavi"
store="$work/config/ember/cloud"
oplog="$store/operations.log"

trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$store/ludusavi/Some Game"
printf 'current save' > "$store/ludusavi/Some Game/save1.dat"

cat > "$stub" <<'STUB'
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$EMBER_STUB_LOG"
case "$1" in
  backup)
    if [ "${EMBER_STUB_BACKUP_RC:-0}" != 0 ]; then
      printf 'stub: backup failed\n' >&2
      exit "${EMBER_STUB_BACKUP_RC}"
    fi
    printf 'Games: %s\n' "${EMBER_STUB_GAMES:-1}"
    ;;
  restore)
    : > "$EMBER_STUB_DIR/restored"
    printf 'Games: 0\n'
    ;;
  *)
    exit 1
    ;;
esac
STUB
chmod +x "$stub"

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"
export PATH="$work/bin:$PATH"
export EMBER_STUB_LOG="$work/calls.log"
export EMBER_STUB_DIR="$work"

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

# 1. A snapshot that fails while saves exist must abort the restore.
rm -f "$work/restored" "$work/calls.log"
out1=$(EMBER_STUB_BACKUP_RC=1 lua "$cli" cloud restore "Some Game" 2>&1) || code1=$?
code1=${code1:-0}
check "failed snapshot exits non-zero" "test $code1 -ne 0"
check "failure names the snapshot stage" "printf '%s' \"\$out1\" | grep -q 'snapshot failed'"
check "nothing was restored" "test ! -f '$work/restored'"
check "restore was never invoked" "! grep -q '^restore' '$work/calls.log'"
check "refused restore is recorded" "grep -q 'restore.*Some Game.*failed' '$oplog'"

# 2. A clean snapshot proceeds, and the snapshot went to the sibling tree.
rm -f "$work/restored" "$work/calls.log"
out2=$(lua "$cli" cloud restore "Some Game" 2>&1) || code2=$?
code2=${code2:-0}
check "clean snapshot exits zero" "test $code2 -eq 0"
check "restore ran" "test -f '$work/restored'"
check "snapshot ran first" "head -1 '$work/calls.log' | grep -q '^backup'"
check "snapshot went to the sibling tree" "grep -q 'ludusavi-pre-restore' '$work/calls.log'"
check "snapshot directory created" "test -d '$store/ludusavi-pre-restore'"
check "restore reports the snapshot" "printf '%s' \"\$out2\" | grep -q 'pre-restore snapshot:'"
check "backup targeted the title" "head -1 '$work/calls.log' | grep -q 'Some Game'"
check "restore recorded with its snapshot" "grep -q 'restore.*ok.*snapshot:' '$oplog'"

# 3. A snapshot with zero detected saves has nothing to protect: proceed.
rm -f "$work/restored" "$work/calls.log"
out3=$(EMBER_STUB_GAMES=0 lua "$cli" cloud restore "Some Game" 2>&1) || code3=$?
code3=${code3:-0}
check "zero-save snapshot exits zero" "test $code3 -eq 0"
check "restore ran after zero-save snapshot" "test -f '$work/restored'"
check "zero-save case says nothing was snapshotted" "printf '%s' \"\$out3\" | grep -q 'no current saves were snapshotted'"
check "zero-save restore recorded" "grep -q 'no saves snapshotted' '$oplog'"

# 4. An interactive restore names no title: no snapshot is possible, and the
# command says so instead of implying coverage. The restore itself proceeds.
rm -f "$work/restored" "$work/calls.log"
out5=$(lua "$cli" cloud restore 2>&1) || code5=$?
code5=${code5:-0}
check "interactive restore exits zero" "test $code5 -eq 0"
check "interactive restore proceeds" "test -f '$work/restored'"
check "interactive restore says no snapshot" "printf '%s' \"\$out5\" | grep -q 'takes no pre-restore snapshot'"
check "interactive restore takes no snapshot" "! grep -q '^backup' '$work/calls.log'"

# 5. The panel host command applies the same gate.
rm -f "$work/restored" "$work/calls.log"
out4=$(EMBER_STUB_BACKUP_RC=1 EMBER_CLI_LIBRARY_ONLY=1 EMBER_CLI="$cli" lua -e '
  local lib = assert(loadfile(os.getenv("EMBER_CLI") or "packages/cli/ember.lua"))()
  local res = lib.panel_command("saves.restore", "{\"title\":\"Some Game\"}", "stable")
  io.write(res)
' 2>&1) || true
check "panel restore shares the gate" "printf '%s' \"\$out4\" | grep -q '\"ok\":false'"
check "panel restore names the snapshot stage" "printf '%s' \"\$out4\" | grep -q '\"stage\":\"snapshot\"'"
check "panel restore with a failed snapshot restores nothing" "test ! -f '$work/restored'"

# 6. Backups by title are recorded too, and `cloud history` reports them.
lua "$cli" cloud backup "Some Game" >/dev/null 2>&1 || backup_code=$?
backup_code=${backup_code:-0}
check "titled backup exits zero" "test $backup_code -eq 0"
check "backup recorded" "grep -q 'backup.*Some Game.*ok' '$oplog'"
hist=$(lua "$cli" cloud history 5 2>&1) || hist_code=$?
check "history exits zero" "test ${hist_code:-0} -eq 0"
check "history lists the operations" "printf '%s' \"\$hist\" | grep -q 'Some Game'"
check "history shows outcomes" "printf '%s' \"\$hist\" | grep -q 'ok'"

if [ "$failures" -gt 0 ]; then
  printf '%d test(s) failed\n' "$failures"
  exit 1
fi
printf 'all save restore tests passed\n'