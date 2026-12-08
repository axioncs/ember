#!/bin/sh
# Fixture test for `ember logs save`: the bundle must contain no home path,
# account id, SteamID64, email, IPv4 or token/session line.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-logs-save-$$

trap 'rm -rf "$work"' EXIT
mkdir -p "$work/config"

export HOME="$work"
export XDG_CONFIG_HOME="$work/config"

cat > "$HOME/.ember.log" <<LOG
[Info] Cloud: listening on 127.0.0.1:41234
[Info] home=$HOME
[Info] account=710463858 app=504230
[Info] cloud/710463858/504230/manifest
[Info] SteamID 76561198000000000 alice@example.com from 192.168.1.42
[Info] session id abcdef0123456789
[Info] token=supersecretvalue
[Info] ordinary line stays
LOG

bundle="$work/bundle.tar.gz"
run=$(lua "$cli" logs save "$bundle" 2>&1) || run_code=$?

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

check "save succeeds" "test \"\${run_code:-0}\" -eq 0"
check "bundle exists" "test -s '$bundle'"

mkdir -p "$work/out"
tar xzf "$bundle" -C "$work/out"
log="$work/out/ember.log"
check "ember.log is in the bundle" "test -f '$log'"
check "home path is masked" "! grep -q '$HOME' '$log'"
check "account id is masked" "! grep -q '710463858' '$log'"
check "SteamID64 is masked" "! grep -q '76561198000000000' '$log'"
check "email is masked" "! grep -q 'alice@example.com' '$log'"
check "IPv4 is masked" "! grep -q '192.168.1.42' '$log'"
check "token line is redacted" "! grep -q 'supersecretvalue' '$log'"
check "session line is redacted" "! grep -q 'abcdef0123456789' '$log'"
check "redaction marker present" "grep -q '<redacted' '$log'"
check "ordinary line survives" "grep -q 'ordinary line stays' '$log'"

if [ "$failures" -gt 0 ]; then
  printf '%s test(s) failed\n' "$failures" >&2
  exit 1
fi
printf '\nALL PASS\n'
