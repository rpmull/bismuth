# Bismuth wiki

Bismuth (`.bi`) is a strictly typed, brace-delimited, natively compiled
language for **games, engines, tools and infrastructure**. Its compiler,
`bic`, is a single program with its own optimizer, x86-64 and AArch64
machine-code backends and ELF/PE/Mach-O linkers. It needs no C compiler,
assembler or linker, and it cross-compiles to Linux, Windows and macOS from
any of them.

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

```
ryan has 70 hp at (0.0, 0.0, 0.0), alive: 1
```

## Start here

| Page | What it covers |
|---|---|
| [Getting started](Getting-Started.md) | Install `bic`, write and run your first program, cross-compile, set up your editor |
| [Language tour](Language-Tour.md) | The whole language, one section at a time, with runnable examples |
| [Best features](Best-Features.md) | What makes Bismuth different, and why it was designed that way |
| [Inheritance and components](Inheritance-and-Components.md) | Base structs, `virtual fn` hooks, scenes of `Shared<Component>`, `is`/`as`: an engine's script components, step by step |
| [Bismuth for C++ programmers](Coming-From-CPP.md) | Structs with methods instead of classes, single inheritance with `virtual`, and every other C++ feature mapped to its Bismuth equivalent |
| [Memory management](Memory-Management.md) | A from-scratch tutorial: ownership, copies, `view`/`ref`, `Shared` and `Weak`, `drop` and `defer`, arenas, threads |
| [Concurrency](Concurrency.md) | `async`/`await`, `spawn`, `parallel for`, reductions, `Atomic`, `Mutex`, `Chan` |
| [Design patterns](Design-Patterns.md) | The patterns that fit Bismuth (state machines, handles, errors per layer, actors, undo by snapshot), applied to a game engine, a server and its clients, and a GUI application |
| [Tutorials](Tutorials.md) | Four small projects built file by file (a UDP tunnel, an HTTP server, a 3D model inspector, a chat server and client), with how to think about, lay out and extend each one when you come from object-oriented languages |

## Libraries

| Page | Modules |
|---|---|
| [Standard library overview](Standard-Library.md) | How `import` and the `std.*` namespaces work, the prelude, every module at a glance |
| [Collections and queries](Collections-and-Queries.md) | `List`, `Map`, `Slice`, `std.collections` (Set, Deque, SortedMap, ...), `std.linq` |
| [Networking](Networking.md) | `std.net` (messages, streams, UDP, DNS), `std.net.tls`, `std.net.http` client and server, `std.net.ws`, `std.net.ssh` and SFTP, `std.io.compression.lz4` |
| [Compression and images](Compression-and-Images.md) | `std.io.compression.deflate`, `.zlib`, `.gzip` (streams, CRC-32, Adler-32), PNG in `std.gfx.image` |
| [3D models](3D-Models.md) | `std.gfx.model`: FBX, OBJ and STL scenes, Assimp's post-processing steps, OBJ and STL out |
| [System modules](System-Modules.md) | `std.os`, `std.os.process`, `std.io.fs`, `std.io.stdin`, `std.time`, `std.rand`, `std.gfx.image`, `std.interop.dl` |
| [Dates and times](Dates-and-Times.md) | `std.time`'s calendar: `Date`, `DateTime`, `Timestamp`, time zones, DST gaps and overlaps, RFC 3339, `strftime` |
| [Command-line flags](Command-Line-Flags.md) | `std.cli`: declared flags, positional arguments, subcommands, generated `--help`, errors with suggestions |
| [Hashing, encryption, signatures, random numbers and UUIDs](Hashing-and-Random.md) | `std.crypto` (SHA-2, BLAKE2b, HMAC, HKDF, PBKDF2, AES-GCM, ChaCha20-Poly1305, X25519, Ed25519, P-256, RSA, PEM keys, secure random bytes), `std.encoding.hex`, `std.encoding.base64`, `std.encoding.der`, `std.encoding.pem`, `std.uuid` |
| [Windows and graphics](Graphics-and-Windows.md) | `std.window`, `std.gfx` (Vulkan, Direct3D 12 and 11, Metal), `std.interop.objc` |
| [User interfaces](User-Interfaces.md) | `std.ui`: an immediate-mode GUI with windows, widgets and TrueType text |
| [Data formats](Data-Formats.md) | `std.encoding.csv` (a streaming CSV reader and writer) and `std.encoding.toml` (TOML 1.0, read and written) |
| [Gamepads](Gamepads.md) | `std.gamepad`: controllers in an Xbox layout, hotplug, deadzones, rumble, SDL mappings, virtual pads |
| [Game maths](Game-Math.md) | `std.noise` (Perlin, OpenSimplex2, cellular, fractals), `std.rand` distributions, `std.collision` (overlaps, rays, SAT, grid and AABB tree) |
| [JSON](JSON.md) | `std.encoding.json`: walk parsed documents by key and index, `encode`/`decode<T>` of your structs, errors with line and column |
| [Audio](Audio.md) | `std.audio`: playing sounds and streams through PulseAudio, ALSA and WASAPI, the mixer, WAV, offline rendering for tests |
| [Regular expressions](Regular-Expressions.md) | `std.text.regex`: linear-time patterns over UTF-8, groups, replace, split |
| [C interop](C-Interop.md) | `extern c fn`, `bic bindgen`, `import c`, linking, C function pointers |
| [Databases with SQLite](Databases.md) | `std.db.sqlite`: statements with parameters, rows into structs, transactions |

