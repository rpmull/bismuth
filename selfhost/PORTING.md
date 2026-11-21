# Porting the rest of bic to Bismuth

The goal: the self-hosted compiler replaces the Go one. It must compile
everything the Go `bic` compiles (the whole language, the real `std`, every
program in `tests/run`, `samples`, `examples`, `bench`), report the errors
`tests/errors` expects, cover the targets and tools (`fmt`, `lsp`,
`bindgen`, `install`, Windows, macOS, arm64), and level or beat the Go
compiler's speed and its programs' speed. Then it is merged to main and
released.

## Status

The port is faithful: each Go file becomes a Bismuth module with the same
functions and algorithms, so each stage can be tested by comparing its
output with Go's (diagnostics, printed IR before and after optimization,
machine code, executable bytes). `PORTING-CHECKER.md` and
`PORTING-BACKEND.md` fix the conventions.

| Part | Go | Bismuth | State |
|---|---|---|---|
| Lexer, parser | lexer.go, parser.go | lexer.bi, parser.bi | done: all 394 .bi files in the repository parse |
| Checker core | check.go, types.go | checker.bi, types.bi | ported |
| Constants, families, serde, tasks | const.go, check_virtual.go, check_serde.go, tasksafety.go | cconst, cvirt, cserde, ctask | ported |
| Expressions, calls, statements, narrowing | check_expr.go, check_call.go, check_stmt.go, narrow.go | cexpr, ccall, cstmt, cnarrow | ported: diagnostics match Go on all 106 tests/run programs and 43 of 45 tests/errors (the shader checks are missing) |
| C imports | cimport.go, bindgen.go, cmd/bic/bindgen.go; C calls, variables, macros and types in lower*.go | cimport.bi, bindgen.bi; lcall, lexpr | ported: diagnostics and -O0 IR match Go on import c programs (system and custom headers: structs, unions, enums, typedefs, function pointers, bit-fields, probed macros, @bi.safe, links) for linux, windows and macos; `bic bindgen` output matches Go on every /usr/include header and the golden widgets.h (bindgenMain is the command line, waiting for the driver) |
| IR | compiler/ir | mir/ | data model ported (ir.bi); print, parse, analysis, verify, eval in progress |
| Lowering | lower*.go | lower* | not started |
| Optimizer | compiler/opt | mopt/ | not started |
| Backends | compiler/backend, x86, arm64 | mbe/, mx86/, marm64/ | x86-64 ported (isel, calls, Win64 ABI, regalloc, emit, debug lines and variable tracking); arm64 not started. betest: executables byte-identical to Go on all 105 tests/run programs at -O0 (from the Bismuth frontend) and -O2 (from `bic ir` text; rand_dist.bi only matches Go's backend on the same parsed IR: the text loses a NaN constant's sign), and on the 49 samples/examples/bench programs; -g identical at -O0 (from source, without variables, which the frontend does not record yet) and on `bic ir -g` text at -O0/-O2; Windows machine IR identical on all programs |
| Object files, debug info | compiler/elf, pe, macho, dbg | melf/, mpe/, mmacho/, mdbg/ | ELF (x86-64) and DWARF ported (see Backends); PE, Mach-O, the AArch64 ELF parts and pdb.go not started |
| Shaders | compiler/shader, shader_*.go | mshader/ | not started |
| Driver and tools | cmd/bic, lsp, format, install | | not started |

gen.bi, ir.bi, opt.bi, cg.bi and rt.bi are the first self-hosted compiler
(the subset, boxed values); they keep the bootstrap fixed point until the
port compiles itself.

## Design decisions

- AST: flat lists in ast.bi (kind, a..f, s, s2, two child lists); the field
  map is documented there. Errors in the parser are recorded, not fatal,
  so speculative parses back out.
- The new pipeline keeps aggregates in memory with the Go compiler's layouts
  (str is {ptr, len, buf}, structs inline, payload enums tagged unions,
  nullables value + flag byte) so the real std, packed structs and C interop
  work unchanged; it lowers to ir.bi, extended with float registers and
  sized memory operations.
- gen.bi (the subset lowering) stays until the new pipeline compiles the
  compiler itself with the bootstrap fixed point intact.
