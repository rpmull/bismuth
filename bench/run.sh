#!/bin/sh
# Builds each benchmark with bic in each build profile and level (-O0,
# --debug, the default -O2, which --release also is, -O3, --unchecked and
# -Os, and the default with --allocator=bismuth), its C twin with gcc -O0
# and -O2 and its Rust twin with rustc -C opt-level=3 (when rustc is on
# PATH), checks that the outputs match and prints the compile time and the
# best of $RUNS (default 3) run times.
# Usage: bench/run.sh [path/to/bic] [benchmark...]
#   QUICK=1 bench/run.sh   only the default build (with each allocator), gcc -O2 and rustc
#   BASE=old/bic bench/run.sh   also another bic's default build ("base")
set -e
BIC=${1:-bic}
[ $# -gt 0 ] && shift
RUNS=${RUNS:-3}
case "$BIC" in */*) BIC=$(cd "$(dirname "$BIC")" && pwd)/$(basename "$BIC") ;; esac
case "$BASE" in */*) BASE=$(cd "$(dirname "$BASE")" && pwd)/$(basename "$BASE") ;; esac
cd "$(dirname "$0")"
OUT=$(mktemp -d)
now() { date +%s%N; }
BENCHES=${*:-fib sieve nbody mandel sort maps strs trees dispatch sha256 alloc matmul particles spectral raytrace aead udp}
PROFILES='-O0|--debug|default|-O3|--unchecked|-Os|--allocator=bismuth|gcc -O0|gcc -O2|rustc'
[ -n "$QUICK" ] && PROFILES='default|--allocator=bismuth|gcc -O2|rustc'
# BASE=path/to/another/bic adds its default build, to compare compilers
[ -n "$BASE" ] && PROFILES="base|$PROFILES"
command -v rustc >/dev/null 2>&1 || PROFILES=$(echo "$PROFILES" | sed 's/|rustc//')
printf "%-9s %-22s %8s %8s  %s\n" bench profile compile run output
for b in $BENCHES; do
    rm -f "$OUT/$b.want"
    IFS='|'
    for p in $PROFILES; do
        unset IFS
        exe="$OUT/$b.$(echo "$p" | tr -dc 'a-zA-Z0-9')"
        start=$(now)
        case "$p" in
        "gcc "*) gcc ${p#gcc } -o "$exe" $b.c -lm -pthread ;;
        rustc) rustc -C opt-level=3 -o "$exe" $b.rs ;;
        default) $BIC build -o "$exe" $b.bi ;;
        base)
            if ! $BASE build -o "$exe" $b.bi >/dev/null 2>&1; then
                printf "%-9s %-22s %8s %8s  %s\n" $b base - - "(the base bic can't build it)"
                IFS='|'
                continue
            fi ;;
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
        printf "%-9s %-22s %6dms %6dms  %s\n" $b "$p" $ct $best "$(tr '\n' ' ' < "$exe.txt")"
        IFS='|'
    done
    unset IFS
done
rm -rf "$OUT"
