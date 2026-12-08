#!/bin/sh
# Fixture test for `ember cloud gc`: only unreferenced blobs are removed, and a
# manifest that cannot be parsed aborts the sweep.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-cloud-gc-$$
store="$work/config/ember/cloud/710463858/504230"
blobs="$store/blobs"

trap 'rm -rf "$work"' EXIT
mkdir -p "$blobs" "$store/.ember/staging/blobs"

sha_keep=$(printf keep | sha256sum | cut -d' ' -f1)
sha_orphan=$(printf orphan | sha256sum | cut -d' ' -f1)
sha_staged=$(printf staged | sha256sum | cut -d' ' -f1)

printf keep > "$blobs/$sha_keep"
printf orphan > "$blobs/$sha_orphan"
printf staged > "$store/.ember/staging/blobs/$sha_staged"

printf '%s\t4\t1000000000\tsave\n' "$sha_keep" > "$store/manifest"
printf '%s\t6\t1000000001\tsave-next\n' "$sha_staged" > "$store/.ember/staging/manifest"
printf '3' > "$store/cn"

export XDG_CONFIG_HOME="$work/config"

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

dry=$(lua "$cli" cloud gc 2>&1) || dry_code=$?
check "dry run succeeds" "test \"\${dry_code:-0}\" -eq 0"
check "dry run reports the orphan" "printf '%s' '$dry' | grep -q '1 unreferenced blob'"
check "dry run keeps the blob" "test -f '$blobs/$sha_orphan'"
check "dry run mentions --apply" "printf '%s' '$dry' | grep -q -- '--apply'"

apply=$(lua "$cli" cloud gc --apply 2>&1) || apply_code=$?
check "apply succeeds" "test \"\${apply_code:-0}\" -eq 0"
check "apply removes the orphan" "test ! -f '$blobs/$sha_orphan'"
check "apply keeps the referenced blob" "test -f '$blobs/$sha_keep'"
check "apply keeps the staged blob" "test -f '$store/.ember/staging/blobs/$sha_staged'"
check "apply reports the removal" "printf '%s' '$apply' | grep -q 'removed 1 blob'"

printf 'garbage\n' > "$store/manifest"
printf orphan-again > "$blobs/$sha_orphan"
corrupt=$(lua "$cli" cloud gc 2>&1) || corrupt_code=$?
check "a corrupt manifest refuses gc" "test \"\${corrupt_code:-0}\" -eq 1"
check "the refusal names the app" "printf '%s' '$corrupt' | grep -q '710463858/504230'"
check "the refusal deletes nothing" "test -f '$blobs/$sha_orphan'"

if [ "$failures" -gt 0 ]; then
  printf '%s test(s) failed\n' "$failures" >&2
  exit 1
fi
printf '\nALL PASS\n'
