#!/bin/sh
# Fixture test for the cloud sync dry-run preview. Real rclone against a
# local-backend scratch remote: the preview must classify what sync would do
# and change nothing, and the safety guards must still refuse in dry-run.
#
#   sh tools/test_cloud_dryrun.sh

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-cloud-dryrun-$$
remote="$work/remote/ember-cloud"
localstore="$work/config/ember/cloud/710463858/504230"

trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$remote" "$localstore/blobs" "$work/config/ember"

printf '[test]\ntype = local\n' > "$work/rclone.conf"

# Local: saveA is new, saveB modified (same path, different bytes). Remote:
# saveC is foreign to this machine, so sync would delete it.
printf 'saveA-bytes' > "$localstore/blobs/sha-a"
printf 'saveB-local' > "$localstore/blobs/sha-b"
printf '7' > "$localstore/cn"
printf 'sha-a\t10\t1000000000\tsaveA\nsha-b\t11\t1000000001\tsaveB\n' > "$localstore/manifest"
mkdir -p "$remote/710463858/504230/blobs"
printf 'saveB-old' > "$remote/710463858/504230/blobs/sha-b"
printf 'saveC-bytes' > "$remote/710463858/504230/blobs/sha-c"
printf '7' > "$remote/710463858/504230/cn"
printf 'sha-c\t9\t999999999\tsaveC\n' > "$remote/710463858/504230/manifest"

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"
export RCLONE_CONFIG="$work/rclone.conf"
export EMBER_CLOUD=1
export EMBER_CLOUD_REMOTE="test:$work/remote"
export EMBER_CLOUD_FOLDER=ember-cloud
export PATH="$work/bin:$PATH"

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

# 1. Push preview: classifies uploads and deletions, changes nothing.
out=$(lua "$cli" cloud push --dry-run 2>&1) || push_code=$?
push_code=${push_code:-0}
check "push dry run exits zero" "test $push_code -eq 0"
check "preview names the upload" "printf '%s' \"\$out\" | grep -q 'sha-a'"
check "preview names the remote deletion" "printf '%s' \"\$out\" | grep -q 'sha-c'"
check "preview says nothing changed" "printf '%s' \"\$out\" | grep -q 'nothing was changed'"
check "remote deletion survived the preview" "test -f '$remote/710463858/504230/blobs/sha-c'"
check "local store survived the preview" "test -f '$localstore/blobs/sha-a'"

# 2. Pull preview classifies the other direction.
out2=$(lua "$cli" cloud pull --dry-run 2>&1) || pull_code=$?
pull_code=${pull_code:-0}
check "pull dry run exits zero" "test $pull_code -eq 0"
check "pull preview names the download" "printf '%s' \"\$out2\" | grep -q 'would download'"
check "pull preview names the local deletion" "printf '%s' \"\$out2\" | grep -q 'would delete locally'"

# 3. A real push after the preview performs the sync the preview described.
push_out=$(lua "$cli" cloud push --yes 2>&1) || true
check "real push synced the new save" "test -f '$remote/710463858/504230/blobs/sha-a'"
check "real push removed the stale remote file" "test ! -f '$remote/710463858/504230/blobs/sha-c'"

# 4. The foreign-account guard still refuses in dry-run.
mkdir -p "$remote/999999999/504230"
printf 'x' > "$remote/999999999/504230/cn"
guard=$(lua "$cli" cloud push --dry-run 2>&1) || guard_code=$?
guard_code=${guard_code:-0}
check "dry run refuses the foreign account" "test $guard_code -ne 0"
check "refusal names the foreign account" "printf '%s' \"\$guard\" | grep -q '999999999'"
check "foreign account still on the remote" "test -f '$remote/999999999/504230/cn'"
rm -rf "$remote/999999999"

# 5. The change-number guard works in both directions. It used to read the
# remote cn as 0 — the push side never refused a newer remote, and the pull
# side refused every pull from a machine with saves.
printf '8' > "$remote/710463858/504230/cn"
newer=$(lua "$cli" cloud push --dry-run 2>&1) || newer_code=$?
newer_code=${newer_code:-0}
check "push refuses a newer remote change number" "test $newer_code -ne 0"
check "refusal names the regression" "printf '%s' \"\$newer\" | grep -q 'go backwards'"
printf '6' > "$remote/710463858/504230/cn"
older=$(lua "$cli" cloud pull --dry-run 2>&1) || older_code=$?
older_code=${older_code:-0}
check "pull refuses a newer local change number" "test $older_code -ne 0"
check "pull refusal names the regression" "printf '%s' \"\$older\" | grep -q 'go backwards'"
printf '7' > "$remote/710463858/504230/cn"

if [ "$failures" -gt 0 ]; then
  printf '%d test(s) failed\n' "$failures"
  exit 1
fi
printf 'all cloud dry-run tests passed\n'