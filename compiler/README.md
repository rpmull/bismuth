# bic, the Bismuth compiler

`compiler/` is bic: the Bismuth compiler, its tools (`bic fmt`, `bic lsp`,
`bic bindgen`, `bic install`, `bic shader`, `bic ts`) and bils, the language server,
all written in Bismuth. bic builds itself.

## Building

bic is built by a bic. `tools/ci/bootstrap.sh` starts from a released
one (downloaded and checked against the release's SHA256SUMS), builds
stage 1 from these sources, has stage 1 build stage 2 and stage 2 build
stage 3, and checks that stages 2 and 3 are the same bytes:

```bash
tools/ci/bootstrap.sh ./bic
```

With a bic already at hand, one build is enough:

```bash
compiler/build.sh BIC OUT [VERSION] [bic build flags...]
compiler/build.sh bic ./bic-windows.exe 0.1.0-dev --target windows
```

build.sh first writes two generated modules (both ignored by git):
`stdpack.bi`, the standard library embedded in the executable (by
`genstd.bi`, from the std folders `stddirs.bi` lists, which the language
server also walks), and `version.bi`. bils is `bils.bi` and bimake
`bimake.bi`, built the same way after build.sh has run
(`bic build --no-lint -o bimake bimake.bi`). `tools/ci/package.sh` builds
all three for every platform from one Linux machine.

## Tests

```bash
cd compiler && bic run --no-lint unittest.bi [-v] [-run SUBSTRING]   # the compiler's unit tests
bic run tests/runner.bi -- --bic ./bic [-v] [-run REGEXP]           # programs, errors, targets, debug info, C interop, GPU, TLS, self-hosting
tools/ci/check-programs.sh ./bic [flags]                            # every program in tests/run and samples, in one profile
```

Unit tests live in `tests/`, one module per area (`irtests`, `opttests`,
`betests`, `tooltests` register theirs). Tests that need a tool the host
lacks (gdb, lldb, wine, qemu, a C compiler, a Vulkan driver) skip.

## Layout

| Part | Modules |
|---|---|
| Driver | `driver.bi` (the `bic` command), `drvlib.bi` (flags, profiles, writing executables), `cbuild.bi` (building the bundled C libraries in `third_party/`), `bils.bi`, `bimake.bi` (the build tool; `mbimake/`: `lists` parses a BiMakeLists.txt, `eval` runs it, `make` configures and builds) |
| Front end | `lexer.bi`, `parser.bi`, `ast.bi`; the checker: `checker.bi`, `types.bi`, `cexpr`, `ccall`, `cstmt`, `cnarrow`, `cconst`, `cvirt`, `cserde`, `ctask`; C imports: `cimport.bi`, `bindgen.bi` |
| Lowering | `lower.bi`, `lexpr`, `lstmt`, `lcall`, `lvirt`, `lserde`, `ldebug` |
| IR | `mir/`: the IR (scalars and SIMD vectors), its printer and parser, analyses, the verifier, the interpreter (`bic run --interp`) and `scalarize.bi` |
| Optimizer | `mopt/`: SSA construction, SROA, combining, SCCP, GVN, inlining, loops, bounds-check elimination, dead-store and tail-call passes, loop and SLP vectorization (`loopvec.bi`, `slp.bi`) |
| Backends | `mbe/` (instruction selection, register allocation, x86-64 and arm64), `mx86/`, `marm64/` (encoders) |
| Executables | `melf/`, `mpe/`, `mmacho/` (ELF, PE, Mach-O; `melf/objlink.bi`, `mpe/coff.bi` and `mmacho/machobj.bi` link static C objects and archives), `mdbg/` (DWARF, PDB), `micon/`, `app.bi` (icons, Windows resources, macOS bundles), `dlls.bi` |
| Shaders | `mshader/` (SPIR-V, MSL, HLSL), `sbuild.bi`, `shaderbin.bi` with `shaderc_<os>.bi` (DXBC and Metal libraries) |
| Tools | `srcfmt.bi`, `fixarrows.bi` (`bic fmt`), `eanalysis.bi`, `outline.bi`, `complete.bi`, `mlsp/` (the language server), `minstall/` (`bic install`, `uninstall`, `upgrade`), `tsgen.bi` (`bic ts`) |

A module whose name ends in `_linux`, `_darwin`, `_windows` or `_unix` is
picked for the target being built, as in the standard library.

## History

bic was first written in Go. The Bismuth version is a faithful port, file
for file, checked against the Go compiler at every stage: the same
diagnostics, the same IR before and after each optimizer pass, and
byte-identical executables for every program on every target, with and
without debug info. The port replaced the Go compiler once it matched it
and compiled faster than it did.
