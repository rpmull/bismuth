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
| `collections` | `Set<T>`, `Deque<T>`, `Queue<T>`, `Stack<T>`, `PriorityQueue<T>`, `LinkedList<T>`, `SortedMap<K, V>`, `SortedSet<T>`, `BitSet`, `Counter<T>`, `MultiMap<K, V>`; see [below](#collections) |
| `linq` | lazy queries: `xs.query().where(...).orderBy(...).select(...).toList()` over List, Slice, Map and every collection; see [below](#linq) |

## collections

`import collections;` then `collections.Set<int>()` (or `import
collections as c;`). The types are written in Bismuth on `mem.*`, as List
and Map are, and keep their discipline: mutating calls move elements in,
every element is dropped exactly once (when it is removed, replaced, or
the collection is dropped or cleared), copying a collection copies its
elements with their own copy glue, and reads (`get`, `front`, `first`,
iteration) return copies. Changing a collection while iterating it is not
allowed. `==` on two collections compares their storage, as it does for
List and Map; use `equals` to compare elements. They live outside the
prelude to keep programs that don't use them compiling fast. A file named
`collections.bi` beside your program shadows this module, as it would any
std module.

| Type | What | Methods |
|---|---|---|
| `Set<T>` | hash set (open addressing, `core.hash` and `==`, like Map's keys); `for x in s` in table order | `new`/`Set<T>()` `fromList` `len` `isEmpty` `add` (reports if new) `remove` (reports if present) `has` `contains` `addAll` `union` `intersect` `difference` `symmetricDifference` `isSubset` `isSuperset` `isDisjoint` `equals` `toList` `iter` `clear` `clone` |
| `Deque<T>` | ring buffer, O(1) at both ends and by index; `dq[i]`, `for i, x in dq` | `new` `withCapacity` `fromList` `len` `isEmpty` `capacity` `pushBack` `pushFront` `popFront` `popBack` `front` `back` `get` `set` `contains` `toList` `iter` `clear` `clone` |
| `Queue<T>` | FIFO on a Deque; iterates oldest first | `new` `len` `isEmpty` `push` `pop` `peek` `contains` `toList` `iter` `clear` `clone` |
| `Stack<T>` | LIFO on a List; iterates bottom first; `asSlice` gives every Slice method | `new` `len` `isEmpty` `push` `pop` `peek` `contains` `asSlice` `toList` `iter` `clear` `clone` |
| `PriorityQueue<T>` | binary heap: `new()` pops the smallest (by `<`), `maxFirst()` the largest, `withComparator((a, b) => ...)` by any "a pops first" test; iteration is heap order | `new` `maxFirst` `withComparator` `fromList` (O(n) heapify) `len` `isEmpty` `push` `pop` `peek` `contains` `toList` `toSortedList` `iter` `clear` `clone` |
| `LinkedList<T>` | doubly linked; `for x in ll`, `for x in ll.iterBack()` | `new` `fromList` `len` `isEmpty` `pushFront` `pushBack` `popFront` `popBack` `front` `back` `get` `set` `insert` `remove` `removeWhere` `contains` `indexOf` `reverse` `splice` (O(1) move of another list) `toList` `iter` `iterBack` `clear` `clone` |
| `SortedMap<K, V>` | ordered map (AVL tree; keys compare with `<` and `==`), O(log n); `for k, v in m` ascending | `new` `len` `isEmpty` `set` `get` `has` `slotOf` `remove` `first` `last` `firstKey` `lastKey` `floor` (≤) `ceiling` (≥) `lower` (<) `higher` (>) `popFirst` `popLast` `range(lo, hi)` ([lo, hi)) `rangeFrom` `rangeTo` `countRange` `iter` `iterDesc` `keys` `values` `height` `clear` `clone`; entries are `(K, V)?`, so `m.floor(k)?.0` is a key |
| `SortedSet<T>` | ordered set on a SortedMap | `new` `fromList` `len` `isEmpty` `add` `remove` `has` `contains` `first` `last` `floor` `ceiling` `lower` `higher` `popFirst` `popLast` `range` `rangeFrom` `rangeTo` `countRange` `iter` `iterDesc` `union` `intersect` `difference` `isSubset` `equals` `toList` `clear` `clone` |
| `BitSet` | set of small non-negative ints, one bit each, growing as needed; `for i in bits` ascending | `new` `withCapacity` `fromList` `capacity` `add` `remove` `toggle` `has` `contains` `count` (members) `len` `isEmpty` `first` `last` `union` `intersect` `difference` `symmetricDifference` (copies) `unionWith` `intersectWith` `differenceWith` `symmetricDifferenceWith` (in place) `isSubset` `equals` `toList` `iter` `clear` `clone`; also `popCount(u64)` `trailingZeros(u64)` |
| `Counter<T>` | counts occurrences; `for x, n in c` | `new` `fromList` `add` `addCount` (n may be negative) `get` (0 if absent) `has` `remove` `len` (distinct) `total` `isEmpty` `keys` `mostCommon(n)` (count descending, then element) `iter` `clear` `clone` |
| `MultiMap<K, V>` | key to a List of values in insertion order; `for k, vs in mm` | `new` `add` `get` (copy, empty if absent) `countOf` `has` `remove` (returns the values) `removeValue` `len` (values) `keyCount` `isEmpty` `keys` `iter` `clear` `clone` |

## linq

`import linq;` adds `query()` to `Slice`, `List`, `Map` (pairs `(K, V)`)
and every collection (`SortedMap`, `Counter` and `MultiMap` give pairs;
the iterators `range`, `iterDesc` and `iterBack` have `query()` too), and
starts queries from `linq.range(start, count)`, `linq.rangeStep(start,
end, step)`, `linq.repeat(x, n)`, `linq.empty<T>()`, `linq.from(slice)`
and `linq.fromIter<T, I>(it)` (any struct with `next(ref self) : T?`).

```bismuth
import linq;

let names = people.query()
    .where(p => p.age >= 18)
    .orderBy(p => p.city)
    .thenByDescending(p => p.age)
    .select(p => p.name)
    .toList();
for g in people.query().groupBy(p => p.city) { print("{g.key}: {g.len()}"); }
```

A `Query<I, T>` is a struct around an iterator. The lazy operators wrap it
in another struct and return at once; nothing runs until a terminal
operator or a `for x in query` loop pulls elements through, and only as
many as it needs (`first`, `take`, `any` stop early). Since every adapter
is a plain struct and std is compiled with the program, a pipeline such as
`where`/`select`/`take`/`sum` inlines into one loop, with the lambdas
inlined too and no heap allocation per element. Terminal operators push
elements through the adapters (each has a `walk(f)` beside `next()`), which
compiles to the loop one would write by hand: summing a filtered,
mapped million-element List takes the same 1.8 ms as the hand-written
`for`. A `for x in query` loop pulls with `next()` instead, which is
correct but about twice as slow on such tiny bodies; `query.each(x => ...)`
is the fast form.

Elements reach lambdas as views and are copied only where something keeps
them (`toList`, a `for` loop's variable, `distinct`'s Set); the source is
not changed, and what a query holds is dropped with it.

| Kind | Operators |
|---|---|
| Lazy, streaming | `where` `select` `indexed` (`(i, x)` pairs) `selectMany` (lambda returns a List) `flatten` (a query of Lists) `take` `skip` `takeWhile` `skipWhile` `distinct` `distinctBy` (keep a Set of what was seen) `concat` `zip` (pairs, or `zip(other, (a, b) => ...)`) `scan` `chunk(n)` |
| Lazy, buffered on the first pull | `orderBy` `orderByDescending` `thenBy` `thenByDescending` (stable merge sort; `thenBy` exists only on an ordered query) `order` `orderWith(less)` `reverse` `groupBy` (yields `Grouping { key, items }` in order of first appearance) `join(inner, outerKey, innerKey, result)` (inner equi-join; inner read into a Map) |
| Elements | `first` `last` `single` `elementAt` (panic when missing) and `firstOrNull` `lastOrNull` `singleOrNull` `elementAtOrNull`; `first`, `last`, `single` and their `OrNull` forms also take a predicate |
| Aggregates | `count` `count(pred)` `any` `any(pred)` `all` `contains` `sequenceEqual` `sum` `sum(f)` (from `T(0)`: numbers, vectors) `min` `max` `minBy` `maxBy` (`T?`, null when empty) `average` `average(f)` (`f64?`) `aggregate(seed, f)` `aggregate(f)` `joinStr(sep)` `each(f)` |
| Collecting | `toList` `toSet` `toSortedSet` `toMap(key)` `toMap(key, value)` (later keys win) `toLookup(key)` (a `MultiMap`) |

Two lifetimes matter, because neither is checked yet. Lambdas capture
local variables by reference, so a query must run while the variables its
lambdas use are alive: build and consume it in one function, or return
only queries whose lambdas capture nothing. And a query reads its source
in place, so the source must outlive it and stay unchanged while it runs.
A temporary source lives until the end of its statement, or until the
loop ends for a `for` loop's iterable, so `for w in s.split(" ").query()`
and `let n = s.split(" ").query().count();` are fine.
This is also why `selectMany` takes a lambda that returns a List rather
than a query: a query built inside that lambda would hold lambdas
capturing the lambda's own parameter.

## Compiler intrinsics

`mem.*` (unsafe memory: `alloc` `allocZeroed` `realloc` `free` `read` `write` `take` `drop` `copy` `move` `zero` `offset` `cast` `addr` `null` `isNull` `size` `align` `needsDrop` `forget`) and `core.*` (`fmt` `hash` `encode` `decode` `typeName` `checkIndex` atomics, `static`, `fnAddr`) are what the library is built from. User code rarely needs them.

## Wire format (`core.encode` / `net`)

Packed structs are their exact bytes (with their declared byte order).
Otherwise: scalars little-endian at their natural width (`bool` 1 byte,
`char` 4), `str` as u32 length + bytes, `List<T>` as u32 count + elements,
structs/tuples/arrays field by field, enums as an i32 tag + payload, and
`T?` as one byte + value. TCP messages carry a 4-byte little-endian length
prefix; a UDP message is one datagram.
