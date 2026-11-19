# bic internals

```
.bi source ──lexer/parser──▶ AST ──checker──▶ typed AST ──lowering──▶ Bismuth IR
                                                                         │
    ELF / PE / Mach-O executable ◀──x86-64 backend◀──optimizer◀───┘
```

## Frontend (`compiler/*.go`)

- **Lexer/parser**: newline-insensitive, `;`-terminated grammar from the spec.
  String interpolation is parsed at lex time (`"{expr:spec}"`). Generic `<`
  is disambiguated by speculative parsing (`List<int>()`, `a < b`), and
  `>>` is two adjacent `>` tokens, so `List<List<T>>` needs no spaces.
- **Checker**: bidirectional local inference (literals adapt to the expected
  type; there are no implicit conversions otherwise), monomorphized
  generics (each instantiation is checked separately after cloning the
  generic body), overloaded methods (`vec3.new(f32)` / `vec3.new(f32, f32,
  f32)`), operator methods (`opAdd`, `opMul`, `opRMul`, `opNeg`, `opCmp`),
  smart-pointer `deref`, flow-sensitive null narrowing (`if x != null`,
  `if x == null { return; }`), match exhaustiveness, `ref` checks at call
  sites, the `parallel for` independence rule, and the iteration protocol
  (`len` + `slot` for indexable collections, `next` for iterators).
- **C headers** (`cimport.go`, `bindgen.go`): the header is preprocessed
  with `cc -E` and the target's OS macros (`CTargetFlags`), and the
  declarations (functions, structs, unions, enums, typedefs) are parsed
  with the file each came from, from the line markers. C types are
  mapped with the target's sizes (`long` is 4 bytes on Windows).
  `bic bindgen` writes the declarations from the header's own directory as
  Bismuth source (`Bindgen`). `import c` uses them directly, and evaluates
  macros it can't read (`#define RED (Color){...}`) by compiling a small
  probe once at import time. Without a C compiler, `import c` reports how to
  generate bindings instead. See [c-interop.md](c-interop.md).

## Lowering (`compiler/lower*.go`)

Every Bismuth type is either a scalar (an SSA value) or an aggregate that
lives in memory and is handled by address. Each expression result is either
*owned* (a fresh value the consumer moves or drops) or *borrowed* (an
address of an existing place). Copies happen only when a borrowed value
must become owned, through generated copy glue (string refcount
increments, user `clone` hooks). Drops and `defer`s run at scope exit on
every path, including early `return`, `break`, `continue` and `?`. Early
exits from the middle of an expression jump through per-statement cleanup
stubs. Returning a local moves it.

Generated per-type glue: `drop`, `copy`, `eq`, `hash`, `fmt` (interpolation),
`bytes`/`frombytes` (packed structs with byte order) and `enc`/`dec` (the
binary wire format).

Bounds checks are emitted in one canonical shape (`ICmp uge i, n` → a
no-return `panicIndex` block) so the optimizer can prove them away.

## IR (`compiler/ir`)

SSA over `i1 i8 i16 i32 i64 f32 f64 ptr`, with explicit memory (`Alloca`,
`Load`, `Store`, `PtrAdd`, `Memcpy`), calls with SysV C-ABI annotations for
struct-by-value arguments and returns, and atomics. The package has a text
printer and parser, a verifier, dominator and loop analyses, and an
interpreter (`bic run --interp`) that serves as the oracle for optimizer
tests.

## Optimizer (`compiler/opt`)

`-O 1` runs per-function cleanups (simplifycfg, SROA, mem2reg, instcombine,
SCCP, GVN, DSE, DCE). `-O 2` (default) adds global optimization, bottom-up
cost-model inlining, devirtualization of closure calls, loop simplification,
LICM, rotation, full unrolling of short loops, strength reduction,
bounds-check elimination, if-conversion, switch formation and tail-recursion
elimination, iterated to a fixed point. `-O 3` raises inlining and unrolling
budgets. Every pass is checked by the IR verifier and a differential fuzzer
that runs random programs through the interpreter before and after
optimization.

## Backend (`compiler/x86`, `compiler/elf`, `compiler/pe`, `compiler/macho`, `compiler/backend`)

Instruction selection fuses compares into branches and `cmov`s, folds
loads, immediates and address arithmetic into x86 operands, uses `lea` and
magic-number division, emits jump tables for dense switches and inlines
small memory copies. Registers are assigned by iterated register coalescing
(George & Appel) with loop-depth-weighted spill costs. The ELF writer emits a
PIE executable with its own `_start`, imports through the GOT (`BIND_NOW`,
RELRO) and a symbol table for profilers. Calls between Bismuth functions
follow the SysV x86-64 ABI on every OS, including struct-by-value C calls
in both directions on Linux and macOS.

### Targets

`backend.Options.OS` picks the executable format; all three share the
code generator and differ only in the C calling convention and the writer,
which takes the same `elf.Program` (code, data, relocations, symbols):

