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
    fn takeHit(ref self, int dmg) { self.hp = Hp.clamp(self.hp - dmg); }
}

fn main() {
    var p = Player { name: "ryan", pos: vec3(0) };
    ref p.takeHit(30);                       // mutation is visible at the call site
    let List<Player> team = [p, Player { name: "alex", pos: vec3(1, 0, 2), hp: 0 }];
    let alive = team.countWhere(x => x.hp > 0);
    print("{p.name} has {p.hp} hp at {p.pos:.1}, alive: {alive}");
}
```

- **Wiki (guides, tour, libraries, roadmap):** [wiki/Home.md](wiki/Home.md)
- **Language spec:** [docs/spec.md](docs/spec.md)
- **Standard library reference:** [docs/stdlib.md](docs/stdlib.md)
- **Compiler internals:** [docs/compiler.md](docs/compiler.md)
- **Tooling (formatter, language server, editors):** [docs/tooling.md](docs/tooling.md)
- **bimake, the build tool (a CMake for bic, BiMakeLists.txt):** [docs/bimake.md](docs/bimake.md)
- **C interop (bindings, linking, the design):** [docs/c-interop.md](docs/c-interop.md)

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
`bic install`, which puts `bic`, `bils` (the language server) and `bimake` (the build tool) in
`~/.local/bin` (`%LOCALAPPDATA%\Programs\Bismuth\bin` on Windows), adds
that to your PATH once, and registers `.bi` files with the OS. No root or
administrator rights are needed. It also puts a
[Claude Code](https://claude.com/claude-code) skill for Bismuth in
`~/.claude/skills/bismuth`, so Claude knows the language when it works on
`.bi` files (`BISMUTH_NO_CLAUDE_SKILL=1` leaves it out; see
[docs/tooling.md](docs/tooling.md#the-claude-code-skill)).

```bash
bic version      # this bic, and the installed one
bic upgrade      # install the latest release in place
bic uninstall    # remove bic, bils, the PATH entry and the file type
```

From a package you unpacked yourself, or from a checkout, run the same
`install`:

```bash
./bic install                                     # from an unpacked package
tools/ci/bootstrap.sh out/bic                     # from a checkout: build bic (below)
(cd compiler && ../out/bic build --no-lint -o ../out/bils bils.bi)
(cd compiler && ../out/bic build --no-lint -o ../out/bimake bimake.bi)
out/bic install                                   # installs bils and bimake too when they sit beside bic
```

`--system`, `--prefix`, `--no-modify-path` and the rest are in
[docs/tooling.md](docs/tooling.md#installing). `bic` is written in
Bismuth and builds itself ([compiler/README.md](compiler/README.md)); it
is a single executable with no runtime dependencies besides the system's
C library. Editor setups for `bils` are in [`editors/`](editors).

## Platforms

| Platform | bic runs | Programs it builds |
|---|---|---|
| Linux x64 | yes | native ELF |
| Linux arm64 | yes | native arm64 ELF ([docs/arm64.md](docs/arm64.md)), or x86-64 with `--arch amd64` |
| Windows 10 and 11, x64 | yes | native PE (`.exe`), linking the Universal C Runtime |
| macOS, Apple Silicon | yes | native arm64 Mach-O ([docs/arm64.md](docs/arm64.md)), or x86-64 with `--arch amd64` (through Rosetta 2) |
| macOS, Intel | yes | native Mach-O |

Any of them builds for the others with `--target linux|windows|macos`
(and `--arch amd64|arm64` for Linux and macOS). `--target uefi` builds an
x86-64 or AArch64 (`--arch arm64`) EFI application that firmware boots with no operating system under
it, for boot loaders and kernels ([docs/uefi.md](docs/uefi.md)).
`--target esp32|esp32s3|esp32c3|esp32c6|esp32h2` builds for those
microcontrollers: a program that has the chip to itself, or an object for an
ESP-IDF project ([docs/esp32.md](docs/esp32.md)).
Every release is tested on Linux and Windows by building and running each
sample and test program there. macOS executables are checked
structurally, and have not yet run on a Mac in CI.

## Use

```bash
bic run hello.bi            # compile to a native binary and run it
bic build game.bi           # build ./game (game.exe on Windows): -O2, all checks
bic build --debug game.bi   # debugger-friendly: -Og -g, no inlining
bic build -Os game.bi       # smaller; also -O0..-O3, -Og, -g as in gcc
bic build --unchecked app.bi   # drop bounds/division/conversion checks
bic build --allocator=bismuth server.bi   # every allocation to BismuthAllocator, made for threads
bic build --target windows game.bi   # cross build: linux, windows or macos
bic build --gui --target windows game.bi   # a Windows GUI program (no console window)
bic build --target uefi kernel.bi   # kernel.efi: an EFI application, no OS under it
bic run --target esp32c3 blink.bi   # flash an ESP32 board and show what it prints
bic build --app --icon icon.png game.bi    # macOS: game.app; Windows: GUI .exe with the icon
bic check file.bi           # type-check only
bic ir file.bi              # print the optimized IR
bic bindgen gfx.h -o gfx.bi # Bismuth bindings for a C header, to check in
bic ts -o api.d.ts api.bi   # TypeScript declarations for the types marked @ts
bic fmt -w .                # format every .bi file under .
bic lsp                     # language server on stdio (same as bils)
```

Flags go before or after the file (`bic check game.bi --target windows`),
except with `bic run`, where what follows the file is the program's.

`bic` compiles straight to a native executable for the machine it runs
on, or for another with `--target`: ELF on Linux, PE (`.exe`) on Windows,
Mach-O on macOS. On Linux and macOS it also writes arm64 executables
(`--arch arm64`, the default on arm64 Linux and Apple Silicon; see
[docs/arm64.md](docs/arm64.md)).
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

On the ten benchmarks in [`bench/`](bench/) measured on the mesh's runner
(recursion, a sieve, n-body vector math, mandelbrot, sorting, hash maps,
string building, allocation, virtual calls, SHA-256), the default build,
checks included, runs level with or ahead of `gcc -O2` on nine and ahead
of `rustc -C opt-level=3` on six, level on two more; `bench/run.sh`
reproduces the table in [docs/compiler.md](docs/compiler.md#performance),
which also has the float-heavy benchmarks added since. Lambdas passed
to library code are specialized and inlined as Rust's closures are, and
reference counts stay non-atomic until a program starts a second thread.
Tasks run M:N on a few threads, as goroutines do, so a server can keep a
task per connection for tens of thousands of connections.

[`samples/`](samples/) has twenty-five small programs to compile, one language area
each, with their expected output.

## Layout

| Path | What |
|---|---|
| `compiler/` | bic, written in Bismuth ([compiler/README.md](compiler/README.md)): the driver (`driver.bi`), lexer, parser, type checker, IR lowering, C headers (`cimport.bi`, `bindgen.bi`), editor analysis (`eanalysis.bi`), the formatter behind `bic fmt` (`srcfmt.bi`), TypeScript declarations for `bic ts` (`tsgen.bi`), bils (`bils.bi`), and bimake (`bimake.bi`, `mbimake/`) |
| `compiler/mir` | Bismuth IR: SSA over machine scalars, printer, parser, verifier, interpreter, analyses |
| `compiler/mopt` | the optimizer |
| `compiler/mbe`, `compiler/mx86`, `compiler/marm64` | instruction selection, register allocation, the x86-64 and AArch64 encoders; SysV, Win64 and AAPCS64 C calls |
| `compiler/melf`, `compiler/mpe`, `compiler/mmacho` | the Linux (ELF, x86-64 and arm64), Windows (PE) and macOS (Mach-O) executable writers |
| `compiler/mlsp` | the language server |
| `compiler/minstall` | `bic install`, `upgrade` and `uninstall`: PATH, file types, in-place updates |
| `std/` | the standard library, written in Bismuth; `*_linux`, `*_windows`, `*_darwin`, `*_unix` files per OS. Beyond the prelude, in namespaces under `std` (`import std.net.http;`): `std.collections` (Set, Deque, Queue, Stack, PriorityQueue, LinkedList, SortedMap, SortedSet, BitSet, Counter, MultiMap), `std.linq` (lazy queries), `std.net` (TCP/UDP streams and messages, socket options, DNS), `std.net.tls` (TLS 1.3 and 1.2 in Bismuth, no OpenSSL), `std.net.http` (HTTP/1.1 client and server: streamed bodies, a router with middleware, SSE, static files), `std.net.ws` (WebSocket with permessage-deflate), `std.net.url` (WHATWG URLs: parsing, joining, IDNA hosts, query parameters), `std.net.ssh`, `std.net.ssh.sftp` (SSH-2 client and server, port forwarding, SFTP), `std.net.quic` (QUIC v1 with datagrams), `std.net.http3` (HTTP/3, QPACK and WebTransport), `std.io.compression.lz4`, `std.db.sqlite` (SQLite through the system's library, or built in), `std.media.h264` (H.264 encoding with OpenH264, built in), `std.time` (monotonic clock, calendar dates, time zones, RFC 3339), `std.cli` (command-line flags and subcommands), `std.ui` (an immediate-mode GUI), `std.webview` (the system's web view in a native window: WebKitGTK, WebView2, WKWebView), `std.desktop` (desktop shell services: native file pickers and message boxes, single instance, saved window state, an opener for URLs and files, and an updater for Tauri's signed manifests), `std.os.process` (running programs), `std.os.pty` (pseudo-terminals: shells in posix_openpt ptys and Windows ConPTY), `std.os.dbus` (D-Bus clients, without libdbus), `std.window.x11` (X11 screen capture through MIT-SHM, input through XTEST, the cursor through XFIXES), `std.os.signal` (signals as values), `std.sync` (Oneshot, Notify, Semaphore, RwLock, Watch, Broadcast, CancelToken), `std.stream` (merge, buffered, length-delimited frames), `std.actions` (subscribable actions: an `Action<T>` field with subscribe, unsubscribe and emit), `std.io.poll` (readiness of any descriptor), `std.os.unix` (ioctl, TUN/utun devices, inotify/kqueue file watching, sessions, process groups, resource limits, users, uname, statvfs, load), `std.os.windows` (registry, job objects, processes, CPU/memory/disk figures, network adapters, Wintun, UTF-16), `std.os.windows.service` (running as a Windows service, installing and controlling services), `std.os.windows.d3d11` and `std.os.windows.dxgi` (Direct3D 11 devices, resources and the video processor; DXGI adapters, outputs, swapchains and desktop duplication), `std.noise` (Perlin, OpenSimplex2, value and cellular noise, fractals), `std.collision` (2D and 3D overlap tests, ray casts, SAT, a grid and an AABB tree), `std.io.compression.deflate`, `.zlib`, `.gzip` (deflate, zlib and gzip, with CRC-32 and Adler-32), `std.io.archive.zip`, `std.io.archive.tar` (zip and tar/.tar.gz archives, read and written, zip64, pax and GNU long names, path cleaning against traversal), `std.gfx.image` (RGBA images, PNG in and out), `std.gfx.model` (FBX, OBJ and STL models with Assimp's post-processing steps; OBJ and STL out), `std.crypto` (SHA-1/2, BLAKE2b, HMAC, HKDF, PBKDF2, ChaCha20-Poly1305, AES-GCM, X25519, Ed25519, P-256 ECDSA and ECDH, RSA signatures, P-384 verification, PKCS#8/SPKI keys, secure random bytes), `std.crypto.x509` (X.509 certificates: parsing, chain verification, the system trust store, building and signing), `std.crypto.minisign` (minisign, rsign and Tauri updater signatures), `std.encoding.hex`, `std.encoding.base64`, `std.encoding.der` and `std.encoding.pem` (ASN.1 DER and PEM armor), `std.uuid`, `std.encoding.json` (JSON values and typed encoding), `std.audio` (sound playback and mixing), `std.encoding.csv`, `std.encoding.toml`, `std.encoding.yaml` (CSV, TOML and YAML 1.2), `std.text.regex` (regular expressions in linear time), `std.text.unicode` (NFC, NFD, NFKC and NFKD normalization), `std.term.vt` (a headless terminal emulator: screen, scrollback, redraw and diff output), and more in [docs/stdlib.md](docs/stdlib.md) |
| `third_party/` | C sources bic builds and links into programs that use them: the SQLite amalgamation (`std.db.sqlite`'s `useBundled`) and OpenH264's encoder (`std.media.h264`); see [docs/c-interop.md](docs/c-interop.md#static-c-libraries) |
| `editors/` | VS Code extension and TextMate grammar, Neovim and Helix configurations |
| `samples/` | small programs to compile, one language area each, with expected output |
| `examples/` | larger runnable examples, including the spec's full example |
| `tests/` | `run/` (programs + expected output), `errors/` (programs that must fail), and `runner.bi`, the integration tests |
| `scripts/` | `install.sh` and `install.ps1`, the first-install scripts |
| `bench/` | Bismuth vs C benchmarks |
| `tools/ci`, `.github/workflows` | CI and the release workflow (run on the mesh's git) |

## Building and tests

bic is built by a bic; no other compiler is needed.
`tools/ci/bootstrap.sh` downloads the latest released bic, has it build
stage 1 from `compiler/`, stage 1 build stage 2 and stage 2 build stage 3,
and checks that stages 2 and 3 are the same bytes:

```bash
tools/ci/bootstrap.sh ./bic [VERSION]                # bic from a released one, built by itself
compiler/build.sh BIC ./bic [VERSION] [flags...]     # one build with a bic you already have
tools/ci/package.sh VERSION [OUT]                    # bic, bils and bimake for every platform, packaged (BIC=path uses that bic)
```

```bash
(cd compiler && ../bic run --no-lint unittest.bi)    # the compiler's unit tests (-v, -run SUBSTRING)
./bic run tests/runner.bi -- --bic ./bic             # programs, errors, cross builds, debug info, C interop, GPU, TLS, self-hosting (-v, -run REGEXP)
BIC_INTERP=1 ./bic run tests/runner.bi -- --bic ./bic   # tests/run's programs through the IR interpreter
BIC_WEB=1 ./bic run tests/runner.bi -- --bic ./bic -run TestRun   # tests/run's programs as WebAssembly under node (Node 24 for tasks)
tools/ci/check-programs.sh ./bic [flags]             # every sample and test program against its .out, natively
```

Fixes are checked with small, scoped tests on the hosts they concern.
CI (`.github/workflows/ci.yml`) is the full sweep, run by hand (a push
starts nothing): these on Linux, with the Windows and arm64 builds of
`bic` compiling them on Windows and arm64 Linux, and on Linux and Windows
it installs, reinstalls, upgrades and uninstalls the release packages
(`tools/ci/test-install.sh`, `test-install.ps1`).
Releases come from `.github/workflows/release.yml`, run by hand on `main`:
it builds `bic` for every platform, checks that it reproduces itself,
runs the programs in the default profile and the install test on each OS
picked, and publishes `v0.1.<commit count>` with the packages; the
compiler's unit and integration tests and the other profiles are CI's. For a change you're
confident in, tick **Skip tests**: the run builds and publishes only, which
takes minutes instead of the full test matrix, and the release notes say so.

## Status and roadmap

[docs/compiler.md](docs/compiler.md#status) lists what is implemented and
what is not yet (hot reload, HTTP/2, a Windows CA store for TLS, gamepads on macOS). Planned work:

| Issue | What |
|---|---|
| [#9](https://git.philab.io/ryan/bismuth/issues/9) | native arm64 code: Linux and Apple Silicon Mach-O are done, C structs by value included ([docs/arm64.md](docs/arm64.md)); Windows on Arm waits for hardware to test on |
| [#26](https://git.philab.io/ryan/bismuth/issues/26) | run the macOS builds (executables, std, window and Metal, `.app` bundles, install) once the macOS runner is back |
| [#12](https://git.philab.io/ryan/bismuth/issues/12) | debug information: done for ELF and Mach-O (DWARF lines, functions, variables) and Windows (PDB); left: inlined frames, scopes, CFI, and running it in lldb on a Mac and Visual Studio on Windows |
| [#16](https://git.philab.io/ryan/bismuth/issues/16) | renderer slice 2: **done**: `std gfx` draws (buffers, images, samplers, pipelines from Bismuth shaders, bindings, per-thread encoders) on Vulkan, Direct3D 12, Direct3D 11 and Metal, with headless devices, `examples/triangle` and `examples/sprites`, and benchmarks against bgfx ([docs/graphics.md](docs/graphics.md), [bench/gfx/RESULTS.md](bench/gfx/RESULTS.md)) |
| [#63](https://git.philab.io/ryan/bismuth/issues/63) | renderer slice 3: **done**: compute passes and storage buffers, mipmaps, MSAA, sampled depth images, sorted passes, translating a pass's encoders in parallel, GPU timestamps; next ([#89](https://git.philab.io/ryan/bismuth/issues/89)): the benchmarks against bgfx on more machines |
| [#17](https://git.philab.io/ryan/bismuth/issues/17) | shaders in Bismuth, compiled to SPIR-V, MSL and HLSL: **done** ([docs/shaders.md](docs/shaders.md)); next: `match` and `ref` parameters in shaders, more texture kinds |
| [#18](https://git.philab.io/ryan/bismuth/issues/18) | native Wayland for `std window`: done (xdg-shell, libdecor or server-side decorations, xkbcommon text, Vulkan surface; variadic C function pointers); left: HiDPI scale, preedit text, a GNOME run |
| [#21](https://git.philab.io/ryan/bismuth/issues/21) | `std ui`, an immediate-mode GUI: the context, layout, widgets, theming, TrueType text, drawing on the GPU through `std gfx` (`examples/ui`) and a CPU renderer are in ([wiki](wiki/User-Interfaces.md)); next: IME, clipboard, accessibility |
