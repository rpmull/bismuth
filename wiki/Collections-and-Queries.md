# Collections and queries

Bismuth has three layers of collection support:

1. **Prelude types**, always available: `List<T>`, `Slice<T>`, `Map<K, V>`,
   with functional methods (`filter`, `map`, `sum`, `sortBy`, ...).
2. **`import std.collections;`**: eleven more data structures (sets, deques,
   priority queues, ordered maps, bit sets, counters, multimaps).
3. **`import std.linq;`**: lazy, composable queries over all of the above, which
   compile down to the loop you'd write by hand.

## List, Slice and Map

```bismuth
fn main() {
    var nums = List<int>();
    for i in 1..=10 { ref nums.push(i * i); }

    let evens = nums.filter(n => n % 2 == 0);
    print("{nums.len()} squares, evens {evens}, sum {nums.sum()}, max {nums.max()}");
    print("first > 20: {nums.find(n => n > 20) ?? -1}, all positive: {nums.all(n => n > 0)}");

    let List<str> words = ["pear", "fig", "apple"];
    print("{words.sorted()} {words.map(w => w.len).sum()} {words.join("+")}");

    var ages = Map<str, int>();
    ref ages.set("ryan", 30);
    ref ages.set("alex", 25);
    print("alex is {ages.get("alex") ?? 0}, has sam: {ages.has("sam")}");
    for name, age in ages { print("{name}: {age}"); }
}
```

```
10 squares, evens [4, 16, 36, 64, 100], sum 385, max 100
first > 20: 25, all positive: true
["apple", "fig", "pear"] 12 pear+fig+apple
alex is 25, has sam: false
ryan: 30
alex: 25
```

### `List<T>`

A growable array. Build one with `List<T>()`, `List<T>.withCapacity(n)`, or
a bracket literal where a `List` is expected (`let List<int> xs = [1, 2];`;
on its own, `[1, 2]` is a fixed array).

| Kind | Methods |
|---|---|
| Change (call with `ref`) | `push` `pop` `insert` `remove` `swapRemove` `set` `clear` `truncate` `append` `reverse` `sort` `sortByInPlace` `reserve(extra)` |
| Read | `len` `isEmpty` `capacity` `get` `first` `last` `xs[i]` (bounds-checked), `asSlice`, `clone` |
| Write the elements | `asMutSlice` (on a `var` list or a `ref` or by-value parameter) |
| Everything `Slice` has | below |

### `Slice<T>`

