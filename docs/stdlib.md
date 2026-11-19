# Bismuth standard library

The standard library is written in Bismuth (`std/`) on top of libc. There is
no C runtime: string building, formatting, hashing, panics, the thread pool
behind `parallel for` and tasks are ordinary Bismuth code, so the optimizer
sees and inlines all of it. On Windows "libc" is the Universal C Runtime
(`ucrtbase.dll`) plus kernel32 and Winsock; per-OS files (`*_linux.bi`,
`*_darwin.bi`, `*_windows.bi`, `*_unix.bi`) hold the parts that differ, so
every module below works the same on Linux, Windows and macOS.

Following the "library, not language" rule, only primitives (`bool`, the
integer and float types, `char`, `str`), structs, enums, tuples, fixed
arrays, pointers, nullables and results are native. Everything below is a
library type.

## Prelude (`std/core`, always visible)

| Area | Items |
|---|---|
| Results | `Result<T, E>` (`T ! E`): `isOk` `isErr` `or` `orElse` `expect` `unwrap` `ok` `err` |
| Errors | `RangeError` (from `T.check`), `DecodeError` (from `fromBytes`/`core.decode`), `ParseError` |
| Output | `print(str)`, `eprint(str)`, `printRaw(str)`; stdout is buffered (line-flushed on a terminal) |
| Panics | `panic(msg) : never`, `assert(cond, msg)`, `unreachable()`, `todo()` |
| Strings | `str`: `len` `isEmpty` `byteAt` `sub` `find` `rfind` `contains` `startsWith` `endsWith` `split` `lines` `trim` `trimStart` `trimEnd` `toUpper` `toLower` `replace` `repeat` `concat` `chars` `charCount` `bytes` `parseInt` `parseFloat` `cstr` |
| | `StrBuf`: `new` `withCapacity` `write` `writeByte` `writeChar` `writeBytes` `take` `str` `len` `clear` |
| | `char`: `isDigit` `isAlpha` `isAlnum` `isSpace` `isUpper` `isLower` `toUpper` `toLower` `code` |
| Collections | `List<T>`: `new`/`List<T>()` `withCapacity` `len` `push` `pop` `get` `set` `first` `last` `insert` `remove` `swapRemove` `clear` `truncate` `append` `reverse` `sort` `sortByInPlace` `asSlice`, plus every `Slice` method |
| | `Slice<T>`: `len` `sub` `toList` `count` `countWhere` `filter` `map` `each` `fold` `find` `findIndex` `any` `all` `contains` `indexOf` `sum` `min` `max` `sortBy` (copy) `sorted` `reversed` `join` `reverseInPlace` `sortInPlace` |
| | `Map<K, V>`: `new` `len` `set` `get` `has` `remove` `keys` `values` `slotOf` `clear`; `for k, v in map` |
| Memory | `Rc<T>` (what `new T { }` makes; fields reached through it), `Weak<T>` (`rc.weak()`, `w.get()`), `Arena` (`Arena(4.mb)`, `alloc<T>(n)`, `reset`, `free`) |
| Numbers | blanket methods on every integer type: `abs` `min` `max` `clampTo` `sign` `isEven` `isOdd` `pow`; `f32`/`f64`: `abs` `sqrt` `floor` `ceil` `round` `pow` `min` `max` `clampTo` `isNan` (+ `exp` `ln` `log2` `log10` on f64); generic `min` `max` `clamp` `abs` `sqrt` `lerp` `swap`; `PI` `TAU` `E` |
| Units | `90.deg` `1.57.rad` → `Angle`; `2.s` `16.ms` `5.us` `100.ns` `3.minutes` → `Duration`; `4.kb` `4.mb` `1.gb` → `int` |
| Angles | `Angle` with operators; `sin` `cos` `tan` take an `Angle`; `asin` `acos` `atan2` return one |
| Vectors | `vec2` `vec3` `vec4` `ivec2` `ivec3`: constructors (`vec3(1, 2, 3)`, `vec3(0)`, `vec4(v.zyx, 1.0)`), `+ - * /` with vectors and scalars, unary `-`, `dot` `cross` `length` `lengthSq` `normalized` `distance` `lerp` `abs` `min` `max`, all 2- and 3-component swizzles (`v.xz`, `v.zyx`) |
| Matrices | `mat4`: `identity` `translate` `scale` `rotateX/Y/Z` `perspective`, `m * m`, `m * vec4`, `transposed`; `quat`: `identity` `axisAngle`, `q * q`, `q * vec3`, `conjugate` |
| Concurrency | `Task<T>` (`spawn`, `await`, `done`, `cancel`), `all` `join` `race` `timeout`, `sleep(d)`, `Atomic<T>` (`load` `store` `add` `sub` `swap` `compareSwap`), `Mutex<T>` (`lock(fn(ref T))` `get` `set`), `Chan<T>` (`send` `recv` `tryRecv` `close`, `for x in ch`) |

