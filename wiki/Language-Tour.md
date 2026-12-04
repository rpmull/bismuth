# Language tour

A walk through the whole language, in the order you'll need it. Every
complete program on this page runs with `bic run`. The formal definition is
the [language spec](../docs/spec.md).

- [Syntax basics](#syntax-basics)
- [Variables and types](#variables-and-types)
- [Functions](#functions)
- [Copy, `ref` and `view`](#copy-ref-and-view)
- [Structs and methods](#structs-and-methods)
- [Inheritance and virtual methods](#inheritance-and-virtual-methods)
- [Enums and `match`](#enums-and-match)
- [Control flow](#control-flow)
- [Errors and nulls](#errors-and-nulls)
- [Generics](#generics)
- [Lambdas](#lambdas)
- [Memory](#memory)
- [Layout control](#layout-control)
- [Vectors, matrices and units](#vectors-matrices-and-units)
- [Printing and formatting](#printing-and-formatting)
- [Operators and protocols](#operators-and-protocols)
- [Modules](#modules)
- [Calling C](#calling-c)
- [Shader stages](#shader-stages)
- [`unsafe`](#unsafe)
- [Naming conventions](#naming-conventions)

## Syntax basics

Bismuth is brace-delimited and every statement ends in `;`. Whitespace never
changes meaning, so a long chain can be split however you like:

```bismuth
let total = items.filter(x => x.active).map(x => x.cost).sum();

let total = items
    .filter(x => x.active)
    .map(x => x.cost)
    .sum();
```

Semicolon rules, in full:

- Statements, declarations, struct fields and constants end in `;`.
- A brace-bodied construct needs no `;` after its `}`: `fn`, `struct`,
  `impl`, `if`, `for`, `while`, and `match` used as a statement.
- A block's **value** is its last expression written *without* `;`. A block
  whose last line ends in `;` has type `void`.
- Match arms and enum variants are separated by `,`.

Comments are `// line` and `/* block */`; block comments nest.

### Literals

| Literal | Examples |
|---|---|
| Integers | `42`, `0xFF`, `0b1010`, `1_000_000` |
| Floats | `3.14`, `1e-6`, `2.0f32` |
| Characters | `'x'` |
| Strings | `"hp {player.hp}"` (interpolated) |
| Raw strings | `r"C:\temp\{not interpolated}"` |
| Ranges | `0..10` (exclusive), `0..=10` (inclusive) |
| Arrays and lists | `[1, 2, 3]` is a fixed array (`[3]int`); `let List<int> xs = [1, 2, 3];` builds a `List` |
| Tuples | `(1, "one")`, fields `.0`, `.1` |
| Vectors | `vec3(1, 2, 3)`, `vec3(0)` |
| Struct literals | `Player { name: "ryan" }`, or `{ proto: .udp, tickRate: 60 }` where the type is known |

Untyped integer literals are `int` (`i64`) and untyped float literals are
`float` (`f32`) unless the context asks for something else.

A bracketed literal on its own is a **fixed array**, `[N]T`, with a `.len`
and indexing but none of the list methods. When the context wants a
`List<T>` (an annotated `let`, a parameter, a field) the same literal builds
a growable `List`, which has the full set of methods (`filter`, `map`,
`sum`, `sortBy`, ...):

`[value; count]` repeats one value: `[0; 256]` is a `[256]int` of zeros,
with `count` a constant and `value` evaluated once. It always makes a fixed
array, and works as a field default (`[256]u8 mem = [0; 256];`).

```bismuth
let a = [1, 2, 3];                       // [3]int
let List<str> words = ["pear", "fig"];   // List<str>
let [8]u8 buf = [0; 8];                  // eight zero bytes
print("{a.len} {words.sorted()} {buf}");
```

## Variables and types

```bismuth
let name = "ryan";       // inferred str; can't be reassigned
var f32 speed = 3.0;     // explicit type, reassignable
speed += 0.5;
const MAX_PARTICLES = 4096;
```

Types come **before** names, everywhere: in `let`/`var`, parameters and
struct fields. They are optional on `let`/`var` because local inference
fills them in.

### Primitive types

| Category | Types |
|---|---|
| Integers | `i8 i16 i32 i64 u8 u16 u32 u64`; `int` = `i64`, `byte` = `u8` |
| Floats | `f32 f64`; `float` = `f32` |
| Other | `bool`, `char`, `str`, `void` |
| Math (library types) | `vec2 vec3 vec4`, `ivec2 ivec3`, `mat3 mat4`, `quat`, `Angle`, `Duration` |

### No implicit conversions

Every conversion is written out. The compiler tells you what to write:

```bismuth
let i32 a = 10;
let f32 b = a;          // error: type mismatch: expected f32, got i32 (convert explicitly: f32(x))
let c = f32(a);         // ok
let d = u8(300);        // error: 300 does not fit in u8; use u8.wrap(x) for wrapping or u8.clamp(x)
let e = u8.wrap(300);   // 44
```

Integer arithmetic wraps. Conversions like `u8(x)` are checked at run time
(and at compile time when `x` is a constant). `T.wrap(x)`, `T.clamp(x)` and
`T.check(x)` are the explicit alternatives. Strings are not joined with `+`;
use interpolation: `"{a}{b}"`.

### Ranged and distinct types

A **ranged type** carries an invariant that is checked wherever a value
enters it. A **distinct type** has its base type's layout but can't be mixed
with it, so you can't pass an `EntityId` where a `u16` count is expected.

```bismuth
type Hp = int in 0..=100;
distinct type EntityId = u16;

fn main() {
    let Hp full = 100;              // a literal is checked at compile time: 120 would be an error
    let raw = 250;
    let hp = Hp.clamp(raw);         // 100: clamps into range
    match Hp.check(raw) {           // a Result: Err(RangeError) when out of range
        Ok(v) => print("fits: {v}"),
        Err(e) => print("{raw} doesn't fit: {e}"),
    }
    let EntityId id = 7;            // literals are fine
    let n = u16(id);                // leaving the distinct type is explicit
    print("{full} {hp} {id} {n}");
}
```

```
250 doesn't fit: OutOfRange
100 100 7 7
```

### Nullable types

A plain `T` is never null. `T?` is a `T` or `null`, and must be checked
before use. See [Errors and nulls](#errors-and-nulls).

## Functions

```bismuth
fn getValue(float f) : float {
    return f * 2.0;
}

fn lerp(f32 a, f32 b, f32 t) : f32 { a + (b - a) * t }   // the last expression is the value

fn reset(ref Player p) { p.hp = 100; }                   // no return type: void
```

Parameters are `Type name`, `:` introduces the return type, and the body is
always a block. A one-line body needs no `return`: its last expression,
without `;`, is the result.

### Default and named arguments

```bismuth
fn spawnAt(vec3 at, int count = 1, f32 spread = 0.0) {
    print("spawn {count} at {at}, spread {spread}");
}

fn main() {
    spawnAt(vec3(1, 2, 3));
    spawnAt(vec3(0), count: 40, spread: 30.0);
}
```

```
spawn 1 at (1.0, 2.0, 3.0), spread 0.0
spawn 40 at (0.0, 0.0, 0.0), spread 30.0
```

### Tuples

Functions can return tuples, and `let (a, b) = ...` unpacks them:

```bismuth
fn divmod(int a, int b) : (int, int) { (a / b, a % b) }

fn main() {
    let (q, r) = divmod(17, 5);
    let pair = divmod(9, 4);
    print("{q} r {r}, {pair.0} r {pair.1}");
}
```

## Copy, `ref` and `view`

This is the rule that most shapes Bismuth code: **every argument is a copy
unless you say otherwise, and a mutating call says so at the call site.**

| Parameter | Meaning | Call site |
|---|---|---|
| `T x` | a copy the function owns and may change freely | `f(x)` |
| `ref T x` | a mutable reference to the caller's value | `f(ref x)` |
| `view T x` | a read-only reference, no copy (for big structs) | `f(x)` |

```bismuth
type Hp = int in 0..=100;
struct Player { str name; Hp hp = 50; }

fn heal(ref Player p, int amount) { p.hp = Hp.clamp(p.hp + amount); }

fn healed(Player p, int amount) : Player {
    p.hp = Hp.clamp(p.hp + amount);   // changes the copy only
    p
}

fn describe(view Player p) : str { "{p.name} ({p.hp} hp)" }

fn main() {
    var player = Player { name: "ryan" };
    let preview = healed(player, 10);
    print("preview {describe(preview)}, still {describe(player)}");
    heal(ref player, 10);
    print("after heal {describe(player)}");
}
```

```
preview ryan (60 hp), still ryan (50 hp)
after heal ryan (60 hp)
```

Forgetting the `ref` is a compile error (`heal(player, 10)` gives
`parameter p takes a reference: pass `ref player``), so you can always see from the calling line which of your
variables might change. The compiler also warns when a copy parameter is
larger than 64 bytes and suggests `view`.

## Structs and methods

```bismuth
distinct type EntityId = u16;
type Hp = int in 0..=100;
enum Team { Red, Blue, Spectator }

struct Player {
    EntityId  id;
    str       name;
    Team      team;
    Hp        hp     = 100;     // fields can have defaults
    EntityId? target = null;

    fn isAlive(view self) : bool { self.hp > 0 }

    fn takeHit(ref self, int dmg) { self.hp = Hp.clamp(self.hp - dmg); }
}

impl Player {                   // methods can also be added from outside
    fn new(EntityId id, str name) : Player { Player { id: id, name: name, team: Team.Spectator } }
}

fn main() {
    var p = Player.new(7, "ryan");
    ref p.takeHit(30);          // `ref` marks a mutating method call
    print("{p}");
    print("alive: {p.isAlive()}");
    let q = p;                  // structs copy
    print("equal: {q == p}");
}
```

```
Player { id: 7, name: "ryan", team: Spectator, hp: 70, target: null }
alive: true
equal: true
```

- The receiver is explicit: `self` (a copy), `ref self` or `view self`, with
  the same rules as any parameter. Calling a `ref self` method is written
  `ref p.takeHit(30);`.
- A method without `self` is a static function: `Player.new(...)`.
- Equality, hashing, printing (`{p}`) and copying are generated for every
  struct. There are no getters or setters; fields are accessed directly.
- Methods go in the struct's body or in `impl` blocks, which also add
  methods to enums, to other modules' types and to every instance of a
  generic type.
- `priv` before a field or a method (`priv fn audit(view self)`) hides it
  outside the module that declares it; any impl block in that module can
  still use it.

## Inheritance and virtual methods

A struct can extend one other struct: it gets the base's fields (first, at
the same offsets) and methods. Methods marked `virtual fn` can be replaced
by the structs that extend it; one written with `;` instead of a body must
be. This is the shape of a game engine's script components:

```bismuth
struct Component {
    int entity;
    virtual fn update(ref self, f32 dt) { }      // a hook with a default
    virtual fn name(view self) : str;            // required
    fn describe(view self) : str { "{self.name()}#{self.entity}" }
}

struct Spinner : Component {
    f32 angle = 0.0;
    fn update(ref self, f32 dt) { self.angle += 90.0 * dt; }
    fn name(view self) : str { "spinner" }
}

struct Timer : Component {
    f32 left;
    fn update(ref self, f32 dt) {
        self.left -= dt;
        if self.left <= 0.0 {
            print("timer {self.entity} rings");
            self.left = 1.0;
        }
    }
    fn name(view self) : str { "timer" }
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Spinner { entity: 1 });
    ref scene.push(new Timer { entity: 2, left: 0.6 });
    for frame in 0..4 {
        for c in scene { ref c.update(0.25); }
    }
    for c in scene { print(c.describe()); }
    let s = scene[0] as Spinner;
    if s != null { print("angle {s.angle:.1}"); }
}
```

```
timer 2 rings
spinner#1
timer#2
angle 90.0
```

- A replacement takes and returns exactly what the virtual method does;
  anything else, or a method named like a base's *non*-virtual one, is an
  error. `super.update(dt)` calls the base's version.
- A struct still missing a required method can't be built.
- A `Spinner` is passed wherever a `Component` is expected by `view` or
  `ref`, and a `Shared<Spinner>` converts to a `Shared<Component>`. A
  struct never turns into its base by value (`let Component c = spinner;`
  is an error).
- `x is Spinner` tests what an object is; `x as Spinner` gives a
  `Shared<Spinner>?`, null when it is something else.
- Dropping the last handle drops the whole object, each level's `drop`
  first-derived-first.
- [Inheritance and components](Inheritance-and-Components.md) builds a
  scene of components step by step, with `GetComponent`-style lookups,
  error messages and a C#/Unity mapping.
- A struct with virtual methods carries a vtable pointer (8 bytes); one
  without has none. Calls are direct whenever no struct that could be
  behind the receiver replaces the method, which the compiler sees because
  it compiles the whole program.

## Enums and `match`

Enums can be plain, or carry data per variant:

```bismuth
enum Shape {
    Circle(f32 r),
    Rect(f32 w, f32 h),
    Triangle(f32 base, f32 height),
}

fn area(Shape s) : f32 {
    match s {
        Circle(r) => PI * r * r,
        Rect(w, h) => w * h,
        Triangle(b, h) => 0.5 * b * h,
    }
}

fn main() {
    let List<Shape> shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0), Shape.Triangle(6.0, 2.0)];
    for s in shapes {
        print("{s}: {area(s):.2}");
    }
    let hp = 20;
    let label = match hp {
        0 => "dead",
        1..=25 => "critical",
        _ => "ok",
    };
    print(label);
}
```

```
Shape.Circle(1.0): 3.14
Shape.Rect(2.0, 3.0): 6.00
Shape.Triangle(6.0, 2.0): 6.00
critical
```

`match` is an expression. Matching on an enum must cover every variant or
use `_`; leaving one out is an error that names it (`match on Team is not
exhaustive: missing [Spectator]`). Arms can match literals, ranges
(`1..=25`), strings, and variants with their fields bound to names. An arm's
body can be a block: `Err(e) => { log(e); 0 },`.

Pattern matching stays deliberately small: patterns appear in `match`, and
`let (a, b) = pair;` unpacks tuples, and `for (k, v) in pairs` unpacks each element. There's no nested destructuring in
parameters.

## Control flow

```bismuth
fn main() {
    for i in 0..3 { print("i = {i}"); }              // ranges: 0..n, 0..=n
    for i, name in ["ann", "bob"] { print("{i}: {name}"); }   // index and element

    var n = 0;
    while n < 10 {
        n += 3;
        if n == 6 { continue; }
        if n > 7 { break; }
        print("n = {n}");
    }

    let kind = n % 2 == 0 ? "even" : "odd";          // the ternary
    if n > 100 {
        print("huge");
    } else if n > 5 {
        print("{n} is {kind}");
    } else {
        print("small");
    }
}
```

`for x in ref list { ... }` iterates by reference so the body can change
each element; `for k, v in map` walks a `Map`. `for await msg in stream`
consumes an async stream ([Concurrency](Concurrency.md)). `if` is also an
expression when both branches have a value.

## Errors and nulls

Bismuth has no exceptions. A function that can fail returns **`T ! E`**
(short for `Result<T, E>`), and a value that may be missing is **`T?`**.
The compiler rejects a result you ignore (`unhandled result of type i64 ! E:
use ?, .or(...), .expect(...) or match`) and a nullable you use without
checking (`me may be null: use ?.name or check it against null first`).

### Results

```bismuth
enum ParseErr { Empty, NotANumber(str text), Negative(int value) }
enum AppError { from ParseErr, TooBig }     // `from` lets ? convert ParseErr into AppError

fn parseCount(str text) : int ! ParseErr {
    let t = text.trim();
    if t == "" { return ParseErr.Empty; }   // returning an error value is enough
    let n = t.parseInt().or(-1);
    if n == -1 && t != "-1" { return ParseErr.NotANumber(t); }
    if n < 0 { return ParseErr.Negative(n); }
    n                                       // and so is returning a plain value
}

fn total(str a, str b) : int ! AppError {
    let x = parseCount(a)?;                 // ? passes the error up to our caller
    let y = parseCount(b)?;
    if x + y > 1000 { return AppError.TooBig; }
    x + y
}

fn main() {
    match total("40", "2") {
        Ok(n) => print("total {n}"),
        Err(e) => print("error {e}"),
    }
    print("with a fallback: {total("", "1").or(0)}");
    let n = parseCount(" 7 ").expect("a literal that parses");
    print("n = {n}");
    match total("40", "x") {
        Ok(n) => print("total {n}"),
        Err(e) => print("error {e}"),
    }
}
```

```
total 42
with a fallback: 0
n = 7
error ParseErr.NotANumber("x")
```

| Form | Effect |
|---|---|
| `f()?` | return the error from the current function |
| `f().or(fallback)` | use a fallback value on error |
| `f().orElse(e => ...)` | compute a fallback from the error |
| `f().expect("msg")` | crash with `msg` on error: for bugs that should never happen |
| `match f() { Ok(v) => ..., Err(e) => ... }` | handle both cases |
| `f().isOk()`, `.isErr()`, `.ok()`, `.err()` | inspect without unwrapping |

Errors only convert automatically when the caller's error type says so with
`from`, so error flow is always visible in the types. `main` may itself
return a result (`fn main() : void ! AppError`); an error that reaches the
top is printed and the program exits with a failure status.

### Nullables

```bismuth
struct User { str name; str? nickname = null; }

fn main() {
    let List<User> users = [User { name: "ryan", nickname: "rp" }, User { name: "alex" }];

    let me = users.find(u => u.name == "alex");     // User?
    print(me?.name ?? "nobody");                    // ?. short-circuits, ?? supplies a default
    print(me?.nickname ?? "no nickname");

    if me != null {
        print("found {me.name}");                   // inside the check, me is a plain User
    }
    let first = users.find(u => u.name == "ryan")!; // crash if null; flagged by the linter
    print(first.nickname ?? "-");
}
```

```
alex
no nickname
found alex
rp
```

## Generics

Generic functions and types use angle brackets; constraints follow `:`.

```bismuth
fn largest<T: Ord>(T a, T b) : T { a > b ? a : b }

struct Stack<T> {
    List<T> items;
}

impl<T> Stack<T> {
    fn new() : Stack<T> { Stack<T> { items: List<T>() } }
    fn push(ref self, T item) { ref self.items.push(item); }
    fn pop(ref self) : T? { ref self.items.pop() }
    fn size(view self) : int { self.items.len }
}

fn main() {
    print("{largest(3, 9)} {largest(2.5, 1.5)} {largest("apple", "pear")}");
    var s = Stack<str>.new();
    ref s.push("first");
    ref s.push("second");
    let top = ref s.pop();
    print("popped {top ?? "nothing"}, {s.size()} left");
}
```

```
9 2.5 pear
popped second, 1 left
```

Each instantiation is compiled separately (monomorphized), so generic code
is as fast as hand-written code for each type.

## Lambdas

Lambdas use `=>`. A single-expression lambda needs no braces; parameter types
are inferred from where the lambda is passed.

```bismuth
let alive = particles.filter(p => p.life > 0).count();
let byHp  = players.sortBy((a, b) => a.hp < b.hp);
let log   = (str msg) => { print("[game] {msg}"); };
log("started");
```

Lambdas capture local variables by reference. When a lambda is passed to
library code (`filter`, `map`, `sortBy`, linq operators), the compiler
specializes the callee for that lambda and inlines it, so a chain compiles
to the loop you would have written by hand.

## Memory

There's no tracing garbage collector and so no collection pauses. Values
live on the stack or inline in their containers by default; you choose
something else explicitly. This section is a summary; the
[Memory management](Memory-Management.md) tutorial explains it all from
scratch, with no prior knowledge assumed.

| Kind | Where it lives | Freed when |
|---|---|---|
| Primitives, vectors, structs | stack, or inline in their container | the owning scope ends |
| `List`, `Map`, `str`, `StrBuf` contents | a heap buffer owned by the value | the owner is dropped |
| `new T { ... }` | heap, reference-counted (`Shared<T>`) | the last reference drops |
| `arena.alloc<T>(n)` | an arena you own | `arena.free()` or `arena.reset()` |
| `mem.alloc<T>(n)` | raw heap | `mem.free(p)`, inside `unsafe` |

```bismuth
struct Node {
    str name;
    List<Shared<Node>> children;
    Weak<Node>? parent = null;          // a weak reference breaks the cycle
}

struct Particle { vec3 pos; f32 life; }

fn main() {
    let root = new Node { name: "root", children: List<Shared<Node>>() };   // Shared<Node>
    let child = new Node { name: "leaf", children: List<Shared<Node>>(), parent: root.weak() };
    print("{child.name}'s parent: {child.parent?.get()?.name ?? "none"}");

    let frame = Arena(1.mb);            // per-frame or per-level memory
    defer frame.free();                 // runs when main exits, on every path
    var ps = frame.alloc<Particle>(256);  // an ArenaSlice<Particle>
    for p in ref ps { p.life = 1.0; }
    print("{ps.len()} particles");
    frame.reset();                      // O(1): reuse the memory next frame
}
```

```
leaf's parent: root
256 particles
```

An arena holds plain data only: a type that needs drop glue (one with a
`str`, `List` or `Shared` field, say) can't live in an arena, and `alloc` panics
with a message naming it. An `ArenaSlice` used after `reset()` or `free()`
panics too (`arena slice used after reset/free`), rather than reading memory
handed out again.

Reference counts are plain (non-atomic) increments until the program starts
its second thread, and `Shared<T>?`/`Weak<T>?` are one machine word with null as
the zero pointer, so a `Shared` handle tree costs what C pointers would.

### `defer`

`defer stmt;` runs `stmt` when the current scope exits, on **every** path:
normal exit, early `return`, `break`, and `?`.

```bismuth
var file = fs.open(path)?;
defer ref file.close();
```

## Layout control

Plain structs use natural alignment, with a deterministic documented layout.
`packed` removes all padding, and `packed(be)` / `packed(le)` also fix the
byte order, which is what wire and file formats need.

```bismuth
struct Pixel packed { u8 r; u8 g; u8 b; u8 a; }

struct PlayerState packed(be) {
    u16  id;      // 2 bytes
    vec3 pos;     // 12 bytes
}
comptime assert sizeof(PlayerState) == 14;
comptime assert offsetof(PlayerState, pos) == 2;

struct GpuLight {
    vec3 pos;
    @align(16) vec4 color;
    @pad(4);
}

fn main() {
    let s = PlayerState { id: 258, pos: vec3(1, 2, 3) };
    print("{s.bytes():hex}");                                  // no allocation, no serializer
    let back = PlayerState.fromBytes(s.bytes()).expect("14 bytes");
    print("{back.id} {back.pos}");
    print("pixel is {sizeof(Pixel)} bytes");
}
```

`comptime assert` fails the build, not the run, when a layout drifts.
Packed structs are sent over `net` as exactly these bytes; see
[Networking](Networking.md).

## Vectors, matrices and units

Vector and matrix types have operators, swizzles and SIMD-friendly storage:

```bismuth
fn main() {
    let v = vec3(1, 2, 3);
    let w = v * 2.0 + vec3(0, 1, 0);
    let flat = v.xz;                    // vec2(1, 3)
    let rgba = vec4(v.zyx, 1.0);        // swizzles in constructors
    print("{w} {flat} {rgba} dot {dot(v, w)} len {v.length:.3}");

    let m = mat4.translate(v) * mat4.rotateY(90.deg);
    let p = m * vec4(w, 1);
    print("{p:.2}");

    let a = 90.deg;                     // an Angle; 1.57.rad is one too
    print("sin {sin(a):.3}");           // trig takes an Angle, so degrees and radians can't mix
    print("{16.ms} {2.s} {4.kb} bytes");   // Durations and byte sizes
}
```

`90.deg` and `1.57.rad` make an `Angle`; `sin`, `cos` and `tan` only accept
`Angle`s. `2.s`, `16.ms`, `5.us`, `100.ns` and `3.minutes` are `Duration`s;
`4.kb`, `4.mb` and `1.gb` are byte counts (`int`).

## Printing and formatting

`print` takes one interpolated string; `eprint` writes to stderr. Any value
can be interpolated, and a format spec follows `:`.

```bismuth
fn main() {
    let hp = 70;
    let pos = vec3(1, 2, 3);
    print("hp {hp}/{100} at {pos:.2}");
    print("{255:hex} {5:b} {3.14159:.3}");
    print("{[1, 2, 3]} {(1, "one")}");
    eprint("warning: low hp");
}
```

```
hp 70/100 at (1.00, 2.00, 3.00)
ff 101 3.142
[1, 2, 3] (1, "one")
```

A spec is `[[fill]align][+][#][0][width][.precision][kind]`, as in Python
and Rust:

| Spec | Example | Output |
|---|---|---|
| `.N` precision (also per vector component) | `{3.14159:.2}`, `{pos:.1}` | `3.14`, `(1.0, 2.0, 3.0)` |
| width, zero padding | `{7:3}`, `{5:02}` | `  7`, `05` |
| alignment and fill (any character) | `{name:<10}`, `{name:>10}`, `{name:*^9}` | `ryan      `, `      ryan`, `**ryan***` |
| `+` sign | `{5:+}` | `+5` |
| kinds | `x` `X` hex, `b` binary, `o` octal, `e` exponent, `f` fixed, `g` general, `%` percent | `{42:x}` → `2a`, `{0.256:.1%}` → `25.6%` |
| `hex` | byte lists and packed bytes as hex | `{s.bytes():hex}` |
| `?` | debug form, strings quoted | `{name:?}` → `"ryan"` |

Structs, enums, lists, maps, tuples and nullables all print with generated
formatting, and a type can define its own (see
[Operators and protocols](#operators-and-protocols)). stdout is buffered and
flushed per line on a terminal. For text you build up, `StrBuf` has `write`,
`writeChar`, `writeByte` and `take`.

## Operators and protocols

Operators and a few language features are ordinary methods with known
names, which is how the library's own `vec3`, `Angle`, `Duration` and
collections work. Your types can implement them too:

| Method | Enables |
|---|---|
| `opAdd` `opSub` `opMul` `opDiv` `opMod`, `opNeg` | `+ - * / %`, unary `-` |
| `opRAdd` `opRSub` `opRMul` `opRDiv` | the operator with your type on the right (`2.0 * v`) |
| `opCmp(self, T o) : int` | `< <= > >=` (return negative, zero or positive) |
| `format(view self, ref StrBuf b, str spec)` | `"{x}"` and `"{x:spec}"` |
| `next(ref self) : T?` | `for x in value` (return `null` to stop) |
| `drop(ref self)` | runs when the value goes out of scope |

```bismuth
struct Money { int cents; }

impl Money {
    fn opAdd(self, Money o) : Money { Money { cents: self.cents + o.cents } }
    fn opMul(self, int k) : Money { Money { cents: self.cents * k } }
    fn opCmp(self, Money o) : int { self.cents < o.cents ? -1 : (self.cents > o.cents ? 1 : 0) }
    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("${self.cents / 100}.{self.cents % 100:02}");
    }
}

struct Countdown { int n; }

impl Countdown {
    fn next(ref self) : int? {
        if self.n == 0 { return null; }
        self.n -= 1;
        self.n + 1
    }
}

struct Handle { str name; }

impl Handle {
    fn drop(ref self) { print("closing {self.name}"); }
}

fn main() {
    let price = Money { cents: 1250 };
    let total = price * 3 + Money { cents: 99 };
    print("total {total}, more than price: {total > price}");

    let launch = Countdown { n: 3 };
    for i in launch { print("{i}..."); }

    {
        let h = Handle { name: "save.dat" };
        print("using {h.name}");
    }                                   // h is dropped here
    print("done");
}
```

```
total $38.49, more than price: true
3...
2...
1...
using save.dat
closing save.dat
done
```

`==` and hashing are generated for every struct, so a struct can be a `Map`
key or `Set` element without any methods.

## Modules

Each `.bi` file is a module. Top-level declarations are visible to
importers unless they're `priv`.

```bismuth
// geom.bi
struct Rect { f32 w; f32 h; }
fn area(Rect r) : f32 { r.w * r.h }
const UNIT = Rect { w: 1.0, h: 1.0 };
```

```bismuth
// main.bi
import geom;
import geom as g;           // an alias

fn main() {
    let r = geom.Rect { w: 2.0, h: 3.0 };
    print("{geom.area(r)} {g.area(g.UNIT)}");
}
```

Module names are **dotted namespaces, as in C#**. The last part is the name
you use in code, and `as` gives another:

```bismuth
import game.physics;         // game/physics.bi, used as physics.step(...)
import std.net.http;         // the standard library, used as http.get(...)
import std.collections as c; // c.Set<int>()
```

Names starting with `std.` are the standard library (`std.net`,
`std.net.http`, `std.io.fs`, `std.collections`, ...); every other name is
one of your files, with dots as folders. The prelude (`List`, `Map`,
`print`, vectors, `Shared`, tasks...) is `std.core` and always visible without
an import. See the
[Standard library overview](Standard-Library.md#how-imports-work).

## Calling C

C functions are declared with `extern c fn` and called like any other.
`bic bindgen` writes those declarations from a header, and you check the
result in and import it like a module, so building needs no C compiler:

```bismuth
// gfx.bi, from `bic bindgen gfx.h -o gfx.bi`
struct Color { u8 r; u8 g; u8 b; u8 a; }
const RED = Color { r: 230, g: 41, b: 55, a: 255 };
@link("gfx") extern c fn InitWindow(i32 width, i32 height, str title);
```

```bismuth
import gfx as rl;

rl.InitWindow(1280, 720, "bismuth");

export c fn bismuth_tick(f32 dt) { /* callable from C */ }
```

`@link("gfx")` links `libgfx.so`, `gfx.dll` or `libgfx.dylib` for the
target. A `str` argument goes to C as a `const char*`, structs pass by
value with the target's C convention, and functions that take or return
raw pointers are `unsafe extern c fn`, called inside `unsafe`. See
[C interop](C-Interop.md).

## Shader stages

A function marked `@vertex`, `@fragment` or `@compute(x, y, z)` is a GPU
shader stage. It is written in a subset of the language (no strings, heap,
closures, nullables, results, pointers, `f64`, recursion or `match` yet),
and bic compiles it to SPIR-V, MSL and HLSL. Its parameter and result
types are its interface, so vertex layouts and bindings come from ordinary
structs, and it stays an ordinary function CPU code can call:

```bismuth
struct Vertex { vec2 pos; vec4 color; }                 // a vertex buffer: one attribute per field
struct Varyings { @position vec4 pos; vec4 color; }     // the vertex stage's result
struct Transform { mat4 mvp; }

@vertex
fn colorVs(Vertex v, @uniform Transform t) : Varyings {
    Varyings { pos: t.mvp * vec4(v.pos, 0.0, 1.0), color: v.color }
}

@fragment
fn colorFs(Varyings i) : vec4 { i.color }

let vs = core.shader(colorVs);   // a ShaderCode, built at compile time
```

`std.gfx` builds pipelines from these `ShaderCode`s; see
[Windows and graphics](Graphics-and-Windows.md#shaders) and
[`docs/shaders.md`](../docs/shaders.md).

## `unsafe`

Raw pointers (`*T`), pointer arithmetic, `mem.alloc` and C functions that
take raw pointers are allowed only inside `unsafe`. The boundary is always
visible in the source:

```bismuth
fn sumSquares(int n) : int {
    var total = 0;
    unsafe {
        let p = mem.alloc<int>(n);
        defer mem.free(p);
        for i in 0..n { p[i] = i * i; }
        for i in 0..n { total += p[i]; }
    }
    total
}

fn firstByte(*u8 p) : u8 unsafe { p[0] }     // an unsafe body; still safe to call
```

`fn f() unsafe { ... }` makes the *body* an unsafe block; the function is
safe to call. `unsafe fn f()` is the opposite: its *callers* need `unsafe`.
Most programs never write `unsafe` at all; the standard library uses it to
implement collections and system calls.

## Naming conventions

The compiler warns (it doesn't fail) when a name breaks the convention for
its kind. `--no-lint` silences the warnings, and generated binding files are
exempt.

| Kind | Convention | Example |
|---|---|---|
| Types, enums, variants | PascalCase | `PlayerState`, `Team.Red` |
| Functions, methods, variables, fields | camelCase | `getValue`, `playerSpeed` |
| Constants | SCREAMING_CASE | `MAX_PARTICLES` |
| Modules | lowercase | `net`, `fs` |

## Next

- [Inheritance and components](Inheritance-and-Components.md): base structs, hooks and scenes
- [Concurrency](Concurrency.md): `async`, `spawn`, `parallel for`
- [Collections and queries](Collections-and-Queries.md): the data structures you'll use daily
- [Best features](Best-Features.md): the reasoning behind the design
