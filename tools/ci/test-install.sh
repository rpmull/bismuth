#!/usr/bin/env bash
# Installs, reinstalls, upgrades and uninstalls the toolchain from this
# host's release package in OUT (package.sh's output), the way a user does,
# against a temporary home and a file:// mirror of the release:
#
#   tools/ci/test-install.sh out
#
# install.sh first, then `bic install` from the unpacked package and from
# the installed bic itself, `bic upgrade` (forced, up to date, and with a
# bad checksum), and `bic uninstall`. After each, PATH must be set up
# exactly once, .bi registered exactly once, the package's third_party
# installed and the Claude Code skill in ~/.claude/skills/bismuth. Linux
# and macOS.
set -euo pipefail
out=$(cd "${1:-out}" && pwd)
repo=$(cd "$(dirname "$0")/../.." && pwd)
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) name=linux-x86_64 ;;
  Linux-aarch64 | Linux-arm64) name=linux-arm64 ;;
  Darwin-arm64) name=macos-arm64 ;;
  Darwin-x86_64) name=macos-x86_64 ;;
  *) echo "::error::test-install.sh runs on Linux and macOS (Windows: test-install.ps1)"; exit 1 ;;
esac
pkg=$(cd "$out" && ls bic-*-"$name".tar.gz)
ver=${pkg#bic-}
ver=${ver%-"$name".tar.gz}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mirror=$work/mirror
mkdir -p "$mirror/download/v$ver" "$work/bad/v$ver"
cp "$out/$pkg" "$out/SHA256SUMS" "$mirror/download/v$ver/"
printf '[{"tag_name":"v%s","draft":false,"prerelease":false,"body":"notes, with a comma"}]\n' "$ver" >"$mirror/releases.json"
cp "$out/$pkg" "$work/bad/v$ver/"
sed -E "s/^[0-9a-f]{64}(  $pkg)\$/$(printf '0%.0s' {1..64})\\1/" "$out/SHA256SUMS" >"$work/bad/v$ver/SHA256SUMS"

export HOME=$work/home
mkdir -p "$HOME"
printf '# my bashrc\n' >"$HOME/.bashrc"
unset XDG_DATA_HOME XDG_CONFIG_HOME ZDOTDIR CLAUDE_CONFIG_DIR BISMUTH_NO_CLAUDE_SKILL
export SHELL=/bin/bash
export BISMUTH_RELEASES_API=file://$mirror/releases.json BISMUTH_DOWNLOAD=file://$mirror/download
bin=$HOME/.local/bin
skill=$HOME/.claude/skills/bismuth
line='. "$HOME/.local/share/bismuth/env"'
tp=$HOME/.local/share/bismuth/third_party
mkdir "$work/pkg"
tar -xzf "$out/$pkg" -C "$work/pkg"
pkgtp=$work/pkg/bic-$ver-$name/third_party
[ -f "$pkgtp/sqlite/sqlite3.c" ] || { echo "::error::$pkg has no third_party/sqlite/sqlite3.c"; exit 1; }
fail=0

step() { printf '\n== %s\n' "$*"; }
bad() {
  echo "FAIL: $*"
  fail=1
}
# PATH set up exactly once, the binaries in place, .bi registered once
check_installed() {
  [ -x "$bin/bic" ] || bad "no $bin/bic"
  [ -x "$bin/bils" ] || bad "no $bin/bils"
  [ -x "$bin/bimake" ] || bad "no $bin/bimake"
  # the package's third_party, where the installed bic looks for it
  diff -r "$pkgtp" "$tp" >/dev/null || bad "$tp differs from the package's third_party"
  # install.json records both third_party and the skill
  grep -qF "\"thirdParty\": \"$tp\"" "$HOME/.local/share/bismuth/install.json" || bad "install.json does not record $tp"
  grep -qF "\"claudeSkill\": \"$skill\"" "$HOME/.local/share/bismuth/install.json" || bad "install.json does not record $skill"
  "$bin/bic" version | grep -qx "installed: bic $ver in $bin" || bad "bic version: $("$bin/bic" version)"
  "$bin/bils" --version | grep -qx "bils $ver" || bad "bils --version: $("$bin/bils" --version)"
  "$bin/bimake" --version | grep -q "^bimake version" || bad "bimake --version: $("$bin/bimake" --version)"
  for f in .profile .bashrc; do
    n=$(grep -cxF "$line" "$HOME/$f" || true)
    [ "$n" = 1 ] || bad "~/$f sources the env script $n times"
  done
  grep -qx '# my bashrc' "$HOME/.bashrc" || bad ".bashrc lost its contents"
  # a new login shell finds bic, with its directory on PATH once even when
  # the env script runs again
  got=$(env -i HOME="$HOME" PATH=/usr/bin:/bin bash -lc "$line; command -v bic; echo \"\$PATH\"")
  [ "$(head -n1 <<<"$got")" = "$bin/bic" ] || bad "a login shell finds bic at $(head -n1 <<<"$got")"
  n=$(tail -n1 <<<"$got" | tr : '\n' | grep -cxF "$bin" || true)
  [ "$n" = 1 ] || bad "a login shell has $bin on PATH $n times"
  cmp -s "$skill/SKILL.md" "$repo/tools/claude-skill/bismuth/SKILL.md" || bad "no Claude Code skill in $skill"
  [ -f "$skill/docs/spec.md" ] || bad "the Claude Code skill has no docs/spec.md"
  if [ "$(uname -s)" = Linux ]; then
    [ -f "$HOME/.local/share/mime/packages/bismuth.xml" ] || bad "no mime package"
    if command -v update-mime-database >/dev/null; then
      n=$(grep -c 'text/x-bismuth:\*\.bi' "$HOME/.local/share/mime/globs2" || true)
      [ "$n" = 1 ] || bad "mime globs list *.bi $n times"
    fi
  fi
}

step "first install with install.sh"
sh "$repo/scripts/install.sh"
check_installed
sum=$(cksum <"$bin/bic")

step "reinstall from the unpacked package"
# a file the package doesn't have goes with the update
echo stale >"$tp/stale"
"$work/pkg/bic-$ver-$name/bic" install
check_installed

step "reinstall with the installed bic"
"$bin/bic" install
check_installed
[ "$(cksum <"$bin/bic")" = "$sum" ] || bad "bic changed"

step "upgrade: already up to date"
"$bin/bic" upgrade | tee "$work/log"
grep -q "up to date" "$work/log" || bad "upgrade did not find bic up to date"

step "upgrade --force: download, check SHA256SUMS, replace the running bic"
# make the installed bic differ from the release's (a byte past the end of
# the image), so the new one has to take the running one's place
printf '\0' >>"$bin/bic"
"$bin/bic" upgrade --force
check_installed
[ "$(cksum <"$bin/bic")" = "$sum" ] || bad "upgrade did not replace bic"

step "upgrade with a bad checksum is refused"
if BISMUTH_DOWNLOAD=file://$work/bad "$bin/bic" upgrade --force; then
  bad "upgrade installed a package that fails its checksum"
fi
check_installed

step "install.sh refuses a bad checksum"
if BISMUTH_DOWNLOAD=file://$work/bad sh "$repo/scripts/install.sh"; then
  bad "install.sh installed a package that fails its checksum"
fi

step "BISMUTH_NO_CLAUDE_SKILL=1 takes the Claude Code skill off"
BISMUTH_NO_CLAUDE_SKILL=1 sh "$repo/scripts/install.sh"
[ ! -e "$skill" ] || bad "BISMUTH_NO_CLAUDE_SKILL=1 left $skill"
"$work/pkg/bic-$ver-$name/bic" install
check_installed

step "uninstall"
"$bin/bic" uninstall
for f in "$bin/bic" "$bin/bils" "$bin/bimake" "$HOME/.profile" "$HOME/.local/share/bismuth" "$HOME/.local/share/mime/packages/bismuth.xml" "$skill"; do
  [ ! -e "$f" ] || bad "$f is still there"
done
[ "$(cat "$HOME/.bashrc")" = '# my bashrc' ] || bad ".bashrc after uninstall: $(cat "$HOME/.bashrc")"
if [ "$(uname -s)" = Linux ] && command -v update-mime-database >/dev/null; then
  ! grep -q x-bismuth "$HOME/.local/share/mime/globs2" || bad "*.bi still in the mime database"
fi

step "uninstall again is harmless"
"$work/pkg/bic-$ver-$name/bic" uninstall

if [ $fail != 0 ]; then
  echo
  echo "::error::install checks failed"
  exit 1
fi
echo
echo "install, reinstall, upgrade and uninstall: ok"
