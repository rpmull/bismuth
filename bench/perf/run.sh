#!/usr/bin/env bash
# The performance gate: builds each benchmark with bic at -O1 and at -O2
# (and with a base bic, such as main's, when BASE is set), its C source
# with gcc -O2 and clang -O2 where it has one, checks that every build
# prints the same, times each on one pinned core and fails when
#
#   - bic -O2 is slower than bic -O1                      (o2-vs-o1)
#   - bic is slower than the base bic at the same level   (o1-vs-base, o2-vs-base)
#   - bic is slower than gcc -O2                          (o1-vs-gcc, o2-vs-gcc)
#
# "Slower" is by more than TOL percent (default 3) in both the minimum and
# the median of RUNS runs (default 5), so that one noisy run doesn't fail
# it. The checks that are known to fail today are listed in
# bench/perf/known, one "benchmark check" a line: those are reported and
# don't fail the gate, and a line whose check passes is reported so that it
# can be taken out (STRICT=1 fails on one). clang is timed for the table
# only.
#
# Usage: bench/perf/run.sh path/to/bic [benchmark...]
#   BASE=path/to/base/bic   also build with this bic and gate against it
#   RUNS=5                  runs of each build (the compiler benchmark: at most 3)
#   TOL=3                   percent a build may be slower before it fails
#   CPU=n                   the core to pin to (default: the last one online)
#   OUT=file.tsv            also write "benchmark build min_us median_us" lines
#   KEEP=dir                work in dir and keep it (default: a temporary one)
#   GATE=0                  report only; never fail on timings
#
# The benchmarks: the twins in bench/ (Bismuth and C), the std programs in
# bench/perf (JSON, regex, deflate, SQLite), a generated state machine,
# QuickJS (bench/quickjs: C translated by bic c2bi, and the same
# preprocessed C built natively) running bench.js and fib(30), and bic
# compiling itself.
set -uo pipefail
[ $# -ge 1 ] || { sed -n '2,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2; }
abs() { case "$1" in /*) echo "$1" ;; *) echo "$PWD/$1" ;; esac; }
BIC=$(abs "$1")
shift
BASE=${BASE:-}
[ -n "$BASE" ] && BASE=$(abs "$BASE")
RUNS=${RUNS:-5}
TOL=${TOL:-3}
GATE=${GATE:-1}
STRICT=${STRICT:-0}
root=$(cd "$(dirname "$0")/../.." && pwd)
here=$root/bench/perf
OUT=${OUT:-}
[ -n "$OUT" ] && OUT=$(abs "$OUT") && : > "$OUT"
if [ -n "${KEEP:-}" ]; then
  work=$(abs "$KEEP")
  mkdir -p "$work"
else
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
fi
TWINS="fib sieve nbody mandel sort maps strs trees dispatch sha256 alloc matmul particles spectral raytrace aead"
STD="json regex deflate sqlite"
ALL="$TWINS $STD statemachine quickjs-bench quickjs-fib selfbuild"
BENCHES=${*:-$ALL}
for b in $BENCHES; do
  case " $ALL " in *" $b "*) ;; *) echo "perf: no benchmark named $b (have: $ALL)" >&2; exit 2 ;; esac
done

pin=()
if command -v taskset >/dev/null 2>&1; then
  CPU=${CPU:-$(taskset -cp $$ 2>/dev/null | sed 's/.*[:,-] *//')}
  [ -n "$CPU" ] && pin=(taskset -c "$CPU")
fi
have_gcc=0 have_clang=0
command -v gcc >/dev/null 2>&1 && have_gcc=1
command -v clang >/dev/null 2>&1 && have_clang=1

echo "bic:   $("$BIC" version 2>/dev/null | head -1) ($BIC)"
[ -n "$BASE" ] && echo "base:  $("$BASE" version 2>/dev/null | head -1) ($BASE)"
[ $have_gcc = 1 ] && echo "gcc:   $(gcc --version | head -1)"
[ $have_clang = 1 ] && echo "clang: $(clang --version | head -1)"
echo "runs:  $RUNS, pinned to core ${CPU:-(not pinned: no taskset)}, tolerance $TOL%"
echo

# ---- builds ---------------------------------------------------------------
# Each build_* leaves executables named $work/<bench>.<build>, <build> one
# of o1 o2 base1 base2 gcc clang; a build that can't be made is left out
# (and said so), except bic's own -O1 and -O2, which must build.
fails=0
note() { echo "  note: $*"; }
die_build() { echo "FAIL  $1: $2" >&2; fails=$((fails + 1)); }

# bic_build BENCH SOURCE [flags...]: the four bic builds of one program
bic_build() {
  local b=$1 src=$2 dir
  shift 2
  dir=$(dirname "$src")
  for lv in 1 2; do
    (cd "$dir" && "$BIC" build --no-lint -O$lv "$@" -o "$work/$b.o$lv" "$(basename "$src")") >"$work/$b.o$lv.log" 2>&1 \
      || { die_build "$b" "bic -O$lv doesn't build it"; tail -5 "$work/$b.o$lv.log" >&2; }
    if [ -n "$BASE" ]; then
      (cd "$dir" && "$BASE" build --no-lint -O$lv "$@" -o "$work/$b.base$lv" "$(basename "$src")") >"$work/$b.base$lv.log" 2>&1 \
        || { rm -f "$work/$b.base$lv"; note "$b: the base bic can't build it at -O$lv"; }
    fi
  done
}

# c_build BENCH "sources and flags": gcc -O2 and clang -O2
c_build() {
  local b=$1
  shift
  [ $have_gcc = 1 ] && { gcc -O2 -w -o "$work/$b.gcc" "$@" >"$work/$b.gcc.log" 2>&1 || { rm -f "$work/$b.gcc"; note "$b: gcc can't build it"; }; }
  [ $have_clang = 1 ] && { clang -O2 -w -o "$work/$b.clang" "$@" >"$work/$b.clang.log" 2>&1 || { rm -f "$work/$b.clang"; note "$b: clang can't build it"; }; }
  return 0
}

build_twin() { bic_build "$1" "$root/bench/$1.bi"; c_build "$1" "$root/bench/$1.c" -lm -pthread; }
build_std() { bic_build "$1" "$here/$1.bi"; }

build_statemachine() {
  STEPS=${STEPS:-100000000} sh "$here/gen-statemachine.sh" "$work/statemachine.bi" "$work/statemachine.c"
  bic_build statemachine "$work/statemachine.bi"
  c_build statemachine -fwrapv "$work/statemachine.c"
}

# QuickJS: each C file is preprocessed once against bic's own libc headers;
# bic c2bi translates those files to one Bismuth module (the base bic makes
# its own translation), and gcc and clang compile the same files, one at a
# time, with shim.c for the helpers those headers name.
quickjs_built=0
build_quickjs() {
  [ $quickjs_built = 1 ] && return
  quickjs_built=1
  local q=$root/bench/quickjs d=$work/quickjs f lv cc
  local cpp=cc
  command -v cc >/dev/null 2>&1 || cpp=gcc
  mkdir -p "$d"
  local srcs="quickjs libregexp libunicode cutils libbf qjsmain"
  for f in $srcs; do
    local src=$q/c/$f.c
    [ $f = qjsmain ] && src=$q/qjsmain.c
    $cpp -E -nostdinc -I "$root/compiler/mc/include" -I "$q/c" -D_GNU_SOURCE -DEMSCRIPTEN '-DCONFIG_VERSION="2024-01-13"' "$src" -o "$d/$f.i" \
      || { die_build quickjs "cannot preprocess $f.c"; return; }
  done
  local is=()
  for f in $srcs; do is+=("$d/$f.i"); done
  "$BIC" c2bi "${is[@]}" -o "$d/qjs.bi" --report "$d/report.md" >"$d/c2bi.log" 2>&1 || { die_build quickjs "bic c2bi fails"; tail -5 "$d/c2bi.log" >&2; return; }
  for lv in 1 2; do
    (cd "$d" && "$BIC" build --no-lint -O$lv -o "$work/quickjs.o$lv" qjs.bi) >"$d/o$lv.log" 2>&1 \
      || { die_build quickjs "bic -O$lv doesn't build it"; tail -5 "$d/o$lv.log" >&2; }
  done
  if [ -n "$BASE" ]; then
    mkdir -p "$d/base"
    if "$BASE" c2bi "${is[@]}" -o "$d/base/qjs.bi" --report "$d/base/report.md" >"$d/base/c2bi.log" 2>&1; then
      for lv in 1 2; do
        (cd "$d/base" && "$BASE" build --no-lint -O$lv -o "$work/quickjs.base$lv" qjs.bi) >"$d/base/o$lv.log" 2>&1 \
          || { rm -f "$work/quickjs.base$lv"; note "quickjs: the base bic can't build it at -O$lv"; }
      done
    else
      note "quickjs: the base bic can't translate it"
    fi
  fi
  for cc in gcc clang; do
    command -v $cc >/dev/null 2>&1 || continue
    mkdir -p "$d/$cc"
    local ok=1 pids=()
    for f in $srcs; do
      $cc -O2 -w -c "$d/$f.i" -o "$d/$cc/$f.o" >"$d/$cc/$f.log" 2>&1 &
      pids+=($!)
    done
    for f in "${pids[@]}"; do wait "$f" || ok=0; done
    $cc -O2 -w -c "$q/shim.c" -o "$d/$cc/shim.o" || ok=0
    if [ $ok = 1 ] && $cc -o "$work/quickjs.$cc" "$d/$cc"/*.o -lm; then :; else rm -f "$work/quickjs.$cc"; note "quickjs: $cc can't build it"; fi
  done
}

# bic compiling itself: the compiler in this tree, built by bic at -O1 and
# -O2 (and by the base bic), each timed building that compiler at -O1.
build_selfbuild() {
  local lv
  for lv in 1 2; do
    bash "$root/compiler/build.sh" "$BIC" "$work/selfbuild.o$lv" 0.1.9999 -O$lv --allocator=bismuth >"$work/selfbuild.o$lv.log" 2>&1 \
      || { die_build selfbuild "bic -O$lv doesn't build the compiler"; tail -5 "$work/selfbuild.o$lv.log" >&2; }
    if [ -n "$BASE" ]; then
      bash "$root/compiler/build.sh" "$BASE" "$work/selfbuild.base$lv" 0.1.9999 -O$lv --allocator=bismuth >"$work/selfbuild.base$lv.log" 2>&1 \
        || { rm -f "$work/selfbuild.base$lv"; note "selfbuild: the base bic can't build this compiler at -O$lv"; }
    fi
  done
}

# run_cmd BENCH EXE: runs one build of a benchmark, its output on stdout
run_cmd() {
  case $1 in
    quickjs-bench) "${pin[@]}" "$2" "$root/bench/quickjs/bench.js" 2>/dev/null ;;
    quickjs-fib) "${pin[@]}" "$2" "$root/bench/quickjs/fib.js" ;;
    selfbuild)
      (cd "$root/compiler" && "${pin[@]}" "$2" build --no-lint -O1 -o "$work/selfbuild.out" driver.bi) >/dev/null 2>&1 \
        && sha256sum < "$work/selfbuild.out" ;;
    *) "${pin[@]}" "$2" ;;
  esac
}

# ---- timing ---------------------------------------------------------------
median() { sort -n | awk '{ a[NR] = $1 } END { if (NR % 2) print a[(NR + 1) / 2]; else print int((a[NR / 2] + a[NR / 2 + 1]) / 2) }'; }
ms() { awk -v u="$1" 'BEGIN { printf "%.1f", u / 1000 }'; }
# slower A_MIN A_MED B_MIN B_MED: is A slower than B by more than TOL% in both?
slower() { awk -v a="$1" -v am="$2" -v b="$3" -v bm="$4" -v t="$TOL" 'BEGIN { exit !(a > b * (1 + t / 100) && am > bm * (1 + t / 100)) }'; }
pct() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%+.0f%%", (a / b - 1) * 100 }'; }
known() { [ -f "$here/known" ] && grep -qE "^$1[[:space:]]+$2([[:space:]]|\$)" "$here/known"; }

declare -A MIN MED
gatefail=0 knownfail=0 fixed=0
check() { # check BENCH NAME A B LABEL: A must not be slower than B
  local b=$1 name=$2 a=$3 ref=$4
  [ -n "${MIN[$b.$a]:-}" ] && [ -n "${MIN[$b.$ref]:-}" ] || return 0
  if slower "${MIN[$b.$a]}" "${MED[$b.$a]}" "${MIN[$b.$ref]}" "${MED[$b.$ref]}"; then
    if known "$b" "$name"; then
      knownfail=$((knownfail + 1))
      echo "  known $name: $5 (min $(pct "${MIN[$b.$a]}" "${MIN[$b.$ref]}"), median $(pct "${MED[$b.$a]}" "${MED[$b.$ref]}"))"
    else
      gatefail=$((gatefail + 1))
      echo "  FAIL  $name: $5 (min $(pct "${MIN[$b.$a]}" "${MIN[$b.$ref]}"), median $(pct "${MED[$b.$a]}" "${MED[$b.$ref]}"))"
    fi
  elif known "$b" "$name"; then
    fixed=$((fixed + 1))
    echo "  fixed $name: passes now; take \"$b $name\" out of bench/perf/known"
  fi
}

printf "%-14s %-7s %10s %10s  %s\n" benchmark build min median "vs gcc -O2 (min)"
for b in $BENCHES; do
  case " $TWINS " in *" $b "*) build_twin "$b" ;; esac
  case " $STD " in *" $b "*) build_std "$b" ;; esac
  case $b in
    statemachine) build_statemachine ;;
    quickjs-*) build_quickjs ;;
    selfbuild) build_selfbuild ;;
  esac
  stem=$b
  case $b in quickjs-*) stem=quickjs ;; esac
  variants=()
  for v in o1 o2 base1 base2 gcc clang; do [ -x "$work/$stem.$v" ] && variants+=($v); done
  [ -x "$work/$stem.o1" ] && [ -x "$work/$stem.o2" ] || continue
  runs=$RUNS
  [ $b = selfbuild ] && [ "$runs" -gt 3 ] && runs=3
  # the runs are interleaved, so that a slow spell on the host touches
  # every build alike
  ok=1
  for v in "${variants[@]}"; do : > "$work/$b.$v.times"; done
  for ((r = 0; r < runs && ok; r++)); do
    for v in "${variants[@]}"; do
      start=${EPOCHREALTIME/./}
      run_cmd "$b" "$work/$stem.$v" > "$work/$b.$v.txt"
      rc=$?
      echo $((${EPOCHREALTIME/./} - start)) >> "$work/$b.$v.times"
      if [ $rc -ne 0 ]; then die_build "$b" "the $v build exits with $rc"; ok=0; break; fi
      if [ $v = o1 ]; then
        [ $r -gt 0 ] && ! cmp -s "$work/$b.o1.txt" "$work/$b.want" && { die_build "$b" "the o1 build's output changes between runs"; ok=0; break; }
        cp "$work/$b.o1.txt" "$work/$b.want"
      elif ! cmp -s "$work/$b.$v.txt" "$work/$b.want"; then
        die_build "$b" "the $v build's output differs from the o1 build's"
        diff "$work/$b.want" "$work/$b.$v.txt" | head -6 >&2
        ok=0
        break
      fi
    done
  done
  [ $ok = 1 ] || continue
  for v in "${variants[@]}"; do
    MIN[$b.$v]=$(sort -n "$work/$b.$v.times" | head -1)
    MED[$b.$v]=$(median < "$work/$b.$v.times")
  done
  for v in "${variants[@]}"; do
    vs=
    case $v in o1 | o2 | base1 | base2 | clang) [ -n "${MIN[$b.gcc]:-}" ] && vs=$(awk -v a="${MIN[$b.$v]}" -v g="${MIN[$b.gcc]}" 'BEGIN { printf "%.2fx", a / g }') ;; esac
    printf "%-14s %-7s %8sms %8sms  %s\n" "$b" "$v" "$(ms "${MIN[$b.$v]}")" "$(ms "${MED[$b.$v]}")" "$vs"
    [ -n "$OUT" ] && printf "%s\t%s\t%s\t%s\n" "$b" "$v" "${MIN[$b.$v]}" "${MED[$b.$v]}" >> "$OUT"
  done
  check "$b" o2-vs-o1 o2 o1 "bic -O2 is slower than bic -O1"
  check "$b" o1-vs-base o1 base1 "bic -O1 is slower than the base bic's -O1"
  check "$b" o2-vs-base o2 base2 "bic -O2 is slower than the base bic's -O2"
  check "$b" o1-vs-gcc o1 gcc "bic -O1 is slower than gcc -O2"
  check "$b" o2-vs-gcc o2 gcc "bic -O2 is slower than gcc -O2"
done

# ---- summary --------------------------------------------------------------
echo
for lv in o1 o2; do
  n=0 wins=0 logsum=0
  for b in $BENCHES; do
    [ -n "${MIN[$b.$lv]:-}" ] && [ -n "${MIN[$b.gcc]:-}" ] || continue
    n=$((n + 1))
    [ "${MIN[$b.$lv]}" -le "${MIN[$b.gcc]}" ] && wins=$((wins + 1))
    logsum=$(awk -v s="$logsum" -v a="${MIN[$b.$lv]}" -v g="${MIN[$b.gcc]}" 'BEGIN { printf "%.6f", s + log(a / g) }')
  done
  [ $n -gt 0 ] && echo "bic -O${lv#o} against gcc -O2: faster on $wins of $n, geometric mean $(awk -v s="$logsum" -v n="$n" 'BEGIN { printf "%.2f", exp(s / n) }')x gcc's time"
done
echo "gate: $gatefail failed, $knownfail known to fail (bench/perf/known), $fixed fixed, $fails broken"
[ $fails -gt 0 ] && exit 1
[ "$GATE" = 1 ] && [ $gatefail -gt 0 ] && exit 1
[ "$STRICT" = 1 ] && [ $fixed -gt 0 ] && exit 1
exit 0
