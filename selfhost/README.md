# The self-hosted compiler

`selfhost/` is a Bismuth compiler written in Bismuth: about 7,300 lines that
compile the subset of the language they are written in straight to a static
x86-64 Linux executable. No C compiler, assembler, linker or C library is
involved, and the runtime is Bismuth too. It compiles itself, and the copy
it builds builds a byte-identical copy:

```
           Go bic                stage 1               stage 2
bic.bi ───────────▶ stage 1 ───────────▶ stage 2 ───────────▶ stage 3
                   (Go-built)           (self-built)          == stage 2
```

```bash
selfhost/bootstrap.sh            # builds stages 1-3 into selfhost/out/ and compares 2 and 3
go test ./tests -run SelfHost    # the bootstrap, plus every program in testdata/ through both stages
```

To compile your own program (x86-64 Linux):

```bash
selfhost/out/stage2 -o hello hello.bi     # optimized
selfhost/out/stage2 -O0 -o hello hello.bi # without the IR optimizer
selfhost/out/stage2 --ir hello.bi         # print the optimized IR
```

## The language it compiles

It accepts the subset of Bismuth it is written in, with the same meaning as
`bic`: every program in `testdata/` prints the same output under both
compilers, which the tests check.

- **Declarations:** `import` of sibling modules (`import util;`, and dotted
  ones from subdirectories, `import geo.shapes;`), `std.io.fs` and `std.os`;
  `const`, `struct` (fields with defaults, methods in the body), `impl`
  blocks, plain `enum`s, functions.
- **Types:** `int`, `u8`, `bool`, `str`, `StrBuf`, `List<T>` (nested freely),
  structs and enums.
- **Parameters:** by copy, `ref` and `view`, for receivers (`self`,
  `ref self`, `view self`) too; `ref` at the call site.
- **Statements and expressions:** `let`, `var`, assignment and compound
  assignment, `if`/`else` (also as expressions), `while`, `for i in a..b`,
  `for i in a..=b`, `for x in list`, `break`, `continue`, `return`, block
  values, `match` on integers, ranges, strings, bools and enum variants (with
  `|` and `_`), integer and bitwise arithmetic, string interpolation, struct
  literals, list literals and `List<T>.withCapacity(n)`.
- **Library:** `print`, `eprint`, `panic`, `int(x)`, `u8(x)`, `str.len`,
  `byteAt`, `sub`, `isEmpty`, `==`; `List.len`, `push`, `clear`,
  `truncate`, `isEmpty`, indexing; `StrBuf.new`, `write`, `writeByte`, `str`,
  `len`, `clear`; `os.args`, `os.exit`; `fs.readText(p).or(...)`,
  `fs.writeBytes(p, bytes).expect(...)`, `fs.exists`, `fs.setExecutable`.

Anything else (floats, nullables, results beyond those calls, generics,
lambdas, enums with data, `defer`, threads, C interop) is a compile error
that names the construct, for example
`fib.bi:1:29: error: '?' is not supported`.

## How it works

| File | Part |
|---|---|
| `lexer.bi` | tokens as parallel lists (kind, start, end, value) |
| `parser.bi`, `ast.bi` | recursive descent into a tree stored as parallel lists; interpolations are parsed by sub-parsers |
| `gen.bi` | name resolution, type checking and lowering to IR, with value semantics, ownership and drops; generates copy, drop, truncate and enum-name glue per type |
| `ir.bi` | the IR: basic blocks over virtual registers |
| `opt.bi` | the optimizer, and the IR printer |
| `cg.bi` | liveness, linear-scan register allocation, instruction selection |
| `x86.bi` | the x86-64 encoder |
| `elf.bi` | the ELF writer, with a symbol table for profilers |
| `rt.bi` | the runtime, as Bismuth source |
| `bic.bi` | the driver |

