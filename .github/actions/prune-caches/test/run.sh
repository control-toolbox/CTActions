#!/usr/bin/env bash
# Tests of prune.sh with a fake `gh`: it lists the caches of a file, and records the deletions.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ " $* " == *" DELETE "* ]]; then
  [ -z "${DENIED:-}" ] || exit 1
  for a; do case "$a" in */caches/*) echo "${a##*/}" >> "$FAKE/deleted" ;; esac; done
else
  cat "$FAKE/caches"
  [ -z "${DOWN:-}" ] || exit 1   # after a first page: a partial list must not be used
fi
GH
chmod +x "$tmp/bin/gh"
export FAKE=$tmp PATH="$tmp/bin:$PATH" REPO=o/r REF=refs/heads/main

cache() { printf '{"id":%s,"key":"%s","created_at":"2026-12-%sT00:00:00Z","size_in_bytes":1000000}\n' "$1" "$2" "$3"; }
check() { # name, expected ids
  bash "$here/../prune.sh" > "$tmp/out"
  got=$(sort -n "$tmp/deleted" 2> /dev/null | xargs || true)
  if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "FAILED: $1: deleted '$got', expected '$2'"; cat "$tmp/out"; exit 1; fi
  rm -f "$tmp/deleted"
}

P='julia-cache;workflow=CI;job=test;'
{ cache 1 "${P}os=Linux;version=1.10;run_id=5;run_attempt=1" 01
  cache 2 "${P}os=Linux;version=1.10;run_id=9;run_attempt=1" 03
  cache 3 "${P}os=Linux;version=1.10;run_id=5;run_attempt=2" 02
  cache 4 "${P}os=macOS;version=1.10;run_id=5;run_attempt=1" 01
  cache 5 "julia-cache;workflow=CI;job=test-smoke;os=Linux;run_id=1;run_attempt=1" 01
  cache 6 "${P}another form" 01; } > "$tmp/caches"
PREFIX=$P SUFFIX='run_id=[0-9]+;run_attempt=[0-9]+' check "ci.yml: the newest of each cell" "1 3"

a=$(printf 'a%.0s' {1..64}); b=$(printf 'b%.0s' {1..64})
{ cache 1 "Linux-julia-1.12.7-artifacts-$a" 01
  cache 2 "Linux-julia-1.12.7-artifacts-$b" 02
  cache 3 "Linux-julia-1.12.7-compiled-haswell-$a" 02
  cache 4 "Linux-julia-1.12.7-compiled-haswell-$b" 01
  cache 5 "Linux-julia-1.13.6-artifacts-$a" 01; } > "$tmp/caches"
PREFIX=Linux-julia-1.12.7- SUFFIX='[0-9a-f]{64}' check "documentation.yml: artifacts and compiled code apart" "1 4"

DENIED=1 PREFIX=Linux-julia-1.12.7- SUFFIX='[0-9a-f]{64}' check "no permission: no failure" ""
[ "$(DENIED=1 PREFIX=Linux-julia-1.12.7- SUFFIX='[0-9a-f]{64}' bash "$here/../prune.sh" | grep -c '^::warning::')" = 2 ]
echo "ok: no permission: a warning for each cache"

DOWN=1 PREFIX=Linux-julia-1.12.7- SUFFIX='[0-9a-f]{64}' check "the listing fails: no failure, nothing deleted" ""
[ "$(DOWN=1 PREFIX=Linux-julia-1.12.7- SUFFIX='[0-9a-f]{64}' bash "$here/../prune.sh" | grep -c '^::warning::')" = 1 ]
echo "ok: the listing fails: a warning"
echo 'not JSON' > "$tmp/bad"; cp "$tmp/bad" "$tmp/caches"
PREFIX=$P SUFFIX='x' check "an unreadable list: no failure, nothing deleted" ""

: > "$tmp/caches"
PREFIX=$P SUFFIX='x' check "no cache" ""
