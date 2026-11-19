# C interop: reading headers, bindings and linking

Issue #7 asked whether `import c "gfx.h" as rl link "libgfx.so";` is the
right model for calling C from Bismuth, or an odd mix of source and build
configuration. This document compares how other languages do it, gives
the model Bismuth adopts and why, and records what is done and what comes
next.

## Where Bismuth was

`import c` ran the build machine's C preprocessor (`cc -E`) on every
compile, parsed the declarations, and mapped C types one to one. That made
the one-line import pleasant, and caused these problems:

- **No C compiler, no build.** Every build of a program that imports a
  header needs `cc`. Most Windows machines have none.
- **The host's header, not the target's.** The header was preprocessed
  with the build machine's macros, and its types were laid out with Linux
  x86-64 sizes for every target. `long` was 8 bytes under
  `--target windows`, where it is 4 (LLP64), so any struct or function
  using `long` had the wrong layout or signature on Windows.
- **Library files in source.** `link "libgfx.so"` names a Linux file. The
  same source could not link `gfx.dll` or `libgfx.dylib`, and on Windows
  the header's functions were imported from the C runtime instead of the
  library.
- **Not reproducible.** What a build sees depends on the machine's
  compiler and system headers, and the language server ran the
  preprocessor on each analysis.

The standard library never used `import c`. It declares `extern c fn`s by
hand, with `@cname` and `@link("kernel32")`.

## How others do it

| Language | Reads C headers when | Declarations live in | Library named in | Needs a C toolchain to build |
|---|---|---|---|---|
| Zig | every compile (`@cImport`, translate-c on a bundled clang) | the header | `build.zig` (`linkSystemLibrary`), or `extern "lib"` in source | no: Zig ships clang and libc headers for its targets |
| Rust | at generation time (bindgen on libclang), in `build.rs` or ahead of time | generated Rust, often checked in (`-sys` crates, the `libc` crate) | source (`#[link(name = "foo")]`) or `build.rs` (`cargo:rustc-link-lib`); search paths in `build.rs` | no, with checked-in bindings |
| Go (cgo) | every build (the comment preamble is C) | the preamble | `#cgo LDFLAGS: -lfoo`, per OS with `#cgo windows LDFLAGS:` | yes, for the target. cgo is why cross-compiling Go is easy only without C |
| Swift | every compile (the Clang importer is in the compiler) | the header, found through a module map | the module map (`link "foo"`), or SwiftPM `systemLibrary` | no extra one: Swift ships clang |
| Odin | never | hand-written `foreign` blocks (the `vendor:` collection ships them) | source: `foreign import lib "system:foo"`, chosen per OS with `when ODIN_OS == ...` | no |
| Jai | at generation time (the `Bindings_Generator` module uses libclang in a metaprogram) | generated Jai, one file per OS, checked in | source: `#foreign_library "foo"`, the extension added per platform | no |
| Nim | every compile, by the C compiler Nim emits code for | `{.importc, header: "foo.h".}` pragmas, or generated (c2nim, Futhark) | `{.dynlib: "libfoo.so".}`, picked per OS with `when defined(windows)` | yes: Nim compiles to C |
| C# | never (ClangSharp's generator, run by hand) | `[DllImport]` / `[LibraryImport]` declarations, checked in | source: `[DllImport("foo")]`. The runtime tries `foo.dll`, `libfoo.so` and `libfoo.dylib`, and `NativeLibrary.SetDllImportResolver` overrides it | no |

The pattern is clear:

- **Reading headers at every compile works when the compiler carries its
  own C front end and target headers.** Zig and Swift bundle clang; Nim and
  cgo use the C compiler they need anyway. Zig has accepted moving
  `@cImport` out of the language into the build system (translate-c as a
  build step), because the import ties every compile to a C front end and
  makes caching and tooling harder. bic is a Go program with no C front
  end, so it borrowed the build machine's: the worst case of the model.
- **Languages that build without a C toolchain use declarations in their
  own syntax**, generated or hand-written, and checked in: Rust's `-sys`
  crates, Odin, Jai and C#. Generation runs once, on a machine with clang
  or cc, and the output is reviewed like code.
