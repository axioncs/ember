#!/bin/sh
# Fixture test for the cloud divergence guard. No real rclone remote is used:
# HOME, XDG_CONFIG_HOME and the rclone on PATH are all scratch copies.

set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cli=${EMBER_CLI:-$repo/packages/cli/ember.lua}
work=${TMPDIR:-/tmp}/ember-cloud-conflicts-$$
remote="$work/remote/710463858/504230"
localstore="$work/config/ember/cloud/710463858/504230"
stub="$work/bin/rclone"

trap 'rm -rf "$work"' EXIT
mkdir -p "$remote/blobs" "$localstore/blobs" "$work/bin"

sha_a=$(printf local-save | sha256sum | cut -d' ' -f1)
sha_b=$(printf shared-save | sha256sum | cut -d' ' -f1)
sha_c=$(printf remote-save | sha256sum | cut -d' ' -f1)

printf local-save > "$localstore/blobs/$sha_a"
printf shared-save > "$localstore/blobs/$sha_b"
printf '7' > "$localstore/cn"
printf '%s\t10\t1000000000\tsave1\n%s\t11\t1000000001\tsave2\n' "$sha_a" "$sha_b" > "$localstore/manifest"

printf remote-save > "$remote/blobs/$sha_c"
printf shared-save > "$remote/blobs/$sha_b"
printf '7' > "$remote/cn"
printf '%s\t10\t1000000000\tsave1\n%s\t11\t1000000001\tsave2\n' "$sha_c" "$sha_b" > "$remote/manifest"

cat > "$stub" <<STUB
#!/bin/sh
set -eu
case "\$1" in
  lsf)
    printf '%s\\n' '710463858/504230/cn' '710463858/504230/manifest'
    ;;
  cat)
    case "\$2" in
      */cn) cat "$remote/cn" ;;
      */manifest) cat "$remote/manifest" ;;
      */blobs/*) cat "$remote/blobs/\${2##*/}" ;;
      *) exit 1 ;;
    esac
    ;;
  copy)
    mkdir -p "\$3/710463858/504230"
    cp "$remote/cn" "\$3/710463858/504230/cn"
    cp "$remote/manifest" "\$3/710463858/504230/manifest"
    ;;
  sync)
    echo synced > "$work/synced"
    ;;
  listremotes)
    echo 'test:'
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
export EMBER_CLOUD=1
export EMBER_CLOUD_REMOTE=test
export EMBER_CLOUD_FOLDER=ember-cloud

failures=0
check() {
  if eval "$2"; then printf 'ok:   %s\n' "$1"; else printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); fi
}

conflicts=$(lua "$cli" cloud conflicts 2>&1) || true
check "conflicts lists the divergent save" "printf '%s' '$conflicts' | grep -q 'save1'"
check "conflicts marks it unresolved" "printf '%s' '$conflicts' | grep -q 'unresolved'"

push_out=$(lua "$cli" cloud push 2>&1) || push_code=$?
check "push refuses the divergence" "test \"\${push_code:-0}\" -eq 1"
check "push names the divergence" "printf '%s' '$push_out' | grep -q 'diverge'"
check "push did not sync" "test ! -f '$work/synced'"

resolve_out=$(lua "$cli" cloud resolve 710463858/504230/save1 local 2>&1) || resolve_code=$?
if [ "${resolve_code:-0}" -ne 0 ]; then printf 'resolve output: %s\n' "$resolve_out" >&2; fi
check "local choice is accepted" "test \"\${resolve_code:-0}\" -eq 0"
check "conflict copy was kept" "test -n \"\$(find '$localstore/conflicts' -name '*.local' -print -quit)\""
check "resolution was recorded" "grep -q 'save1.*local' '$localstore/conflicts/resolutions'"

rm -f "$work/synced"
unset push_code
push_out=$(lua "$cli" cloud push 2>&1) || push_code=$?
check "push proceeds after resolution" "test \"\${push_code:-0}\" -eq 0"
check "push reached rclone" "test -f '$work/synced'"

# The other choice: take the remote bytes locally and preserve the local copy.
rm -rf "$localstore/conflicts"
unset resolve_code
lua "$cli" cloud resolve 710463858/504230/save1 remote >/dev/null 2>&1 || resolve_code=$?
check "remote choice is accepted" "test \"\${resolve_code:-0}\" -eq 0"
check "remote bytes became the local manifest" "grep -q '$sha_c' '$localstore/manifest'"
check "local bytes were preserved" "grep -ql 'local-save' '$localstore'/conflicts/*.local"

if [ "$failures" -gt 0 ]; then
  printf '%s test(s) failed\n' "$failures" >&2
  exit 1
fi
printf '\nALL PASS\n'
