#!/usr/bin/env bash
# See action.yml. Reads $REPO, $REF, $PREFIX, $SUFFIX and $GH_TOKEN.
set -euo pipefail
tmp=$(mktemp -d)
gh api --paginate -X GET "repos/$REPO/actions/caches" -f per_page=100 -f ref="$REF" -f key="$PREFIX" \
  --jq '.actions_caches[] | {id, key, created_at, size_in_bytes}' > "$tmp/caches.json"
jq -rs --arg prefix "$PREFIX" --arg suffix "($SUFFIX)\$" '
  map(select(.key | startswith($prefix) and test($suffix)))
  | group_by(.key | sub($suffix; ""))
  | map(sort_by(.created_at) | .[:-1]) | add // []
  | .[] | [.id, (.size_in_bytes / 1e6 | floor), .key] | @tsv' "$tmp/caches.json" > "$tmp/old.tsv"
echo "$(jq -s length "$tmp/caches.json") caches '$PREFIX...' on $REF, $(wc -l < "$tmp/old.tsv") to delete"
while IFS=$'\t' read -r id size key; do
  if gh api -X DELETE "repos/$REPO/actions/caches/$id" > /dev/null; then
    echo "Deleted: $key ($size MB)"
  else
    echo "::warning::Cache not deleted (the caller must grant \`actions: write\`): $key"
  fi
done < "$tmp/old.tsv"