**Values.** Every value is 8 bytes. Scalars are themselves; a `str` points to
its length and bytes (with a NUL after them, for system calls); a `List` or
`StrBuf` points to a `[data, len, cap]` header; a struct points to its
fields, 8 bytes each. Copies follow Bismuth's value semantics: a value read
from a place (a variable, field or element) is cloned when it has to become
owned (a `let`, a by-copy argument, a field initializer, an assignment),
while results of calls and literals are owned already. A `view` or `ref` of
a struct or list passes its pointer; a `ref` of a scalar passes the address
of its variable, field or element, which lives in a stack slot when its
address is taken. An assignment evaluates its right-hand side before the
place, so a right-hand side that grows a list cannot leave the place
pointing into the list's old buffer.

**Ownership.** Owned locals are dropped when their scope ends, on every exit
(`return`, `break`, `continue`); a block's own local used as its value is
moved out instead. Assignment drops what it overwrites, `truncate` and
`clear` drop the removed elements, and temporaries passed to `view`
parameters or left unused by an expression statement are dropped after use.
Strings are shared without counts and never freed. Memory comes from a
power-of-two size-class allocator with free lists, over 64 MB chunks from
`mmap`.

**Runtime.** `rt.bi` holds Bismuth source in a raw string, compiled into
every program by this compiler only. It runs on Linux system calls and uses
intrinsics only the runtime may call (`__load`, `__store`, their byte forms,
`__syscall`, `__global`, `__bits`); its strings are written between
backticks, since the source sits in a raw string. The entry code calls
`init` with the initial stack pointer (for `os.args`), then `main`, then
`exit(0)`.

**Optimizer** (`-O0` turns it off). Most IR registers are assigned once (the
temporaries lowering makes, and `let` bindings), and the passes rely on
that: copy propagation, constant folding and algebraic simplification
(`x * 2^k` becomes a shift), branch folding, local value numbering (repeated
arithmetic and loads in a block reuse the first result, and a store
forwards its value to later loads of the address until memory may change),
dead-code elimination by worklist, jump threading, block merging, and
inlining of small functions (one level per round, two rounds, within a
growth budget per caller), with compaction of each function's instruction
and register numbering after every round. Functions no call reaches are
dropped from the output.

**Code generation.** Liveness bitsets cover only the registers that live
across blocks; the rest get their live intervals from instruction
positions. Linear-scan allocation over RSI, RDI, R8-R10 (caller-saved) and
RBX, R12-R15 (callee-saved) puts values live across a call in callee-saved
registers or spills them; calls to the runtime's panics and `exit` never
return, so they do not count. Constants, data addresses and stack-slot
addresses are rematerialized at each use instead of holding a register.
Parameters stay in the register they arrive in when they can, and argument
moves are solved as parallel moves (with `xchg` for swaps). Instruction
selection fuses compares into branches, uses immediate and memory operands,
`test` for comparisons with zero, and scaled-index addressing for list
elements (`mov (%r9,%rsi,8),%r9`). Calls pass six arguments in RDI, RSI,
RDX, RCX, R8 and R9 and the rest on the stack, and return in RAX.

## Measurements

On an x86-64 Linux container (wall time, best of several runs):

| | built by the Go `bic -O2` (stage 1) | built by itself (stage 2) |
|---|---|---|
| compile `bic.bi`, optimized | 0.19 s, 19 MB | 0.28 s, 27 MB |
| compile `bic.bi`, `-O0` | 0.035 s, 13 MB | 0.044 s, 15 MB |
| executable size | 473 KB (dynamically linked) | 729 KB (static) |
| `bench/sieve.bi` | 0.40 s | 0.46 s |
| `hello.bi` executable | 24.5 KB | 9.8 KB |

Before it freed memory, the self-built compiler needed 311 MB to compile
itself.

## Bugs found on the way

Bootstrapping exercises both compilers on the same 7,300 lines, and turned
up a bug in `bic`: a local used as the value of an `if`-expression branch is
moved out even when it is used afterwards
([#71](https://git.philab.io/ryan/bismuth/issues/71)). This compiler copies
such a local instead, and its own source avoids the pattern so both
compilers agree on it.
