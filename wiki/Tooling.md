# Tooling

Everything ships as two binaries built from this repository:

| Binary | What |
|---|---|
| `bic` | the compiler (`build`, `run`, `check`, `ir`), shader packager (`shader`), C binding generator (`bindgen`), TypeScript declarations (`ts`), formatter (`fmt`), language server (`lsp`), and installer (`install`, `upgrade`, `uninstall`, `version`) |
| `bils` | the language server on its own, for editors that expect a dedicated binary |

`bic` is written in Bismuth and builds itself; it is a single executable
with no runtime dependencies beyond the system's C library. It contains its own optimizer, x86-64 and AArch64
backends and ELF/PE/Mach-O writers: there's no C compiler, assembler or
linker in the pipeline. The full reference is
[`docs/tooling.md`](../docs/tooling.md).

## bic commands

```bash
bic run hello.bi [args...]      # compile to a native executable and run it
bic build game.bi               # write ./game (game.exe for Windows)
bic build -o out/game game.bi   # choose the output path
bic check file.bi               # type-check only
bic ir file.bi                  # print the optimized IR
bic shader -o shaders game.bi   # write each shader stage as a .bishader package, SPIR-V, MSL and HLSL
bic fmt -w .                    # format every .bi file under .
bic bindgen gfx.h -o gfx.bi     # Bismuth bindings for a C header
bic ts -o api.d.ts api.bi       # TypeScript declarations for the types marked @ts (docs/tooling.md)
bic lsp                         # language server on stdio (same as bils)
bic version                     # this bic, the installed one, and what each profile means
```

## Build flags

