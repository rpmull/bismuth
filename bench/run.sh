#!/bin/sh
# Builds each benchmark with bic (-O3 --unchecked and default -O2) and with
# gcc -O2, then times them. Usage: bench/run.sh [path/to/bic]
set -e
BIC=${1:-bic}
cd "$(dirname "$0")"
OUT=$(mktemp -d)
for b in fib sieve nbody; do
    $BIC build -O 2 -o "$OUT/$b.bi" $b.bi
    $BIC build -O 3 --unchecked -o "$OUT/$b.bi.unchecked" $b.bi
    gcc -O2 -o "$OUT/$b.c" $b.c -lm
    for v in bi bi.unchecked c; do
        start=$(date +%s.%N)
        "$OUT/$b.$v" > "$OUT/$b.$v.txt"
        end=$(date +%s.%N)
        printf "%-6s %-13s %6.3fs  %s\n" "$b" "$v" "$(echo "$end - $start" | bc)" "$(tr '\n' ' ' < "$OUT/$b.$v.txt")"
    done
done
rm -rf "$OUT"