| Target | Writer | C calls | Notes |
|---|---|---|---|
| `linux` | `compiler/elf` | SysV | PIE, `_start` calls `__libc_start_main`, links `libc.so.6`/`libm.so.6` |
| `windows` | `compiler/pe` | Microsoft x64 (`win64.go`) | PE32+ console image, ASLR with base relocations, imports from `ucrtbase.dll` (the Universal C Runtime) and the DLLs `@link` names; the IAT is the GOT; an entry stub calls `main` then ucrt's `exit`; stack probes for frames of 4 KB and more; 8 MB main stack |
| `darwin` | `compiler/macho` | SysV | x86-64 Mach-O PIE, `LC_MAIN` (dyld calls `main`), imports bound from `libSystem` through `__DATA_CONST,__got` with `LC_DYLD_INFO` opcodes, ad-hoc SHA-256 code signature; Apple Silicon runs it through Rosetta 2 |

On Windows only the boundary with C changes: calls to C pass arguments in
RCX, RDX, R8, R9 / XMM0-3 by position above a 32-byte home area, structs of
1, 2, 4 or 8 bytes as integers and others by reference to a copy, and
functions C calls (`main` and `export c fn`s, such as thread entry points)
also preserve RDI, RSI and XMM6-15.

The standard library has per-OS files picked by suffix (`std/embed.go`):
`name_linux.bi`, `name_darwin.bi`, `name_windows.bi`, and `name_unix.bi`
for both Linux and macOS. They hold what differs: raw I/O, errno, threads,
locks and condition variables, clocks, sleeping, task-local storage, file
flags and directory listing, and socket numbers and layouts. User
modules can do the same: when `m.bi` is missing, `import m` loads
`m_<os>.bi`, else `m_unix.bi` on Linux and macOS.

An `extern c fn` names its library with `@link("gfx")`, and `import c`
with `link "gfx"`. A name without an extension becomes the target's file
(`ir.LibFile`): `libgfx.so` on Linux, with DT_RUNPATH `$ORIGIN` so the
executable finds it beside itself, `gfx.dll` on Windows (the DLL each
function is imported from), and `libgfx.dylib` on macOS.

## Performance

`bench/run.sh` builds each benchmark with bic and its C twin with
`gcc -O2` and checks that the outputs match (x86-64, this session's machine):

| benchmark | bic -O2 | bic -O3 --unchecked | gcc -O2 |
|---|---|---|---|
| fib(35), recursive | 0.019 s | 0.018 s | 0.017 s |
| sieve, 50M, `List<bool>` with checked access | 0.56 s | 0.41–0.84 s (noisy) | 0.52 s |
| n-body, `vec3` library math | 0.23 s | 0.21–0.24 s | 0.20 s |

All three are within about 15% of C. Vector math written with library
structs and operator methods compiles to the same register code as
hand-written C, because inlining, SROA (including mixed-width slots),
sret copy elision and scalar promotion remove the temporaries.

The optimizer also has type-based alias analysis behind
`opt.Ctx.TypeBasedAlias`. It is off by default until the frontend formally
guarantees that memory is never reread with a different scalar class
outside `unsafe` punning.

## Status

Implemented: everything in the spec's language sections. That covers types,
ranged/distinct types, generics, copy/ref/view passing, methods, packed
layouts with `comptime assert sizeof/offsetof`, enums/match, results and
nullables with `?`, `?.`, `??`, `!`, `defer`, `unsafe`, closures, `Rc`/`Weak`,
arenas, `spawn`/`await`/`all`/`race`/`timeout`, `parallel for` with chunk/tile
options and reductions, `Atomic`/`Mutex`/`Chan`, interpolated printing with
format specs, TCP/UDP networking, C interop (`extern c fn`, `bic bindgen`,
`import c`) and naming lints.

Platforms: bic runs on Linux, Windows and macOS (x86-64 and arm64) and
builds x86-64 executables for all three (`--target`). On a machine that
can't run them (arm64 Linux) `bic run` uses the IR interpreter. C bindings
generated by `bic bindgen` build anywhere; `import c` needs a C
preprocessor on the build machine.

Not implemented yet:

- **Native arm64 code** (Apple Silicon runs the x86-64 Mach-O through
  Rosetta 2; arm64 Linux interprets).
- **Hot reload** (`@hot` is accepted with a warning and compiles normally).
- **TLS** (`http.get` supports plain `http://` only), reliable/acked UDP and
  `lz4` compression. The options are accepted and documented as reserved.
- Static archives and object files (`link "x.o"`, `"libfoo.a"`): native
  builds link shared libraries only (`@link("foo")`, `link "foo"`), because
  bic does not ship a static linker. Library search paths come with build
  profiles (#8).
- In C bindings: extern variables, bit-fields, unions with named members
  and typed function pointers (see [c-interop.md](c-interop.md#status)).
- Tasks run on their own OS threads. `parallel for` runs on the shared
  pool. Cancellation is cooperative: blocking std operations (sleep,
  channels, sockets) check it.

Design decisions taken where the spec was open:

- Vectors, matrices, `quat`, `Angle`, `Duration`, `Rc`, `Task`, collections
  and all concurrency types are **library types** (`std/core`), built from a
  small native core. This was requested explicitly: nonstandard types and
  functionality belong in the library.
- Untyped float literals default to `float` (`f32`); integer literals to
  `int` (`i64`). Integer arithmetic wraps; conversions `u8(x)` and ranged
  assignments are checked; `T.wrap/clamp/check(x)` are the explicit
  alternatives.
- `--unchecked` removes bounds, division and conversion checks for
  best-case C speed.