A read-only view of contiguous elements: a `List`, part of one
(`xs.sub(a, b)`), or memory from an `Arena` (an `ArenaSlice<T>` has them all,
checked against the arena's `reset()`/`free()` on the way in). Every `List`
has these too.

| Kind | Methods |
|---|---|
| Transform (new List) | `filter` `map` `sorted` `sortBy` `reversed` `toList` `sub` |
| Search | `find` (`T?`) `findIndex` `indexOf` `contains` `any` `all` |
| Aggregate | `count` `countWhere` `sum` `min` `max` `fold` `join` |
| Iterate | `each`, `for x in xs`, `for i, x in xs`, `for (k, v) in pairs` |

### `MutSlice<T>`

The same view with write access to the elements, from `xs.asMutSlice()`.
Only a list that may itself change gives one (a `var`, a `ref` parameter or
one taken by value), so a function taking a `view List<T>` or a `Slice<T>`
can't change the caller's elements. A `MutSlice<T>` has every `Slice`
method and passes as a `Slice<T>` wherever one is expected; `sub` gives a
`MutSlice` again.

| Kind | Methods |
|---|---|
| Write | `s[i] = v`, `s[i] += 1`, `for x in ref s` |
| In place | `reverseInPlace` `sortInPlace` |

```bismuth
fn zero(MutSlice<f32> s) { for x in ref s { x = 0.0; } }

var List<f32> samples = [0.5, -0.25, 0.75];
zero(samples.asMutSlice().sub(0, 2));
samples.asMutSlice().sortInPlace((a, b) => a < b);   // [0, 0, 0.75]
```

Before November 2026 a `Slice` could write its elements; such code now
takes a `MutSlice` (`asMutSlice()`, and `MutSlice<T>` parameters).

`sort` is an introsort and `sortBy` takes a "less than" lambda:
`players.sortBy((a, b) => a.hp < b.hp)`. Both are specialized on the lambda
you pass, which is why sorting 5M ints is 4.6× faster than C's `qsort`
([Performance](Performance.md)).

### `Map<K, V>`

A hash map with open addressing, probed eight slots at a time as Swiss
tables are (a control byte per slot holds 7 bits of the key's hash, so
most slots are ruled out without comparing keys). Keys can be any type
with `==` and a hash, which every struct, enum, string and number has
automatically.

| Methods | |
|---|---|
| `set(k, v)` (with `ref`), `get(k) : V?`, `has(k)`, `remove(k) : V?` (with `ref`), `len`, `isEmpty`, `clear`, `clone` | |
| `keys()`, `values()` (Lists), `for k, v in map` | iteration in table order |
| `slotOf(k)` | for update-in-place patterns |

For ordered keys use `collections.SortedMap`.

### Ownership rules

Collections own their elements. Adding moves a value in; reads (`get`,
`first`, iteration) return copies; every element is dropped exactly once.
Changing a collection while you iterate over it isn't allowed. `==` on a
`List` or `Map` compares elements (a `Map`'s entries in any order); on the
`collections` types it compares storage identity, so use their `equals`
to compare contents.

## The `collections` module

```bismuth
import std.collections;

struct Job { str name; int priority; }

fn main() {
    var seen = collections.Set<str>();
    for w in ["a", "b", "a", "c"] { ref seen.add(w); }
    print("set has {seen.len()} items, b? {seen.has("b")}");

    var todo = collections.PriorityQueue<Job>.withComparator((a, b) => a.priority > b.priority);
    ref todo.push(Job { name: "write docs", priority: 2 });
    ref todo.push(Job { name: "fix crash", priority: 9 });
    ref todo.push(Job { name: "refactor", priority: 5 });
    while !todo.isEmpty() {
        let j = ref todo.pop();
        print("next: {j?.name ?? "-"}");
    }

    var dq = collections.Deque<int>();
    ref dq.pushBack(1);
    ref dq.pushBack(2);
    ref dq.pushFront(0);
    print("deque {dq.toList()}, front {dq.front() ?? -1}");

    var medals = collections.SortedMap<int, str>();
    ref medals.set(50, "bronze");
    ref medals.set(80, "silver");
    ref medals.set(95, "gold");
    print("a score of 72 earns {medals.floor(72)?.1 ?? "nothing"}");

    var words = collections.Counter<str>();
    for w in "the cat and the hat and the bat".split(" ") { ref words.add(w); }
    print("most common {words.mostCommon(2)}");

    var bits = collections.BitSet();
    ref bits.add(3);
    ref bits.add(64);
    print("bits {bits.toList()}, count {bits.count()}");
}
```

```
set has 3 items, b? true
next: fix crash
next: refactor
next: write docs
deque [0, 1, 2], front 0
a score of 72 earns bronze
most common [("the", 3), ("and", 2)]
bits [3, 64], count 2
```

| Type | Use it for | Notable methods |
|---|---|---|
| `Set<T>` | membership, de-duplication | `add` (reports if new) `remove` `has` `union` `intersect` `difference` `isSubset` |
| `Deque<T>` | a ring buffer: O(1) at both ends and by index | `pushBack` `pushFront` `popFront` `popBack` `front` `back` `dq[i]` |
| `Queue<T>` | FIFO (on a Deque) | `push` `pop` `peek` |
| `Stack<T>` | LIFO (on a List) | `push` `pop` `peek` `asSlice` |
| `PriorityQueue<T>` | binary heap: schedulers, A*, event queues | `new()` (smallest first), `maxFirst()`, `withComparator((a, b) => ...)`, `fromList` (O(n)), `toSortedList` |
| `LinkedList<T>` | O(1) splicing, stable positions | `pushFront` `pushBack` `insert` `remove` `removeWhere` `splice` `iterBack` |
| `SortedMap<K, V>` | ordered keys, range queries (AVL tree, O(log n)) | `floor` (≤) `ceiling` (≥) `lower` (<) `higher` (>) `range(lo, hi)` `rangeFrom` `rangeTo` `popFirst` `iterDesc` |
| `SortedSet<T>` | ordered unique values | as `SortedMap`, plus set algebra |
| `BitSet` | sets of small non-negative ints, one bit each | `add` `toggle` `has` `count`; in-place `unionWith` and friends; `popCount(u64)` `trailingZeros(u64)` |
| `Counter<T>` | tallies | `add` `addCount(x, n)` `get` (0 if absent) `total` `mostCommon(n)` |
| `MultiMap<K, V>` | one key, many values | `add` `get` (a List) `countOf` `removeValue` `keyCount` |

`SortedMap` entries come back as `(K, V)?`, so `m.floor(k)?.0` is the key
and `?.1` the value. Every type has `len`, `isEmpty`, `iter`, `clear`,
`clone` and `contains`/`has`, and all but `SortedMap`, `Counter` and
`MultiMap` have `toList` (use `keys()` or `iter()` there). The full method lists are in
[`docs/stdlib.md`](../docs/stdlib.md#collections).

## Queries with `linq`

`import std.linq;` adds `.query()` to `List`, `Slice`, `Map` (as `(K, V)`
pairs) and every `collections` type, and lets you start queries from
`linq.range(start, count)`, `linq.rangeStep(start, end, step)`,
`linq.repeat(x, n)`, `linq.empty<T>()`, `linq.from(slice)` and
`linq.fromIter<T, I>(it)` (any struct with `next(ref self) : T?`; give
both types, as in `linq.fromIter<char, StrChars>(s.chars())`).

```bismuth
import std.linq;

struct Player { str name; str team; int score; }

fn main() {
    let List<Player> players = [
        Player { name: "ryan", team: "red", score: 42 },
        Player { name: "alex", team: "blue", score: 37 },
        Player { name: "sam", team: "red", score: 37 },
        Player { name: "kim", team: "blue", score: 55 },
        Player { name: "lee", team: "green", score: 12 },
    ];

    let top = players.query()                 // nothing runs until toList pulls
        .where(p => p.score > 20)
        .orderByDescending(p => p.score)
        .thenBy(p => p.name)
        .select(p => "{p.name} ({p.score})")
        .take(3)
        .toList();
    print("top 3: {top}");

    for g in players.query().groupBy(p => p.team) {
        print("team {g.key}: {g.items.query().sum(p => p.score)} points from {g.len()}");
    }

    let avg = players.query().average(p => p.score) ?? 0.0;
    let best = players.query().maxBy(p => p.score);
    print("average {avg:.1}, best {best?.name ?? "-"}");

    let squares = linq.range(1, 10).select(x => x * x);
    print("even squares {squares.where(x => x % 2 == 0).toList()}");
}
```

```
top 3: ["kim (55)", "ryan (42)", "alex (37)"]
team red: 79 points from 2
team blue: 92 points from 2
team green: 12 points from 1
average 36.6, best kim
even squares [4, 16, 36, 64, 100]
```

A `List` or `Slice` starts a query with `where` too, without `query()`:
`players.where(p => p.team == "red").firstOrDefault(nobody)`.
`firstOrDefault` takes the value to return when nothing matches, since
Bismuth has no `default(T)`; `firstOrNull` is the `T?` form.

[`samples/queries.bi`](../samples/queries.bi) adds `join`, `toLookup`,
`scan` and collecting into a `SortedSet`.

### Operators

| Kind | Operators |
|---|---|
| Lazy, streaming | `where` `select` `indexed` `selectMany` `flatten` `take` `skip` `takeWhile` `skipWhile` `distinct` `distinctBy` `concat` `zip` `scan` `chunk(n)` |
| Lazy, buffered on first pull | `orderBy` `orderByDescending` `thenBy` `thenByDescending` (stable) `order` `orderWith(less)` `reverse` `groupBy` `join(inner, outerKey, innerKey, result)` |
| Single elements | `first` `last` `single` `elementAt` (panic if missing), and `...OrNull` forms returning `T?`; `first`/`last`/`single` also take a predicate; `firstOrDefault(fallback)` / `firstOrDefault(pred, fallback)` return `T` |
| Aggregates | `count` `count(pred)` `any` `any(pred)` `all` `contains` `sequenceEqual` `sum` `sum(f)` `min` `max` `minBy` `maxBy` (`T?`, null when empty) `average` `average(f)` (`f64?`) `aggregate(seed, f)` `aggregate(f)` `joinStr(sep)` `each(f)` |
| Collecting | `toList` `toSet` `toSortedSet` `toMap(key)` `toMap(key, value)` `toLookup(key)` (a `MultiMap`) |

### How it's fast

A `Query` is a struct wrapping an iterator; each lazy operator wraps it in
another struct and returns immediately. Since std is compiled with your
program and lambdas are specialized into their callers, a pipeline like
`where` → `select` → `sum` **inlines into a single loop with no allocation
per element**. Summing a filtered, mapped million-element `List` takes the
same 1.8 ms as a hand-written `for` loop.

Terminal operators (`sum`, `toList`, `each`, ...) *push* elements through,
which is fastest. `for x in query` *pulls* one at a time with `next()`,
which is correct but about twice as slow on tiny loop bodies, so prefer
`query.each(x => ...)` in hot code.

### Two lifetime rules

The compiler doesn't check these yet, so keep them in mind:

1. **Lambdas capture locals by reference.** Build and consume a query in
   the same function, or only return queries whose lambdas capture nothing.
2. **A query reads its source in place.** The source must outlive the query
   and stay unchanged while it runs. Temporaries live until the end of the
   statement (or the end of the loop for a `for`), so
   `for w in s.split(" ").query() { ... }` is fine.

## Choosing a container

| You need | Use |
|---|---|
| a sequence you append to and index | `List<T>` |
| a key → value lookup | `Map<K, V>` |
| keys in order, nearest-key or range lookups | `collections.SortedMap<K, V>` |
| uniqueness | `collections.Set<T>` (or `SortedSet<T>` for order) |
| a FIFO work queue / sliding window | `collections.Queue<T>` / `Deque<T>` |
| always take the most urgent item | `collections.PriorityQueue<T>` |
| flags for entity ids, tiles, visited nodes | `collections.BitSet` |
| counting things | `collections.Counter<T>` |
| many objects freed together (per frame, per level) | `Arena` + `arena.alloc<T>(n)` |
| shared, mutable graph nodes | `Shared<T>` via `new T { }`, with `Weak<T>` back-pointers |