- **The library's name is in source; where to find it, and how to link
  it, is build configuration.** Rust's `#[link(name = "foo")]`, Odin's
  `"system:foo"`, Jai's `#foreign_library "foo"` and C#'s
  `DllImport("foo")` all name the library without its platform's prefix
  and extension. Search paths, static or dynamic linking, and versioned
  file names come from `build.rs`, the build file or the command line.
  Which library provides `InitWindow` is a fact about the binding, like
  its signature. Where `libgfx.so` sits on this machine is not.
- **Bindings are per target.** A header with `long`, `#ifdef _WIN32` or a
  platform typedef produces different declarations for each target.
  bindgen output is target-specific, Jai generates one file per OS, and
  the Rust `libc` crate is written per target.

## The model for Bismuth

1. **Bindings are ordinary Bismuth source.**
   `bic bindgen gfx.h -o gfx.bi` writes the header's functions, structs,
   enums and constants as `extern c fn`, `struct`, `type` and `const`
   declarations. The output is checked in and imported like any other
   module (`import gfx as rl;`). Building needs no C compiler and gives
   the same result on every machine. Generating does need one; that runs
   once, when the header changes.
2. **Bindings are generated for every target.** bindgen preprocesses the
   header as each target's compiler would (its OS macros, Windows's LLP64
   sizes) and compares the three results. When they agree, it writes one
   file. When they differ, it writes `gfx_linux.bi`, `gfx_windows.bi` and
   `gfx_darwin.bi`, and `import gfx` picks the target's file, as the
   standard library picks its per-OS files.
