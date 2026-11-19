# Bismuth

Bismuth (`.bi`) is a strictly typed, brace-delimited language for games,
engines, tools and infrastructure. This repository holds the language spec,
the compiler **`bic`** and the standard library.

```bismuth
struct Player {
    str  name;
    vec3 pos;
    Hp   hp = 100;
}

type Hp = int in 0..=100;

impl Player {
    fn takeHit(ref self, int dmg) -> { self.hp = Hp.clamp(self.hp - dmg); }
}

fn main() -> {
    var p = Player { name: "ryan", pos: vec3(0) };
    ref p.takeHit(30);                       // mutation is visible at the call site
    let List<Player> team = [p, Player { name: "alex", pos: vec3(1, 0, 2), hp: 0 }];
    let alive = team.countWhere(x => x.hp > 0);
    print("{p.name} has {p.hp} hp at {p.pos:.1}, alive: {alive}");
}
```

- **Language spec:** [docs/spec.md](docs/spec.md)
- **Standard library reference:** [docs/stdlib.md](docs/stdlib.md)
- **Compiler internals:** [docs/compiler.md](docs/compiler.md)
- **Tooling (formatter, language server, editors):** [docs/tooling.md](docs/tooling.md)
- **C interop (bindings, linking, the design):** [docs/c-interop.md](docs/c-interop.md)

## Install