## Modules (`import name;`)

| Module | Contents |
|---|---|
| `os` | `args()`, `env(name) : str?`, `exit(code)`, `pid()`, `hostname()`, `cpuCount()` |
| `fs` | `read(path) : List<u8> ! IoError`, `readText`, `write`, `append`, `writeBytes`, `exists`, `remove`, `makeDir`, `listDir`, `open(path, mode) : File` with `read` `readAll` `write` `close` |
| `time` | `now() : Instant` (`elapsed`, `-`), `unixMillis()`, `sleep(d)` |
| `rand` | `Rng.new(seed)` / `Rng.fromTime()` with `next` `range(lo, hi)` `float` `chance`; global `rand.range(lo, hi)`, `rand.float()`, `rand.seed(s)` |
| `net` | `listen(addr, opts) : Server`, `connect(addr, opts) : Conn` (async), `Conn.send/recv/request` (async), `Server.messages<T>()`, `receive<T>`, `broadcast`, `accept`, `port`; `ListenOptions { proto, tickRate, maxClients, timeoutMs, ... }` |
| `http` (also `net.http`) | `get(url) : Response ! HttpError` (plain HTTP/1.1) |
| `image` | `Image.new(w, h)`, `img[x, y]`, `normalAt`, `savePpm`, `Color.gray/rgbf/new` |
| `window` | `open(Options { title, width, height, resizable }) : Window ! WindowError`; `for e in w` gives `Event`s (`Close`, `Resize`, `KeyDown(Key, repeat)`, `KeyUp`, `MouseMove`, `MouseDown`/`MouseUp(MouseButton)`, `Scroll`, `Focus`); `width` `height` `setTitle` `native` `close`. X11 (xcb) on Linux, Win32, Cocoa; see [graphics.md](graphics.md) |
| `gfx` | `open(window, Options { backend, vsync }) : Device ! GfxError`; `beginPass(PassDesc { clear })` `endPass` `commit` `resize` `backend` `adapter` `close`; `rgb` `rgba`. Vulkan (Linux, Windows), Direct3D 11 (Windows), Metal (macOS), loaded at run time |
| `dl` | `open(name) : Lib?`, `c()` (the C runtime), `Lib.sym(name) : *u8`, `has`, `close`: shared libraries and their symbols at run time, for `extern c fn` pointer types |
| `objc` | the Objective-C runtime (macOS): `load` `cls` `sel` `send<T>` `sendStret<T>` `msg0` `msg1` `msgU` `msgB` `msgRetU` `msgRetF` `call` `nsString` `toStr` `subclass` `setTag` `tag` `poolPush` `poolPop` |

## Compiler intrinsics

`mem.*` (unsafe memory: `alloc` `allocZeroed` `realloc` `free` `read` `write` `take` `drop` `copy` `move` `zero` `offset` `cast` `addr` `null` `isNull` `size` `align` `needsDrop` `forget`) and `core.*` (`fmt` `hash` `encode` `decode` `typeName` `checkIndex` atomics, `static`, `fnAddr`) are what the library is built from. User code rarely needs them.

## Wire format (`core.encode` / `net`)

Packed structs are their exact bytes (with their declared byte order).
Otherwise: scalars little-endian at their natural width (`bool` 1 byte,
`char` 4), `str` as u32 length + bytes, `List<T>` as u32 count + elements,
structs/tuples/arrays field by field, enums as an i32 tag + payload, and
`T?` as one byte + value. TCP messages carry a 4-byte little-endian length
prefix; a UDP message is one datagram.