3. **Source names the library, not its file.** `@link("gfx")` links
   `libgfx.so` on Linux, `gfx.dll` on Windows and `libgfx.dylib` on macOS.
   A Linux executable looks beside itself first (RUNPATH `$ORIGIN`), as a
   Windows one does, and `bic run` adds the program's directory to the
   loader's search path. Search paths, static linking and per-machine
   overrides belong on the command line and in the project manifest that
   build profiles (#8) introduce, not in `.bi` files.
4. **`import c` stays as a convenience for exploring a header.** It shares
   bindgen's preprocessor run and parser, so it now uses the target's type
   sizes and macros. It accepts only a bare library name or the target's
   own kind of file. Without a C compiler, it explains how to generate
   bindings instead. It still needs a C compiler on every build machine
   and reads the build machine's system headers, so programs meant for
   others should check in generated bindings.

Why this over the alternatives:

- **Correct cross builds.** A Windows binding is generated for Windows. It
  does not reuse the host's layout. `bic build --target windows` on Linux
  needs nothing the Windows machine would not.
- **Hermetic and cacheable.** Inputs are `.bi` files only. There is no
  dependence on `cc`, system headers or `CC`/`CFLAGS`, so the build
  output depends on the source alone. That also simplifies a future
  compile cache.
- **Readable and reviewable.** The declarations are in the repository. A
  header update shows up as a diff of signatures and layouts, the same in
  code review as in `git blame`.
- **Editor tooling for free.** bils sees ordinary declarations: hover,
  go-to-definition and completion work on C functions and structs without
  running a preprocessor on every keystroke.
- **Fits the language.** The standard library already binds C this way
  (`extern c fn` with `@cname` and `@link`). Generated bindings use the
  same mechanism, so there is one path into C, and `import c` is a
  shortcut to it.
- **Bundling a C front end, as Zig does, is out of reach.** It would make
  bic depend on clang, or require writing a C preprocessor and parser plus
  target system headers. Reading headers at every compile without one is
  the model that broke.
- **Keeping only `import c` keeps every problem above.** A cache would
  speed it up, but builds would still need a C compiler and the host's
  headers.

## What generated bindings look like

```bismuth
// Code generated by bic bindgen from gfx.h; DO NOT EDIT.
//
//   bic bindgen gfx.h -o gfx.bi
//
// The same for Linux, Windows and macOS. The functions come from the
// library "gfx": libgfx.so, gfx.dll or libgfx.dylib.

struct Color {
    u8 r;
    u8 g;
    u8 b;
    u8 a;
}

const RED = Color { r: 230, g: 41, b: 55, a: 255 };   // #define RED (Color){ 230, 41, 55, 255 }
const MAX_FRAMES = 3;

@link("gfx") extern c fn InitWindow(i32 width, i32 height, str title);
@link("gfx") extern c fn LoadDefaultTexture() : Texture;
```

and, from a header whose function returns a pointer:

```bismuth
@link("widgets") unsafe extern c fn widget_new(str name, Shape shape) : *Widget;
```

The rules:

- Only declarations from the header's own directory are emitted, not the
  system headers it includes.
- C types map by size on the target. `long` is `i64` on Linux and macOS
  and `i32` on Windows. `size_t` is `u64`, and fixed-width typedefs map to
  their Bismuth types.
- A `const char*` parameter is a `str`, passed as a pointer to its
  NUL-terminated bytes.
- Functions that take or return other raw pointers are `unsafe extern c
  fn`, callable only inside `unsafe { }`, unless the header marks them
  `@bi.safe`.
- C enums are `type E = i32;` plus `const i32` constants.
- Object-like macros become constants. That covers numbers (with their
  `u`/`l`/`f` suffixes), strings, integer expressions of other constants,
  and compound literals of a struct (`(Color){...}`, designated or not),
  which become struct constants.
- Opaque structs become empty structs, to use through pointers.
- Unions become a byte array of the union's size and alignment, with a
  comment naming the members.
- Function pointers are `*void`.
- What has no Bismuth form yet is left out with a note on stderr: extern
  variables, bit-fields, `static inline` functions (no library exports
  them), function-like macros and `va_list`.
- The first line marks the file as generated, so the compiler does not
  lint its C-style names.

## Status

Done (#7):

- `bic bindgen` with per-target generation and per-target files
  (`m_<os>.bi`, `m_unix.bi`) picked by `import`.
- Library names by target (`@link("gfx")`, `link "gfx"`) with RUNPATH
  `$ORIGIN` on Linux, and `bic run` finding libraries beside the program.
- `import c` with the target's type sizes and OS macros, the target's
  library on Windows and macOS, errors for another OS's library file or a
  static archive, and a clear error without a C compiler.
- Language support the bindings need: struct-valued constants, a `str`
  argument to an `extern c fn` passed as `const char*`, and no naming
  lints in generated files.
- `examples/particles` builds for Linux, Windows and macOS from its
  checked-in `gfx.bi`, with no C compiler.

Done (#20), structs by value in both directions:

- An `export c fn` takes structs by value and returns structs with the
  target's C convention on every x86-64 target. On Windows (Microsoft
  x64), structs of 1, 2, 4 or 8 bytes arrive in an integer register or
  stack slot, floats included, and others as a pointer to the caller's
  copy; a result of 1, 2, 4 or 8 bytes goes back in RAX, and others
  through the hidden pointer that comes in RCX ahead of the arguments
  and goes back in RAX. Linux and macOS use SysV's classification. Its
  parameters and result cannot own memory (`str`, `List<T>`), as C
  copies them bitwise, and a direct call from Bismuth uses the same
  convention as C's.
- COM method pointer types, `extern com fn(*T, ...) : R`. MSVC returns
  every struct from a C++ member function through a hidden pointer
  passed after `this` (and back in RAX), even one a C function would
  return in RAX, such as D3D12's 8-byte `D3D12_CPU_DESCRIPTOR_HANDLE`.
  Elsewhere (the Itanium C++ ABI) a method returns as a C function does,
  so the type is called as `extern c fn` there.
- `tests/cabi_test.go` checks both conventions against a C++ compiler:
  a library with struct-valued callbacks, functions and a virtual class,
  built with the system's `c++` on Linux, and with clang for
  `x86_64-pc-windows-msvc` and lld-link for Windows, where the program
  runs under Wine. `tests/run/cabi_windows.bi` runs in Windows CI and
  checks each struct size class against the convention's scalar form.

Next:

- **Search paths and static linking in the build configuration** (with
  #8): `-L`-style directories, a library's file per target when it isn't
  `lib<name>.so`, and static archives once bic has a static linker.
- **A per-module library default**, so a file of bindings can say
  `@link("gfx")` once instead of on every function.
- **More of C:** extern variables, unions with named members, typed
  function pointers, and bit-fields.
- **`bic bindgen --check`** for CI: regenerate and fail if the checked-in
  bindings are stale (`tests/cinterop_test.go` does this for particles).
- **Decide later whether `import c` stays.** Once bindings cover what
  real headers need, `import c` could be reduced to `bic bindgen` run at
  build time, or deprecated.
