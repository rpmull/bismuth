# Best features

What makes Bismuth worth using, and the reasoning behind each choice. Each
section links to where the feature is covered in depth.

## 1. Mutation you can see

Every argument is a copy unless the function says `ref`, and then the
**caller** must write `ref` too:

```bismuth
heal(ref player, 10);          // player may change
let preview = healed(player, 10);   // player can't change
ref player.takeHit(25);        // a mutating method call
```

Reading any line of Bismuth tells you which of your variables it can
change, with no need to look up the signature. Large read-only arguments use
`view`, which avoids the copy without allowing writes, and the compiler
warns when a copied parameter is over 64 bytes. C++ hides this behind `&`
in a declaration, and Rust gets close with `&mut` at call sites but only
for references. In Bismuth it covers methods too.
[More in the tour](Language-Tour.md#copy-ref-and-view).

## 2. Types that carry invariants

```bismuth
type Hp = int in 0..=100;          // checked wherever a value enters it
distinct type EntityId = u16;      // same layout as u16, but not interchangeable

let Hp hp = 120;                   // compile error: 120 does not fit in Hp (0..=100)
let hp2 = Hp.clamp(raw);           // explicit: clamp
let hp3 = Hp.check(raw)?;          // explicit: fail with a RangeError
```

Ranged types replace a whole class of `assert(hp >= 0 && hp <= 100)`
checks, and distinct types stop you passing an entity id where a count was
expected. Together with **no implicit conversions** (`f32(a)`, never a
silent `int` → `float`) and helpful errors (`300 does not fit in u8; use
u8.wrap(x) for wrapping or u8.clamp(x)`), many bugs become type errors.
[More](Language-Tour.md#ranged-and-distinct-types).

## 3. Errors and nulls the compiler won't let you forget

```bismuth
fn loadSprite(str path) : Texture ! LoadError {
    let bytes = fs.read(path)?;
    if bytes.len == 0 { return LoadError.Empty; }
    Texture.from(png.decode(bytes)?)
}

let name = players.find(p => p.id == id)?.name ?? "nobody";
```

`T ! E` results, `?` propagation, `T?` nullables, `?.` and `??`, with no
exceptions and no null pointers in safe code. Ignoring a result or
dereferencing a nullable without a check is a compile error. Errors convert
only where the receiving type declares `from`, so error flow stays explicit.
[More](Language-Tour.md#errors-and-nulls).

## 4. Memory layout you control, and a wire format for free

```bismuth
struct PlayerState packed(be) {
    EntityId id;     // 2 bytes
    vec3     pos;    // 12 bytes
}
comptime assert sizeof(PlayerState) == 14;

await conn.send(state)?;                     // these 14 bytes go on the wire
let s = PlayerState.fromBytes(buf)?;         // and come back, with no parser
```

`packed`, `packed(be)`/`packed(le)`, `@align`, `@pad`, and
`comptime assert` on `sizeof`/`offsetof` make layout a checked part of the
type. File formats, GPU buffers and network packets are plain structs, and
`net` sends them as their exact bytes. Non-packed types get a generated
binary encoding, so there's no serializer to write either way.
[More](Language-Tour.md#layout-control).

## 5. Concurrency designed for games

```bismuth
parallel for p in ref particles {      // one job per chunk, on every core
    p.vel.y -= 9.8 * dt;
    p.pos   += p.vel * dt;
}

let (a, b) = await all(fetchScores("eu"), fetchScores("us"))?;
```

Two models, built into the language and sharing one scheduler:
`async`/`await` for waiting on I/O, and `parallel for` for data work. The
compiler **checks that parallel iterations are independent** (`total is
shared (use reduce, Atomic<T>, Mutex<T> or Chan<T>)`), and `reduce` merges
per-job results without locks. Tasks are scoped: one that isn't awaited is
cancelled when its scope ends. [More](Concurrency.md).

## 6. No garbage collector, no ceremony

Values live on the stack or inline in their containers. Shared objects are
reference-counted (`new T { }` → `Shared<T>`, with `Weak<T>` for back
pointers), so there are no collection pauses mid-frame. Per-frame and
per-level data goes in an `Arena` that's freed or reset in O(1). `defer`
handles cleanup on every exit path. Raw pointers exist, but only inside
`unsafe`. You never write a lifetime annotation or fight a borrow checker,
and you never call `free` in safe code.
[More](Memory-Management.md).

## 7. Fast by default, checked by default

The default build is **`-O2` with bounds and conversion checks on**, and it
runs level with or ahead of `gcc -O2` on eight of nine benchmarks and
ahead of Rust on five; virtual calls over a mixed list run five times as
fast as C's function-pointer tables. Lambdas passed to library code are
specialized and inlined, library `vec3` math compiles to the same register
code as hand-written C, and sorting runs about five times as fast as C's
`qsort`. There's no "debug build is unplayable" problem and no "release
build has no checks" surprise. [More](Performance.md).

## 8. A self-contained toolchain that cross-compiles

`bic` is one binary. It has its own optimizer, x86-64 and AArch64 code
generators and ELF/PE/Mach-O writers, with **no C compiler, assembler or
linker** involved:

```bash
bic build --target windows game.bi    # from Linux or macOS: game.exe
bic build --target macos game.bi
bic build --target linux --arch arm64 game.bi   # for a Raspberry Pi
```

Cross builds need no SDK or sysroot. C libraries come in through
checked-in bindings that `bic bindgen` generates per target, so a Windows
build is correct when built on Linux. One `curl | sh` installs the compiler
and the language server, and `bic upgrade` keeps them current.
[More](Getting-Started.md#5-cross-compiling).

## 9. Batteries included, written in Bismuth

Out of the box: vectors, matrices, quaternions and angle-safe trig;
`List`, `Map` and eleven more collections; lazy LINQ-style queries that
compile to plain loops; files, processes, time zones, command-line flags,
random numbers and noise; TCP, UDP (with a reliable mode), DNS, TLS, an
HTTP/1.1 client and server, WebSocket; SQLite, JSON, CSV, TOML, regular
expressions, hashing and compression; PNG images and 3D models; audio,
gamepads, native windows, a Vulkan/Direct3D 12/Direct3D 11/Metal GPU
device with shaders written in Bismuth, and an immediate-mode GUI. It's all
Bismuth source
compiled with your program, so the optimizer sees through it and you can
read it with go-to-definition. [More](Standard-Library.md).

```bismuth
var app = http.Server.new();
ref app.get("/players/:id", req => http.Response.json(200, lookupPlayer(req.param("id"))));
spawn app.listen(":8080");
```

## 10. Common things are short

```bismuth
print("hp {p.hp}/{MAX_HP} at {p.pos:.2}");            // interpolation with format specs
let server = net.listen(":7777", { proto: .udp })?;    // options as one literal with defaults
let alive = particles.filter(p => p.life > 0).count();
let m = mat4.translate(v) * mat4.rotateY(90.deg);      // units: 90.deg, 16.ms, 4.mb
```

Struct equality, hashing, printing and copying are generated. There are no
getters, setters, header files or build files for a single-file program,
and `90.deg` vs `1.57.rad` means degrees and radians can't be mixed up.

## 11. Tooling that is the compiler

`bils`, the language server, runs the compiler's own parser and checker,
so editor errors are exactly `bic check`'s. It provides hover with inferred
types, go-to-definition into the standard library, rename, completion that
only offers methods that apply, inlay hints and semantic highlighting.
`bic fmt` normalizes indentation without ever changing a token, and keeps
your hand-aligned columns. [More](Tooling.md).

## 12. Calling C is one line

```bismuth
@link("raylib") extern c fn InitWindow(i32 width, i32 height, str title);
```

Or generate a whole library's bindings with `bic bindgen raylib.h -o raylib.bi`
and `import raylib as rl;`. C structs, enums and constants map directly
(structs pass by value with the target's C convention), `str` passes as
`const char*`, and raw-pointer functions are marked `unsafe` automatically.
[More](C-Interop.md).

## 13. Components without the class machinery

```bismuth
struct Component {
    int entity;
    virtual fn update(ref self, f32 dt) { }    // a hook with a default
    virtual fn name(view self) : str;          // required
}

struct Spinner : Component {
    f32 angle = 0.0;
    fn update(ref self, f32 dt) { self.angle += 90.0 * dt; }
    fn name(view self) : str { "spinner" }
}
```

Single inheritance and `virtual fn` hooks, the shape of an engine's script
components, and nothing else from class-based languages: no constructors,
no `protected`, no hidden slicing (a `Spinner` turns into a `Component`
only by `view`/`ref` or as a `Shared` handle). Overrides need no keyword
but are checked against what they replace. Because the whole program is
compiled at once, calls are direct wherever no other struct could be
behind them, and a hook called over a mixed scene runs five times as fast
as C's function-pointer tables. [More](Inheritance-and-Components.md).