[Releases](https://git.philab.io/ryan/bismuth/releases) have `bic` for
every platform below, with `samples/` and the docs. Unpack the package for
your machine and put `bic` on your PATH:

```bash
# Linux and macOS
tar -xzf bic-<version>-<platform>.tar.gz
cp bic-<version>-<platform>/bic ~/.local/bin/
xattr -d com.apple.quarantine ~/.local/bin/bic    # macOS: clear the download's quarantine
```

```powershell
# Windows (PowerShell): unpack, then add the folder to your user PATH
Expand-Archive bic-<version>-windows-x86_64.zip $env:LOCALAPPDATA\Programs\Bismuth
```

Each release lists its packages' SHA-256 sums in `SHA256SUMS`. A standard
`bic install` (PATH, `.bi` file type, in-place updates) is planned in
[#6](https://git.philab.io/ryan/bismuth/issues/6).

`bic` is a single Go program with no runtime dependencies besides the
system's C library. Building it from source needs Go 1.22+:

```bash
scripts/install.sh      # builds bic and bils into ~/.local/bin (Linux, macOS)
go install ./cmd/bic ./cmd/bils     # anywhere, into Go's bin directory
```

`bils` is the language server (`bic lsp` is the same server); editor
setups are in [`editors/`](editors). Release packages carry `bic` only for
now.

## Platforms

| Platform | bic runs | Programs it builds |
|---|---|---|
| Linux x64 | yes | native ELF |
| Linux arm64 | yes | native arm64 ELF ([docs/arm64.md](docs/arm64.md); `bic run` interprets the few programs the arm64 backend doesn't cover yet), or x86-64 with `--arch amd64` |
| Windows 10 and 11, x64 | yes | native PE (`.exe`), linking the Universal C Runtime |
| macOS, Apple Silicon | yes | x86-64 Mach-O, run through Rosetta 2; native arm64 is [#9](https://git.philab.io/ryan/bismuth/issues/9) |
| macOS, Intel | yes | native Mach-O |

Any of them builds for the others with `--target linux|windows|macos`
(and `--arch amd64|arm64` for Linux).
Every release is tested on Linux and Windows by building and running each
sample and test program there. macOS executables are checked
structurally, and have not yet run on a Mac in CI.

## Use

```bash
bic run hello.bi            # compile to a native binary and run it
bic build game.bi           # build ./game (game.exe on Windows): -O2, all checks
bic build --debug game.bi   # debugger-friendly: -Og -g, no inlining
bic build -Os game.bi       # smaller; also -O0..-O3, -Og, -g as in gcc
bic build --unchecked app.bi   # drop bounds/overflow/division checks
bic build --target windows game.bi   # cross build: linux, windows or macos
bic build --gui --target windows game.bi   # a Windows GUI program (no console window)
bic check file.bi           # type-check only
bic ir file.bi              # print the optimized IR
bic bindgen gfx.h -o gfx.bi # Bismuth bindings for a C header, to check in
bic fmt -w .                # format every .bi file under .
bic lsp                     # language server on stdio (same as bils)
```

`bic` compiles straight to a native executable for the machine it runs
on, or for another with `--target`: ELF on Linux, PE (`.exe`) on Windows,
Mach-O on macOS (x86-64, which Apple Silicon Macs run through Rosetta 2).
On Linux it also writes arm64 executables (`--arch arm64`, the default on
arm64 Linux; see [docs/arm64.md](docs/arm64.md)).
It has its own optimizer, machine-code backend and linkers, with no C
compiler, assembler or linker in the pipeline. Programs link dynamically
against the system's C library: glibc and libm on Linux, the Universal C
Runtime and kernel32 on Windows, libSystem on macOS, plus any shared
libraries the program names (`@link("gfx")` links `libgfx.so`, `gfx.dll`
or `libgfx.dylib`), as Go or Rust binaries do. C libraries are called
through bindings that `bic bindgen` writes from their headers and that are
checked in, so building needs no C compiler; `import c "header.h"` reads a
header at every build instead and needs one
([docs/c-interop.md](docs/c-interop.md)).

Programs are optimized by default (`-O2`), with bounds, division and
conversion checks on; `--unchecked` removes the checks. `--debug` builds
for a debugger (`-Og -g`). `--release` is the same as the default, because
`-O3` measured no faster. The measurements and the reasoning are in
[docs/compiler.md](docs/compiler.md#optimization-levels-and-build-profiles).

[`samples/`](samples/) has ten small programs to compile, one language area
each, with their expected output.

## Layout

| Path | What |
|---|---|
| `cmd/bic`, `cmd/bils` | the compiler driver and the language server binary |
| `compiler/` | lexer, parser, type checker, IR lowering, C headers (`cimport.go`, `bindgen.go`), editor analysis (`analysis.go`) |
| `compiler/ir` | Bismuth IR: SSA over machine scalars, printer, parser, verifier, interpreter, analyses |
| `compiler/opt` | the optimizer |
| `compiler/backend`, `compiler/x86`, `compiler/arm64` | instruction selection, register allocation, the x86-64 and AArch64 encoders; SysV, Win64 and AAPCS64 C calls |
| `compiler/elf`, `compiler/pe`, `compiler/macho` | the Linux (ELF, x86-64 and arm64), Windows (PE) and macOS (Mach-O) executable writers |
| `std/` | the standard library, written in Bismuth; `*_linux`, `*_windows`, `*_darwin`, `*_unix` files per OS |
| `format/` | the formatter behind `bic fmt` |
| `lsp/` | bils, the language server |
| `editors/` | VS Code extension and TextMate grammar, Neovim and Helix configurations |
| `samples/` | small programs to compile, one language area each, with expected output |
| `examples/` | larger runnable examples, including the spec's full example |
| `tests/` | `run/` (programs + expected output), `errors/` (programs that must fail), cross builds |
| `bench/` | Bismuth vs C benchmarks |
| `tools/ci`, `.github/workflows` | CI and the release workflow (run on the mesh's git) |

## Tests

```bash
go test ./...                    # compiler unit tests, both Bismuth suites, Windows/macOS cross builds
BIC_INTERP=1 go test ./tests/    # run programs through the IR interpreter
tools/ci/check-programs.sh bic   # every sample and test program against its .out, natively
```

CI (`.github/workflows/ci.yml`) runs these on Linux and, with the Windows
build of `bic` compiling them there, on Windows for every pushed branch.
Releases come from `.github/workflows/release.yml`, run by hand on `main`:
it builds `bic` for every platform, checks the programs on each OS picked,
and publishes `v0.1.<commit count>` with the packages.

## Status and roadmap

[docs/compiler.md](docs/compiler.md#status) lists what is implemented and
what is not yet (hot reload, TLS, reliable UDP, lz4). Planned work:

| Issue | What |
|---|---|
| [#6](https://git.philab.io/ryan/bismuth/issues/6) | `bic install`: PATH, `.bi` file type on every OS, in-place updates, install scripts |
| [#7](https://git.philab.io/ryan/bismuth/issues/7) | C interop review: `import c` vs generated bindings, per-target type sizes and library names |
| [#12](https://git.philab.io/ryan/bismuth/issues/12) | debug information: DWARF line tables for ELF and Mach-O, then CodeView/PDB |
| [#9](https://git.philab.io/ryan/bismuth/issues/9) | native arm64 code: Linux works ([docs/arm64.md](docs/arm64.md)); Apple Silicon Mach-O next |
| [#10](https://git.philab.io/ryan/bismuth/issues/10) | windows and input, a bgfx-class renderer (Vulkan, Metal, D3D), GUI apps |
