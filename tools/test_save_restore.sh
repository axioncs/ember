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
    if [ "${2:-}" = "--preview" ]; then
      printf 'Some Game [1.0 KiB] [+]:\n'
      printf '  - [+] /fake/path/save1.dat\n'
      printf 'Other Game [2.0 KiB] [+]:\n'
      printf '  - [+] /fake/path/save2.dat\n'
      exit 0
    fi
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

# 7. Batch: --all backs up every detected title and records each; one failing
# title does not abort the rest, and the failures are recorded too.
rm -f "$work/calls.log" "$oplog"
out7=$(lua "$cli" cloud backup --all 2>&1) || all_code=$?
all_code=${all_code:-0}
check "batch backup exits zero when all pass" "test $all_code -eq 0"
check "batch reports both titles ok" "printf '%s' \"\$out7\" | grep -q '2 backed up, 0 failed'"
check "batch recorded the first title" "grep -q 'backup.*Some Game.*ok' '$oplog'"
check "batch recorded the second title" "grep -q 'backup.*Other Game.*ok' '$oplog'"
check "batch passed --force per title" "grep -q 'force' '$work/calls.log'"
rm -f "$oplog"
out7b=$(EMBER_STUB_BACKUP_RC=1 lua "$cli" cloud backup --all 2>&1) || allb_code=$?
allb_code=${allb_code:-0}
check "batch fails loudly when backups fail" "test $allb_code -ne 0"
check "batch reports the failure tally" "printf '%s' \"\$out7b\" | grep -q '0 backed up, 2 failed'"
check "failed batch backups are recorded" "grep -q 'backup.*Some Game.*failed' '$oplog'"

# 8. Retention: the log keeps only its newest records past the cap, and a
# zero history limit is clamped rather than printing nothing.
rm -f "$oplog"
seq 1 1000 | while read -r i; do
  printf '%d\tbackup\tAncient%04d\tok\t\n' "$((1600000000 + i))" "$i" >> "$oplog"
done
lua "$cli" cloud backup "Fresh Save" >/dev/null 2>&1 || true
ancient_count=$(grep -c Ancient "$oplog" || true)
check "retention pruned the oldest record" "! grep -q 'Ancient0001' '$oplog'"
check "retention kept the next oldest" "grep -q 'Ancient0002' '$oplog'"
check "retention kept the fresh record" "grep -q 'Fresh Save' '$oplog'"
check "retention cap holds" "test $ancient_count -eq 999"
hist0=$(lua "$cli" cloud history 0 2>&1) || hist0_code=$?
check "history clamps a zero limit" "printf '%s' \"\$hist0\" | grep -q 'Fresh Save'"

# 9. Verification: a readable backup tree reports what was checked; an
# unreadable file refuses the restore before anything is touched.
rm -f "$work/restored" "$work/calls.log" "$oplog"
printf 'save-bytes' > "$store/ludusavi/Some Game/save1.dat"
out9=$(lua "$cli" cloud restore "Some Game" 2>&1) || v_code=$?
v_code=${v_code:-0}
check "restore with backup content exits zero" "test $v_code -eq 0"
check "restore ran after inspection" "test -f '$work/restored'"
check "source-check summary reported" "printf '%s' \"\$out9\" | grep -q 'backup source checked: 1 file(s), 10 B'"
check "source check recorded in history" "grep -q 'backup source checked: 1 file(s)' '$oplog'"
rm -f "$work/restored" "$oplog"
printf 'broken' > "$store/ludusavi/Some Game/save2.dat"
chmod 000 "$store/ludusavi/Some Game/save2.dat"
out9b=$(lua "$cli" cloud restore "Some Game" 2>&1) || vb_code=$?
vb_code=${vb_code:-0}
check "unreadable backup refuses the restore" "test $vb_code -ne 0"
check "refusal names the unreadable files" "printf '%s' \"\$out9b\" | grep -q 'unreadable file'"
check "nothing restored from a corrupt backup" "test ! -f '$work/restored'"
check "corrupt refusal is recorded" "grep -q 'restore.*failed' '$oplog'"
chmod 644 "$store/ludusavi/Some Game/save2.dat" 2>/dev/null || true
rm -f "$store/ludusavi/Some Game/save1.dat" "$store/ludusavi/Some Game/save2.dat"

# 10. Pathological names and unsafe inspection: apostrophes in titles and
# directories, a newline inside a filename, a symlink leaving the tree, and
# an enumeration that cannot complete. Inspection must stay accurate or fail
# closed — never guess.
lua_abs=$(command -v lua)

mkdir -p "$store/ludusavi/O'Brien Game"
printf 'apostrophe-save' > "$store/ludusavi/O'Brien Game/save.dat"
rm -f "$work/restored" "$work/calls.log"
out10=$(lua "$cli" cloud restore "O'Brien Game" 2>&1) && a_code=0 || a_code=$?
check "apostrophe-title restore exits zero" "test $a_code -eq 0"
check "apostrophe-title backup inspected" "printf '%s' \"\$out10\" | grep -q 'backup source checked: 1 file(s)'"
check "ludusavi received the exact title" "grep -q 'restore.*O.Brien Game' '$work/calls.log'"

mkdir -p "$store/ludusavi/NL Game"
badname=$(printf 'bad\nname.dat')
printf x > "$store/ludusavi/NL Game/plain.dat"
printf y > "$store/ludusavi/NL Game/$badname"
rm -f "$work/restored"
out10b=$(lua "$cli" cloud restore "NL Game" 2>&1) && b_code=0 || b_code=$?
check "newline filename restores cleanly" "test $b_code -eq 0"
check "newline filename counted once" "printf '%s' \"\$out10b\" | grep -q 'backup source checked: 2 file(s)'"

mkdir -p "$store/ludusavi/Sym Title"
printf z > "$store/ludusavi/Sym Title/real.dat"
ln -s /etc/passwd "$store/ludusavi/Sym Title/outside-link"
rm -f "$work/restored"
out10c=$(lua "$cli" cloud restore "Sym Title" 2>&1) && c_code=0 || c_code=$?
check "external symlink does not block the restore" "test $c_code -eq 0"
check "external symlink counted as skipped" "printf '%s' \"\$out10c\" | grep -q '1 symlink(s) skipped'"
check "symlink target not counted as a file" "! printf '%s' \"\$out10c\" | grep -q '2 file(s)'"

# An enumeration that cannot run refuses the restore instead of treating the
# missing evidence as an empty, healthy backup. Only find is absent from PATH.
minbin="$work/minbin"
mkdir -p "$minbin"
ln -s "$(command -v sh)" "$minbin/sh"
rm -f "$work/restored"
out10d=$(env PATH="$work/bin:$minbin" "$lua_abs" "$cli" cloud restore "Some Game" 2>&1) && d_code=0 || d_code=$?
check "failed enumeration refuses the restore" "test $d_code -ne 0"
check "refusal explains the uninspectable source" "printf '%s' \"\$out10d\" | grep -q 'could not be inspected'"
check "no restore ran after failed enumeration" "test ! -f '$work/restored'"
check "failed enumeration recorded" "grep -q 'restore.*Some Game.*failed' '$oplog'"

if [ "$failures" -gt 0 ]; then
  printf '%d test(s) failed\n' "$failures"
  exit 1
fi
printf 'all save restore tests passed\n'