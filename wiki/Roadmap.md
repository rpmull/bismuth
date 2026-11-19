# Roadmap

Where Bismuth is going: tracked work, features the spec defines but the
compiler doesn't implement yet, and design questions still open. Status as
of November 2026. The live list is the
[issue tracker](https://git.philab.io/ryan/bismuth/issues); the compiler's
own status section is in [`docs/compiler.md`](../docs/compiler.md#status).

## Tracked work

| Issue | Feature | Where it stands |
|---|---|---|
| [#9](https://git.philab.io/ryan/bismuth/issues/9) | **Native arm64 code** | Linux arm64 is done and tested in CI on a Raspberry Pi. Next: Mach-O arm64 for Apple Silicon (so Macs stop needing Rosetta 2), C structs by value on arm64, then arm64-specific optimizations. Windows on Arm later. |
| [#26](https://git.philab.io/ryan/bismuth/issues/26) | **Run everything on a real Mac** | macOS executables, std on Darwin, the Cocoa window, Metal and the installer are built and checked structurally, but haven't run in CI yet. Waiting on the macOS runner. |
| [#12](https://git.philab.io/ryan/bismuth/issues/12) | **Debug information** | Carry source positions through the optimizer, then DWARF line tables for ELF (gdb/lldb stepping by source line, `perf` with lines), then Mach-O, then variables at `-Og`, then CodeView/PDB for Visual Studio, WinDbg and RemedyBG. `--debug` will turn it on. |
| [#16](https://git.philab.io/ryan/bismuth/issues/16) | **Renderer slice 2** | `gfx` learns to draw: buffers, images, samplers, pipelines, bindings, per-thread encoders, draws; Vulkan dynamic rendering; D3D11 and Metal to match; a new **Direct3D 12** backend; triangle and sprite examples; benchmarks against bgfx. |
| [#17](https://git.philab.io/ryan/bismuth/issues/17) | **Shaders in Bismuth** | **Done.** Functions marked `@vertex`, `@fragment` or `@compute`, in a checked subset of the language (scalars, vectors, `mat4`, structs, fixed arrays, control flow), compile to SPIR-V, MSL and HLSL with no external toolchain; `core.shader(fn)` embeds them at compile time. Vertex layouts and bindings come from the struct types; the same functions run on the CPU and in the interpreter, and CI runs a compute shader on Vulkan (lavapipe) against the CPU. Built-in color, sprite and GUI shaders are in `std.gfx`. Next: `match`, `ref` parameters, more texture kinds. See [`docs/shaders.md`](../docs/shaders.md). |
| [#18](https://git.philab.io/ryan/bismuth/issues/18) | **Native Wayland** | `std window` on `xdg-shell` by default when `WAYLAND_DISPLAY` is set (X11 stays available), with server-side or libdecor decorations, xkbcommon text input and a Wayland Vulkan surface. Needs variadic C function pointer types in the compiler. |
| [#21](https://git.philab.io/ryan/bismuth/issues/21) | **`std ui`** | An immediate-mode GUI on `gfx` (`if ui.button("Save") { ... }`): layout, widgets, a TrueType rasterizer and glyph atlas, text input with IME, clipboard, DPI scaling; later an accessibility tree. |
| [#19](https://git.philab.io/ryan/bismuth/issues/19) | **App packaging** | `bic build --app` for macOS `.app` bundles (Info.plist, icon, signing, a path to notarization); a `.rsrc` section for Windows executables (manifest with DPI awareness, icon, version info). |
| [#20](https://git.philab.io/ryan/bismuth/issues/20) | **Struct-valued C callbacks on Windows** | `export c fn` taking or returning structs by value under the Win64 convention, and COM methods that return structs (needed by D3D12). |

Recently finished: shaders written in Bismuth (#17), C#-style dotted namespaces for imports, with the
standard library under `std` (`import std.net.http;`), build profiles and gcc-style flags (#8), checked-in C
bindings with `bic bindgen` (#7), `bic install`/`upgrade`/`uninstall`
(#6), windows and a rendered frame on all three OSes (#10), and a fix for
match arms ending in a bound error value (#22).

### Suggested order of the graphics work

1. Renderer slice 2 (#16)
2. Native Wayland (#18)
3. `std ui`, text rendering and input (#21)
4. Bismuth shaders (#17): done
5. `.app` bundles and Windows resources (#19)
6. Struct-valued C callbacks on Windows (#20)

## In the spec, not implemented yet

| Feature | Today |
|---|---|
| **Hot reload** (`@hot`, `@hot(onReload: f)`): edit a function while the program runs, keeping state, with a migration hook when a struct's layout changes | `@hot` is accepted with a warning and compiles as a normal function |
| `net` `codec: .json` and `tickRate` | accepted and reserved |
| HTTP/2, `gzip`, cookies, streaming request/response bodies | not yet; bodies are read whole into memory |
| A Windows CA store for TLS | pass `caFile` or set `SSL_CERT_FILE` on Windows |
| Recovering from a panic in an HTTP handler | a handler panic is fatal |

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
- **Tasks on a shared scheduler**: tasks currently each get an OS thread;
  `parallel for` already uses the shared pool.
- **Lifetime checks for queries**: a linq query's lambdas capture locals by
  reference and the source must outlive the query; neither is checked yet.
- **Performance**: auto-vectorization; on arm64, magic-number division,
  `madd`/shifted-operand folding, `cbz`/`tbz`, `ldp`/`stp` pairing and LSE
  atomics; type-based alias analysis turned on once the frontend
  guarantees it.
- **Editor**: a tree-sitter grammar (for Helix and Neovim highlighting),
  hover and navigation inside std files, renaming named arguments.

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

## How the language changes

Breaking syntax changes come with an automatic rewrite. When function
bodies moved from `fn f() : T -> { ... }` to `fn f() : T { ... }` in
November 2026, the old form became an error and `bic fmt --fix -w .`
rewrites it. Expect the same for any future change.
