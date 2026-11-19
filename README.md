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

Releases on the mesh's git have `bic` for Linux (x64, arm64), Windows (x64)
and macOS (Apple Silicon, Intel): unpack the package for your machine and
put `bic` (`bic.exe`) on your PATH. On macOS, clear the download's
quarantine first: `xattr -d com.apple.quarantine bic`.

`bic` is a single Go program with no runtime dependencies besides the
system's C library. Building it needs Go 1.22+:

```bash
scripts/install.sh      # builds bic and bils into ~/.local/bin
```

`bils` is the language server; editor setups are in [`editors/`](editors).

## Use

```bash
bic run hello.bi            # compile to a native binary and run it
bic build -O 3 game.bi      # build ./game (game.exe on Windows)
bic build --unchecked app.bi   # drop bounds/overflow/division checks
bic build --target windows game.bi   # cross build: linux, windows or macos
bic check file.bi           # type-check only
bic ir file.bi              # print the optimized IR
bic bindgen gfx.h -o gfx.bi # Bismuth bindings for a C header, to check in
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
libraries the program names (`@link("gfx")` links `libgfx.so`, `gfx.dll`
or `libgfx.dylib`), as Go or Rust binaries do. C libraries are called
through bindings that `bic bindgen` writes from their headers and that are
checked in, so building needs no C compiler; `import c "header.h"` reads a
header at every build instead and needs one
([docs/c-interop.md](docs/c-interop.md)).

[`samples/`](samples/) has ten small programs to compile, one language area
each, with their expected output.

## Layout

| Path | What |
|---|---|
| `compiler/` | lexer, parser, type checker, IR lowering, C headers (`cimport.go`, `bindgen.go`), editor analysis (`analysis.go`) |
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
| `tools/ci`, `.github/workflows` | CI and the release workflow (run on the mesh's git) |
| `bench/` | Bismuth vs C benchmarks |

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

## Status

See [docs/compiler.md](docs/compiler.md#status) for what is implemented and
what is not yet (hot reload, TLS, reliable UDP, lz4).