| Flag | Effect |
|---|---|
| `-o path` | the output file (default: the source's name without `.bi`, plus `.exe` for Windows) |
| *(none)*, `--release` | `-O2` with bounds, division and conversion checks: everyday and shipping builds |
| `--debug` | `-Og -g`: no inlining, frame pointers, all checks, for stepping in a debugger |
| `-O0` `-O1` `-O2` `-O3` `-Os` `-Og` | gcc-style optimization levels (also `-O 2`, `-O=2`); the last one given wins |
| `-g` | debug information (DWARF; a `.pdb` beside Windows executables) and frame pointers |
| `--unchecked` | drop bounds, division and conversion checks (combine with any profile) |
| `--target linux\|windows\|macos` | cross-compile for another OS |
| `--arch amd64\|arm64` | CPU; arm64 is Linux-only so far, and the default on arm64 Linux |
| `--gui` | Windows: a GUI-subsystem program, started without a console window |
| `--app` | macOS: write a `.app` bundle; Windows: the same as `--gui` ([below](#gui-programs-icons-and-app-bundles)) |
| `--icon`, `--app-name`, `--app-id`, `--app-version`, `--company`, `--copyright` | the icon and the version/bundle information of a Windows or macOS program |
| `--manifest file` | Windows: embed this application manifest instead of the default |
| `--sign-identity id` | macOS, on a Mac: sign the `.app` with a Developer ID and the hardened runtime, for notarization |
| `--interp` | run through the IR interpreter instead of native code |
| `--no-lint` | silence naming-convention warnings |

Why `-O2` with checks is the default (and `--release` is the same thing) is
explained, with measurements, on the [Performance](Performance.md#build-profiles)
page.

### What gets built

| Target | Output |
|---|---|
| Linux | ELF, x86-64 or arm64, linked against glibc and libm |
| Windows | PE `.exe`, x86-64, linked against the Universal C Runtime and kernel32 |
| macOS | Mach-O, x86-64 (Apple Silicon runs it through Rosetta 2), ad-hoc signed, linked against libSystem |

Programs link C libraries dynamically, as Go and Rust binaries do.
`bic run` falls back to the IR interpreter where the machine can't run the
target's code, or for the few programs the arm64 backend doesn't cover yet.

Every Windows executable also carries an application manifest that makes
the UTF-8 code page the program's ANSI code page (Windows 10 1903 and
later), so command-line arguments, environment variables and file names
reach a Bismuth program as UTF-8 on every OS.

### GUI programs: icons and app bundles

```bash
bic build --gui --icon icon.png --app-version 1.2.0 app.bi                     # Windows
bic build --app --icon icon.png --app-id com.example.app --target macos app.bi # macOS: app.app
```

On **Windows**, `--icon` (a 1024×1024 PNG, or a `.ico`) becomes the
executable's icon in Explorer, the taskbar and std `window`'s title bar.
GUI programs get version information (Properties → Details:
`--app-name`, `--app-version`, `--company`, `--copyright`) and a manifest
with per-monitor DPI awareness and modern common controls. `--manifest
file.xml` replaces the manifest.

On **macOS**, `--app` writes `Name.app`: `Info.plist` (bundle id from
`--app-id`, version, Retina support), the icon as `AppIcon.icns`, and the
executable signed ad hoc for the bundle, as `codesign --sign -` would.
That runs locally; to ship to other Macs, sign with a Developer ID
(`--sign-identity "Developer ID Application: ..."` on a Mac), then
notarize with `xcrun notarytool` and staple. The steps, and what each
file holds, are in
[`docs/tooling.md`](../docs/tooling.md#gui-programs-icons-manifests-and-app-bundles).

## bic shader

Functions marked `@vertex`, `@fragment` or `@compute` are compiled to
SPIR-V, MSL and HLSL with the rest of the program, and `core.shader(f)`
gives the program a stage as a `ShaderCode` ([shaders](../docs/shaders.md)). `bic build` and `bic run`
also precompile them where the host can make the binary for the target:
DXBC on Windows (through `d3dcompiler_47.dll`) and a Metal library on a
Mac with Xcode. The results are cached under the user's cache folder
(`bismuth/shaders`), and `BIC_SHADER_BINARIES=0` turns this off. Without
a binary, the program compiles the shader from source when it loads it.

```bash
bic shader game.bi                      # every stage, into the current directory
bic shader -o shaders --entry waterVs game.bi   # one stage, into shaders/
```

Flags go before or after the file. `bic shader` writes each stage as `<fn>.bishader`, a package that
`gfx.loadShader(path)` reads at run time (for mods, tools and shaders the
program wasn't built with), and as `<fn>.spv`, `<fn>.metal` and
`<fn>.hlsl` for tools such as `spirv-val`, RenderDoc or Xcode, with
`<fn>.dxbc` on Windows and `<fn>.metallib` on a Mac with Xcode. See
[`docs/shaders.md`](../docs/shaders.md#32-shader-packages-bic-shader).

## Installing, upgrading and removing

```bash
bic install          # put bic and bils on PATH and register .bi files
bic upgrade          # install the latest release in place (--version V, --force)
bic uninstall        # remove everything install added
```

| | Per user (default) | `--system` |
|---|---|---|
| Linux, macOS | `~/.local/bin` | `/usr/local/bin` |
| Windows | `%LOCALAPPDATA%\Programs\Bismuth\bin` | `%ProgramFiles%\Bismuth\bin` |

| Flag | |
|---|---|
| `--system` | install machine-wide (needs root or an administrator) |
| `--prefix DIR` | install into `DIR/bin` |
| `--no-modify-path` | leave PATH and shell profiles alone |
| `--no-register` | leave `.bi` file types alone |
| `--no-claude-skill` | leave out the Claude Code skill (also `BISMUTH_NO_CLAUDE_SKILL=1`) |

From a release package, `bic install` also puts a Claude Code skill for
Bismuth (`tools/claude-skill/bismuth/SKILL.md` and the docs) in
`~/.claude/skills/bismuth`, so Claude Code knows the language whenever it
reads or writes `.bi` files; `bic uninstall` removes it.

`bic install` is safe to run again: an identical binary is left alone, a
different one is replaced atomically, so the installed `bic` is always a
whole old or a whole new one. On Linux and macOS it adds one line to your
shell profiles (as rustup does) only if the bin directory isn't on PATH
already; on Windows it appends to the user `Path` and broadcasts the change.

Install scripts honour `BISMUTH_VERSION` (pin a release),
`BISMUTH_RELEASES_API` and `BISMUTH_DOWNLOAD` (point at a mirror; `file://`
works). `bic upgrade` reads the same variables and refuses a package whose
SHA-256 doesn't match the release's `SHA256SUMS`.

## bic fmt

```bash
bic fmt file.bi             # print the formatted file
bic fmt -w src/             # rewrite every .bi file under src/
bic fmt -l .                # list files whose formatting differs
bic fmt --check .           # the same, and exit 1 if any (for CI)
bic fmt < in.bi > out.bi    # stdin to stdout
bic fmt --fix -w .          # also rewrite syntax the language no longer accepts
bic fmt --tabs -w .         # indent with tabs (--indent n sets the width; default 4)
```

The formatter normalizes indentation and whitespace and **never changes a
token**. Indentation follows bracket nesting; continuation lines (starting
with `.`, `?.` or an operator, or following a line ending in one, or in
`=`, `=>` or `:`) get one extra level. Spacing *inside* a line is kept, so
aligned struct fields and match arms stay aligned. Trailing whitespace goes,
blank-line runs collapse to one, CRLF files stay CRLF.

`--fix` rewrites syntax the language has replaced: the old function form
(`fn f() : T -> { ... }`, replaced in November 2026) into the current one
(`fn f() : T { ... }`), and `Rc<T>`, renamed `Shared<T>` the same month,
into `Shared<T>` (a file that declares a type of its own named `Rc` is left
alone).

## bils, the language server

`bils` speaks LSP 3.17 over stdio and runs the compiler's own parser and
checker on your unsaved text, so editor diagnostics are exactly what
`bic check` reports.

| Feature | |
|---|---|
| Diagnostics | errors and lint warnings as you type (250 ms after the last edit); errors inside an imported module also show on its `import` line |
| Hover | the declaration, its `//` doc comment, inferred types of `let`/`var`, narrowed types (`Player?` → `Player` inside `if me != null`) |
| Navigation | go to definition (including into std sources), go to type definition, find references, document highlights |
| Rename | locals, parameters, fields, functions, methods, types, variants, constants in your workspace |
| Completion | members after `.`/`?.` (only methods whose `impl` applies), locals, module declarations, the prelude, keywords and snippets, module names after `import` |
| Signature help | the active parameter as you type a call |
| Inlay hints | inferred types before `let`/`var` names written without one |
| Semantic tokens | types, functions, methods, parameters, fields, variants, modules; `readonly` for `let` and constants; `defaultLibrary` for std |
| Symbols | document outline, workspace symbol search |
| Formatting | `bic fmt` with the editor's indentation settings |

Settings, sent as `initializationOptions` or in the `bismuth` section of
`workspace/didChangeConfiguration`:

```json
{ "lint": true, "target": "windows" }
```

`target` checks your code against another OS's standard library and C
bindings, which is handy when writing platform-specific modules.
`bils --log FILE` logs each analysis and its time; `--delay 500ms` changes
the diagnostics delay.

## Editors

| Editor | Setup |
|---|---|
| **VS Code**, VSCodium, Open VSX hosts | `cd editors/vscode && npm install && npx @vscode/vsce package && code --install-extension bismuth-0.1.0.vsix`. Settings: `bismuth.server.path`, `bismuth.server.args`, `bismuth.lint`, `bismuth.target`, `bismuth.trace.server`. Command: **Bismuth: Restart Language Server**. |
| **Neovim** 0.10+ | copy `editors/nvim/bismuth.lua` to `~/.config/nvim/plugin/`. It registers the filetype, indentation and starts `bils` with `vim.lsp.start`. |
| **Helix** | merge `editors/helix/languages.toml` into `~/.config/helix/languages.toml` (format-on-save included). There's no tree-sitter grammar yet, so highlighting is limited; diagnostics, hover, navigation, completion and formatting come from `bils`. |
| **Sulfur** | Extensions → Optional language extensions → `bismuth` |
| **Sublime Text, Zed, Shiki, GitHub Linguist** | the TextMate grammar `editors/vscode/syntaxes/bismuth.tmLanguage.json` (scope `source.bismuth`) |
| Anything with LSP | run `bils` on stdio for `*.bi` files |

## Inspecting what the compiler does

```bash
bic ir -O2 game.bi | less        # the optimized SSA IR, per function
bic ir -O0 game.bi               # straight out of lowering
bic run --interp game.bi         # run through the IR interpreter
BIC_TIME=1 bic build game.bi     # time each phase: parse, check, lower, optimize, backend
```

`bic ir` is the quickest way to check that a lambda was inlined, a bounds
check was removed, or a temporary was promoted to registers. On Linux, executables
keep a symbol table, so `perf record` / `perf report` and gdb backtraces
show Bismuth function names. Build with `-g` (or `--debug`) for source
lines and frame-pointer stacks.

## Debugging

`bic build --debug game.bi` (`-Og -g`: no inlining) gives an executable a
debugger steps through by source line, with arguments and local variables:

```bash
bic build --debug game.bi
gdb ./game          # break game.bi:42, run, next, step, bt, info locals, print p.hp
lldb ./game         # breakpoint set -f game.bi -l 42, run, thread step-over, frame variable
```

Linux and macOS executables carry DWARF (on macOS in the executable
itself, no dSYM needed); a Windows build writes `game.pdb` beside
`game.exe` for Visual Studio, WinDbg and RemedyBG (checked with
`llvm-pdbutil` so far, not yet in those debuggers; lldb on a Mac hasn't
been tried yet either). `-g` with the default
`-O2` keeps line tables for `perf report` and backtraces, but inlined
functions show as their caller and their variables are not shown. Debug
information is never loaded at run time and doesn't change the code.

Function names are the IR's (`game.main`, `List<int>.push`); quote them in
gdb (`break 'game.main'`) or break by line. Standard library frames show
`std/core/...` files: point the debugger at a Bismuth checkout to see
their source (gdb: `directory /path/to/bismuth`).

## Working on the compiler

The compiler is in `compiler/`, written in Bismuth
([`compiler/README.md`](../compiler/README.md)). It is built by a `bic`:

```bash
tools/ci/bootstrap.sh out/bic        # from the latest released bic: stages 1, 2, 3; 2 and 3 must match
compiler/build.sh bic out/bic        # one build with the bic you have
(cd compiler && ../out/bic run --no-lint unittest.bi)   # compiler unit tests (-v, -run SUBSTRING)
out/bic run tests/runner.bi -- --bic out/bic           # integration tests (-v, -run REGEXP)
BIC_INTERP=1 out/bic run tests/runner.bi -- --bic out/bic   # test programs through the IR interpreter
tools/ci/check-programs.sh out/bic   # every sample and test against its .out file
bench/run.sh out/bic                 # benchmarks against gcc and rustc (QUICK=1 for the short table)
```

The pipeline: lexer → parser → checker (`compiler/checker.bi` and its
`c*.bi` parts) → lowering to Bismuth IR, an SSA over machine scalars
(`compiler/mir`) → optimizer (`compiler/mopt`: inlining, closure
specialization, SROA, mem2reg, GVN, SCCP, loop passes, bounds-check
elimination, dead-store and dead-loop elimination...) → instruction selection and register allocation
(`compiler/mbe`) → encoders (`compiler/mx86`, `compiler/marm64`) →
executable writers (`compiler/melf`, `compiler/mpe`, `compiler/mmacho`).
[`docs/compiler.md`](../docs/compiler.md) describes each stage.
