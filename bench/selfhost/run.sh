#!/bin/sh
# Compares the Go bic with the self-hosted compiler (selfhost/) on the
# benchmarks, against the same gcc -O2 and rustc -C opt-level=3 twins
# bench/run.sh uses. The self-hosted compiler takes a subset of the
# language, so this directory holds ports of the benchmarks to that subset:
# each is built by both compilers from the same source, and must print
# what the C twin prints. bic's build of the original bench/<name>.bi is
# listed too. nbody and mandel use floats, which the subset lacks.
#
# Usage: bench/selfhost/run.sh [path/to/bic] [path/to/self-hosted bic] [benchmark...]
#   RUNS=5 (default) runs per build; the best time is shown.
# Without a self-hosted compiler, selfhost/bootstrap.sh builds one.
set -e
here=$(cd "$(dirname "$0")" && pwd)
BIC=${1:-bic}
SH=${2:-$here/../../selfhost/out/stage2}
[ $# -gt 0 ] && shift
[ $# -gt 0 ] && shift
RUNS=${RUNS:-5}
case "$BIC" in */*) BIC=$(cd "$(dirname "$BIC")" && pwd)/$(basename "$BIC") ;; esac
if [ ! -x "$SH" ]; then "$here/../../selfhost/bootstrap.sh" >/dev/null; fi
SH=$(cd "$(dirname "$SH")" && pwd)/$(basename "$SH")
cd "$here"
OUT=$(mktemp -d)
now() { date +%s%N; }
BENCHES=${*:-fib sieve sort maps strs trees dispatch sha256}
PROFILES='gcc -O2|rustc|bic, original|bic, port|self-hosted, port'
command -v rustc >/dev/null 2>&1 || PROFILES=$(echo "$PROFILES" | sed 's/rustc|//')
printf "%-9s %-18s %8s %8s  %s\n" bench build compile run output
for b in $BENCHES; do
    rm -f "$OUT/$b.want"
    IFS='|'
    for p in $PROFILES; do
        unset IFS
        exe="$OUT/$b.$(echo "$p" | tr -dc 'a-zA-Z0-9')"
        start=$(now)
        case "$p" in
        "gcc -O2") gcc -O2 -o "$exe" ../$b.c -lm ;;
        rustc) rustc -C opt-level=3 -o "$exe" ../$b.rs ;;
        "bic, original") $BIC build --no-lint -o "$exe" ../$b.bi ;;
        "bic, port") $BIC build --no-lint -o "$exe" $b.bi ;;
        "self-hosted, port") "$SH" -o "$exe" $b.bi ;;
        esac
        ct=$(( ($(now) - start) / 1000000 ))
        best=
        i=0
        while [ $i -lt "$RUNS" ]; do
            start=$(now)
            "$exe" > "$exe.txt"
            t=$(( ($(now) - start) / 1000000 ))
            if [ -z "$best" ] || [ $t -lt $best ]; then best=$t; fi
            i=$((i + 1))
        done
        if [ -f "$OUT/$b.want" ]; then
            cmp -s "$OUT/$b.want" "$exe.txt" || { echo "$b: $p output differs" >&2; exit 1; }
        else
            cp "$exe.txt" "$OUT/$b.want"
        fi
        printf "%-9s %-18s %6dms %6dms  %s\n" $b "$p" $ct $best "$(tr '\n' ' ' < "$exe.txt" | cut -c1-40)"
        IFS='|'
    done
    unset IFS
done
rm -rf "$OUT"
