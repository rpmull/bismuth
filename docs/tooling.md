# Bismuth tooling

The toolchain is two binaries built from this repository:

| Binary | What |
|---|---|
| `bic` | compiler (`build`, `run`, `check`, `ir`), shader compiler (`shader`), C binding generator (`bindgen`), TypeScript declarations (`ts`), formatter (`fmt`) and language server (`lsp`) |
| `bils` | the language server on its own, for editors that expect a dedicated binary |

See [Installing](#installing) for how to put them on a machine.

## Installing

There is one supported way to install, update and remove the toolchain:
`bic install`, `bic upgrade` and `bic uninstall`. The install scripts are a
way to run the first `bic install` on a machine that has no bic yet.

```sh
# Linux, macOS
curl -fsSL https://git.philab.io/ryan/bismuth/raw/main/scripts/install.sh | sh
# Windows, PowerShell
irm https://git.philab.io/ryan/bismuth/raw/main/scripts/install.ps1 | iex
```

Each script finds the newest release on
<https://git.philab.io/ryan/bismuth/releases>, downloads the package for
the machine (`bic-VERSION-<platform>.tar.gz`, or `.zip` for Windows),
checks it against the release's `SHA256SUMS` and refuses it on a mismatch,
clears macOS's quarantine attribute, and runs the `bic install` inside it,
which also puts the package's Claude Code skill for Bismuth in
`~/.claude/skills/bismuth` (see [below](#the-claude-code-skill)).
`install.sh` takes `bic install` flags after `sh -s --`; `install.ps1` takes
them as arguments when run as a file. Both are also attached to every
release (and listed in its `SHA256SUMS`).

| Variable | |
|---|---|
| `BISMUTH_VERSION` | install that release (`0.1.30`) instead of the latest |
| `BISMUTH_RELEASES_API` | the releases list (JSON), default `https://git.philab.io/api/v1/repos/ryan/bismuth/releases` |
| `BISMUTH_DOWNLOAD` | the base of release files, at `<base>/<tag>/<file>`; default `https://git.philab.io/ryan/bismuth/releases/download` |
| `BISMUTH_NO_CLAUDE_SKILL` | `1`: don't install the [Claude Code skill](#the-claude-code-skill) |

`BISMUTH_RELEASES_API` and `BISMUTH_DOWNLOAD` point at a mirror;
`file://` URLs work. `bic upgrade` reads the same variables.

### bic install

`bic install` copies the running `bic`, and `bils` when it sits in the same
directory (every release package has both), into the bin directory:

| | Per user (default) | `--system` |
|---|---|---|
| Linux | `~/.local/bin` | `/usr/local/bin` |
| macOS | `~/.local/bin` | `/usr/local/bin` |
| Windows | `%LOCALAPPDATA%\Programs\Bismuth\bin` | `%ProgramFiles%\Bismuth\bin` |

The package's `third_party/` (the C sources of the libraries bic builds
itself, such as SQLite for `sqlite.useBundled()`) goes into
`~/.local/share/bismuth/third_party` (`/usr/local/share/bismuth/third_party`
with `--system`, `DIR/share/bismuth/third_party` with `--prefix`;
`third_party` beside `bin` on Windows), where the installed bic finds it;
`bic uninstall` removes it.

`--prefix DIR` installs into `DIR/bin` instead. The per-user install needs
no root or administrator rights. `~/.local/bin` is the XDG location that
systemd's file hierarchy, pipx and many distributions already put on PATH;
it is used on macOS too, because `/opt/homebrew/bin` belongs to Homebrew.

Running `bic install` again is always safe, and is how an install is
updated: a binary with the same bytes is left alone, a different one is
replaced atomically (written to a temporary file beside it, then renamed
over it), so the installed `bic` is always a whole old one or a whole new
one. On Windows the running `bic.exe` can't be overwritten or deleted, but
it can be renamed: it is moved aside to `bic.exe.old`, which the next
install removes. `install.json` in the state directory records the
installed version, which `bic version` shows:

```
$ bic version
bic 0.1.31
installed: bic 0.1.31 in /home/you/.local/bin
profiles: default -O2, --debug -Og -g, --release -O2
```

`bic install` prints what it changed. Its flags (`uninstall` and
`upgrade` take the same):

| Flag | |
|---|---|
| `--system` | install machine-wide (above); needs root or an administrator |
| `--prefix DIR` | install into `DIR/bin` |
| `--no-modify-path` | leave PATH and shell profiles alone |
| `--no-register` | leave `.bi` file types alone |
| `--no-claude-skill` | leave out the Claude Code skill (below); so does `BISMUTH_NO_CLAUDE_SKILL=1` |
| `--registry-root KEY` | Windows: write `HKCU\KEY\Environment` and `HKCU\KEY\Classes` instead of the real keys, and broadcast nothing; for tests |

#### PATH

Linux and macOS work as rustup does. When the bin directory is not on
PATH already, `bic install` writes `~/.local/share/bismuth/env`, a POSIX
shell script that prepends the directory unless PATH already holds it,
and adds one line, `. "$HOME/.local/share/bismuth/env"`, to `~/.profile`,
to each of `~/.bash_profile`, `~/.bash_login` and `~/.bashrc` that exists,
and to `~/.zshenv` (`$ZDOTDIR/.zshenv`) when zsh is in use, which is always
on macOS. fish gets `~/.config/fish/conf.d/bismuth.fish` when fish is
installed. A profile that already has the line is left alone, and the env
script checks PATH before it adds to it, so the directory is on PATH once
however often either runs. When the directory already is on PATH (many
distributions add `~/.local/bin` once it exists), no profile is touched.
`--system` never edits profiles: `/usr/local/bin` is on PATH by default.

Windows works as the Go, Node and rustup installers do: the bin directory
is appended to the user `Path` value in `HKCU\Environment` (the machine
`Path` in `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment`
with `--system`) unless an entry already names it (compared without case,
trailing `\` or `%VARIABLE%` differences), keeping the value's
`REG_EXPAND_SZ` type, and `WM_SETTINGCHANGE` is broadcast so terminals
opened afterwards see it. Terminals already open keep their old PATH,
except the one that ran `install.ps1`: the script adds the bin directory
to that session's `$env:Path` too (not with `--no-modify-path`).

#### File types

- **Linux**: a shared-mime-info package,
  `~/.local/share/mime/packages/bismuth.xml`, declares `text/x-bismuth`
  for `*.bi`, a sub-class of `text/plain`, so file managers show a Bismuth
  icon (`~/.local/share/icons/hicolor/scalable/mimetypes/text-x-bismuth.svg`)
  and offer text editors to open it. `update-mime-database` then rebuilds
  the cache; without shared-mime-info installed, the package is picked up
  once it is.
- **Windows**: `HKCU\Software\Classes\.bi` points to the ProgID
  `Bismuth.Source` (with `Content Type` `text/x-bismuth`, `PerceivedType`
  `text`, and an `OpenWithProgids` entry), which has the Bismuth icon
  (`%LOCALAPPDATA%\Programs\Bismuth\bismuth.ico`), **Open** and **Edit**
  in Notepad, and **Run with bic**, which runs the file in a console that
  stays open. If `.bi` files already open with another program (an
  editor registered its own ProgID), that default is kept and
  `Bismuth.Source` is only added under **Open with**; a choice made in
  Explorer ("Always use this app") overrides all of this.
  Explorer is told to reread associations (`SHChangeNotify`).
- **macOS**: nothing is registered; see below.

##### File types on macOS

macOS identifies file types by Uniform Type Identifier, and only an app
bundle can declare one (`UTExportedTypeDeclarations` in its `Info.plist`,
read by Launch Services when it finds the bundle). A command-line tool in
`~/.local/bin` can't. The options were:

1. **A tiny `Bismuth.app`** in `~/Applications` that declares a UTI for
   `.bi` (conforming to `public.source-code` and `public.plain-text`) and
   does nothing else. It would give `.bi` files a name and an icon in
   Finder, but it shows up in Spotlight and Launchpad as an app that does
   nothing when opened; unsigned and not notarized, it gets Gatekeeper
   warnings; Launch Services keeps its registration after the bundle is
   deleted until `lsregister -u` runs; and it still wouldn't choose an
   editor, since the type's handler is whatever app declares it can open
   it.
2. **Leave it to editors.** macOS gives an undeclared extension a dynamic
   UTI; Finder's **Open With** offers any app, **Always Open With** sticks
   for the extension, and editors that support Bismuth (the extensions in
   [`editors/`](../editors)) take care of highlighting and bils.

`bic install` does the second, which is also what Go, rustup, Deno, Bun and
Zig do on macOS for their source files: none of them registers a file type.
It changes nothing on the system that the user would have to find and
undo, and an editor that declares a Bismuth UTI later (an editor bundle
can) takes over cleanly. A dedicated `.app` is worth it only once there is
a Bismuth GUI application to own the type.

#### The Claude Code skill

Every release package carries a [Claude Code](https://claude.com/claude-code)
skill for Bismuth in `skills/bismuth`: a `SKILL.md` that teaches the
language (syntax, types, `ref` and `view`, results and nullables, the
std modules, bic's commands and the usual mistakes) and loads whenever
Claude reads or writes `.bi` files, plus these docs for it to read for
more. Its source is
[`tools/claude-skill/bismuth/SKILL.md`](../tools/claude-skill/bismuth/SKILL.md),
and every code example in it compiles.

`bic install` copies that folder to `~/.claude/skills/bismuth`
(`%USERPROFILE%\.claude\skills\bismuth` on Windows, or
`$CLAUDE_CONFIG_DIR/skills/bismuth` when that is set), so Claude Code
knows the language without being told, and records it in `install.json`;
`bic upgrade` updates it with the rest, dropping files a newer release no
longer has, and `bic uninstall` removes it. A `bic` with no skill beside
it (one built from source) leaves an installed skill as it is.
`--no-claude-skill` or `BISMUTH_NO_CLAUDE_SKILL=1` (which the install
scripts pass on) leaves it out and takes off one installed before.
`--system` installs skip it, since skills are per user. To install it by
hand, copy `tools/claude-skill/bismuth` (and `docs/` into it) to
`~/.claude/skills/`.

Each release also publishes the skill, with the docs, as the `bismuth`
plugin of the Claude plugin marketplace at
`https://github.com/pmghartman/phosphorus-marketplace`
(`tools/ci/publish-plugin.sh`), for Claude apps that don't run
`bic install`. In Claude Code: `/plugin marketplace add
https://github.com/pmghartman/phosphorus-marketplace`, then `/plugin install
bismuth@phosphorus`, with auto-update on for the marketplace; in
claude.ai, Claude Desktop or Cowork: Customize, Plugins, Add marketplace,
then install Bismuth. With both the plugin and `bic install`'s copy,
Claude Code loads the skill twice: pass `--no-claude-skill` to keep only
the plugin.

### bic upgrade

`bic upgrade` installs the latest release when it is newer than the
installed version (`--version V` picks one, `--force` reinstalls or
downgrades): it downloads the package for this machine and `SHA256SUMS`,
refuses the package unless its SHA-256 matches, unpacks it and runs the new
`bic install` with the same flags, so the new version installs itself. On
Windows that replaces the running `bic.exe` as above.

### bic uninstall

`bic uninstall` removes `bic` and `bils` from the bin directory, the PATH
entry (the profile lines and env script, or the `Path` entry), the file
type, the icon, the Claude Code skill it installed and `install.json`. Shared directories such as
`~/.local/bin` stay; on Windows the `Bismuth` directory goes once it is
empty. A profile that held nothing but the Bismuth line is removed; any
other keeps the rest of its contents. The running `bic.exe` on Windows is
moved to the temporary directory and deleted once it exits.

### Building from source

bic is written in Bismuth and built by a bic. From a checkout,
`tools/ci/bootstrap.sh` builds it from the latest released bic (stage 1,
then stages 2 and 3, which must match); build bils beside it with the
new bic and install from there:

```sh
tools/ci/bootstrap.sh out/bic
(cd compiler && ../out/bic build --no-lint -o ../out/bils bils.bi)
out/bic install
```

With a bic already installed, `compiler/build.sh bic out/bic` is one
build instead of three. [compiler/README.md](../compiler/README.md) has
the details.

### Tests

The compiler's unit tests (`compiler/tests/tool_install.bi`) install,
reinstall, update and uninstall into temporary homes and prefixes, with
the Windows logic run against an in-memory registry on every OS (and, on
Windows, the real registry under a throwaway key). CI runs [`tools/ci/test-install.sh`](../tools/ci/test-install.sh)
on Linux (and macOS) and [`tools/ci/test-install.ps1`](../tools/ci/test-install.ps1)
on Windows against each build's release packages: the install script,
`bic install` from the package and from the installed bic, `bic upgrade`
(up to date, forced over the running bic, and with a bad checksum), and
`bic uninstall`, checking each time that PATH holds the bin directory once
and `.bi` has one association. On Windows they run under a temporary
`%LOCALAPPDATA%` with `--registry-root`, and check that the host's own
`Path` and file types are unchanged afterwards.

## Shared libraries and import paths

`bic build --library file.bi` writes a shared library instead of an
executable: `libfile.so` on Linux (x86-64 or arm64) and `file.dll` on
Windows; macOS `.dylib` output is not supported yet. A library needs no
`main`. Its `export c fn`s are its exported symbols (`@cname("c_name")`
picks a symbol name other than the function's), callable from C, from any
language's foreign function interface, or from a Bismuth program through
`std.interop.dl`:

```bismuth
// game.bi: bic build --library -o build/libgame.so game.bi
@cname("game_tick")
export c fn gameTick(f32 dt) : i32 { ... }

// host.bi
import std.interop.dl;

fn main() {
    unsafe {
        let lib = dl.open("build/libgame.so") ?? panic("no game library");
        let tick = core.bitcast<extern c fn(f32) : i32>(lib.sym("game_tick"));
        tick(0.016);
    }
}
```

A library carries its own copy of the runtime and the standard library.
The dynamic loader sets it up when it loads the library (`DT_INIT_ARRAY`
on Linux, `DllMain` on Windows) and flushes the library's buffered
standard output when it is unloaded or the process exits. Two Bismuth
images in one process (a program and the libraries it loads, or several
libraries) therefore share nothing but the C library: each has its own
standard output buffer, scheduler and `core.static` storage. They can pass
each other plain data, `export c fn` pointers and memory from the C
library's heap (the default allocator); a Bismuth object made by one image
should be used through functions of that image, since a struct's methods,
its virtual methods' table and its `drop` are compiled into the image that
made it.

`-I dir` (repeatable) adds a directory where `import` finds a program's own
modules, searched after the main file's directory, so a project can use
modules that live elsewhere (an engine's SDK, a shared library of code):

```sh
bic build --library -I ../engine -o build/libgame.so game.bi   # import engine.api;
```

After the `-I` directories come those in the `BIC_PATH` environment
variable, separated by `:` (`;` on Windows), for modules a machine keeps for
every program. On OSMX, bic then looks in `/usr/include/osmx`, where the system
installs its own modules, so `import lib.os;` works in a program written
there with no flags.

A project of several programs and libraries is built with
[bimake](bimake.md) (`bic make`), which reads a `BiMakeLists.txt` in
CMake's language and runs bic for each target with these flags:

```cmake
project(game)
add_library(game SHARED game.bi)
target_include_directories(game PRIVATE ../engine)
add_executable(host host.bi)
target_link_libraries(host PRIVATE game)
```

## GUI programs: icons, manifests and app bundles

```sh
bic build --gui --icon icon.png --app-version 1.2.0 app.bi          # Windows: app.exe with resources
bic build --app --icon icon.png --app-id com.example.app app.bi     # macOS: app.app
bic build --app --icon icon.png --app-name "My App" --target macos app.bi   # from any OS
```

| Flag | Windows | macOS (with `--app`) |
|---|---|---|
| `--app` | the same as `--gui` | write `Name.app` instead of a bare executable |
| `--icon file` | `RT_ICON` and `RT_GROUP_ICON` resources | `Contents/Resources/AppIcon.icns` |
| `--app-name name` | `ProductName`, `FileDescription`, `InternalName` (default: the executable's name) | `CFBundleName`, `CFBundleDisplayName`, the bundle's and executable's file name (default: `-o` or the source file's name) |
| `--app-id id` | (not used) | `CFBundleIdentifier` (default `local.bismuth.<name>`; set your own reverse-DNS id for anything you ship) |
| `--app-version v` | `FileVersion`, `ProductVersion` and the fixed version (up to four numbers) | `CFBundleShortVersionString`, `CFBundleVersion` (default `1.0`) |
| `--company name` | `CompanyName` | (not used) |
| `--copyright text` | `LegalCopyright` | `NSHumanReadableCopyright` |
| `--manifest file` | embed this manifest instead of the default | |
| `--sign-identity id` | | on a Mac, sign with `codesign` for distribution (below) |

The flags are an error for Linux targets, and for macOS without `--app`:
a bare macOS executable has nowhere to keep an icon.

### Icons

`--icon` takes a PNG or a `.ico` file. A PNG should be square and
1024×1024, which gives every size both platforms use; a smaller one gives
only the sizes up to its own (images are never enlarged), and one that
isn't square is centred on a transparent square. The other sizes are
made by shrinking with a box filter: each output pixel is the
area-weighted average of the source pixels it covers, in premultiplied
alpha. Design small sizes by hand and pass a `.ico` if the shrunk ones
are too soft.

- **Windows** gets 16, 20, 24, 32, 40, 48 and 64 pixels as 32-bit BGRA
  bitmaps and 256 as a PNG. A `.ico` is embedded image for image, as it
  is.
- **macOS** gets a `.icns` of PNG entries: `icp4`, `icp5`, `ic07`,
  `ic08`, `ic09` (16, 32, 128, 256, 512 points) and `ic11` to `ic14` and
  `ic10` (the same at 2x, up to 1024 pixels). From a `.ico`, the largest
  PNG or 32-bit image is the source.

[`compiler/assets/bismuth-app.png`](../compiler/assets/bismuth-app.png)
is the Bismuth app icon; CI builds `examples/window` with it.

### Windows resources

Every Windows executable has a `.rsrc` section with an application
manifest. That changes no program's behaviour beyond these settings:

| Manifest setting | Programs | Why |
|---|---|---|
| `activeCodePage` UTF-8 | all | the C runtime's narrow `argv`, environment and file names (`_open`, `FindFirstFileA`), which std uses, become UTF-8 as on Linux and macOS, instead of the system's ANSI code page (Windows 10 1903 and later) |
| `longPathAware` | all | paths past 260 characters, where the system allows them |
| `supportedOS` Windows 10 | all | Windows 10 behaviour, without compatibility shims |
| `requestedExecutionLevel asInvoker` | all | Windows never guesses from the name (`setup.exe`) that it needs elevation |
| `dpiAwareness` PerMonitorV2 | `--gui` | sizes in physical pixels, no bitmap stretching; std's window already asks for this at run time, the manifest makes it apply before any window exists |
| Common Controls 6.0 | `--gui` | themed message boxes and dialogs |

`--manifest` replaces it whole (for `requireAdministrator`, say). A GUI
program (`--gui` or `--app`) also gets version information
(`VS_VERSIONINFO`, the Details tab in a file's Properties), and so does
any program built with `--app-name`, `--app-version`, `--company` or
`--copyright`. `--icon` adds the icon: Explorer and the taskbar show it,
and std's `window` registers its window class with it (`LoadIconW` of
group icon 1), so it is the title bar's too. Check with
`llvm-readobj --coff-resources app.exe`.

### macOS app bundles

```
Name.app/Contents/Info.plist
Name.app/Contents/MacOS/Name                 the executable
Name.app/Contents/Resources/AppIcon.icns     with --icon
Name.app/Contents/_CodeSignature/CodeResources
```

`Info.plist` has the bundle id, name, version, `CFBundleIconFile`,
`NSHighResolutionCapable` (Retina resolution, without scaled-up
points), `NSSupportsAutomaticGraphicsSwitching` (the integrated GPU is
fine for Metal), `NSPrincipalClass` `NSApplication` and
`LSMinimumSystemVersion` 10.15. Building over an existing bundle replaces
it; bic refuses to replace anything at that path that isn't one.

The bundle is signed ad hoc, as `codesign --sign - Name.app` would sign
it: the executable's signature (a SHA-256 hash per 4 KB page, as for every
macOS executable bic writes) names the bundle id and binds the bundle in
through the CodeDirectory's special slots, the hashes of `Info.plist`
(slot 1), of the empty requirement set (2) and of
`_CodeSignature/CodeResources` (3), which lists the SHA-1 and SHA-256 of
every resource under codesign's default rules. Changing any file in the
bundle breaks the signature. An ad-hoc signature is enough to run anywhere the bundle isn't
quarantined (Apple Silicon requires at least that) and passes
`codesign --verify --strict --verbose=2 Name.app`, but Gatekeeper rejects
it in a download: a quarantined app needs Developer ID and notarization.

### Developer ID signing and notarization

On a Mac with a "Developer ID Application" certificate in the keychain,
`--sign-identity` re-signs the bundle with it and the hardened runtime,
which notarization requires (`codesign --force --timestamp --options
runtime --sign ID Name.app`). Then submit, wait and staple:

```sh
bic build --app --icon icon.png --app-id com.example.app \
  --sign-identity "Developer ID Application: Example Ltd (TEAMID1234)" app.bi
ditto -c -k --keepParent app.app app.zip
xcrun notarytool submit app.zip --keychain-profile notary --wait
xcrun stapler staple app.app            # the ticket, for offline Gatekeeper checks
spctl --assess --type execute --verbose app.app
```

`xcrun notarytool store-credentials notary` saves the Apple ID, team id and
app-specific password once. Ship the stapled `app.app` in a zip or a
disk image (`hdiutil create -srcfolder app.app app.dmg`, then sign,
notarize and staple the `.dmg` the same way). The hardened runtime
allows what std does (`dlopen` of system libraries, Objective-C classes
made at run time); a program that loads unsigned third-party dylibs
(MoltenVK from Homebrew, say) needs the
`com.apple.security.cs.disable-library-validation` entitlement: sign it
with `codesign --entitlements` by hand. `--sign-identity` needs macOS;
elsewhere build the bundle and sign it on a Mac.

## The UEFI target

`bic build --target uefi prog.bi` writes `prog.efi`, an x86-64 EFI
application (AArch64 with `--arch arm64`) with no imports and std's own freestanding runtime, for boot
loaders and kernels. `std.uefi` has the firmware's services, hooks for
output, input, exit, the clock and the heap, and the CPU instructions
bare-metal code needs. [uefi.md](uefi.md) has the details;
`tools/uefi/qemu-boot.sh prog.efi` boots one under QEMU with OVMF
(`qemu-boot-arm64.sh`, an AArch64 one with AAVMF).

## The ESP32 targets

`bic build --target esp32c3 prog.bi` (`esp32`, `esp32s3`, `esp32c6`,
`esp32h2`) compiles for a microcontroller of the ESP32 family: `prog.elf`,
and `prog.bin`, the image its bootloader starts. `bic run` with such a
target has `espflash` write the program to the board on USB and shows what
it prints. `--stack 32k` sets the size of the main stack (16k without it).
With `--library` bic writes `prog.o` instead, an object for an ESP-IDF
project to link, where std has Wi-Fi's sockets and the project's files.
`std.esp` has the chip's devices. [esp32.md](esp32.md) has all of it.

## C code in OSMX programs

A program for OSMX (`--target osmx`, x86-64, or AArch64 with `--arch
arm64`) links C objects and archives as a Linux one does, with
`@link(static: ...)` or `--link-static`:

```sh
osmx-cc -c -O2 -fPIE -o codec.o codec.c      # ryan/osmx's tools/osmx-cc
bic build --target osmx --link-static codec.o -o app.efi app.bi
```

An OSMX image imports nothing: Bismuth's code or an object must define
each function the C code calls. [c-interop.md](c-interop.md#c-in-osmx-programs)
has the calling convention, the C functions std defines and the rules for
threads.

## The web target

```sh
bic build --target web game.bi          # game.html, game.js and game.wasm
bic build --target web -o out/app.js app.bi    # app.js and app.wasm: no page
bic build --target web -o app.wasm app.bi      # the module alone
bic run --target web tool.bi -- args    # runs it with node (BIC_NODE names node)
```

`--target web` (also `wasm`) compiles a program to WebAssembly as
emscripten does: `NAME.wasm`, `NAME.js`, a runtime that loads it and
gives it the C library std calls (files in memory in a browser, the real
ones under node; stdout and stderr to the page or the console), and
`NAME.html`, a page that runs it with a `#canvas` for std.window and
std.gfx and an `#output` for what it prints (`?arg=x&arg=y` in its URL are
its arguments). Browsers fetch the module only over HTTP, so serve the
folder (`python3 -m http.server`, then open
`http://localhost:8000/NAME.html`; localhost counts as secure, which
WebGPU needs). Opening the file directly does not work. A page of your own sets `var Bismuth = { arguments,
canvas, print, printErr, onExit }` before `<script src="NAME.js">`;
`Bismuth.ready` is a promise for the exit status. Sections of the runtime
a program doesn't use (std.window, std.gfx) are left out of its `.js`.

C compiled with `clang --target=wasm32 -c` links in as on the desktop
(`@link(static: "libgfx.a")`, `--link-static gfx.o`), and JavaScript for
an `extern c fn` by `@link(js: "gfx.js")` or `--link-js gfx.js`, a file
that sets `env.NAME = function (...) { ... }` (docs/c-interop.md, "The
web").

Pointers are 32 bits and the program's memory grows to 4 GiB. Vector
types (`vec4`, `float4`, `[4]f32` math the vectorizers make) are
WebAssembly SIMD (`v128`, every browser since 2021 and node 16): `f32x4`
arithmetic, every operation of `std.core`'s integer vectors (`u8x16`,
`i16x8`, `u32x4`, `u64x2` and the rest; `u8x16.shuffle` is
`i8x16.swizzle`, or `i8x16.shuffle` by constant indexes), splats, shuffles
and lanes; a 32-byte vector is two `v128`s. A function using a CPU's
SHA-256, AES or carry-less multiply instruction, which simd128 lacks,
computes its vectors lane by lane instead, with the same results. Tasks
(`spawn`, `await`, channels, sleeps) run on one thread, as fibers on
JavaScript Promise Integration (Chrome 137 or later, Node 24 or later;
without it `spawn` fails saying so); a wait lets the page run, and
`std.gfx`'s `commit()`, which waits for the next frame, gives each task
that can run a turn.

`startThread` starts a thread: a Worker (node's `worker_threads` under
node) running the same module on the same memory, which a program that
starts threads has shared (a `WebAssembly.Memory` with `shared: true`, up
to 4 GiB; its data is copied in once, by `__wasm_init_memory`). Atomics are
the WebAssembly threads instructions, and `Atomic`, `Mutex`, `Chan`,
`std.sync` and printing work across threads: a blocked thread waits on a
futex (`memory.atomic.wait64` and `notify`), but the page's own thread,
which the browser does not let block, spins for a lock and runs its
tasks while it waits for another thread. Each thread has its own data
stack (`startThreadStack`'s size, 4 MiB by default) and thread-local
block; under node its machine stack is as big, while a browser's Worker
keeps the browser's (deep recursion there overflows sooner than on the
desktop). A thread that exits or fails ends the program. A page needs
SharedArrayBuffer for this, so it must be served cross-origin isolated
(`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`); without it the program
stops at start saying so. A program that starts no thread keeps an
unshared memory and needs neither header. The task scheduler stays on
the page's thread, and in a browser a thread's files are its own (the
in-memory file system is per Worker).

Processes, sockets, `dl` and `signals` are not there.
On the web, std's `x_web.bi` files replace `x_linux.bi` and `x_unix.bi`,
and a module with a web port named for it (`window_web.bi`) uses none of
its Linux files.

std.window's window is the page's canvas (its CSS size times
`devicePixelRatio`); keys, the mouse, the wheel, focus, text input,
pointer lock and fullscreen (both after a click, the browser's rule) and
the cursor work. std.gfx draws with WebGPU (`Backend.WebGPU`): each stage
runs as the WGSL `bic shader` writes beside its other forms
(`ShaderCode.wgsl`), and `dev.commit()` waits for the page's next
animation frame. Stages using what WebGPU lacks (subgroups, f16,
cooperative matrices, storage images) get a WGSL stub, and a pipeline
made from one fails naming what is missing; occlusion queries and
`importBuffer` are not there either.

A C++, Go or Rust program transpiled to Bismuth (`bic transpile`,
`bic go2bi`, `bic rs2bi`) builds for the web like any other:

```sh
bic transpile hello.cpp -o hello.bi          # or a project: bic transpile src -o bi
bic build --target web -o web/hello hello.bi # web/hello.wasm, .js, .html
bic run --target web hello.bi                # or run it under node
```

Speed: the wasm is the native build's optimized IR (loops versioned out
of their bounds checks, the same inlining), so under V8's optimizing
compiler bench/matmul runs within about 20% of clang -O2's wasm, and the runtime
the page loads is the JavaScript the program imports, about 42 KB (13 KB
gzipped). V8 first runs every function in its baseline compiler and
switches a function to optimized code at its next call, never in the
middle of one: loops in a function that is called once and runs long,
such as `main` with the work the optimizer inlined into it, would stay in
baseline code, up to 2.4 times slower. So in a function that runs at most
once (`main`, and what only it calls outside a loop), bic moves the body
of each outermost loop that holds other loops into a wasm function of its
own: each outer iteration is a call, and V8 optimizes that function after
the first few (bench/matmul 838 to 290 ms, nbody 884 to 325 under node's
default tiering). A single loop with no loop inside is left as it is, and
so stays baseline code when nothing calls it again; `bic run --target web`
still starts node with `--no-liftoff`, and in a page such work belongs in
functions the main loop calls (a frame function, say), as a game's loop
does anyway.

`BIC_WEB=1 bic run tests/runner.bi -- --bic ./bic -run TestRun` runs
`tests/run`'s programs this way (a `name.web.out` holds the output where
the web's differs), skipping those that need what a page lacks.
`BIC_ESP=riscv32` and `BIC_ESP=xtensa` run them as ESP32 code on QEMU's
machines ([esp32.md](esp32.md#tests)).

## bic shader

`bic shader [-o dir] [--entry fn] file.bi` writes each shader stage in a
program (or only `fn`) to `dir` as `<fn>.bishader`, a package
`gfx.loadShader` reads, and as `.spv`, `.metal`, `.hlsl` and `.wgsl`
(WebGPU's, for `--target web`), with `.dxbc`
on Windows and `.metallib` on a Mac with Xcode. `bic build` and `bic run`
put the same binaries in the program's `ShaderCode`s when the host can
make them for the target, cached under the user's cache folder
(`bismuth/shaders`); `BIC_SHADER_BINARIES=0` turns that off. See
[shaders.md §3.1](shaders.md#31-precompiled-binaries).

## bic bindgen

```sh
bic bindgen gfx.h -o gfx.bi           # bindings for Linux, Windows and macOS
bic bindgen --lib raylib -I include raylib.h -o raylib.bi
bic bindgen --target windows gfx.h    # one target, to stdout
```

Writes a C header's functions, structs, enums and macros as Bismuth
declarations (`extern c fn`, `struct`, `type`, `const`) to check in, so
building needs no C compiler (generating does: it runs `$CC`, else `cc`).
Functions are linked from the library `--lib` names, by default the
header's name (`gfx` links `libgfx.so`, `gfx.dll` or `libgfx.dylib`).
When the declarations differ between targets, each gets its own file
(`gfx_linux.bi`, `gfx_windows.bi`, `gfx_darwin.bi`) and `import gfx`
picks the target's. What it cannot translate is left out with a note on
stderr. See [c-interop.md](c-interop.md).

## bic ts

```sh
bic ts api.bi                 # TypeScript declarations, to stdout
bic ts -o web/src/api.d.ts api.bi
```

Type-checks a program and writes TypeScript declarations for the
structs, enums and type aliases marked `@ts`, in the shape
`std.encoding.json`'s typed encoder writes them (`json.encode`, with the
`@serde(...)` attributes; see [stdlib.md](stdlib.md#json)), so a web
client's types match what the server sends, as ts-rs does for Rust:

```bismuth
// A host on the mesh.
@ts
@serde(renameAll: "camelCase")
struct Host {
    HostId host_id;
    str? address;
    @serde(skipIfNull) str? os;
    Hp health;
}

@ts type HostId = str;
@ts type Hp = int in 0..=100;

@ts
@serde(tag: "type")
enum Event { Joined(str host, int at), Ping }
```

```ts
// Code generated by bic ts from api.bi. DO NOT EDIT.

/** A host on the mesh. */
export interface Host {
    hostId: HostId;
    address: string | null;
    os?: string;
    health: Hp;
}

export type HostId = string;

/**
 * @minimum 0
 * @maximum 100
 */
export type Hp = number;

export type Event =
    | { type: "Joined"; host: string; at: number }
    | { type: "Ping" };
```

| Bismuth | TypeScript |
|---|---|
| integers, floats, ranged and distinct numbers | `number` (a ranged type marked `@ts` gets `@minimum` and `@maximum`) |
| `str`, `char` | `string` |
| `bool` | `boolean` |
| `T?` | `T \| null`; a field `@serde(skipIfNull)` or `skipIfEmpty` leaves out is optional, `name?: T` |
| `List<T>` | `T[]` |
| `[n]T`, vectors, `quat`, `mat4` | a tuple of n (`T[]` past 16) |
| `(A, B)` | `[A, B]` |
| `Map<str, V>` | `Record<string, V>` |
| struct | `interface` of the fields the encoder writes, renamed as `@serde` says (`priv` and `skip` fields left out); flattened structs are `& Other`, a flattened map an index signature |
| generic struct or enum | declared once over its type parameters, `Page<T>`, and used as `Page<User>` |
| enum without data | `"A" \| "B"` |
| enum with data | a union tagged as the encoder tags it: `{ Name: data }` and `"Name"`; `{ type: "Name"; ...fields }`; `{ t: "Name"; c: data }`; or untagged, the data alone (`null` for a variant without) |
| `int ! E`, `time.Weekday` and other std enums | written out in place |
| `time.Date` and other std structs of public fields only | declared, after the program's own types |
| a type with its own `serialize<W>` method (`json.Value`, `json.RawValue`) | `unknown`, or what `@ts(as: "...")` on it says |
| pointers, `Shared<T>`, `time.Zone` and other std handles (std structs with private fields), function values, maps with other keys | errors, as for `json.encode` |

**What is declared.** Every type marked `@ts` in the program's own
modules, and every struct and enum they refer to, marked or not (each
needs a name). Type aliases are different: a plain, ranged or `distinct`
alias marked `@ts` is declared and named where it is used; one that is
not is written out in place (`type Tags = List<str>;` is `string[]`).
Declarations come in source order, modules by name, then the std
structs they reach, with the `//` comment above each type, field and
variant as JSDoc. Two types with one
TypeScript name are an error, as is a program with no `@ts` type.

| Attribute | On | Does |
|---|---|---|
| `@ts` | struct, enum, `type` | declare it |
| `@ts(name: "Name")` | struct, enum, `type` | under another name |
| `@ts(as: "string")` | struct, enum, `type`, field, a variant's value | this TypeScript type instead (for a type written by its own `serialize<W>`) |
| `@ts(optional)` | field, a variant's named value | `name?: T` (a `T?` the client may leave out when it sends one; decoding takes it as `null`) |
| `@ts(skip)` | variant | left out of the enum's declaration (the program still writes it) |

`tests/ts/` has programs with their expected declarations; the test
runner checks the declarations, and with `tsc` in PATH type-checks them
and the values each program encodes against them.

## bic fmt

```sh
bic fmt file.bi             # print the formatted file
bic fmt -w src/             # rewrite every .bi file under src/
bic fmt --check .           # list unformatted files, exit 1 if any (for CI)
bic fmt < in.bi > out.bi    # stdin to stdout
bic fmt --fix -w .          # also rewrite old syntax: bodies after ->, Rc<T>
```

`--fix` first rewrites what the language no longer accepts, then formats.
Today that is the old name `Rc<T>`, which is `Shared<T>` (a file that
declares a type of its own named `Rc` is left alone), and the old
function form: `fn f() : T -> { ... }` becomes
`fn f() : T { ... }`, `-> unsafe { ... };` becomes `unsafe { ... }`, and an
expression body `-> expr;` becomes `{ expr }` (with the braces on lines of
their own when it spans lines). It works from the parser, so strings,
comments and nested braces are safe; a file with other syntax errors is
left alone.

The formatter normalizes layout and never changes a token:

- Lines are indented by bracket nesting, one level per line that opens
  brackets (`foo(a, {` indents its body once, though it opens two). A line that starts
  with closing brackets lines up with the line that opened them.
- A line that continues an expression gets one more level: it starts with
  `.`, `?.` or a binary operator, or the line before ended with one, or with
  `=`, `=>` or `:`.
- Trailing whitespace is removed, runs of blank lines collapse to one, and
  the file ends with one newline. CRLF files stay CRLF.
- Spacing inside a line is kept as written, so aligned struct fields and
  match arms stay aligned. The inside of multi-line strings and block
  comments is copied unchanged.

`--tabs` indents with tabs, `--indent n` sets the width (default 4). It
refuses files with unbalanced brackets or unterminated strings or comments,
naming the line.

## bils, the language server

`bils` speaks LSP 3.17 over stdio (`bic lsp` is the same server). It runs the
compiler's own lexer, parser and checker on the editor's unsaved text, so
editor diagnostics are exactly what `bic check` reports.

| Feature | Notes |
|---|---|
| Diagnostics | errors and naming-lint warnings as you type (250 ms after the last edit). Errors in an imported module are also shown on the `import` line of the file that imports it. |
| Hover | the declaration as source (`fn takeHit(ref self, int dmg)`, whole short structs and enums), its `//` doc comment, the inferred type of `let`/`var` bindings and narrowed types (`Player?` → `Player` inside `if me != null`), and the module a declaration comes from (`from the standard library, std.window`, `from module game.world`). A binding's, parameter's, field's or constant's hover ends with its type, each declared type in it a link to its definition (`type: [Event](file:///…/window/window.bi#L55,6)`, the form VS Code opens), so an editor can show that type's hover in turn. A project file the editor hasn't opened is answered too, read from disk. |
| Go to definition | locals, parameters, fields, methods, variants, types, constants, functions in other modules, and the standard library: std sources are written to the user cache directory (`~/.cache/bismuth/std-<hash>/`) so they open as files. An editor that opens only its project's files can ask for one with `bismuth/source` (`{ textDocument: { uri } }` → `{ source, path }`, null outside the std folder; advertised as `experimental.bismuthSource`). A std file is answered by its uri in that folder whether or not it was opened: semantic tokens, hover, document symbols and definitions treat it as part of its std module (a `_windows.bi` file checked for Windows). |
| Go to type definition | the struct or enum of a value's type, inferred or written. |
| Code actions | quick fixes (`quickfix`) for the problems on the lines asked about: `import std.io.fs;` for an undefined std module, `ref` at a call that passes a `ref` parameter or mutates its receiver, `var` for a `let` binding that changes, `i32(x)` where a conversion is asked for, `?` (in a function returning a result) or `.expect(...)` for a result left unhandled, renaming a declaration to the case the naming lint asks for, and the old `->` function bodies rewritten with braces. |
| References, highlights | every use of the declaration in the analyzed program. |
| Rename | locals, parameters, fields, functions, methods, types, variants and constants declared in the workspace; std and C symbols are refused. |
| Completion | after `.`/`?.`: fields, methods (only those whose `impl` applies to the receiver), variants and static functions of a type, public members of a module or C header; elsewhere: locals in scope, module declarations, the prelude, primitive types, std modules, keywords and snippets; after `import`: std modules and sibling `.bi` files. |
| Signature help | parameters of the function being called, with the active one; `self` is left out for method calls. |
| Formatting | `bic fmt` with the editor's tab size and tabs/spaces setting. |
| Inlay hints | the inferred type before each `let`/`var` name written without one. |
| Semantic tokens | types, structs, enums, functions, methods, parameters, variables, fields, variants, modules; modifiers `declaration`, `readonly` (`let`, constants) and `defaultLibrary` (std). |
| Symbols | document outline (structs with fields, enums with variants, impls with methods, functions, constants, types) and workspace symbol search over every `.bi` file under the workspace folders. |

Positions use UTF-8 when the client offers it and UTF-16 otherwise.

Settings (`initializationOptions` or the `bismuth` section of
`workspace/didChangeConfiguration`):

```json
{ "lint": true, "target": "windows" }
```

`lint: false` silences the naming-convention warnings, like `bic --no-lint`.
`target` (`linux`, `windows` or `macos`) checks programs against that OS's
standard library and C headers, like `bic --target`; without it they are
checked for the machine the server runs on, as `bic` builds by default. An
ESP32 chip (`esp32c3`) is for programs that have the chip to themselves,
`esp32c3-idf` for code in an ESP-IDF project (`--library`).

Flags: `bils --log FILE` (or `--log -` for stderr) logs each analysis and
its time; `--delay 500ms` changes the diagnostics delay.

### Implementation

`compiler.Analyze` parses and checks a file and everything it imports, using
open editor buffers in place of files on disk, then builds an index from
source positions to declarations. The checker already records what each
name resolves to on the AST (`Ident.Sym`, `Member.Field`, `Call.Inst`, ...),
and checks each generic function once per instantiation on a clone that
keeps the original positions, so the index walks every checked body and
keys each resolved name by its position. Generic functions that are never
instantiated are not type-checked; their globals still resolve, their
locals do not.

Completion after a dot patches the text with a placeholder name when
nothing has been typed after the dot yet, analyzes it even if the edit left
the file with syntax errors, and lists the members of the receiver's type.
The compiler keeps some package-level tables; `compiler.ResetState` clears
them before each analysis so a long-running server neither grows nor mixes
up analyses, and the server runs one analysis at a time.

An edit does not check the whole program again. A program's analysis
continues a base: the modules it imports that are not being edited (an
engine's SDK, the standard library, project files nobody changed), loaded
and checked once from a main file that only imports them
(`eanalysis.analyzeBase`). An analysis continues a copy of the base
(`eanalysis.analyzeOn`): it loads, checks, indexes and lowers the edited
file and the modules that import an edited file, runs the checks that need
every body (lambdas kept by detached tasks, state shared with tasks, changes
through `ref` parameters, the copy advice) over the whole program, and
lowers only its own bodies. The base's modules don't import the edited file,
so they check the same with it as without it, and the diagnostics are those
of analyzing the whole program. Where that could fail, the whole program is
analyzed instead: the program adds methods to a type of the base (an `impl`
of an imported type), no longer imports a module of the base, or the base
has an error.

Diagnostics need only the base's check. Indexing the base's files (for
references and hover links into them) and lowering its bodies (for the few
errors lowering reports, such as copying a drop-only type) take longer than
checking them, so a background task does both after the base is built
(`eanalysis.completeBase`); lowering errors it finds are published then. A
base is shared: it is kept by the target, include folders and modules it
holds, and every document whose program wants those modules uses it (the
scripts of a game that all import its engine share one), as does a program
that imports more (it checks the rest itself). The most recently used base
keeps a copy made in the background, so the next analysis on it doesn't wait
for one.

A file edited in the editor never stays in a base: its first edit builds the
bases of the programs that import it again, without it. Before each use a
base compares its files with the open documents and the disk, and is built
again when one changed; a file created or deleted, or a changed file other
than a `.bi` (a C header, a `core.includeStr` file), reported by
`workspace/didChangeWatchedFiles`, drops every base. The server keeps four
bases, the least recently used dropped first, and drops one no open
document uses.

An edit, opening or closing a document republishes only the documents whose
program loads that file (by the modules their last analysis loaded), the
edited one first; the others keep their analyses. The server takes requests
and edits between publishing one document and the next, so a hover waits
for at most one analysis. `--log` names each base built and each analysis,
with the time of each step: for a script importing the Cobalt engine (319
modules) the first diagnostics take about 4 s instead of 9 s, an edit is
analyzed in about 0.3 s, and five open scripts share one base instead of
building one each.
Diagnostics are published in position order.

### Limits

- References and rename cover the analyzed program: the file and the modules
  it imports. A module imported by several programs is renamed in the
  program you rename from.
- Named arguments (`spawn(origin, count: 40)`) are not renamed with their
  parameter.
- On a base, references and rename inside the generic functions of the
  imported modules see the instances those modules make and miss the ones
  only the edited file asks for.
- Hover and navigation inside std files opened from a definition are not
  supported; they show no diagnostics.

## bic transpile

```sh
bic transpile [flags] [dir]             # transpile a C++ project (default: .) to <dir>/bismuth_out
bic cpp2bi -o out/ .                    # alias for bic transpile
bic transpile Foo.cpp -o foo.bi         # a single C++ source/header file (also --file Foo.cpp)
```

`bic transpile` converts a C++17/20 project into idiomatic Bismuth modules, with no external compiler:

- Pairs matching `.h`/`.hpp` headers and `.cpp`/`.cc` sources into Bismuth modules (attaching out-of-line `Class::Method` bodies, inheriting parameter defaults and doc comments, and translating `#include` dependencies into `import` statements).
- Converts `CMakeLists.txt` into `BiMakeLists.txt` and generates `all.bi` for library modules.
- Maps C++ primitives, STL containers (`std::vector` -> `List`, `std::unordered_map` -> `Map`, `std::optional` -> `T?`, `std::variant` -> tagged `enum`, `std::shared_ptr` -> `Shared<T>?`), `nlohmann::json`, and GLM math types/functions to native Bismuth equivalents; `printf`, `fprintf` to `stdout`/`stderr` and `puts` with a literal format become `print`, `printRaw` and `eprint` of an interpolated string (`%5d` -> `{n:>5}`, `%.2f` -> `{x:.2}`, `%x` -> `{n:x}`), the same text C prints.
- Applies Bismuth optimization passes (`let` vs `var`, `view self` vs `ref self`, `for i in a..b`, `for x in xs`, `List<T>.withCapacity(n)`, string interpolation, implicit returns, boilerplate elimination) unless `--no-opt` is set.
- Formats output with `bic fmt` (unless `--no-fmt`), runs an iterative in-process `bic check` auto-fix pass for missing `ref`, `var`, imports, casts, and unhandled results (unless `--no-check`), and writes `MIGRATION_REPORT.md` (unless `--no-report`).

Flags: `-o/--out DIR`, `--pkg PREFIX`, `--strip-prefix PREFIX` (default `src`, `include`), `--exclude DIR`, `--file FILE`, `--no-opt`, `--no-fmt`, `--no-check`, `--max-fix-passes N`, `--report PATH`, `--no-report`, `-v/--verbose`.

## bic c2bi

```sh
bic c2bi a.c b.c -o lib.bi              # C files to one Bismuth module
bic c2bi -I include -DNDEBUG main.c     # preprocessor flags pass to cc -E
bic c2bi prog.i -o prog.bi              # already preprocessed C
bic transpile --lang c ...              # the same, through bic transpile
```

`bic c2bi` (C mode) translates C so that it keeps C's meaning exactly,
for low-level C (interpreters, codecs, compression) where an idiomatic
rewrite would change behaviour. The result is one module of `unsafe`
Bismuth over raw pointers, to be checked, run against the C program and
then rewritten into idiomatic Bismuth step by step.

- Each file is preprocessed with the host's C compiler (`cc -E`, or
  `--cc CMD`) against bic's own freestanding libc headers; `.i` files are
  taken as they are. The files are one program: `static` names stay per
  file, external ones link, and a struct several files declare alike is
  one Bismuth struct.
- C types map to their Bismuth sizes (`int` `i32`, `long` `i64`, `char`
  `i8`, `T *` `*T`, `void *` `*u8`, function pointers `extern c fn`,
  arrays `[N]T`); structs keep C's layout; a union is raw storage read
  through pointer casts; bit-fields are masked loads and stores of their
  storage unit, and bit-fields whose units overlap (a `uint8_t` flag in
  the last byte of a `uint32_t` field's word) all go through the widest
  one, so that a load of the word never follows a store of one of its
  bytes; `__int128` is `crt.I128`/`crt.U128`.
- Globals live in `core.static` storage behind an accessor (`g_x()[0]`),
  initialised on first use. Locals are declared at the top of their
  function, so C's forward `goto`s stay `goto`s; `switch` becomes a
  `match` that jumps to case labels (fallthrough and Duff's device
  included); a function whose gotos Bismuth can't express (backward, or
  into a block) becomes a state machine.
- Conversions are C's: wrapping (`T.wrap`), truncating float to integer,
  pointer casts (`mem.cast`), pointer arithmetic (`mem.offset`).
- A variadic function takes its extra arguments as a `crt.Va` array and a
  count; `va_list` is `crt.VaList`. A function called through a function
  pointer passes structs by address.
- `std.crt` is the libc: the printf family, strings and memory, `malloc`,
  `strtod`, math, time and `FILE`, and a POSIX layer: `unistd.h`,
  `fcntl.h`, `sys/stat.h`, `sys/mman.h`, `pthread.h`, `threads.h`,
  `sched.h`, `dirent.h`, `termios.h`, `sys/wait.h`, `sys/select.h`,
  `sys/random.h` and others on `std.io.fs` and
  `std.os`, for every target bic builds for (OSMX included). A call a
  target cannot make fails with `errno` set (`ioctl` `ENOTTY`; `dup`,
  `pipe`, `ftw`, `poll`, `eventfd`, the socket calls, `fork`, the `exec`
  functions and `popen` `ENOSYS`; `waitpid` `ECHILD`; `tcgetattr` and
  `tcsetattr` `ENOTTY`), `select` is a sleep when it is given no
  descriptors and `ENOSYS` with some, `environ` is the environment at its
  first use, `readdir` gives `DT_UNKNOWN`, `syslog` drops its message,
  `getauxval` names no CPU features, `getpwuid` finds no user,
  `statvfs`, `utime` and `pthread_cancel` fail with `ENOSYS`, `dlopen` and
  `dlsym` find nothing, `mmap` gives heap memory (a file mapping is a
  copy of the file; `MAP_FIXED` maps into memory an earlier `mmap` gave;
  a `MAP_SHARED` file mapping writes the bytes that changed back to the
  file at `msync` and `munmap`, and `close` keeps the file open until
  then), `memfd_create` gives a file of the program's own (a descriptor
  that the OS does not know; its `MAP_SHARED` mappings are all the same
  memory, and it cannot grow past that memory while mapped: `EBUSY`;
  `memfdOver(data, size)` gives one over memory the caller owns, of a
  fixed size, or over null a size alone; `memfdMemory(alloc, free)` takes
  memfds' buffers from the program's own functions, as for shared memory
  that another process maps, and `memfdData(fd)` says where one is),
  signal handlers are kept and never run, and `flock` and
  `fcntl` record locks are taken at once (`F_GETLK` reports `F_UNLCK`).
  `ftruncate` and `truncate` set a file's size, and `posix_fallocate`
  makes a file longer (with zeros, and no disk space held).
  `inotify_init` fails with `ENOSYS`. `linux/types.h`, `asm/ioctl.h`,
  `linux/dma-buf.h` and `linux/udmabuf.h` are there for kernel interface
  headers (DRM, virglrenderer), and `elf.h`
  has glibc's ELF types and constants.
- `posix_memalign` and `aligned_alloc` give blocks that `free` and
  `realloc` take: every `malloc` block has a 16-byte header with its size
  (`malloc_usable_size` gives it). `atexit` keeps 32 functions, which
  `exit` and a return from `main` call. The scanf family reads strings
  and streams opened for reading (not stdin). `open_memstream`, `fdopen`
  (a stream for reading reads all of the descriptor at once), `getline`,
  `asprintf`, `mkstemp`, `realpath`, `setenv`, `qsort_r` and the GNU
  string functions (`strndup`, `strtok_r`, `strsep`, `stpcpy`, `memmem`
  and others) are there. `chown` and `mknod` give
  `ENOSYS`; thread affinity and priority are kept by no target.
- `regex.h` is on `std.text.regex`: `regcomp` changes an ERE or BRE
  pattern to that syntax. Matching is leftmost-first, where POSIX
  has leftmost-longest; a back-reference gives `REG_BADPAT`, and
  `REG_NOTBOL` and `REG_NOTEOL` have no effect.
- `zlib.h` is on `std.io.compression`: `deflate`, `inflate`,
  `compress2`, `uncompress`, `crc32`, `adler32` and the `gz*` file
  functions, with zlib's names and values. The compressed bytes can
  differ from zlib's, but each side reads the other's. `deflate` makes
  output only at `Z_FINISH`; `inflate` decodes when it has the whole
  stream, and data after the stream's end is an error. A `gzFile` opened
  for writing writes its data at `gzclose` (`gzflush` does no I/O).
  `zalloc`, `zfree` and `opaque` are not used.
- Each pthread is an OS thread of its own; mutexes, conditions and
  read-write locks wait as Bismuth's task locks do, and all of them are
  ready when zeroed. `_Thread_local` is accepted and dropped: such a
  variable is one global for every thread (use `pthread_getspecific`).
- `offsetof` takes indexes known only at run time (`offsetof(T,
  a[n + 1])`). An array parameter's size may name an earlier parameter
  (`int n, T a[n]`); a run-time size in a later dimension (`int a[n][m]`)
  is an error, as its stride is not known until run time. `__auto_type`
  works on a local with an initializer.
- `__attribute__((cleanup(f)))` on a local calls `f(&local)` where the
  local's scope ends: at the block's end, and at a `return` (after its
  value is taken), `break`, `continue` or `goto` out of it.
- `__label__` makes a label that belongs to its block, so a macro with a
  label may be used twice in a function. A statement expression with labels
  inside (`({ ...; goto out; ...; out: x; })`) works when its gotos jump
  forward to them. Labels as values (`&&label`, `goto *p`) work: a label's
  value is its number in the function, and every `goto *p` goes through one
  `switch` of these numbers, so a value is good only in the function it
  came from. An interpreter that can use a `switch` instead is faster with
  it: a table of labels is one more load for each jump. `__builtin_frame_address(0)` is an address at the top of the
  function's frame, for stack checks (not a frame to walk from), and
  `__builtin_return_address` is null. `__builtin_object_size` always gives GCC's answer for
  an object that it doesn't know.
- `#pragma pack` (`n`, nothing, `push` and `pop`) lays structs out as GCC
  does, bit-fields included. A member may have its own `packed` or
  `aligned(n)`.
- `_Alignas` on a struct member aligns that member only, as in GCC; the
  member's type keeps its own alignment everywhere else.
- A call to a function with no declaration is an error, as in C99 and
  GCC 14 (C89's implicit `int f()` is not taken).
- `__builtin_add_overflow`, `_sub_` and `_mul_` work on integers of up
  to 64 bits, of any signedness.
- `__builtin_ctz`, `_clz`, `_ffs`, `_popcount` and `_parity` (and their
  `l` and `ll` forms) of a constant are constants, for a `case` or an
  enumerator.
- The GCC `__atomic` and `__sync` builtins and `stdatomic.h` work on
  objects of 1 to 8 bytes; every operation is sequentially consistent.
  `_Atomic` (and `_Atomic(T)`) is dropped: `++` and `op=` on an `_Atomic` object are not
  atomic (use `atomic_fetch_add` and the others).
- SIMD intrinsics are off: the host compiler's `__SSE2__`, `__AVX__`,
  `__ARM_NEON` and the others are undefined when it preprocesses, so code
  takes its portable paths, and `__MC_C2BI__` is defined.
- GCC vector types (`__attribute__((vector_size(N)))`) are a struct with
  one array member, of GCC's size and alignment; they take brace
  initializers and subscripts, but not arithmetic operators.
- `xmmintrin.h` to `nmmintrin.h` (SSE to SSE4.2), `immintrin.h`,
  `x86intrin.h` and `popcntintrin.h` are portable C on these vector
  types, so code that includes them without a `__SSE__` check builds for
  every target. They give the results of real SSE, with these limits:
  MXCSR is a variable (`_mm_setcsr` changes no rounding and sets no
  exception flags), the AVX types are declared without functions, and
  `cpuid.h`, `_xgetbv` and `__rdtsc` give zeros, so CPU detection finds
  no features. `__builtin_ia32_mfence`, `_lfence`, `_sfence`, `_clflush`
  and `_clflushopt` are a full fence; `_pause` does nothing.
- `alloca` is `core.stackAlloc`: memory of the calling function's stack
  frame, released when it returns (on Linux and OSMX; on the other targets
  it is heap memory that is never freed). `inline` and
  `__attribute__((always_inline))` functions are `@inline`, and
  `__attribute__((noinline))` ones `@noinline`.
- An enum has GCC's size: `int`, or `unsigned int` or `long` when its
  values do not fit. A packed enum (`enum __attribute__((packed)) E` or
  the attribute after the body) takes the smallest integer type that holds
  its values, and C23's `enum E : T` takes `T`.
- The Microsoft x64 `va_list` (`__builtin_ms_va_list` and its
  `__builtin_ms_va_start`, `_end` and `_copy`, as Wine's and MinGW's
  headers use them) is the same `crt.VaList`: inside one translated
  program the calling convention (`__attribute__((ms_abi))`) does not
  change how variadic arguments pass. The TS 18661-3 types of glibc's
  headers are C's: `_Float32` is `float`, `_Float64` and `_Float32x`
  `double`, and `_Float64x`, `_Float128` and `__float128` `double`, as
  `long double` is.
- A typedef may be declared again, and a variable or member may take a
  typedef's name (`typedef HANDLE HMODULE;` twice, `HANDLE HDC;`).
- An error stops only the top-level declaration it is in: c2bi records
  it, skips to the end of that declaration and goes on. A function whose
  body failed stays declared and panics when called (a note says so),
  and the static locals it declared go with it. A file-scope variable
  whose initializer failed stays, as zero storage (a note says so).
  The exit status is 1 when there was an error.
- Adjacent narrow and wide string literals join into one wide literal,
  as C11 says (`L"1\0" "1847\0"`): the narrow part's UTF-8 becomes one
  code unit for each character.
- An enumeration constant that does not fit `int` has the enum's type,
  as in GCC and C23: `unsigned int` for `0x80000200`, `long` past that.
- Two anonymous structs or unions are one Bismuth struct only when their
  members have the same types, pointer targets included: a struct of
  `char *` and one of `wchar_t *` stay two.
- A `static` function of a header that the C file does not use is left
  out, its body unread: a program of many files holds only the inline
  functions it calls.
- An initializer of 512 or more scalars is one read-only array of the
  bytes that the variable has in memory (`g_x_data`), and functions
  (`g_x_fill`) that store the addresses in it; a smaller one is a store
  for each scalar.
- An index into an array is checked, except into a struct's last member.
  C code uses such an array for as long as the memory behind the struct
  is: `T x[]` and `T x[1]` always, and an array of any length when a
  pointer leads to the struct (`p->x[i]`), as GCC and Clang take it.
- C files may declare one function or variable with different types, when
  the machine passes them in the same way (`u8 *` for `struct node *`,
  `int` for an enum): the call converts each argument and the result.
  A declaration that the definition cannot be called by is an error. A
  libc function declared with other types than its header's (a 32-bit
  `long`, as in Windows code) is called with the same conversions; one
  declared with a struct of the program's own (its own `FILE`) is not
  `std.crt`'s, and is a function that the program must define.
- `fesetround` sets the mode that printf rounds decimals by and `rint`,
  `nearbyint` and `lrint` integers; arithmetic always rounds to nearest, so
  it gives 1 for the other modes.
- `__attribute__((constructor))` functions run before `main`, and
  `destructor` ones at `exit`, in the order of their priorities. A module
  without a `main` has them in `runConstructors()`, which the program must
  call first (a note says so).
- A local array with a length known only at run time, `T x[n]`, is memory
  in the function's stack frame until the function returns. Such an array
  of arrays with a run-time inner length is an error.
- `_Generic` picks its association by the type of the first operand, the
  `const` of what a pointer points to included, and only the choice is
  evaluated.
- `setjmp` and `longjmp` are libc's (bic's own on OSMX and UEFI; they are
  not there for Windows). A local that the function changes between
  `setjmp` and the jump has no certain value after it, `volatile` or not
  (c2bi drops `volatile`): keep such a value behind a pointer. `fenv.h`
  has no exception flags: its environment is empty.
- The temporaries of the code that c2bi writes (`lp`, `sp`, `old`, `bp`,
  `bv`, `st`, `a1`, `sw1`, `va_args` and others) never hide a C name: a C local of
  the same name is renamed.
- `--short-wchar` gives a 2-byte `wchar_t`, as `cc -fshort-wchar`: it is
  passed to the preprocessor, and `L"..."` holds UTF-16 units. Windows
  code such as Wine needs it; without it `L"..."` is UTF-32.
- `--extern PREFIX` (repeatable): a function whose name starts with
  PREFIX and that no C file defines becomes an `extern c fn` (without
  the flag it is a stub that panics). The program defines it with an
  `export c fn` of the same name and C types (or a linked C library does), so C glue code can call
  Bismuth. It is an error for a variadic function.

It writes `MIGRATION_REPORT.md` (`--report PATH`) with what could not be
translated. Flags: `-o/--out FILE`, `--pkg NAME`, `-I`, `-D`, `-U`, `--cc
CMD`, `--crt MODULE`, `--report PATH`, `--short-wchar`, `--extern PREFIX`.

## bic go2bi

```sh
bic go2bi [flags] [dir]                 # a Go module (default: .) to <dir>/bismuth_out
bic go2bi --file main.go -o main.bi     # one Go file
bic transpile --lang go ...             # the same, through bic transpile
```

`bic go2bi` turns a Go module into Bismuth: one module per package folder
(`store/` -> `store.bi`), a `BiMakeLists.txt` (`add_executable` for
`package main`) and `MIGRATION_REPORT.md`, listing what it could not map.

- `(T, error)` results become `T ! str` and the `if err != nil { return
  ..., err }` idiom `?`; interfaces become enums of the types that
  implement them (a type switch a `match`); pointers become nullable
  values; generics, embedding, `iota`, closures and `defer` carry over.
- Goroutines become tasks, channels `Chan<T>`, `select` a
  `tryRecv`/`trySend` loop; `recover()` in a deferred function becomes
  `core.panicTrap`. An unbuffered channel (`make(chan T)`) is
  `Chan<T>.unbuffered()`: a send waits until a receiver takes the value,
  as in Go. A send in a `select` case does not wait for its receiver.
- `fmt` verbs become interpolation printing as Go does.
- Unless `--no-check`, an in-process `bic check` repair loop fixes what
  the translation can't see (`let` that must be `var`, needless `!`).

Flags: those of `bic transpile` (`-o/--out`, `--file`, `--pkg`,
`--exclude`, `--no-opt`, `--no-fmt`, `--no-check`, `--max-fix-passes N`,
`--report PATH`, `--no-report`, `-v/--verbose`).

## bic rs2bi

```sh
bic rs2bi                               # the crate in . to ./bismuth_out
bic rs2bi path/to/crate -o out          # another crate and output directory
bic rs2bi --file main.rs -o main.bi     # one file
bic transpile --lang rust ...           # the same, through bic transpile
```

`bic rs2bi` turns a Cargo crate (its library, `src/main.rs`,
`src/bin/*.rs`, `[[bin]]`s and `mod x;` files) into Bismuth: each Rust
module a module (the library's root `<crate>.bi`, its children under
`<crate>/`, each binary `<bin>.bi`), `rsrt.bi` with the support code it
used, a `BiMakeLists.txt` and `MIGRATION_REPORT.md`; then `bic check` with
automatic fixes, as `bic transpile` does.

- `&T` becomes `view` and `&mut T` `ref`; `Option<T>` `T?`; `Result<T, E>`
  `T ! E` (with `?` kept, and `impl From` where `?` converts); `Vec`
  `List`, `HashMap` `Map`, and `HashSet`, `BTreeMap`, `BTreeSet` and
  `VecDeque` std.collections' kinds.
- A trait used as `dyn` becomes a base struct with `virtual` methods, and
  `Box<dyn T>` `Shared<T>`; other traits are duck-typed. `Display` and
  `Debug` impls become `format`, operator traits `opAdd`, `opCmp` and the
  rest.
- `thread::spawn`, `Arc<Mutex<T>>`, atomics and mpsc channels become
  `spawn`, `Mutex`, `Atomic` and `Chan`.
- The report lists what was not translated (closures returned with
  captures, slice patterns, `macro_rules!`, external crates, `#[cfg(test)]`
  code) and what to review (integer overflow wraps; assignment copies).

Flags: those of `bic go2bi`.

## Editors

See [`editors/`](../editors): a VS Code extension with a TextMate grammar,
Neovim and Helix configurations. Sulfur ships Bismuth as an optional
language extension.
