# Standard library overview

The standard library lives in [`std/`](../std) and is **written in Bismuth**
on top of the system's C library. There's no separate C runtime: string
building, formatting, hashing, panics, the thread pool behind `parallel for`,
tasks, sockets and TLS are all ordinary Bismuth code. Because std is
compiled together with your program, the optimizer sees all of it and can
inline a `List.sort` comparator or a whole `where`/`select`/`sum` query into
your loop.

It follows a **"library, not language"** rule. Only primitives (`bool`, the
integer and float types, `char`, `str`), structs, enums, tuples, fixed
arrays, pointers, nullables and results are built into the compiler.
Vectors, matrices, `Angle`, `Duration`, `Shared`, `List`, `Map`, tasks and every
concurrency type are library types built from a small native core.

The exhaustive reference, with every method, is
[`docs/stdlib.md`](../docs/stdlib.md). This page is the map.

## How imports work

Modules are named with **dotted namespaces, as in C#**, and the standard
library lives under `std`:

```bismuth
import std.io.fs;               // then fs.readText(...)
import std.net.http;            // then http.get(...)
import std.collections as c;    // then c.Set<int>()
import game.world;              // your own game/world.bi
import gfx as rl;               // your own or generated gfx.bi, renamed
```

- The **prelude** (`std.core`) is always visible: no import for `List`,
  `Map`, `print`, `vec3`, `Shared`, `Task`, `Chan`, and so on.
- The **last part** of a namespace is the name you use in code (`http` for
  `std.net.http`); `as` picks another. Two imports that would give one file
  the same name are an error until one is renamed.
- **`std.` always means the standard library.** Every other name is a
  module of your program, found from the main file's directory, with the
  dots as folders: `import game.world;` reads `game/world.bi`. Your files
  never shadow std, and std never shadows your files.
- Each **distinct part of std has its own namespace**: `std.net` for
  messages and sockets, `std.net.tls`, `std.net.http` and `std.net.ws` on top
  of it, `std.io.fs` for files, and so on (the table below). A namespace
  that only groups others, like `std.io` or `std.interop`, has nothing to
  import itself.
- **Per-OS files:** when there's no plain `world.bi`, `import game.world`
  picks `world_linux.bi`, `world_windows.bi` or `world_darwin.bi` for the
  build target, falling back to `world_unix.bi` on Linux and macOS. std uses
  this for everything OS-specific, and you can use it for your own code and
  C bindings.
- Modules are only visible through an import. Using `fs` without
  `import std.io.fs;` is an error that names the import to add.
- Modules outside the prelude cost nothing when unused, and keep programs
  that don't need them compiling fast.

Code written before namespaces said `import net;`; the compiler now answers
that with the new name (`unknown module net (the standard library's is
std.net: import std.net;)`).

## The prelude

