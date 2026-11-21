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
| Lexer, parser | lexer.go, parser.go | lexer.bi, parser.bi | done: all 394 .bi files in the repository parse; soft mode (bic check, the language server) reports every lexing and syntax error with Go's recovery, messages and positions: identical `bic check` output on 2,900 randomly broken variants of tests/run and samples files, apart from 3 where Go's parser panics |
| Checker core | check.go, types.go | checker.bi, types.bi | ported |
| Constants, families, serde, tasks | const.go, check_virtual.go, check_serde.go, tasksafety.go | cconst, cvirt, cserde, ctask | ported |
| Expressions, calls, statements, narrowing | check_expr.go, check_call.go, check_stmt.go, narrow.go | cexpr, ccall, cstmt, cnarrow | ported: diagnostics match Go on all 106 tests/run programs and 43 of 45 tests/errors (the shader checks are missing) |
| C imports | cimport.go, bindgen.go, cmd/bic/bindgen.go; C calls, variables, macros and types in lower*.go | cimport.bi, bindgen.bi; lcall, lexpr | ported: diagnostics and -O0 IR match Go on import c programs (system and custom headers: structs, unions, enums, typedefs, function pointers, bit-fields, probed macros, @bi.safe, links) for linux, windows and macos; `bic bindgen` output matches Go on every /usr/include header and the golden widgets.h (bindgenMain is the command line, waiting for the driver) |
| IR | compiler/ir | mir/ | data model ported (ir.bi); print, parse, analysis, verify, eval in progress |
| IR interpreter | ir/interp.go, cmd/bic/interp.go | mir/interp.bi (+ mir/gofmt.bi: Go fmt/strconv for printf, strtod; mir/gomath.bi: Go math bit for bit) | ported, iterative (explicit frame stack); `interp.runInterp(m)` is `bic run --interp`; `interptest FILE -O0/-O2` matches `bic run --interp` (stdout, stderr, exit code) on 257 of 262 tests/run and samples runs; the other 5 are OOM-killed under Go (Go never frees interpreter memory), where the port gives the expected output (2) or hits the 2e9 step limit (3); `interptest --ir`/`--irrun` match Go on IR-text traps, printf, strtod and math |
| Lowering | lower*.go | lower* | not started |
| Optimizer | compiler/opt | mopt/ | not started |
| Backends | compiler/backend, x86, arm64 | mbe/, mx86/, marm64/ | x86-64 ported (isel, calls, Win64 ABI, regalloc, emit, debug lines and variable tracking); arm64 not started. betest: executables byte-identical to Go on all 105 tests/run programs at -O0 (from the Bismuth frontend) and -O2 (from `bic ir` text; rand_dist.bi only matches Go's backend on the same parsed IR: the text loses a NaN constant's sign), and on the 49 samples/examples/bench programs; -g identical at -O0 (from source, without variables, which the frontend does not record yet) and on `bic ir -g` text at -O0/-O2; Windows machine IR identical on all programs |
| Object files, debug info | compiler/elf, pe, macho, dbg | melf/, mpe/, mmacho/, mdbg/ | x86-64 ELF, PE (with resources: manifest, icon images, version info) and PDB, Mach-O (ad-hoc signature, .app bundles) and DWARF ported; lowering records debug variables and types (ldebug). betest vs bic build over tests/run+samples+examples+bench: Windows -O0 155/155 (exe), -O2 153/155 from `bic ir` text (rand_dist: round trip only; cabi_windows: the text loses the hidden result-buffer parameter, Go's backend fails on it too); macOS -O0 154/154, -O2 154/154 (rand_dist via round trip); -O0 -g with variables 154/154 Linux, 155/155 Windows (exe and pdb), 154/154 macOS; through driver.bi, `-g` and `--debug` (optimized, with variables) 154/154 on Linux. Icons (micon/: compiler/icon with the PNG codec and Go's deflate compressor) and the app packaging flags (app.bi: cmd/bic/app.go) ported: .ico/.icns identical on 28 test images (pngsuite, generated, the install assets), Windows resources and macOS .app bundles identical on 18 flag combinations |
| Shaders | compiler/shader, shader_*.go | mshader/ | not started |
| Formatter | format/, cmd/bic/fmt.go, fixarrows.go | srcfmt.bi (fmtMain is `bic fmt`), fixarrows.bi | ported: `bic fmt` output, exit codes and messages identical to Go on every .bi file in the repository (467) and 467 mangled copies (indentation stripped, CRLF, blank runs), with -l/--check/-w/--tabs/--indent/--fix, stdin and directories; --fix syntax-error messages list only the parser's first error |
| Editor analysis | analysis.go, outline.go, complete.go | eanalysis.bi, outline.bi, complete.bi | ported: occurrences, entities, hints, scopes, imports, outlines, member and scope completions identical to Go (a Go dump driver against antest) on tests/run, tests/errors (also forced), samples, examples and selfhost sources; the checker gained overlays and soft parsing (syntax errors become diagnostics) |
| Language server | lsp/, cmd/bils | mlsp/ (server.bi: `lspMain(args, stdSrc)` is `bic lsp`, stdSrc "" for the embedded std; rpc, pos, items), bils.bi | ported: replayed JSON-RPC sessions (lifecycle, diagnostics with several syntax errors, hover, definition into the std cache directory Go uses, references, highlights, symbols, workspace symbols, completion, signature help, formatting, rename, inlay hints, semantic tokens, C imports, UTF-16/UTF-8, CRLF) give byte-identical responses with the embedded std, except where Go's output is random (map order); single-threaded: diagnostics run when the server waits for input |
| Install | install/, cmd/bic/install.go | minstall/ (one module per Go file: layout, files, install, mime, profile, upgrade, winreg, sys_unix/sys_windows; osys_unix/osys_windows + ostat_linux/ostat_darwin + fpath: Go's os, os/exec and filepath; assets: the embedded icons; bicinstall: `installMain(cmd, args)` is `bic install/uninstall/upgrade`, `printInstalled(ver)` the installed line of `bic version`) | ported: the Go unit tests' scenarios pass (insttest test, Windows ones on the in-memory registry); `bic install/uninstall/upgrade` messages, exit codes and written files identical to Go in sandboxed HOME/prefix runs (install, reinstall, update, uninstall, flags, --help, flag errors, profiles, fish, zsh, symlinked profiles); upgrade identical against a local fake release (http and file://) and on the real feed's HTTPS (std.net.http + tls); tar (GNU, PAX, ustar) and zip unpacking match tar/python; Windows installs on the in-memory registry (plain, another default, --registry-root, --system, --prefix) print and write the same as Go's package (`insttest winscn`). The same results with insttest built by the self-hosted driver. The real Windows layer (osys_windows, sys_windows: files, registry, broadcasts) compiles but is untested (no Windows host); HTTP error texts differ from Go's net/http; HTTPS needs OpenSSL (std.net.tls), which macOS and Windows lack by default |
| Driver and tools | cmd/bic | | not started |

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
