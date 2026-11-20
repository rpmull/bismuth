# Go bic vs the self-hosted compiler

`run.sh` builds each benchmark five ways and times the best of five runs:
the C twin with `gcc -O2`, the Rust twin with `rustc -C opt-level=3` (the
same twins `bench/run.sh` uses), the original `bench/<name>.bi` with the Go
`bic`, and the port in this directory with both the Go `bic` and the
self-hosted compiler (`selfhost/`, built by itself). Every build must print
what the C twin prints.

```bash
bench/selfhost/run.sh path/to/bic [path/to/self-hosted-bic] [benchmark...]
```

The ports exist because the self-hosted compiler takes only the subset of
the language it is written in: `fib` uses an `if` for `?:`, `sort` a written-out
quicksort over a wrapping `int` instead of `u64` and `List.sort`, `maps` the
open-addressing map of `maps.c` instead of `Map`, `strs` written-out
`endsWith` and `split`, `trees` children owned in a `List` instead of
`Shared`, `dispatch` a `match` on a kind instead of virtual methods, and
`sha256` SHA-256 over masked `int`s instead of `std.crypto`. `nbody` and
`mandel` need floats, which the subset lacks.

## Results

x86-64 Linux container, 4 cores, gcc 13.3, rustc 1.97; best of two
`run.sh` runs, milliseconds.

| bench | gcc -O2 | rustc | bic, original | bic, port | self-hosted, port | self-hosted / bic (port) |
|---|---:|---:|---:|---:|---:|---:|
| fib | 15 | 25 | 18 | 17 | 60 | 3.5x |
| sieve | 316 | 327 | 336 | 301 | 419 | 1.4x |
| sort | 751 | 132 | 189 | 507 | 630 | 1.2x |
| maps | 268 | 409 | 294 | 419 | 540 | 1.3x |
| strs | 63 | 73 | 59 | 51 | 155 | 3.0x |
| trees | 114 | 121 | 110 | 208 | 292 | 1.4x |
| dispatch | 59 | 35 | 28 | 27 | 44 | 1.6x |
| sha256 | 243 | 254 | 211 | 481 | 681 | 1.4x |
| **geometric mean vs gcc -O2** | 1.00 | | | 1.05 | 1.82 | 1.7x |

Compile times: the self-hosted compiler takes 4 to 11 ms per benchmark,
the Go `bic` 90 to 160 ms (450 ms for the original `sha256`, which pulls in
`std.crypto`), gcc 45 to 120 ms and rustc 100 to 300 ms.

Where the self-hosted compiler loses most: `fib` is call overhead (every
call sets up a frame and saves the callee-saved registers it uses; `bic`
inlines and specializes the recursion), and `strs` is string building
(each interpolation is several runtime calls and allocations, where `bic`
formats in place). On loops over lists (`sieve`, `sort`, `maps`, `sha256`)
it is 1.2 to 1.4 times slower than `bic`, from its simpler optimizer:
no loop-invariant code motion or bounds-check elimination, and live ranges
without holes for the register allocator.