Always available. Full method lists are in
[`docs/stdlib.md`](../docs/stdlib.md#prelude-stdcore-always-visible).

| Area | What's there |
|---|---|
| Output | `print(str)`, `eprint(str)` (stderr), `printRaw(str)` (no newline) |
| Panics | `panic(msg)`, `assert(cond, msg)`, `unreachable()`, `todo()` |
| Results | `Result<T, E>` (`T ! E`): `isOk` `isErr` `or` `orElse` `expect` `unwrap` `ok` `err`; std error types `RangeError`, `DecodeError`, `ParseError` |
| Strings | `str` (`len` `split` `lines` `trim` `find` `replace` `toUpper` `parseInt` `parseFloat` `chars` `bytes` `cstr` ...), `StrBuf` (a string builder), `char` (`isDigit` `isAlpha` `toUpper` `code` ...) |
| Collections | `List<T>`, `Slice<T>`, `Map<K, V>`; see [Collections and queries](Collections-and-Queries.md) |
| Memory | `Shared<T>` (from `new T { }`), `Weak<T>`, `Arena` |
| Numbers | `abs` `min` `max` `clampTo` `pow` `sqrt` `floor` `round` `isNan` ... on every number type; generic `min` `max` `clamp` `lerp` `swap`; `PI` `TAU` `E` |
| Units | `90.deg`, `1.57.rad` → `Angle`; `2.s`, `16.ms`, `5.us`, `100.ns`, `3.minutes` → `Duration`; `4.kb`, `4.mb`, `1.gb` → `int` |
| Math | `vec2` `vec3` `vec4` `ivec2` `ivec3` (operators, swizzles, `dot` `cross` `length` `normalized` `distance` `lerp`), `mat4` (`translate` `scale` `rotateX/Y/Z` `perspective`), `quat`, trig on `Angle` |
| Concurrency | `Task<T>`, `spawn`/`await`, `all` `join` `race` `timeout` `sleep`, `Atomic<T>`, `Mutex<T>`, `Chan<T>`; see [Concurrency](Concurrency.md) |

### Strings in practice

```bismuth
fn clean(str word) : str { word.trim().replace(".", "").replace(",", "").toLower() }

fn main() {
    let text = "The quick brown fox. The lazy dog, the end.";
    var counts = Map<str, int>();
    for raw in text.split(" ") {
        let w = clean(raw);
        if w.isEmpty() { continue; }
        ref counts.set(w, (counts.get(w) ?? 0) + 1);
    }
    print("'the' appears {counts.get("the") ?? 0} times");
    print("{"bismuth".toUpper()} {"a,b,c".split(",").len()} {"42".parseInt().or(0) + 1}");

    var b = StrBuf.new();
    for i in 0..3 { ref b.write("[{i}]"); }
    print(ref b.take());
}
```

```
'the' appears 3 times
BISMUTH 3 43
[0][1][2]
```

`str` is UTF-8 and immutable. `len` is in bytes; `charCount()` and `chars()`
work in Unicode scalar values. Strings aren't joined with `+`: use
interpolation, `join`, or a `StrBuf` for loops.

## Namespaces

| Namespace | What it's for | Page |
|---|---|---|
| `std.collections` | `Set`, `Deque`, `Queue`, `Stack`, `PriorityQueue`, `LinkedList`, `SortedMap`, `SortedSet`, `BitSet`, `Counter`, `MultiMap` | [Collections and queries](Collections-and-Queries.md#the-collections-module) |
| `std.linq` | lazy, composable queries over any collection: `where`, `select`, `orderBy`, `groupBy`, `join`, ... | [Collections and queries](Collections-and-Queries.md#queries-with-linq) |
| `std.net` | typed messages over TCP/UDP (with reliable UDP and lz4), byte streams, datagrams, DNS | [Networking](Networking.md) |
| `std.net.tls` | TLS 1.3 and 1.2 client and server, written in Bismuth (no OpenSSL) | [Networking](Networking.md#tls) |
| `std.net.http` | HTTP/1.1 client (keep-alive, redirects, proxies) and server (routing, WebSocket) | [Networking](Networking.md#http) |
| `std.net.ws` | WebSocket client and server (RFC 6455) | [Networking](Networking.md#websocket) |
| `std.net.ssh`, `std.net.ssh.sftp` | SSH-2 client and server (exec, terminals, port forwarding, ssh-agent, known_hosts) and SFTP | [Networking](Networking.md#ssh-and-sftp) |
| `std.io.compression.lz4` | LZ4 block compression | [Networking](Networking.md#lz4) |
| `std.io.compression.deflate`, `.zlib`, `.gzip` | deflate, zlib and gzip, one-shot and streamed; CRC-32 and Adler-32 | [Compression and images](Compression-and-Images.md) |
| `std.io.archive.zip`, `.tar`, `std.io.archive` | zip and tar (.tar.gz) archives read and written; `cleanPath` against path traversal | [docs/stdlib.md](../docs/stdlib.md#zip-and-tar-archives) |
| `std.encoding.json` | JSON values (parse, walk, build, write) and `encode`/`decode<T>` of structs | [JSON](JSON.md) |
| `std.os` | arguments, environment, exit, pid, hostname, CPU count | [System modules](System-Modules.md#os) |
| `std.os.process` | run programs: arguments as a list, pipes, exit codes, environment, working directory | [System modules](System-Modules.md#process) |
| `std.io.fs` | read, write, append, list, create and remove files and directories | [System modules](System-Modules.md#fs) |
| `std.io.stdin` | read what is typed or piped in: a line, a prompt's answer, every line, or all of it | [System modules](System-Modules.md#stdin) |
| `std.time` | monotonic `Instant`s, wall-clock milliseconds, `sleep` | [System modules](System-Modules.md#time) |
| `std.time` (calendar) | dates, times, Unix timestamps, time zones (IANA, fixed, POSIX rules), RFC 3339, `strftime` | [Dates and times](Dates-and-Times.md) |
| `std.cli` | command-line flags, positional arguments, subcommands, `--help` and suggestions | [Command-line flags](Command-Line-Flags.md) |
| `std.rand` | a seedable fast PRNG: unbiased ranges, normal, exponential and Poisson distributions, weighted choice, shuffles, random points | [System modules](System-Modules.md#rand), [Game maths](Game-Math.md#randomness) |
| `std.noise` | seedable Perlin, OpenSimplex2, value and cellular noise; fbm, ridged, turbulence | [Game maths](Game-Math.md#noise) |
| `std.collision` | 2D and 3D overlap tests, closest points, ray casts, SAT, a uniform grid and a dynamic AABB tree | [Game maths](Game-Math.md#collision) |
| `std.gfx.image` | CPU images with `img[x, y]`, `Color`, PPM output, PNG in and out | [System modules](System-Modules.md#image), [PNG](Compression-and-Images.md#png) |
| `std.gfx.model` | 3D models: FBX, OBJ/MTL and STL into scenes of nodes, meshes, materials, bones, morph targets, cameras, lights and animations; Assimp's post-processing steps; OBJ and STL out | [3D models](3D-Models.md) |
| `std.db.sqlite` | SQLite databases through the system's library: parameters, rows into structs, transactions | [Databases with SQLite](Databases.md) |
| `std.crypto` | SHA-1/224/256/384/512, SHA-512/256, BLAKE2b, HMAC, HKDF, PBKDF2, AES-GCM, ChaCha20-Poly1305, X25519, Ed25519, P-256 ECDSA/ECDH, P-384 verification, RSA signatures, PKCS#8/SPKI/PEM keys, constant-time compare, secure random bytes from the OS | [Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md) |
| `std.encoding.hex`, `std.encoding.base64` | bytes as hex and base64 text (standard and URL-safe, padded or not) and back | [Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md#hex-and-base64) |
| `std.crypto.x509` | X.509 certificates: parsing, chain and host name verification, the system trust store, building and signing certificates and requests | [Standard library reference](../docs/stdlib.md#x509-certificates) |
| `std.encoding.der`, `std.encoding.pem` | ASN.1 DER reader and writer, PEM armor, for keys and certificates | [Standard library reference](../docs/stdlib.md#der-and-pem) |
| `std.uuid` | UUID v4 and v7, parse and format | [Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md#uuids) |
| `std.interop.dl` | load shared libraries and look up symbols at run time | [C interop](C-Interop.md#loading-libraries-at-run-time) |
| `std.window` | native windows and input events: Wayland, X11, Win32, Cocoa | [Windows and graphics](Graphics-and-Windows.md) |
| `std.gfx` | a GPU device: Vulkan, Direct3D 12 and 11, Metal | [Windows and graphics](Graphics-and-Windows.md#gfx) |
| `std.gamepad` | game controllers: evdev, XInput; deadzones, rumble, SDL mappings | [Gamepads](Gamepads.md) |
| `std.audio` | sound playback: a mixer thread, voices and streams, WAV; PulseAudio, ALSA, WASAPI, CoreAudio, Web Audio, offline | [Audio](Audio.md) |
| `std.interop.com` | calling COM objects through their vtables, and making them in Bismuth (Windows) | [C interop](C-Interop.md) |
| `std.interop.winrt` | the Windows Runtime: HSTRINGs, activation, events, parameterized-interface IIDs | [C interop](C-Interop.md) |
| `std.text.regex` | regular expressions: linear-time search, groups, replace, split | [Regular expressions](Regular-Expressions.md) |
| `std.interop.objc` | the Objective-C runtime, for calling Cocoa on macOS | [Windows and graphics](Graphics-and-Windows.md#objc) |
| `std.encoding.csv` | CSV: a streaming reader with views into its buffer, strict and lenient modes, a writer | [Data formats](Data-Formats.md#csv) |
| `std.encoding.toml` | TOML 1.0: a parser into a tree of values, and a writer | [Data formats](Data-Formats.md#toml) |
| `std.ui` | an immediate-mode GUI: windows, layout, widgets, TrueType text, a CPU renderer | [User interfaces](User-Interfaces.md) |

## Compiler intrinsics

`mem.*` (raw allocation, reads, writes, moves, `size`, `align`, `forget`)
and `core.*` (`fmt`, `hash`, `encode`/`decode`, `typeName`, `fields`,
`serialize`/`deserialize`, atomics, `bitcast`, `fnAddr`) are what the
library is built from. Application code
rarely needs them, and most `mem` operations require `unsafe`. Some that are
useful directly:

- `core.encode(value, ref buf)` and `core.decode<T>(bytes, len, ref pos)`
  give you the same binary encoding `net` uses, for save files and caches.
  The format is specified in
  [`docs/stdlib.md`](../docs/stdlib.md#wire-format-coreencode--net).
- `core.typeName<T>()` for debugging and logging.
- `core.fields<T>()` describes a struct's layout (each field's offset,
  name and type) for code that fills one from outside data, as
  `std.db.sqlite`'s `query<T>` does.

## Writing your own library

A library is a `.bi` file (or a few, per OS) that programs import. There's no
package manager yet, so share libraries as files or git submodules beside
your program. Conventions std follows, which work well for your code too:

- Put a `//` doc comment above each public declaration; `bils` shows it on
  hover.
- Mark internals `priv`.
- Return `T ! YourError` with a small error enum, and add `from` variants so
  callers' error types can absorb yours with `?`.
- Take big inputs as `view`, and make mutating methods `ref self` so call
  sites show it.
- Give option structs defaults for every field, so callers write
  `open(path, {})` or `{ timeout: 5.s }`.
