# Getting started

This page takes you from nothing to a running, cross-compiled Bismuth
program with editor support. It takes about five minutes.

## 1. Install the toolchain

The toolchain is two binaries: **`bic`**, the compiler (and formatter,
binding generator and language server), and **`bils`**, the language server
on its own for editors that want a dedicated binary.

**Linux and macOS:**

```bash
curl -fsSL https://git.philab.io/ryan/bismuth/raw/main/scripts/install.sh | sh
```

**Windows (PowerShell):**

```powershell
irm https://git.philab.io/ryan/bismuth/raw/main/scripts/install.ps1 | iex
```

The script downloads the newest [release](https://git.philab.io/ryan/bismuth/releases)
for your machine, checks it against the release's `SHA256SUMS`, and runs
`bic install`, which:

- copies `bic` and `bils` to `~/.local/bin` (Windows:
  `%LOCALAPPDATA%\Programs\Bismuth\bin`),
- adds that directory to your `PATH` once (open a new terminal afterwards),
- registers `.bi` files with the OS (an icon and "Run with bic" on Windows,
  a MIME type on Linux).

No root or administrator rights are needed. Check it worked:

```bash
bic version
```

```
bic 0.1.31
installed: bic 0.1.31 in /home/you/.local/bin
profiles: default -O2, --debug -O1 -g, --release -O2
```

Later, `bic upgrade` installs the newest release in place and
`bic uninstall` removes everything `bic install` added. Machine-wide installs
(`--system`), custom prefixes (`--prefix DIR`) and the other flags are on the
[Tooling](Tooling.md#installing-upgrading-and-removing) page.

### From source

`bic` is written in Bismuth and builds itself: `tools/ci/bootstrap.sh`
downloads the latest released `bic` and uses it to build this checkout's.
It has no other build or runtime dependencies besides the system's C
library.

```bash
git clone https://git.philab.io/ryan/bismuth.git
cd bismuth
tools/ci/bootstrap.sh out/bic
(cd compiler && ../out/bic build --no-lint -o ../out/bils bils.bi)
out/bic install
```

## 2. Your first program

Create `hello.bi`:

```bismuth
fn main() {
    print("hello from Bismuth");
    let name = "world";
    print("hello, {name}!");
}
```

Run it:

```bash
bic run hello.bi
```

```
hello from Bismuth
hello, world!
```

`bic run` compiles to a real native executable and runs it; there is no VM.
To keep the executable:

```bash
bic build hello.bi      # writes ./hello (hello.exe on Windows)
./hello
```

A few things to notice already:

- Every statement ends in `;`. Newlines and indentation never change meaning.
- `let` makes a binding that can't be reassigned; `var` makes one that can.
- `print` takes one string, and `{...}` interpolates any expression into it.
- `main` takes no parameters. Command-line arguments come from `os.args()`.

## 3. A slightly bigger program

```bismuth
import std.os;

struct Item {
    str name;
    int price;
    int qty = 1;
}

fn total(view List<Item> items) : int {
    items.map(i => i.price * i.qty).sum()
}

fn main() {
    let List<Item> cart = [
        Item { name: "sword", price: 120 },
        Item { name: "potion", price: 15, qty: 4 },
        Item { name: "map", price: 30 },
    ];
    let expensive = cart.filter(i => i.price > 20).map(i => i.name).join(", ");
    print("{cart.len()} items, total {total(cart)} gold");
    print("expensive: {expensive}");

    let args = os.args();
    if args.len() > 1 {
        print("you passed: {args[1]}");
    }
}
```

```bash
bic run shop.bi --hello
```

```
3 items, total 210 gold
expensive: sword, map
you passed: --hello
```

Arguments after the file name go to the program (`bic run [flags] file.bi [args...]`).

## 4. Build modes

The default build is optimized (`-O2`) **and** checked (bounds, division and
conversion checks), so the build you test is the build you ship.

```bash
bic build game.bi               # -O2, all checks: everyday builds and releases
bic build --debug game.bi       # -Og -g: no inlining, frame pointers, for a debugger
bic build -Os game.bi           # smaller executable
bic build --unchecked game.bi   # drop bounds/division/conversion checks
bic check game.bi               # type-check only, no executable
```

`--release` is accepted and means the same as the default. Why `-O2` with
checks is the default, with measurements, is on the
[Performance](Performance.md#build-profiles) page.

## 5. Cross-compiling

Any machine builds for any supported OS. No SDK, sysroot or C toolchain is
needed, because `bic` writes the executable itself and links dynamically
against the target OS's C library.

```bash
bic build --target windows game.bi          # game.exe
bic build --target macos game.bi            # x86-64 Mach-O (Intel Macs; Apple Silicon via Rosetta 2)
bic build --target macos --arch arm64 game.bi   # arm64 Mach-O (Apple Silicon)
bic build --target linux game.bi            # x86-64 ELF
bic build --target linux --arch arm64 game.bi   # AArch64 ELF (Raspberry Pi and friends)
bic build --gui --target windows game.bi    # a Windows GUI program, no console window
```

| Platform | `bic` runs there | Programs it builds |
|---|---|---|
| Linux x64 | yes | native ELF |
| Linux arm64 | yes | native arm64 ELF (`bic run` interprets the few programs the arm64 backend doesn't cover yet) |
| Windows 10/11 x64 | yes | native PE (`.exe`) |
| macOS, Apple Silicon | yes | native arm64 Mach-O |
| macOS, Intel | yes | native Mach-O |

## 6. Set up your editor

`bils` gives you diagnostics as you type, hover with inferred types, go to
definition (including into the standard library), find references, rename,
completion, signature help, inlay hints, semantic highlighting and
formatting. The configurations are in [`editors/`](../editors):

- **VS Code:** the extension in `editors/vscode` (TextMate grammar plus the
  language client). See its [README](../editors/vscode/README.md).
- **Neovim:** `editors/nvim/bismuth.lua` registers the filetype and starts
  `bils` through the built-in LSP client.
- **Helix:** add `editors/helix/languages.toml` to your Helix config.
- **Sulfur** ships Bismuth as an optional language extension.

Any other LSP client works too: run `bils` (or `bic lsp`) over stdio.

Format your code with:

```bash
bic fmt -w .           # rewrite every .bi file under the current directory
bic fmt --check .      # for CI: list unformatted files, exit 1 if any
```

## 7. Learn the language

- Work through the [samples](../samples): twenty-five short programs, one
  language area or library each, with their expected output beside them.
- Read the [Language tour](Language-Tour.md), which covers everything in
  order. Coming from C++? Start with
  [Bismuth for C++ programmers](Coming-From-CPP.md). Building an engine's
  components? See [Inheritance and components](Inheritance-and-Components.md).
- Browse the [examples](../examples): a window with a rendered frame, a
  spinning triangle, bouncing sprites, a GUI drawn on the GPU, and a
  particle demo that calls a C library.

```bash
bic run samples/fizzbuzz.bi
bic run samples/results.bi
bic run samples/queries.bi
```

## Project layout

There is no package manager or build file yet. A program is one `.bi` file
with a `main`, plus the modules it imports:

```
mygame/
├── main.bi        // import physics; import render as r; import ai.pathing;
├── physics.bi     // a module: its top-level declarations are importable
├── render.bi
└── ai/
    └── pathing.bi // import ai.pathing; then pathing.find(...)
```

Module names are dotted namespaces, as in C#: `import physics;` reads
`physics.bi` beside the main file, and `import ai.pathing;` reads
`ai/pathing.bi`. The standard library is everything under `std.`
(`import std.io.fs;`, `import std.net.http;`), so your files never clash
with it. Per-OS variants (`render_linux.bi`, `render_windows.bi`,
`render_darwin.bi`, or `render_unix.bi`) are picked automatically for the
target when there's no plain `render.bi`. See
[Standard library overview](Standard-Library.md#how-imports-work).
