#!/usr/bin/env bash
# Runs every program that has an expected output with bic and compares
# stdout byte for byte: samples/*.bi and tests/run/*.bi, each beside its
# .out file. tests/errors/*.bi must fail to type-check with their
# "// error:" messages (compiled by bic shader when the file has a
# "// run: bic shader" line). A program named name_windows.bi, name_linux.bi or
# name_darwin.bi runs only on that OS, and one whose output differs on an
# OS has it in name.<os>.out (windows, linux, darwin) beside name.out.
# --allocator=... is not passed to a program that declares its own
# @allocator struct. CHECK_PROGRAMS_ONLY=<extended regex> checks only the
# programs whose path (samples/hello.bi, tests/errors/x.bi) it matches;
# unset or empty, every one.
# Run from the repository root:
#
#   tools/ci/check-programs.sh path/to/bic [bic flags, e.g. --interp]
#
# Works in Git Bash on Windows as on Linux and macOS.
set -uo pipefail
bic=$1
shift
case "$bic" in /*) ;; *) bic="$PWD/$bic" ;; esac
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) hostos=windows ;;
  Darwin) hostos=darwin ;;
  *) hostos=linux ;;
esac
fail=0
pass=0
only=${CHECK_PROGRAMS_ONLY:-}
picked() { [ -z "$only" ] || grep -qE -- "$only" <<<"$1"; }
for f in samples/*.bi tests/run/*.bi; do
  want="${f%.bi}.out"
  [ -f "$want" ] || continue
  picked "$f" || continue
  [ -f "${f%.bi}.$hostos.out" ] && want="${f%.bi}.$hostos.out"
  case "$f" in
    # an ESP32's own programs: tests/runner.bi runs them, with BIC_ESP
    *_esp.bi) continue ;;
    *_windows.bi | *_linux.bi | *_darwin.bi) [ "${f%_"$hostos".bi}" != "$f" ] || continue ;;
  esac
  dir=$(dirname "$f")
  name=$(basename "$f")
  # a program that picks its own allocator with an @allocator struct can't
  # also take --allocator (bic refuses the pair), so that flag is dropped
  args=("$@")
  if grep -q '^[[:space:]]*@allocator' "$f"; then
    args=()
    for a in "$@"; do case "$a" in --allocator=*) ;; *) args+=("$a") ;; esac; done
  fi
  got=$(mktemp)
  (cd "$dir" && "$bic" run --no-lint ${args[@]+"${args[@]}"} "$name") >"$got" 2>"$got.err"
  rc=$?
  if [ $rc -eq 0 ]; then
    if cmp -s "$got" "$want"; then
      pass=$((pass + 1))
      echo "ok    $f"
    else
      fail=$((fail + 1))
      echo "FAIL  $f: output differs"
      diff "$want" "$got" | head -20
    fi
  else
    fail=$((fail + 1))
    echo "FAIL  $f: exit $rc"
    head -20 "$got.err"
    # the end of its output, which says where it stopped
    lines=$(wc -l <"$got")
    if [ "$lines" -gt 20 ]; then echo "... the last 20 of $lines lines of output:"; fi
    tail -n 20 "$got"
  fi
  rm -f "$got" "$got.err"
done
for f in tests/errors/*.bi; do
  picked "$f" || continue
  # a file with a "// run: bic shader" line is compiled by bic shader, as
  # tests/rt_run.bi does
  if grep -qF "// run: bic shader" "$f"; then
    sd=$(mktemp -d)
    out=$("$bic" shader --no-lint -o "$sd" "$f" 2>&1)
    rc=$?
    rm -rf "$sd"
  else
    out=$("$bic" check --no-lint "$f" 2>&1)
    rc=$?
  fi
  if [ $rc -eq 0 ]; then
    fail=$((fail + 1))
    echo "FAIL  $f: expected a compile error"
    continue
  fi
  ok=1
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    if ! grep -qF -- "$w" <<<"$out"; then
      ok=0
      echo "FAIL  $f: missing error \"$w\""
    fi
  done < <(sed -n 's/.*\/\/ error:[[:space:]]*//p' "$f" | tr -d '\r')
  if [ $ok = 1 ]; then pass=$((pass + 1)); echo "ok    $f"; else fail=$((fail + 1)); fi
done
echo "$pass passed, $fail failed"
if [ -n "$only" ] && [ $((pass + fail)) -eq 0 ]; then
  echo "FAIL  no program matches CHECK_PROGRAMS_ONLY=$only"
  exit 1
fi
[ "$fail" -eq 0 ]
