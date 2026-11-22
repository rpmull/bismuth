#!/usr/bin/env bash
# Deletes all but the newest releases on the mesh's git, and their tags,
# so the forge keeps only the most recent few. The release workflow runs it
# after publishing:
#
#   API=https://git.philab.io/api/v1/repos/ryan/bismuth TOKEN=... \
#     tools/ci/prune-releases.sh [--keep N] [--protect TAG] [--dry-run]
#
# --keep N       how many releases to keep (default 10)
# --protect TAG  a release never deleted, whatever its date (the one just
#                published); it counts toward the N kept
# --dry-run      list what would be deleted and delete nothing (TOKEN is
#                then optional)
#
# Only published releases with a version tag (vX.Y.Z) are counted or
# deleted; drafts and other tags are left alone. Newest is by created_at,
# then id. A delete that fails is reported as a warning and the rest go on;
# the script fails only when the releases can't be listed.
set -uo pipefail
keep=10
protect=
dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --keep) keep=$2; shift 2 ;;
    --protect) protect=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) echo "prune-releases: unknown argument $1" >&2; exit 2 ;;
  esac
done
: "${API:?API is the API URL of the repository, e.g. https://git.philab.io/api/v1/repos/ryan/bismuth}"
case "$keep" in '' | *[!0-9]*) echo "prune-releases: --keep takes a number" >&2; exit 2 ;; esac
[ "$keep" -ge 1 ] || { echo "prune-releases: --keep must be at least 1" >&2; exit 2; }
if [ $dry = 0 ] && [ -z "${TOKEN:-}" ]; then
  echo "prune-releases: TOKEN is needed to delete (or pass --dry-run)" >&2
  exit 2
fi
auth=()
[ -n "${TOKEN:-}" ] && auth=(-H "Authorization: token $TOKEN")

# every release, page by page; a page with nothing new ends the list (some
# servers ignore page and return the whole list each time)
all=$(mktemp)
trap 'rm -f "$all" "$all.page"' EXIT
echo '[]' >"$all"
page=1
while [ $page -le 100 ]; do
  if ! curl -fsS "${auth[@]}" "$API/releases?limit=50&page=$page" >"$all.page"; then
    echo "::error::prune-releases: could not list releases (page $page)" >&2
    exit 1
  fi
  merged=$(jq -s '(.[0] | map(.id)) as $seen | [.[1][] | select(.id as $i | $seen | index($i) | not)] as $new | {n: ($new | length), all: (.[0] + $new)}' "$all" "$all.page") || {
    echo "::error::prune-releases: the releases list is not JSON" >&2
    exit 1
  }
  [ "$(jq .n <<<"$merged")" -gt 0 ] || break
  jq .all <<<"$merged" >"$all"
  page=$((page + 1))
done

# newest first; those past the first $keep, never the protected one
old=$(jq -r --argjson keep "$keep" --arg protect "$protect" '
  [.[] | select(.draft != true and (.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")))]
  | sort_by([.created_at, .id]) | reverse
  | (map(.tag_name) | index($protect)) as $p
  | (if $protect != "" and $p != null and $p >= $keep then $keep - 1 else $keep end) as $k
  | [.[] | select(.tag_name != $protect)] | .[$k:]
  | .[] | "\(.id) \(.tag_name) \(.created_at)"' "$all")
total=$(jq '[.[] | select(.draft != true and (.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")))] | length' "$all")
if [ -z "$old" ]; then
  echo "prune-releases: $total releases, keeping up to $keep: nothing to delete"
  exit 0
fi
echo "prune-releases: $total releases, keeping the newest $keep${protect:+ ($protect always among them)}; deleting $(wc -l <<<"$old"):"
failed=0
while read -r id tag created; do
  if [ $dry = 1 ]; then
    echo "  would delete $tag (release $id, $created)"
    continue
  fi
  if curl -fsS -o /dev/null -X DELETE "${auth[@]}" "$API/releases/$id"; then
    # the tag after its release: a forge may refuse to delete a tag a
    # release still uses
    if curl -fsS -o /dev/null -X DELETE "${auth[@]}" "$API/tags/$tag"; then
      echo "  deleted $tag (release $id, $created)"
    else
      echo "::warning::prune-releases: deleted release $tag but not its tag"
      failed=$((failed + 1))
    fi
  else
    echo "::warning::prune-releases: could not delete release $tag ($id)"
    failed=$((failed + 1))
  fi
done <<<"$old"
[ $failed = 0 ] || echo "::warning::prune-releases: $failed of $(wc -l <<<"$old") deletes failed"
exit 0