## Reference

| Page | What it covers |
|---|---|
| [Tooling](Tooling.md) | Every `bic` command and flag, build profiles, `bic fmt`, the `bils` language server, editors |
| [Performance](Performance.md) | Benchmarks against gcc and Rust, what the optimizer does, how to write fast Bismuth |
| [Roadmap](Roadmap.md) | Planned features, what is not implemented yet, and the language's open design questions |
| [FAQ and troubleshooting](FAQ.md) | Common errors and how to fix them |

The authoritative documents stay in [`docs/`](../docs): the
[language spec](../docs/spec.md), the [standard library reference](../docs/stdlib.md),
[compiler internals](../docs/compiler.md), [tooling](../docs/tooling.md),
[C interop design](../docs/c-interop.md), [graphics design](../docs/graphics.md)
and [arm64 backend](../docs/arm64.md). This wiki is the guided path through
them; when the two disagree, `docs/` wins.

## At a glance

- **Strict, with little ceremony.** No implicit conversions, exhaustive
  `match`, ranged and distinct types, non-null by default, but local type
  inference keeps annotations rare.
- **Visible costs.** Arguments are copied unless you write `ref`, at both the
  declaration and the call site. No hidden allocations, no tracing GC.
- **Errors are values.** `T ! E` results with `?`, nullables `T?` with `?.`
  and `??`, and the compiler rejects an unhandled result.
- **Inheritance without the class machinery.** `struct Spinner : Component`
  and `virtual fn` hooks, with overrides checked and calls devirtualized
  across the whole program; no constructors, no `protected`, no hidden
  slicing.
- **Layout you control.** `packed`, `packed(be)`, `@align`, `@pad`, and
  `comptime assert sizeof(...)`. Packed structs go over the network as their
  exact bytes.
- **Concurrency built in.** `async`/`await` for I/O, and `parallel for` with
  compiler-checked independence for data work.
- **Batteries included.** Vector/matrix math, collections, lazy queries,
  TCP/UDP/TLS/HTTP/WebSocket, windows and a GPU device, all written in
  Bismuth and compiled with your program.
- **Fast by default.** The default build is `-O2` with bounds checks on, and
  it runs level with or ahead of `gcc -O2` on eight of nine benchmarks.
