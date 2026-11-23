# Performance

Bismuth is meant for games and engines, so the build you get by default
must already be fast enough to ship. This page has the numbers, the
reasoning behind the build profiles, and advice for writing fast Bismuth.
Source data and methodology: [`docs/compiler.md`](../docs/compiler.md#performance).

## Benchmarks

[`bench/`](../bench) has programs that each have a C twin and a Rust
twin producing identical output; the ten below are from the CI runner. Default `bic` build (`-O2`, bounds and
conversion checks **on**) against `gcc -O2` and `rustc -C opt-level=3`
(also with bounds checks); x86-64 Linux, best of 5, all from one run:

| Benchmark | bic (default) | gcc -O2 | rustc -O3 |
|---|---|---|---|
| fib(35), recursive | **11 ms** | 13 ms | 20 ms |
| sieve, 50M, `List<bool>` with checked access | 255 ms | **249 ms** | 252 ms |
| n-body, `vec3` library math | 208 ms | 211 ms | **153 ms** |
| mandelbrot 1600×1200, f64 | 179 ms | 178 ms | **177 ms** |
| sort 5M random ints | 103 ms | 507 ms (`qsort`) | **73 ms** |
| 2M inserts + 4M lookups, `Map<int, int>` | 206 ms | **177 ms** | 241 ms |
| 2M interpolated strings, split and join | **45 ms** | 49 ms | 63 ms |
| binary trees, 40 × depth 16, `Shared<Node>?` | **62 ms** | 78 ms | 75 ms |
| 20M virtual calls over mixed components | **21 ms** | 107 ms | 94 ms |
| SHA-256 of 64 MB, then 100000 chained hashes (`std.crypto`)* | 191 ms | **188 ms** | 224 ms |

\* From a later run on the same runner, after the x86-64 backend learned to
select `ror` for rotates. The C and Rust twins use portable round loops,
no SHA instructions.

Timings vary by about 10% between runs. **bic is level with or ahead of gcc
on eight of the nine in the main run (the hash map is 16% behind), and
ahead of Rust on five**, with checks enabled.
Rust's lead on n-body comes from LLVM vectorizing the unrolled loops with
`sqrtps`, and on sorting from ipnsort's sorting networks.

On a Raspberry Pi 4 (Cortex-A72), the native arm64 backend is within 5% of
gcc on fib and 12% on the sieve, and furthest behind on n-body
([`docs/arm64.md`](../docs/arm64.md)). Those numbers predate the arm64
operand-folding work and haven't been re-measured on the Pi.

Reproduce them:

```bash
bench/run.sh              # every profile, plus gcc and rustc, checking outputs match
QUICK=1 bench/run.sh      # just the default build against gcc -O2 and rustc -O3
BASE=old/bic QUICK=1 bench/run.sh   # also another bic, to compare compilers
```

## Why it's fast

- **The whole program is one module.** The standard library is Bismuth
  source compiled with your program, so `List.sort`, `Map.get`, `vec3`
  operators and linq adapters are all inlinable.
- **Lambdas are specialized.** A function that receives a lambda
  (`sortBy`, `filter`, `where`) is cloned for that lambda and the lambda is
  inlined, as Rust does with closures. This took sorting from 568 ms to
  150 ms.
- **Library math becomes register code.** Inlining, SROA (scalar
  replacement of aggregates, including mixed-width slots), result-copy
  elision and scalar promotion remove the temporaries in `a + b * dt`, so
  `vec3` code compiles to what hand-written C would.
- **SIMD for vector math.** The SLP vectorizer packs isomorphic float
  operations on adjacent fields (`vec2`, `vec4`, the x and y of `vec3`,
  `mat4 * vec4`, pairs of `f64`) into SSE vectors, with results
  bit-identical to the scalar code.
- **Alias facts from `nocapture`.** Stack slots only passed to functions
  that don't keep the pointer stay in registers, which also lets
  bounds-check elimination remove checks in loops (n-body: 231 → 200 ms).
- **Single-threaded until proven otherwise.** Reference counts and the
  stdout lock are non-atomic until the program starts a second thread.
- **Compact memory.** `Shared<T>?` and `Weak<T>?` are one word (null is the
  zero pointer), and a `Shared` box keeps both counts in one word (binary
  trees: 226 → 143 ms).
- **Fast formatting.** Two-digits-at-a-time integer printing and a direct
  write path (string benchmark: 96 → 57 ms; 2M printed lines: 101 → 56 ms,
  vs 70 ms for C's `printf`).
- **Virtual calls that aren't.** The whole program is compiled at once,
  so a call of a `virtual fn` is direct when no struct that could be
  behind it replaces the method. When a few can, the call compares the
  object's vtable with theirs and calls each method directly, inlined if
  small: 20M calls over a mixed list of components take a fifth of the
  time of C's function-pointer tables or Rust's `dyn` (see the table).
- **Loops with known trip counts.** A loop storing one byte to
  consecutive addresses (filling the sieve's `List<bool>`) becomes a
  `memset`. After n pushes into a list made with room for n, the capacity
  checks are gone and the list's length is known, so the loops that read
  it need no bounds checks.
- **Owned arguments stay private.** A function knows nothing else points
  into the copy of a struct it was given, so moving out of it leaves
  nothing to drop (`new T { }` builds the object straight into its box).
- **Recursive drops in one function.** Dropping a tree of `Shared` nodes
  runs one recursive function, not four glue functions per node.
- **Dead-loop deletion**, an introsort, an open-addressing hash map that
  probes once per insert, and jump tables for dense `match`es.

## Build profiles

| Flags | Optimizer | Frame pointers | Checks | Use |
|---|---|---|---|---|
| *(none)*, `--release` | `-O2` | no | yes | everyday builds and shipping |
| `--debug` | `-Og` (= `-O1`) | yes | yes | stepping in a debugger: no inlining |
| `--unchecked` (with any profile) | as the profile | as the profile | **no** | best-case speed, after measuring |

The reasoning, from measurements:

- **Optimizing is cheap to compile.** A sample program takes 50–70 ms at
  `-O0` and 100–260 ms at `-O2`, so even optimized rebuilds take well under
  a second.
- **Unoptimized code is too slow for games.** n-body runs **13× slower at
  `-O0`** than at `-O2`, because library vectors and collections depend on
  inlining far more than C does. A 5 ms frame would take 65 ms. That's why
  `-O0` can't be the default as it is in gcc.
- **`-O3` doesn't pay.** It compiles 2.7× slower, makes 20% larger
  executables, and runs no faster (the sieve is 16% *slower*). So
  `--release` means `-O2`; it exists so cargo habits work.
- **Checks stay on in release.** `--unchecked` gained nothing measurable on
  the benchmarks, and integer arithmetic wraps by definition, so there are
  no overflow checks to drop. Turning checks off is a separate, explicit
  decision.
- **`-Os`** makes executables about 11% smaller than `-O2` and runs as fast,
  except where it skips recursive inlining. A hello-world executable is
  about 14 KB on Linux and under 6 KB on Windows.

## Writing fast Bismuth

1. **Measure first.** `bic build` is already optimized; profile with
   `perf` (Linux keeps symbols; add `-g` for source lines and frame-pointer stacks) before
   changing code.
2. **Pass big structs as `view`**, not by copy. The compiler warns above
   64 bytes.
3. **Prefer terminal linq operators** (`sum`, `toList`, `each`) to
   `for x in query` in hot loops: pushing is about twice as fast as pulling
   for tiny bodies. Chains of `where`/`select`/`sum` become one loop.
4. **Use arenas for per-frame data.** `Arena.reset()` is O(1) and there's no
   per-object free. Keep arena types plain (no `str`/`List`/`Shared` fields).
5. **Pre-size collections** with `List<T>.withCapacity(n)` when you know the
   size.
6. **Use `parallel for`** for independent per-element work; tune with
   `chunk:` or `tile:` only after profiling.
7. **Packed structs for I/O.** `fromBytes`/`bytes()` don't allocate or
   parse.
8. **`--unchecked`** only for code you've measured to be check-bound, and
   keep a checked build in CI.
9. **Inspect the IR** with `bic ir file.bi` to confirm that a lambda was
   inlined or a check was removed.

## What's not there yet

- **Wider loop vectorization**: counted loops over float lists get a
  vector body, but reductions stay scalar (bit-identical results), the
  vector body is not unrolled or interleaved (arm64 runs it as NEON
  code, as it does std's SIMD types).
- **More arm64 code-generation work**: `ldp`/`stp` for adjacent accesses,
  tail duplication and LSE atomics (magic-number division, `madd` and
  shifted-operand folding and `cbz`/`cbnz` are done).
- **Type-based alias analysis** exists behind a flag and is off until the
  frontend formally guarantees it's safe.
- **Profile-guided optimization** and per-package optimization levels
  (once there are packages).

See the [Roadmap](Roadmap.md).
