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

`bic` is a single Go program with no runtime dependencies besides the
system's libc. Building it needs Go 1.22+.

```bash
scripts/install.sh      # builds bic and bils into ~/.local/bin
```

`bils` is the language server; editor setups are in [`editors/`](editors).

## Use

```bash
bic run hello.bi            # compile to a native binary and run it
bic build -O 3 game.bi      # build ./game
bic build --unchecked app.bi   # drop bounds/overflow/division checks
bic check file.bi           # type-check only
bic ir file.bi              # print the optimized IR
bic fmt -w .                # format every .bi file under .
bic lsp                     # language server on stdio (same as bils)
```

`bic` compiles straight to a native x86-64 ELF executable: its own
optimizer and machine-code backend, no C compiler, assembler or linker in
the pipeline. Programs link dynamically against libc (and libm, plus any
shared libraries named in `import c ... link "..."`), like Go or Rust
binaries do. `import c "header.h"` runs the system C preprocessor (`cc -E`)
to read the header; only programs that import C headers need it.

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
| `bench/` | Bismuth vs C benchmarks |

## Tests

```bash
go test ./...                    # compiler unit tests + both Bismuth suites
BIC_INTERP=1 go test ./tests/    # run programs through the IR interpreter
```

## Status

See [docs/compiler.md](docs/compiler.md#status) for what is implemented and
what is not yet (hot reload, TLS, reliable UDP, lz4).
