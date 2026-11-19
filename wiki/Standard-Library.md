# Standard library overview

The standard library lives in [`std/`](../std) and is **written in Bismuth**
on top of the system's C library. There's no separate C runtime: string
building, formatting, hashing, panics, the thread pool behind `parallel for`,
tasks, sockets and TLS bindings are all ordinary Bismuth code. Because std is
compiled together with your program, the optimizer sees all of it and can
inline a `List.sort` comparator or a whole `where`/`select`/`sum` query into
your loop.

It follows a **"library, not language"** rule. Only primitives (`bool`, the
integer and float types, `char`, `str`), structs, enums, tuples, fixed
arrays, pointers, nullables and results are built into the compiler.
Vectors, matrices, `Angle`, `Duration`, `Rc`, `List`, `Map`, tasks and every
concurrency type are library types built from a small native core.

The exhaustive reference, with every method, is
[`docs/stdlib.md`](../docs/stdlib.md). This page is the map.

## How imports work

```bismuth
import fs;                  // then fs.readText(...)
import collections as c;    // then c.Set<int>()
import gfx as rl;           // works for your own and generated modules too
```

- The **prelude** (`std/core`) is always visible: no import for `List`,
  `Map`, `print`, `vec3`, `Rc`, `Task`, `Chan`, and so on.
- `import name;` looks for `name.bi` **beside the importing file first**,
  then in the standard library. So a local `collections.bi` shadows the std
  module of the same name.
- **Per-OS files:** when there's no plain `name.bi`, `import name` picks
  `name_linux.bi`, `name_windows.bi` or `name_darwin.bi` for the build
  target, falling back to `name_unix.bi` on Linux and macOS. std uses this
  for everything OS-specific, and you can use it for your own code and C
  bindings.
- Modules outside the prelude cost nothing when unused, and keep programs
  that don't need them compiling fast.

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
| Memory | `Rc<T>` (from `new T { }`), `Weak<T>`, `Arena` |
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

## Modules

| Module | What it's for | Page |
|---|---|---|
| `collections` | `Set`, `Deque`, `Queue`, `Stack`, `PriorityQueue`, `LinkedList`, `SortedMap`, `SortedSet`, `BitSet`, `Counter`, `MultiMap` | [Collections and queries](Collections-and-Queries.md#the-collections-module) |
| `linq` | lazy, composable queries over any collection: `where`, `select`, `orderBy`, `groupBy`, `join`, ... | [Collections and queries](Collections-and-Queries.md#queries-with-linq) |
| `net` | typed messages over TCP/UDP (with reliable UDP and lz4), byte streams, datagrams, DNS | [Networking](Networking.md) |
| `tls` | TLS client and server on OpenSSL, loaded at run time | [Networking](Networking.md#tls) |
| `http` | HTTP/1.1 client (keep-alive, redirects, proxies) and server (routing, WebSocket) | [Networking](Networking.md#http) |
| `ws` | WebSocket client and server (RFC 6455) | [Networking](Networking.md#websocket) |
| `lz4` | LZ4 block compression | [Networking](Networking.md#lz4) |
| `os` | arguments, environment, exit, pid, hostname, CPU count | [System modules](System-Modules.md#os) |
| `fs` | read, write, append, list, create and remove files and directories | [System modules](System-Modules.md#fs) |
| `time` | monotonic `Instant`s, wall-clock milliseconds, `sleep` | [System modules](System-Modules.md#time) |
| `rand` | a seedable fast PRNG and global helpers | [System modules](System-Modules.md#rand) |
| `image` | CPU images with `img[x, y]`, `Color`, PPM output | [System modules](System-Modules.md#image) |
| `dl` | load shared libraries and look up symbols at run time | [C interop](C-Interop.md#loading-libraries-at-run-time) |
| `window` | native windows and input events: X11, Win32, Cocoa | [Windows and graphics](Graphics-and-Windows.md) |
| `gfx` | a GPU device: Vulkan, Direct3D 11, Metal | [Windows and graphics](Graphics-and-Windows.md#gfx) |
| `objc` | the Objective-C runtime, for calling Cocoa on macOS | [Windows and graphics](Graphics-and-Windows.md#objc) |

## Compiler intrinsics

`mem.*` (raw allocation, reads, writes, moves, `size`, `align`, `forget`)
and `core.*` (`fmt`, `hash`, `encode`/`decode`, `typeName`, atomics,
`bitcast`, `fnAddr`) are what the library is built from. Application code
rarely needs them, and most `mem` operations require `unsafe`. Two that are
useful directly:

- `core.encode(value, ref buf)` and `core.decode<T>(bytes, len, ref pos)`
  give you the same binary encoding `net` uses, for save files and caches.
  The format is specified in
  [`docs/stdlib.md`](../docs/stdlib.md#wire-format-coreencode--net).
- `core.typeName<T>()` for debugging and logging.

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
