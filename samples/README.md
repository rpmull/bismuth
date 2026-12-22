# Samples

Small Bismuth programs to compile and run, one language area each. Each
`name.bi` has its expected output beside it in `name.out`; CI runs them all
on Linux, Windows and macOS and checks the output byte for byte.

| Program | Shows |
|---|---|
| `hello.bi` | the smallest program: `main` and `print` with interpolation |
| `fizzbuzz.bi` | loops, `if` / `else if`, the ternary, `match` on ranges |
| `structs.bi` | structs with defaults, methods, ranged and distinct types, copy vs `ref` |
| `shapes.bi` | enums carrying data, exhaustive `match`, `map` / `sum` / `countWhere` |
| `results.bi` | errors as values (`T ! E`, `?`, `from`), nullables (`T?`, `?.`, `??`) |
| `collections.bi` | `List` and `Map`, lambdas, `filter` / `map` / `sortBy` / `join` |
| `components.bi` | struct inheritance and `virtual fn`: script components in a `List<Shared<Component>>`, `as` |
| `generics.bi` | generic functions with constraints, a generic `Stack<T>` |
| `vectors.bi` | `vec3` math, swizzles, a small projectile simulation |
| `primes.bi` | a sieve, recursion and loops: number crunching |
| `wordcount.bi` | strings: `split`, `trim`, `replace`, a word count in a `Map` |
| `calendar.bi` | `import std.cli` and `std.time`: a `cal`-like month calendar with flags, ISO week numbers and month arithmetic |
| `terrain.bi` | `std.noise`, `std.rand` and `std.collision`: an island from fractal noise, weighted random trees, a ray cast |
| `compression.bi` | `import std.io.compression.gzip` and `std.gfx.image`: gzip a text and read it back, encode a sprite as PNG, CRC-32 checks |
| `json.bi` | `import std.encoding.json`: walk a parsed document, decode a `List` of structs, encode them back compact and pretty |
| `queries.bi` | `import std.linq`: lazy `where` / `orderBy` / `thenBy` / `groupBy` / `join` queries, collecting into a `SortedSet` |
| `processes.bi` | `import std.os.process`: starting copies of itself as workers, arguments, piped stdin and stdout, exit codes |
| `gui.bi` | `import std.ui`: an immediate-mode GUI driven by scripted clicks and typing, drawn on the CPU |
| `titlebar.bi` | `import std.window`: a client-drawn title bar (`clientTitleBar`, `setTitleBar`), drawn with std.ui, and what the OS's hit test is answered; `--window` opens it as a real window's title bar |
| `icons.bi` | `std.ui` SVG icons: play controls loaded from SVG text (`loadIcon`), drawn as `iconButton`s tinted with the theme's text colour and a gradient logo in its own colours, from the atlas; an icon printed as text at two sizes |
| `editor_chrome.bi` | `std.ui` custom widgets and theming: an editor's mode tabs, tool strip, dropdown, switches, tooltip and status bar built from `reserve`, `interact`, shapes, shadows and overlays, in three looks |
| `sound.bi` | `import std.audio`: a tune of voices at different pitches and pans, mixed by the offline backend into 16-bit samples |
| `dataformats.bi` | `import std.encoding.toml` and `std.encoding.csv`: a TOML config ranks the rows of a CSV table, written back out as CSV |
| `gamepad_menu.bi` | `import std.gamepad`: a virtual pad's events (`ButtonDown`, `Connected`) and deadzoned stick driving a menu, no hardware needed |
| `highscores.bi` | `import std.db.sqlite`: a table in SQLite, `?` parameters, rows read into a struct, a transaction |
| `signing.bi` | `import std.crypto`: SHA-256 checksums, a key from a password with PBKDF2, HMAC-signed tokens checked in constant time, a UUID |
| `regex.bi` | `import std.text.regex`: named groups over log lines, `findAll`, `replaceAll` with `${name}`, `split`, a bad pattern's error |

`esp-idf/` is a project for ESP-IDF, with Bismuth on an ESP32
microcontroller: Wi-Fi, an HTTP request, a blinking LED
([docs/esp32.md](../docs/esp32.md#in-an-esp-idf-project)). `idf.py` builds it.

## Running them

```bash
bic run samples/hello.bi              # compile to a native executable and run it
bic build samples/primes.bi           # writes ./primes (primes.exe on Windows)
bic build --unchecked samples/primes.bi   # no bounds/division checks
```

`bic` builds for the machine it runs on: an ELF executable on Linux, a
`.exe` on Windows, a Mach-O executable on macOS. Any machine can build for
the others with `--target`:

```bash
bic build --target windows samples/hello.bi    # hello.exe
bic build --target macos samples/hello.bi      # hello, for macOS
bic build --target linux samples/hello.bi      # hello, for Linux
```

All of them at once, checking each output (Linux, macOS, or Git Bash on
Windows):

```bash
tools/ci/check-programs.sh path/to/bic
```

In PowerShell:

```powershell
Get-ChildItem samples\*.bi | ForEach-Object { bic run $_.FullName }
```
