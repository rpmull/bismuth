#!/usr/bin/env bash
# Publishes the Claude skill for Bismuth as the bismuth plugin of the
# Claude plugin marketplace on GitHub (pmghartman/phosphorus-marketplace), which
# claude.ai, Claude Desktop and Claude Code add. The release workflow runs it
# after publishing:
#
#   VERSION=0.1.1400 GH_TOKEN=... tools/ci/publish-plugin.sh
#
# REPO           the marketplace repository (default pmghartman/phosphorus-marketplace)
# GH_TOKEN       a token that may push to it; unset, nothing is published
# PLUGIN_REMOTE  a git URL or path to publish to instead (to try it locally)
#
# The marketplace is shared with pmh/phosphorus, whose release owns its README
# and marketplace.json: this replaces only plugins/bismuth and the bismuth
# entry in marketplace.json, and leaves everything else as it is.
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
repo=${REPO:-pmghartman/phosphorus-marketplace}
remote=${PLUGIN_REMOTE:-https://github.com/$repo.git}
: "${VERSION:?VERSION is the version just released}"
[ -n "${GH_TOKEN:-}" ] || { echo "::warning::no PLUGIN_GITHUB_TOKEN secret: the bismuth plugin is not published"; exit 0; }
# token in a header, never in the remote or the log
auth="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)"
g() { git -c "http.https://github.com/.extraheader=$auth" "$@"; }
m=.claude-plugin/marketplace.json
desc="The Bismuth language (.bi files) and its compiler bic: write, read and debug Bismuth. Updated with every bic release."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

publish() {
  rm -rf "$d/repo"
  g clone -q --depth 1 "$remote" "$d/repo" && cd "$d/repo" || return 1
  [ -f "$m" ] || { echo "::error::$repo has no $m: pmh/phosphorus's release makes it"; return 2; }
  rm -rf plugins/bismuth
  mkdir -p plugins/bismuth/.claude-plugin plugins/bismuth/skills/bismuth/docs || return 1
  # the same skill a release package carries (tools/ci/package.sh)
  cp "$root/tools/claude-skill/bismuth/SKILL.md" plugins/bismuth/skills/bismuth/ || return 1
  cp "$root"/docs/*.md plugins/bismuth/skills/bismuth/docs/ || return 1
  jq -n --arg v "$VERSION" --arg desc "$desc" \
    '{name: "bismuth", version: $v, description: $desc, author: {name: "Bismuth"}}' \
    > plugins/bismuth/.claude-plugin/plugin.json || return 1
  jq --arg desc "$desc" \
    '.plugins = ([.plugins[]? | select(.name != "bismuth")] + [{name: "bismuth", description: $desc, source: "./plugins/bismuth"}])' \
    "$m" > "$d/m.json" && mv "$d/m.json" "$m" || return 1
  git add -A || return 1
  if git diff --cached --quiet; then echo "bismuth plugin unchanged"; return 0; fi
  git -c user.name=bismuth -c user.email=bismuth@localhost commit -q -m "Bismuth plugin for bic $VERSION" &&
    g push -q origin HEAD:main &&
    echo "published the bismuth plugin $VERSION to $repo"
}

# another release may have pushed between our clone and push
for n in 1 2 3; do
  (publish)
  case $? in
    0) exit 0 ;;
    2) exit 1 ;;
  esac
  echo "::warning::bismuth plugin publish try $n failed"
  sleep $((n * 10))
done
echo "::error::the bismuth plugin is not published"
exit 1
