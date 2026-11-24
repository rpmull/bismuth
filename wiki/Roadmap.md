# Roadmap

Where Bismuth is going: tracked work, features the spec defines but the
compiler doesn't implement yet, and design questions still open. Status as
of November 2026. The live list is the
[issue tracker](https://git.philab.io/ryan/bismuth/issues); the compiler's
own status section is in [`docs/compiler.md`](../docs/compiler.md#status).

## Tracked work

| Issue | Feature | Where it stands |
|---|---|---|
| [#9](https://git.philab.io/ryan/bismuth/issues/9) | **Native arm64 code** | Linux arm64 is done and tested in CI on a Raspberry Pi, including C structs by value (HFAs in V registers, AAPCS64 in both directions) and the first arm64 optimizations (division by constants, shifted operands and `madd`, `cbz`). Mach-O arm64 for Apple Silicon is in too, so Macs no longer need Rosetta 2. Left: Windows on Arm, waiting on hardware to test on. |
| [#26](https://git.philab.io/ryan/bismuth/issues/26) | **Run everything on a real Mac** | macOS executables, std on Darwin, the Cocoa window, Metal, `.app` bundles and the installer are built and checked structurally, but haven't run in CI yet. Waiting on the macOS runner. |
| [#12](https://git.philab.io/ryan/bismuth/issues/12) | **Debug information** | Done: `-g`/`--debug` carry source positions through the optimizer to DWARF line tables, functions and variables (location lists at `-Og`) for ELF (x86-64 and arm64; gdb and lldb step by source line and print locals) and Mach-O (a `__DWARF` segment lldb reads without a dSYM), and CodeView in a PDB beside Windows executables (checked with `llvm-pdbutil`). Left: run it in lldb on a Mac and in Visual Studio, WinDbg and RemedyBG on Windows; inlined frames (`DW_TAG_inlined_subroutine`) at `-O2`, lexical scopes, variables split by SROA, call frame information. |
| [#16](https://git.philab.io/ryan/bismuth/issues/16) | **Renderer slice 2** | **Done.** `gfx` draws: buffers, images, samplers, shaders, pipelines and bindings from descriptor literals behind generational handles; per-thread encoders whose command streams `endPass` translates in order; Vulkan dynamic rendering, Direct3D 11 and Metal to match, and a new **Direct3D 12** backend; headless devices for tests and tools; `examples/triangle` and `examples/sprites`; pixel tests against the CPU rasterizer on every backend CI has; benchmarks against bgfx in `bench/gfx` ([RESULTS.md](../bench/gfx/RESULTS.md)). Next: renderer slice 3, [#63](https://git.philab.io/ryan/bismuth/issues/63). |
| [#63](https://git.philab.io/ryan/bismuth/issues/63) | **Renderer slice 3** | **Done.** Compute passes and storage buffers (read back with `readBuffer`, read by any stage), mipmaps and their generation, MSAA render targets and resolves (the window's too), sampling depth images, sorted passes (`PassDesc.sort`, `setSortKey`), translating a pass's encoders in parallel (Vulkan secondary command buffers, D3D12 command lists, Metal parallel render encoders), GPU timestamps (`Options.timing`) in the benchmarks, and Metal pipelines kept on disk. Tested on Vulkan (lavapipe, under the validation layer); Direct3D 11 and 12 run the same test in CI on torus. |
| [#89](https://git.philab.io/ryan/bismuth/issues/89) | **Slice 3 follow-ups** | In progress. `bench/gfx` against bgfx has run on d6 (Vulkan, D3D12, D3D11) and razer (Vulkan on Linux), with the sorted and parallel cases; the lavapipe crash once seen with Mesa 26 does not happen with main on Mesa 26.0.8. Left: torus again, the macbook, and the clear-only frame on Vulkan against bgfx. |
| [#17](https://git.philab.io/ryan/bismuth/issues/17) | **Shaders in Bismuth** | **Done.** Functions marked `@vertex`, `@fragment` or `@compute`, in a checked subset of the language (scalars, vectors, `mat4`, structs, fixed arrays, control flow), compile to SPIR-V, MSL and HLSL with no external toolchain; `core.shader(fn)` embeds them at compile time. Vertex layouts and bindings come from the struct types; the same functions run on the CPU and in the interpreter, and CI runs a compute shader on Vulkan (lavapipe) against the CPU. Built-in color, sprite and GUI shaders are in `std.gfx`. Precompiled DXBC and Metal libraries followed in [#68](https://git.philab.io/ryan/bismuth/issues/68). Next: `match`, `ref` parameters, more texture kinds. See [`docs/shaders.md`](../docs/shaders.md). |
| [#68](https://git.philab.io/ryan/bismuth/issues/68) | **Precompiled shader binaries** | **Done.** Where bic runs on Windows, `core.shader` also holds DXBC from `d3dcompiler_47.dll`; on a Mac with Xcode, a Metal library. Direct3D and Metal then create shaders without compiling them at startup (`dev.sourceCompiles()` stays 0); a Windows program cross-built on Linux compiles its HLSL once and keeps it in a shader cache on disk (`BISMUTH_SHADER_CACHE`). `bic shader` writes `.bishader` packages, which `gfx.loadShader(path)` reads, for shaders a program wasn't built with. See [Windows and graphics](Graphics-and-Windows.md#precompiled-shaders-and-shader-packages). |
| [#18](https://git.philab.io/ryan/bismuth/issues/18) | **Native Wayland** | Done: `std window` on `xdg-shell` by default when `WAYLAND_DISPLAY` is set (`BISMUTH_WINDOW=x11` keeps X11), with server-side or libdecor decorations, xkbcommon text and `zwp_text_input_v3` input methods (`Text` events after `w.textInput(true)`), and a Wayland Vulkan surface in `gfx`; the compiler gained variadic C function pointer types for it. Tested under weston. Left: HiDPI (buffer and fractional scale), preedit text and compose sequences, and a run on GNOME with libdecor's GTK plugin. |
| [#70](https://git.philab.io/ryan/bismuth/issues/70) | **Self-hosting** | **Done.** `bic` is written in Bismuth (`compiler/`) and builds itself: `tools/ci/bootstrap.sh` starts from a released `bic`, and the second and third stages it builds are byte for byte the same. It is a file-for-file port of the Go compiler it replaced, checked against it at every stage (the same diagnostics, the same IR after each optimizer pass, byte-identical executables on every target) ([compiler/README.md](../compiler/README.md)). Building Bismuth no longer needs Go. |
| [#21](https://git.philab.io/ryan/bismuth/issues/21) | **`std ui`** | First slice in: an immediate-mode GUI (`if gui.button("Save") { ... }`) with windows, layout (lines, columns, tables, scrolling regions), labels, buttons, checkboxes, sliders, text fields, headers and tree nodes; a TrueType parser and rasterizer, a glyph atlas, UTF-8 and DPI scaling, all in Bismuth; theming with rounded corners, outlines and soft or hard shadows, and custom widgets drawn with anti-aliased shapes, with overlays for tooltips and dropdowns; frames come out as vertices, indices and draw commands, drawn on the GPU through `gfx` (`ui.gpu`, `examples/ui`) and by a CPU renderer for the tests, which check the two give the same pixels ([User interfaces](User-Interfaces.md)). Left: text input events on X11, Windows and macOS, IME composition, the clipboard, kerning, and an accessibility tree. |
| [#78](https://git.philab.io/ryan/bismuth/issues/78) | **Libraries to replace Rust in phosphorus** | In progress. Done: the M:N task scheduler (epoll, kqueue, AFD on Windows), `std.sync`, `std.stream`, signals, Unix sockets, `std.io.poll`, streaming HTTP bodies and a router with middleware, RFC 6455 WebSocket, socket options, a WHATWG `Url`, TLS 1.3 and 1.2 without OpenSSL with X.509 and the OS trust stores, ECDSA, Ed25519, X25519, ChaCha20-Poly1305, AES-GCM, BLAKE2 and RSA, SSH and SFTP, QUIC, HTTP/3 and WebTransport, serde-like attributes and a streaming JSON parser, YAML, a VT100 terminal emulator, `std.os.unix`, Win32 bindings, Windows services, D-Bus, X11 capture and input, `bic ts` (TypeScript declarations) and a fast multithreaded allocator (`--allocator=bismuth`). a bundled SQLite and OpenH264 linked into Linux, Windows and macOS executables (static C libraries). |
| [#79](https://git.philab.io/ryan/bismuth/issues/79) | **SIMD vector types** | **Done.** Vector types in the IR (`f32x2`, `f32x4`, `f64x2`, `i32x4`, `i32x8`), packed SSE in the x86-64 backend, and an SLP vectorizer that packs matching scalar operations on adjacent memory, so `vec2`/`vec4` math, `mat4 * vec4` and n-body's velocity updates run as `mulps`/`addps`. Results stay bit-identical: nothing is reassociated. |
| [#80](https://git.philab.io/ryan/bismuth/issues/80) | **Alias analysis by stride and offset** | **Done.** Two elements of one list are addresses at the same base plus multiples of the element size, so a store to one field can't overlap a load of another; invariant loads leave loops (nbody's inner loop). |
| [#81](https://git.philab.io/ryan/bismuth/issues/81) | **False dependencies of scalar float instructions** | **Done.** `sqrtss`, `cvtsi2sd` and friends write only the low lane; the backend clears the destination first, as gcc and LLVM do, so the CPU doesn't wait for the register's old value. |
| [#82](https://git.philab.io/ryan/bismuth/issues/82) | **Float-heavy benchmarks** | **Done.** Matrix multiply, a particle update, spectral norm and a small ray tracer in `bench/`, with C and Rust twins ([`docs/compiler.md`](../docs/compiler.md#performance) has the timings). |
| [#83](https://git.philab.io/ryan/bismuth/issues/83) | **Bounds checks in affine loops** | **Done.** When every checked index is affine in the loop variable, the largest is tested once before the loop and a copy without checks runs; the checked loop stays as the fallback, so a panic happens at the same iteration (matmul 339 → 264 ms). |
| [#84](https://git.philab.io/ryan/bismuth/issues/84) | **Loop vectorizer for float lists** | **Done.** Innermost counted loops over float lists (`c[j] += a * b[j]`) run as vector code with a scalar remainder and a run-time overlap check, with bit-identical results (matmul 270 → 154 ms). Next: unrolling the vector loops, vectorized reductions where reassociation is allowed, and NEON. |

Recently finished: precompiled shader binaries and `.bishader` packages
(#68); the compiler written in Bismuth (#70), which since runs the
optimizer and instruction selection on every core (#76); Windows
executables no longer up to seven times larger than Linux ones (#74: a
function that never returns, such as `panic`, is no longer inlined at
every bounds check); game maths (`std.noise`, distributions and weighted
choice in `std.rand`, `std.collision` with a grid and an AABB tree;
[Game maths](Game-Math.md)); deflate, zlib and gzip (`std.io.compression`, streamed too) and PNG decoding and encoding in `std.gfx.image`, with gzip bodies in the HTTP client; running programs with `std.os.process` (arguments as a
list with no shell, pipes, exit codes and signals, environment and working
directory, on Linux, macOS and Windows); shaders written in Bismuth (#17); C#-style dotted namespaces for imports, with the
standard library under `std` (`import std.net.http;`); native Wayland
windows with variadic C function pointer types (#18); app packaging (#19:
`bic build --app` writes signed macOS `.app` bundles, and Windows
executables get a manifest, an icon and version information; the bundle
still has to run on a real Mac, #26); structs by value in C callbacks
(`export c fn`) on every x86-64 target, Windows included, and
`extern com fn` types for COM methods that return structs (#20); build
profiles and gcc-style flags (#8), checked-in C bindings with
`bic bindgen` (#7), `bic install`/`upgrade`/`uninstall` (#6), windows and
a rendered frame on all three OSes (#10), and a fix for match arms ending
in a bound error value (#22).

The standard library gained SQLite (`std.db.sqlite`): the system's
library loaded at run time, `?` parameters, a prepared-statement cache,
rows into structs by column name, untyped rows, and transactions that roll
back unless committed ([Databases with SQLite](Databases.md)). Not yet:
user-defined SQL functions, the backup and incremental blob APIs,
`sqlite3_interrupt`, and sharing one connection between threads.
`sqlite.useBundled()` links SQLite into a Linux or Windows program instead
of loading the system's library.

Also new: regular expressions, `std.text.regex`: a Thompson NFA run
by a lazy DFA, a Pike VM and a bounded backtracker, so every search is
linear in the text ([Regular expressions](Regular-Expressions.md)). Left
for later: Unicode classes (`\p{L}`), Unicode-aware `\w` and `\b`, and
multi-character case folds; backreferences and look-around are left out
on purpose, as they can't be matched in linear time.

### Known bugs

| Issue | Bug | Where it stands |
|---|---|---|
| [#71](https://git.philab.io/ryan/bismuth/issues/71) | **A local returned from an `if`-expression branch is moved out and left empty** | To do. After `let alias = if path.len() > 10 { "x" } else { path };`, `path` reads as empty: a local that a branch yields is moved into the result even when it is used afterwards. |
| [#75](https://git.philab.io/ryan/bismuth/issues/75) | **Copy warning suggests `view` for a function used as a callback** | To do. Following the advice breaks the build when the function is passed as a value whose type takes the parameter by copy (an HTTP handler, say); ignore the warning there. |

### Suggested order of the graphics work

1. `std ui` text input and IME (#21; it draws on the GPU since `ui.gpu`)
2. Benchmarks against bgfx on more machines (#89)

(Native Wayland, #18, `.app` bundles with Windows resources, #19,
struct-valued C callbacks on Windows, #20, Bismuth shaders, #17,
renderer slices 2 and 3, #16 and #63, and precompiled shader binaries,
#68, are done.)

## In the spec, not implemented yet

| Feature | Today |
|---|---|
| **Hot reload** (`@hot`, `@hot(onReload: f)`): edit a function while the program runs, keeping state, with a migration hook when a struct's layout changes | `@hot` is accepted with a warning and compiles as a normal function |
| `net` `codec: .json` and `tickRate` | accepted and reserved; `std.encoding.json` exists, but messages would need every type the binary codec sends (enums with data) to have a JSON form first |
| HTTP/2, cookies | not yet; HTTP/1.1 with streamed bodies both ways, SSE and protocol switches is done |
| A glTF loader for meshes and scenes | planned in `std.gfx.model`, beside FBX, OBJ and STL, on the JSON module |
| Ray and swept-shape queries on `collision.AabbTree`, GJK/EPA for convex 3D shapes | not yet: query the tree with a ray's bounds, then cast against each candidate |
| Audio on macOS (`std.audio`) | `audio.open` returns `Unsupported` (the mixer and the offline backend work); an AudioQueue backend is planned. Linux (PulseAudio, ALSA) and Windows (WASAPI) are done |
| Ogg Vorbis in `std.audio` | `decode` recognises Ogg files and returns `Unsupported`; WAV works. The decoder is a follow-up |
| Gamepads on macOS (`std.gamepad`) | `gamepad.open` returns `Unsupported` (virtual pads work); IOKit HID is planned. Linux (evdev) and Windows (XInput) are done |

## Toolchain and compiler

- **A project manifest and build configuration**: library search paths
  (`-L`-style), a library's file name per target when it isn't
  `lib<name>.so`, per-machine overrides, and eventually packages with
  per-package optimization levels (so a debug build can optimize std and
  leave your code easy to step through).
- **Static linking**: static archives and object files, once `bic` has a
  static linker. Today only shared libraries link.
- **More C in bindings**: extern variables, bit-fields, unions with named
  members, typed function pointers; a per-module default `@link`; and
  `bic bindgen --check` for CI to catch stale bindings. Later, a decision on
  whether `import c` stays or becomes `bindgen` run at build time.
- **Lifetime checks for queries**: a linq query's lambdas capture locals by
  reference and the source must outlive the query; neither is checked yet.
- **Performance**: float code: SIMD vector types and an SLP vectorizer
  (#79), a loop vectorizer (#84), alias analysis by stride and offset
  (#80), no false dependencies in scalar float instructions (#81), bounds
  checks hoisted out of affine loops (#83) and benchmarks to measure them
  (#82) are done; next are unrolling the vector loops, vectorized
  reductions where reassociation is allowed (NEON is done, #426). Also: on arm64,
  `tbz`, `ldp`/`stp` pairing of adjacent accesses and LSE atomics;
  type-based alias analysis turned on once the frontend guarantees it.
- **Editor**: a tree-sitter grammar (for Helix and Neovim highlighting),
  hover and navigation inside std files, renaming named arguments.

## Standard library

- **Dates and times** (`std.time`): parsing by a `strftime` pattern
  (`strptime`); names of months and days in languages other than English;
  leap seconds (Unix time, and so `std.time`, has none); on Windows, the
  zone's history (`GetTimeZoneInformationForYear` per year, where today the
  current rule is applied to every year) and IANA names without a
  `ZONEINFO` directory (Windows ships no zone files).
- **Command-line flags** (`std.cli`): flags inherited by subcommands,
  values from environment variables, choices restricted to a set, a
  `--no-name` form for bools, and shell completion scripts.
- **Cryptography**: `std.crypto` has SHA-1, SHA-2 and BLAKE2b, HMAC,
  HKDF, PBKDF2, AES-GCM, ChaCha20-Poly1305 and XChaCha20-Poly1305, X25519,
  Ed25519, ECDSA and ECDH on P-256, RSA signatures, PKCS#8 and
  SubjectPublicKeyInfo keys with PEM, a constant-time compare and the OS's
  random bytes, and `std.uuid` makes v4 and v7 UUIDs
  ([Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md)).
  Not yet: RSA key generation, P-384 signing and ECDH (P-384 ECDSA verification is done), memory-hard password hashes (Argon2,
  scrypt), SHA-3, and the CPU's AES and SHA instructions.

- **Data formats** (`std.encoding.csv`, `std.encoding.toml`): reading
  CSV rows and TOML tables into structs by field name, which needs the
  compiler to give per-type field names (shared with the JSON work);
  CSV over `net` streams (their reads are async); keeping comments and
  layout when a TOML document is edited and written back; TOML 1.1.

## Open design questions

These are from the [spec](../docs/spec.md#open-questions) and are
deliberately undecided. Feedback is welcome on the issue tracker.

- **Block values.** A block's value is its last expression without `;`, as
  in Rust, so one stray `;` makes a block `void`. Should `return` be
  required everywhere instead?
- **Mutating method calls.** Today it's `ref player.takeHit(25);`.
  Alternatives are `player.takeHit!(25);`, or no marker for methods,
  relying on the receiver being a `var`.
- **Variable syntax.** `let i32 a` keeps types first, as in parameters;
  `let a: i32` is more familiar. Which reads better?
- **Units of measure.** Only `Angle` (and `Duration`) are checked unit
  types. Should `m`, `s` and `m/s` become checked types too?
- **Contracts.** Ranged types cover part of the need. Are `expect`/`ensure`
  invariant checks wanted as well?
- **Default alignment.** Should plain structs stay naturally aligned, or
  should `packed` be the default with an aligned opt-out?
- **Hot reload scope.** Per function (`@hot`), per module, or the whole
  program in dev builds?
- **Interfaces.** A struct extends at most one other. Should there also be
  interfaces without fields that a struct can take several of (dispatched
  through a second pointer, as Go's are), or do base structs, generic
  bounds and function-typed fields cover enough? See
  [Inheritance and components](Inheritance-and-Components.md#when-to-use-something-else).

## How the language changes

Breaking syntax changes come with an automatic rewrite. When function
bodies moved from `fn f() : T -> { ... }` to `fn f() : T { ... }` in
November 2026, the old form became an error and `bic fmt --fix -w .`
rewrites it. When `Rc<T>` was renamed `Shared<T>` the same month, `Rc`
kept compiling with a warning, and the same command renames it. Expect
the same for any future change.

Added in November 2026: struct inheritance with `virtual fn`, required
methods, `super`, `is` and `as`, and methods written in a struct's body
([Inheritance and components](Inheritance-and-Components.md)). Generic
and `packed` structs can't extend or be extended yet, and there are no field-less
interfaces (an open question above).
