#!/bin/sh
# Builds each benchmark with bic in each build profile and level (-O0,
# --debug, the default -O2, which --release also is, -O3, --unchecked and
# -Os) and its C twin with gcc -O0 and -O2, checks that the outputs match
# and prints the compile time and the best of $RUNS (default 3) run times.
# Usage: bench/run.sh [path/to/bic]
set -e
BIC=${1:-bic}
RUNS=${RUNS:-3}
case "$BIC" in */*) BIC=$(cd "$(dirname "$BIC")" && pwd)/$(basename "$BIC") ;; esac
cd "$(dirname "$0")"
OUT=$(mktemp -d)
now() { date +%s%N; }
printf "%-6s %-22s %8s %8s  %s\n" bench profile compile run output
for b in fib sieve nbody; do
    for p in "-O0" "--debug" "default" "-O3" "--unchecked" "-Os" "gcc -O0" "gcc -O2"; do
        exe="$OUT/$b.$(echo "$p" | tr -dc 'a-zA-Z0-9')"
        start=$(now)
        case "$p" in
        "gcc "*) gcc ${p#gcc } -o "$exe" $b.c -lm ;;
        default) $BIC build -o "$exe" $b.bi ;;
        *) $BIC build $p -o "$exe" $b.bi ;;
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
        printf "%-6s %-22s %6dms %6dms  %s\n" $b "$p" $ct $best "$(tr '\n' ' ' < "$exe.txt")"
    done
done
rm -rf "$OUT"
