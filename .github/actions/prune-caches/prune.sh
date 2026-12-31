#!/usr/bin/env bash
# See action.yml. Reads $REPO, $REF, $PREFIX, $SUFFIX and $GH_TOKEN.
# Always ends as a success, with a warning when something failed: a clean-up must not fail its
# job, and `continue-on-error` on a step that calls a composite action does not always prevent
# it (comment of the self-hosted tests in ci.yml).
set -uo pipefail
give_up() { echo "::warning::The previous caches '$PREFIX...' are not deleted: $1."; exit 0; }

tmp=$(mktemp -d) || give_up "no temporary folder"
gh api --paginate -X GET "repos/$REPO/actions/caches" -f per_page=100 -f ref="$REF" -f key="$PREFIX" \
  --jq '.actions_caches[] | {id, key, created_at, size_in_bytes}' > "$tmp/caches.json" ||
  give_up "GitHub did not list them"
jq -rs --arg prefix "$PREFIX" --arg suffix "($SUFFIX)\$" '
  map(select(.key | startswith($prefix) and test($suffix)))
  | group_by(.key | sub($suffix; ""))
  | map(sort_by(.created_at) | .[:-1]) | add // []
  | .[] | [.id, (.size_in_bytes / 1e6 | floor), .key] | @tsv' "$tmp/caches.json" > "$tmp/old.tsv" ||
  give_up "their list could not be read"
echo "$(jq -s length "$tmp/caches.json") caches '$PREFIX...' on $REF, $(wc -l < "$tmp/old.tsv") to delete"
while IFS=$'\t' read -r id size key; do
  if gh api -X DELETE "repos/$REPO/actions/caches/$id" > /dev/null; then
    echo "Deleted: $key ($size MB)"
  else
    echo "::warning::Cache not deleted (the caller must grant \`actions: write\`): $key"
  fi
done < "$tmp/old.tsv"
exit 0
