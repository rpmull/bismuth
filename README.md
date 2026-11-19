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

## Install

Linux and macOS:

```bash
curl -fsSL https://git.philab.io/ryan/bismuth/raw/main/scripts/install.sh | sh
```

Windows (PowerShell):

```powershell
irm https://git.philab.io/ryan/bismuth/raw/main/scripts/install.ps1 | iex
```

Both download the latest [release](https://git.philab.io/ryan/bismuth/releases)
for your machine, check it against the release's `SHA256SUMS` and run
`bic install`, which puts `bic` and `bils` (the language server) in
`~/.local/bin` (`%LOCALAPPDATA%\Programs\Bismuth\bin` on Windows), adds
that to your PATH once, and registers `.bi` files with the OS. No root or
administrator rights are needed.

```bash
bic version      # this bic, and the installed one
bic upgrade      # install the latest release in place
bic uninstall    # remove bic, bils, the PATH entry and the file type
```

From a package you unpacked yourself, or from a checkout (Go 1.22+), run
the same `install`:

```bash
./bic install                                     # from an unpacked package
go build -o out/ ./cmd/bic ./cmd/bils && out/bic install   # from source
```

`--system`, `--prefix`, `--no-modify-path` and the rest are in
[docs/tooling.md](docs/tooling.md#installing). `bic` is a single Go program
with no runtime dependencies besides the system's C library. Editor setups
for `bils` are in [`editors/`](editors).

## Use

```bash
bic run hello.bi            # compile to a native binary and run it
bic build -O 3 game.bi      # build ./game (game.exe on Windows)
bic build --unchecked app.bi   # drop bounds/overflow/division checks
bic build --target windows game.bi   # cross build: linux, windows or macos
bic check file.bi           # type-check only
bic ir file.bi              # print the optimized IR
bic fmt -w .                # format every .bi file under .
bic lsp                     # language server on stdio (same as bils)
```

`bic` compiles straight to a native x86-64 executable for the machine it
runs on, or for another with `--target`: ELF on Linux, PE (`.exe`) on
Windows, Mach-O on macOS (which Apple Silicon Macs run through Rosetta 2).
It has its own optimizer, machine-code backend and linkers, with no C
compiler, assembler or linker in the pipeline. Programs link dynamically
against the system's C library: glibc and libm on Linux, the Universal C
Runtime and kernel32 on Windows, libSystem on macOS, plus any shared
libraries named in `import c ... link "..."`, as Go or Rust binaries do.
`import c "header.h"` runs the system C preprocessor (`cc -E`) to read the
header; only programs that import C headers need it.

[`samples/`](samples/) has ten small programs to compile, one language area
each, with their expected output.

## Layout

| Path | What |
|---|---|
| `compiler/` | lexer, parser, type checker, IR lowering, C header import, editor analysis (`analysis.go`) |
| `compiler/ir` | Bismuth IR: SSA over machine scalars, printer, parser, verifier, interpreter, analyses |
| `compiler/opt` | the optimizer |
| `compiler/x86`, `compiler/elf`, `compiler/backend` | x86-64 encoder, ELF writer, instruction selection and register allocation |
| `format/` | the formatter behind `bic fmt` |
| `lsp/`, `cmd/bils` | bils, the language server |
| `editors/` | VS Code extension and TextMate grammar, Neovim and Helix configurations |
| `std/` | the standard library, written in Bismuth |
| `tests/` | `run/` (programs + expected output), `errors/` (programs that must fail) |
| `examples/` | runnable examples, including the spec's full example |
| `samples/` | small programs to compile, one language area each, with expected output |
| `compiler/pe`, `compiler/macho` | the Windows (PE) and macOS (Mach-O) executable writers |
| `install/`, `cmd/bic/install.go` | `bic install`, `upgrade` and `uninstall`: PATH, file types, in-place updates |
| `scripts/` | `install.sh` and `install.ps1`, the first-install scripts |
| `tools/ci`, `.github/workflows` | CI and the release workflow (run on the mesh's git) |
| `bench/` | Bismuth vs C benchmarks |

## Tests

```bash
go test ./...                    # compiler unit tests, both Bismuth suites, Windows/macOS cross builds
BIC_INTERP=1 go test ./tests/    # run programs through the IR interpreter
tools/ci/check-programs.sh bic   # every sample and test program against its .out, natively
```

CI (`.github/workflows/ci.yml`) runs these on Linux and, with the Windows
build of `bic` compiling them there, on Windows for every pushed branch,
and on both installs, reinstalls, upgrades and uninstalls the release
packages (`tools/ci/test-install.sh`, `test-install.ps1`).
Releases come from `.github/workflows/release.yml`, run by hand on `main`:
it builds `bic` for every platform, checks the programs on each OS picked,
and publishes `v0.1.<commit count>` with the packages.

## Status

See [docs/compiler.md](docs/compiler.md#status) for what is implemented and
what is not yet (hot reload, TLS, reliable UDP, lz4).
