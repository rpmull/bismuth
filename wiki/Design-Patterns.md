# Design patterns

Many familiar patterns come from working around a language: builders
stand in for named arguments, visitors stand in for `match`, and
dependency-injection containers often hide globals. Bismuth's rules make
some of these unnecessary and change others, so this page collects the
patterns that work best in it, and then applies them to three kinds of
program: **game engines**, **servers and their clients**, and **GUI
applications**.

The rules that shape everything below:

- **Values copy.** Assignment and arguments copy unless you write `ref` or
  `view`, and a mutating call says `ref` where it happens.
- **No tracing GC, no exceptions.** Memory has owners; failure is a value
  (`T ! E`, `T?`) the compiler makes you handle.
- **One base struct, no interfaces.** Polymorphism comes from enums,
  generics, `virtual fn` hooks and function-typed fields.
- **Tasks can't share mutable state by accident.** The compiler rejects
  writes to shared data from `parallel for` bodies and spawned tasks;
  sharing goes through `Chan`, `Mutex` and `Atomic`.
- **The whole program is compiled at once.** Generics are monomorphized,
  lambdas passed to library code are inlined, and virtual calls are
  devirtualized, so small abstractions cost nothing.

- [The patterns at a glance](#the-patterns-at-a-glance)
- [Core patterns](#core-patterns)
- [Game engines](#game-engines)
- [Servers and clients](#servers-and-clients)
- [GUI applications](#gui-applications)
- [Patterns to avoid](#patterns-to-avoid)

## The patterns at a glance

| You want | In C++, C# or Java | In Bismuth |
|---|---|---|
| A value with a few optional settings | builder, telescoping constructors | a struct literal with field defaults, or default and named arguments |
| A fixed set of kinds (shapes, messages, states) | class hierarchy plus visitor | an `enum` with data and an exhaustive `match` |
| A state machine | State pattern, a class per state | `enum State` and `fn next(State s, Input i) : State` |
| An open set of kinds handled alike | abstract base class | a base struct with `virtual fn` hooks, kept in `List<Shared<Base>>` |
| One algorithm, many types | templates, generics with interfaces | generics with bounds: `fn f<T: Ord>(...)`, or a base struct as the bound |
| Behavior chosen per object (strategy, callback) | interface with one method, delegate | a field of function type: `fn(int) : int damage;` |
| A fixed skeleton with steps to fill in (template method) | base class calling `protected virtual` methods | a non-virtual base method that calls `virtual fn` hooks |
| Undo and redo (command, memento) | command objects, deep copies | an enum of messages, and snapshots that are plain copies |
| Pointers between objects | raw or smart pointers | indices or generational handles into a list; `Shared` only for shared ownership, `Weak` for back links |
| Cleanup (RAII, `using`, `try`/`finally`) | destructors, `IDisposable` | `drop(ref self)` on the type, `defer` in the scope |
| Short-lived allocations | pools, custom allocators | an `Arena` per frame, level or request |
| Shared mutable state between threads | locks around everything | one owner task fed by a `Chan` (an actor); `Mutex<T>` for small state |
| Error handling | exceptions | one error enum per layer, joined with `from`, passed up with `?` |
| Singletons and globals | static instances | pass a context struct by `ref`; `const` for true constants |

## Core patterns

### 1. Data first: plain structs, and functions over them

Start with the data. A struct is its fields; equality, hashing, copying
and printing are generated, and there are no getters or setters. Behavior
is methods with an explicit receiver (`self`, `view self` or `ref self`)
or plain functions, which is often better: a function that takes
`view World` and `ref List<Event>` says exactly what it reads and writes.

Construction needs no constructors. Give fields defaults, and a literal
fills in only what differs; when there is real work to do, write a static
function, by convention `new`:

```bismuth
struct ServerConfig {
    str      addr        = ":8080";
    int      maxClients  = 64;
    Duration idleTimeout = 30.s;
    bool     verbose     = false;
}

impl ServerConfig {
    fn forTests() : ServerConfig { ServerConfig { addr: "127.0.0.1:0", maxClients: 4 } }
}

fn main() {
    let prod = ServerConfig { verbose: true };     // the builder pattern, without the builder
    let test = ServerConfig.forTests();
    print("{prod.addr} {prod.maxClients} | {test.addr} {test.maxClients}");
}
```

```
:8080 64 | 127.0.0.1:0 4
```

Where the type is known (a parameter, a field), the type name can be left
out: `net.listen(":7777", { proto: .udp, maxClients: 32 })`. Default and
named arguments (`spawnAt(at, count: 40)`) cover the remaining builder
uses.

Pass big structs by `view`, change them by `ref`, and copy small ones. The
compiler warns when a copied parameter is over 64 bytes.

### 2. Make wrong states unrepresentable

Put invariants in the types, so they are checked once, where a value
enters, instead of everywhere it is used:

| Instead of | Write |
|---|---|
| an `int` that must stay in 0 to 100 | `type Hp = int in 0..=100;` (checked on entry; `Hp.clamp(x)`, `Hp.check(x)`) |
| a `u16` id that must not mix with counts | `distinct type EntityId = u16;` |
| a sentinel such as `-1` or `""` for "none" | `EntityId?`, `str?`, checked before use |
| a status code plus fields that only some codes use | `enum Reply { Ok(Score s), NotFound, Throttled(Duration retryIn) }` |
| a `bool` flag pair where only three of four combinations are legal | an enum with three variants |

An enum with data is the most useful of these: each variant carries only
the fields that make sense for it, and `match` won't compile until every
variant is handled, so adding a variant shows you every place to update.

### 3. Enums and `match`: states, messages and commands

A **state machine** is an enum of states and a function from the current
state and an input to the next state. It is a pure function, so it is
trivial to test, and the compiler checks that every state is handled:

```bismuth
enum Door { Open, Closed, Locked(int code) }

enum Action { Push, Pull, Lock(int code), Unlock(int code) }

fn next(Door d, Action a) : Door {
    match d {
        Open => match a {
            Push => Door.Closed,
            _ => d,
        },
        Closed => match a {
            Pull => Door.Open,
            Lock(code) => Door.Locked(code),
            _ => d,
        },
        Locked(code) => match a {
            Unlock(given) => given == code ? Door.Closed : d,
            _ => d,
        },
    }
}

fn main() {
    var d = Door.Open;
    let List<Action> script = [Action.Push, Action.Lock(42), Action.Pull, Action.Unlock(7), Action.Unlock(42), Action.Pull];
    for a in script {
        d = next(d, a);
        print("{d}");
    }
}
```

```
Door.Closed
Door.Locked(42)
Door.Locked(42)
Door.Locked(42)
Door.Closed
Door.Open
```

The same shape covers **messages and commands**: put everything that can
happen to some state in one enum, and handle it in one function,
`fn update(ref State s, Msg m)`. Messages are values, so they can be
queued, logged, sent over a channel or a socket, replayed in a test, and
undone. The [game engine](#game-engines), [actor](#one-owner-many-senders-actors)
and [GUI](#gui-applications) examples below are all built this way.

### 4. Errors as values, one enum per layer

Each layer of a program gets its own error enum, describing failures in
its own terms. A layer that calls another absorbs that layer's errors with
`from`, so `?` passes them up unchanged; at a boundary (an HTTP handler, a
UI, `main`) one function turns the error into what the outside sees.

```bismuth
enum ConfigError { Missing(str key), Invalid(str key, str value) }
enum AppError { from ConfigError, from fs.IoError, Shutdown }   // ? converts these into AppError
```

- Use `?` to pass an error up, `.or(fallback)` when a default is fine
  (`loadTexture(path).or(checkerboard)`), and `match` when each case needs
  different handling.
- Keep `.expect("...")` and `!` for conditions that would be bugs, never
  for input from users, files or the network.
- Don't flatten errors into strings early. An enum keeps the cases
  apart, so the boundary can tell a 404 from a 400.

### 5. Ownership: one owner, handles for the rest

Every value has one owner. When several parts of a program need to refer
to the same thing, pick the lightest option that works:

| Relationship | Use |
|---|---|
| A owns B | B is a field of A, or an element of A's `List` |
| Many things refer to items in one collection | an **index**, or a **generational handle** (`struct Handle { int index; int gen; }`) that goes stale when its item is removed |
| Several owners, none of them clearly first | `Shared<T>` (`new T { ... }`), reference-counted |
| A child that needs its parent, an observer that must not keep its subject alive | `Weak<T>?`, from `shared.weak()`, read with `.get()` |
| Memory that all dies at once (a frame, a level, a request) | an `Arena` |

Handles are the default for games and long-lived servers. Removing the
item bumps the slot's generation, so an old handle can't silently reach
whatever moved into its slot later. Copying a handle costs nothing and
there are no reference counts or cycles. The
[game engine](#a-complete-engine-loop) below uses them.

`Shared` is for objects that really have several owners, such as
components that both a scene and a physics system hold, or a texture
used by many materials. A tree of `Shared` children with `Weak` parents
is fine; a graph where every node holds `Shared` handles to its neighbours
leaks its cycles. See [Memory management](Memory-Management.md#8-loops-of-references-and-weak).

### 6. Polymorphism: pick the lightest tool

| The kinds are... | Use | Dispatch |
|---|---|---|
| a closed set you `match` on (messages, shapes, AI states) | an `enum` with data | a `match`, checked for exhaustiveness |
| unrelated types that share an operation | a generic function, `fn f<T: Ord>(T a, T b)` | static, one copy per type |
| an open set handled through a common part (components, entities, widgets) | a base struct with `virtual fn` hooks | direct when the compiler can see the struct, otherwise a check of a few types or the vtable |
| one kind of thing with behavior picked per instance | a function-typed field | a call through a function value |

Two patterns from object-oriented design carry over directly:

- **Template method.** A non-virtual method on the base fixes the
  skeleton and calls `virtual fn` hooks for the steps. `Component.tick`
  in [Inheritance and components](Inheritance-and-Components.md#the-whole-program)
  runs `start` once and then `update`, and no component can skip that.
- **Strategy.** A field of function type holds the behavior:

```bismuth
struct Weapon {
    str name;
    fn(int) : int damage;            // the strategy: hit points for a distance
}

fn falloff(int dist) : int { dist < 10 ? 30 : 30 - (dist - 10) }

fn main() {
    let List<Weapon> arsenal = [
        Weapon { name: "sword", damage: d => d <= 2 ? 50 : 0 },
        Weapon { name: "bow", damage: d => falloff(d) },
    ];
    for w in arsenal {
        print("{w.name}: {w.damage(1)} close, {w.damage(20)} far");
    }
}
```

```
sword: 50 close, 0 far
bow: 30 close, 20 far
```

There are no interfaces yet ([Roadmap](Roadmap.md#open-design-questions)).
Where C# would put an `IDamageable` on unrelated types, use a base struct
if they really are one kind of thing, an enum if the set is closed, or a
function field.

### 7. Resources: `drop` and `defer`

Cleanup that belongs to a **type** goes in `drop(ref self)`, which runs
when the value goes out of scope (for a `Shared` object, when the last
handle goes). Cleanup that belongs to a **scope** goes in `defer`, which
runs on every way out: the end of the block, `return`, `break` and `?`.

```bismuth
import std.db.sqlite;

struct Player { int id; int hp; }

fn setHp(sqlite.Db db, int id, int hp) : void ! sqlite.SqlError {
    let tx = db.begin()?;            // rolls back when dropped, unless committed
    db.exec("update players set hp = ? where id = ?", hp, id)?;
    if hp < 0 {                      // returning here drops tx: the update is undone
        return sqlite.SqlError { code: sqlite.CONSTRAINT, message: "hp can't be {hp}" };
    }
    tx.commit()?;
}

fn show(sqlite.Db db) : void ! sqlite.SqlError {
    for p in db.query<Player>("select id, hp from players")? {
        print("player {p.id}: {p.hp} hp");
    }
}

fn main() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;
    defer db.close();
    db.exec("create table players (id int primary key, hp int not null)")?;
    db.exec("insert into players values (?, ?)", 1, 100)?;

    setHp(db, 1, 70)?;
    show(db)?;
    match setHp(db, 1, -5) {
        Ok(_) => print("set"),
        Err(e) => print("refused: {e.message}"),
    }
    show(db)?;
}
```

```
player 1: 70 hp
refused: hp can't be -5
player 1: 70 hp
```

The transaction is a guard: its `drop` rolls back, so an error anywhere
between `begin` and `commit` leaves the database as it was. The second
`setHp` writes -5, then returns its error before `commit`; dropping `tx`
undoes the write, and the player still has 70 hp. `defer db.close()`
closes the database however `main` ends. Use the same shape for locks,
timers, GPU objects and anything else that must be undone.

### 8. Memory by lifetime: arenas

Group allocations that die together. A game's per-frame scratch data, a
level's static geometry and a server's per-request buffers each go in an
`Arena`, which hands out memory by bumping a pointer and frees it all with
`reset()` in O(1). Arenas hold plain data (no `str`, `List` or `Shared`
fields), and an `ArenaSlice` used after its arena was reset panics instead
of reading reused memory.

```bismuth
let frame = Arena(4.mb);
defer frame.free();
while running {
    frame.reset();                                  // last frame's scratch is gone
    var visible = frame.alloc<DrawItem>(maxItems);  // no malloc, no free
    // ... cull into visible, sort, submit ...
}
```

### 9. Concurrency: share by sending

| Work | Pattern |
|---|---|
| The same operation over many elements | `parallel for` over `ref` elements; `reduce` to combine results |
| Waiting on I/O or timers | `async fn`, `spawn`, `await`, with `all`, `race` and `timeout` |
| State that many tasks update | one task owns it and the others send it messages over a `Chan` (an actor) |
| A small value read and written by several tasks | `Mutex<T>` with `lock(t => ...)` |
| Counters and flags | `Atomic<int>` |

Tasks are structured: a task that is never awaited is cancelled when the
scope that spawned it ends, so a function that spawns helpers can't leak
them. Copies of a `Chan`, `Mutex` or `Atomic` share the same object, so
pass them to tasks by value. See [Concurrency](Concurrency.md).

### 10. Modules as boundaries

Each `.bi` file is a module, and dotted imports map to folders
(`import game.physics;` is `game/physics.bi`). Split by layer and by
audience:

- a **protocol** module of wire types that the server and the client both
  import, so they can't drift apart;
- **domain** modules of plain data and functions, with no I/O, which are
  easy to test;
- **edge** modules that do I/O (HTTP handlers, the window loop, file
  loading) and translate between the outside world and the domain.

`priv` on a field or function hides it outside its module, which is how a
module keeps its invariants: a `Pool` whose `slots` are `priv` can only be
changed through methods that keep the generations right.

## Game engines

An engine is a loop that turns input and time into state, and state into
pictures and sound. The patterns that matter most:

1. **A fixed time step.** Simulate in steps of a fixed `dt` and render as
   often as the display allows. Accumulate real elapsed time and run as many
   steps as it covers. The simulation stays deterministic, which networking,
   replays and tests rely on.
2. **Input as commands.** Turn `std.window` and `std.gamepad` events into
   a small enum of what the player asked for (`Jump`, `Fire`, `Pause`).
   The game reacts to commands, not keys, so rebinding, AI players,
   replays and scripted tests all feed the same enum.
3. **Entities in lists, referred to by handles.** Keep entities (or each
   component type) in a `List` and refer to them by generational
   handles. The data stays contiguous, so `parallel for` can work through it.
4. **Systems are functions.** `fn move(ref World w, f32 dt)`,
   `fn damage(view World w, ref List<Event> out)`: each says in its
   signature what it reads and writes.
5. **Events, queued.** Systems don't call each other; they push events
   (`Hit`, `Died`, `Spawned`) that are handled in one place, in order,
   after the systems run. Handling an event may queue more.
6. **Modes as a state machine.** Title, playing, paused and game over are
   an enum, and the loop matches on it.
7. **Scripts as components.** Gameplay code that designers add to entities
   is a base `Component` with `virtual fn` hooks, kept as
   `List<Shared<Component>>`. See
   [Inheritance and components](Inheritance-and-Components.md).
8. **Memory by lifetime.** Per-frame scratch data in a frame arena, level
   data in a level arena, and assets that may fail to load with
   `.or(placeholder)`.

### A complete engine loop

This program puts patterns 1 to 6 together. Input is scripted, so it runs
anywhere; [below](#in-a-window) is how the same loop gets real input. A
step of a quarter of a second keeps the numbers readable.

```bismuth
// The skeleton of a game: a fixed-step loop, entities behind generational
// handles, systems as plain functions, an event queue and a mode machine.

struct Handle { int index; int gen; }

struct Entity {
    int  gen   = 0;          // bumped when the entity is destroyed
    bool alive = false;
    str  name  = "";
    vec2 pos   = vec2(0);
    vec2 vel   = vec2(0);
    int  hp    = 0;
}

struct World {
    List<Entity> slots;
    List<int>    free;       // slots to reuse
}

impl World {
    fn new() : World { World { slots: List<Entity>(), free: List<int>() } }

    fn create(ref self, str name, vec2 pos, vec2 vel, int hp) : Handle {
        let reused = ref self.free.pop();
        let i = reused ?? self.slots.len();
        if i == self.slots.len() { ref self.slots.push(Entity { name: name }); }
        let gen = self.slots[i].gen;
        self.slots[i] = Entity { gen: gen, alive: true, name: name, pos: pos, vel: vel, hp: hp };
        Handle { index: i, gen: gen }
    }

    // live is false for a handle whose entity was destroyed, even after
    // its slot has been reused
    fn live(view self, Handle h) : bool {
        h.index < self.slots.len() && self.slots[h.index].alive && self.slots[h.index].gen == h.gen
    }

    fn destroy(ref self, Handle h) {
        if !self.live(h) { return; }
        self.slots[h.index].alive = false;
        self.slots[h.index].gen += 1;
        ref self.free.push(h.index);
    }

    fn count(view self) : int { self.slots.countWhere(e => e.alive) }
}

enum Event {
    Hit(Handle target, int dmg),
    Died(Handle who),
}

enum Mode { Title, Playing, Paused, Won }

enum Command { Start, TogglePause }

fn next(Mode m, Command c) : Mode {
    match m {
        Title   => c == Command.Start ? Mode.Playing : m,
        Playing => c == Command.TogglePause ? Mode.Paused : m,
        Paused  => c == Command.TogglePause ? Mode.Playing : m,
        Won     => m,
    }
}

// systems: each says in its signature what it reads and writes

fn move(ref World w, f32 dt) {
    parallel for e in ref w.slots {
        if e.alive { e.pos += e.vel * dt; }
    }
}

fn lava(view World w, ref List<Event> events) {
    for i, e in w.slots {
        if e.alive && e.pos.x >= 4.0 {
            ref events.push(Event.Hit(Handle { index: i, gen: e.gen }, 40));
        }
    }
}

fn handle(ref World w, ref List<Event> events, ref List<str> log) {
    var i = 0;
    while i < events.len() {                  // handling an event can queue more
        let ev = events[i];
        match ev {
            Hit(h, dmg) => {
                if w.live(h) {
                    w.slots[h.index].hp -= dmg;
                    if w.slots[h.index].hp <= 0 { ref events.push(Event.Died(h)); }
                }
            },
            Died(h) => {
                if w.live(h) {
                    ref log.push("{w.slots[h.index].name} died");
                    ref w.destroy(h);
                }
            },
        }
        i += 1;
    }
    ref events.clear();
}

struct Game {
    World       world;
    Mode        mode = Mode.Title;
    List<Event> events;
    List<str>   log;
    int         steps = 0;
}

fn step(ref Game g, f32 dt) {
    move(ref g.world, dt);
    lava(g.world, ref g.events);
    handle(ref g.world, ref g.events, ref g.log);
    g.steps += 1;
}

fn main() {
    var g = Game { world: World.new(), events: List<Event>(), log: List<str>() };
    let slime = ref g.world.create("slime", vec2(0, 0), vec2(4, 0), 100);
    let bat = ref g.world.create("bat", vec2(3, 0), vec2(2, 0), 50);

    // each frame: how long it took, and what the player pressed
    let List<f32> frames = [0.25, 0.5, 0.25, 0.75];
    let List<Command?> pressed = [Command.Start, null, Command.TogglePause, Command.TogglePause];

    let dt = 0.25;
    var acc = 0.0;
    for f, frameTime in frames {
        let c = pressed[f];
        if c != null { g.mode = next(g.mode, c); }
        if g.mode == Mode.Playing {
            acc += frameTime;
            while acc >= dt {                 // as many fixed steps as the frame covers
                step(ref g, dt);
                acc -= dt;
            }
            if g.world.count() == 0 { g.mode = Mode.Won; }
        }
        print("frame {f}: {g.mode}, step {g.steps}, {g.world.count()} alive");
        for line in g.log { print("  {line}"); }
        ref g.log.clear();
    }

    print("bat's handle is live: {g.world.live(bat)}");
    let ghost = ref g.world.create("ghost", vec2(0), vec2(0), 10);
    print("ghost reuses slot {ghost.index} at generation {ghost.gen}; slime's old handle is live: {g.world.live(slime)}");
}
```

```
frame 0: Playing, step 1, 2 alive
frame 1: Playing, step 3, 1 alive
  bat died
frame 2: Paused, step 3, 1 alive
frame 3: Won, step 6, 0 alive
  slime died
bat's handle is live: false
ghost reuses slot 0 at generation 1; slime's old handle is live: false
```

Things to notice:

- `World` is the only owner of entities. Everything else holds a
  `Handle`, which is two ints and copies for free. `live` makes a stale
  handle harmless: `slime`'s handle no longer reaches slot 0, though the
  ghost lives there now.
- `move` runs as a `parallel for` because each iteration writes only its
  own element. `lava` only reads the world, and says so with `view`.
- No system calls another. `lava` reports hits; `handle` decides what
  they mean, and a hit that kills queues a `Died` that is handled in the
  same pass.
- The mode machine is the same pure `next` function as the
  [door](#3-enums-and-match-states-messages-and-commands). Pausing stops
  the clock from accumulating, so nothing jumps when play resumes.

In a real engine, `World` grows a `List` per component type (positions,
velocities, sprites) with the same handle scheme, or keeps one `Entity`
struct while that is fast enough. Profile before splitting it; see
[Performance](Performance.md).

### In a window

The same loop with real time and real input, using
[`std.window`](Graphics-and-Windows.md) and [`std.gfx`](Graphics-and-Windows.md#gfx).
Keys become `Command`s in one function, so nothing else knows about keys:

```bismuth
fn commandFor(window.Key k) : Command? {
    if k == window.Key.Enter { return Command.Start; }
    if k == window.Key.Escape { return Command.TogglePause; }
    null
}

// in main, after window.open and gfx.open
let dt = 1.0 / 60.0;                        // seconds of game time per step
var last = time.now();
var acc = 0.0;
while running {
    for e in w {
        match e {
            Close => { running = false; },
            Resize(width, height) => dev.resize(width, height),
            KeyDown(k, repeat, _) => {
                let c = commandFor(k);
                if c != null && !repeat { g.mode = next(g.mode, c); }
            },
            _ => {},
        }
    }
    let now = time.now();
    let frameTime = f32((now - last).secs());
    last = now;
    if g.mode == Mode.Playing {
        acc += min(frameTime, 0.25);          // after a stall, don't try to catch up all at once
        while acc >= dt { step(ref g, dt); acc -= dt; }
    }
    render(dev, g.world, acc / dt);           // reads the world; blend by how far into the next step
    dev.commit();
}
```

`render` takes the world by `view`: drawing never changes the game. The
leftover fraction `acc / dt` lets it interpolate between the last two
steps for smooth motion at any frame rate.

## Servers and clients

The patterns that matter most:

1. **One protocol module** that both sides import: the request and reply
   structs, packed structs for game state, and the error codes. When
   they're shared, the two sides can't drift apart.
2. **Three layers.** A **domain** of plain data and pure functions (scores,
   rules, validation), a **service** that owns the state and its locking,
   and a **transport** (HTTP routes, a socket loop) that only decodes,
   calls the service and encodes. Only the transport knows about HTTP.
3. **Errors mapped once.** The domain's error enum turns into status codes
   in one function at the edge.
4. **One owner for mutable state.** Small state goes in a `Mutex<T>`;
   anything bigger, or anything that must happen in order, goes to an
   owner task that receives commands over a `Chan`.
5. **Clients that expect failure.** Every call has a timeout, network
   errors are values, and retries back off.
6. **Tests over loopback.** Listen on port 0, serve in a spawned task and
   call it from the same program, as the examples below do.

### A layered HTTP service

```bismuth
import std.net;
import std.net.http;
import std.encoding.json;

// ---- protocol: the wire types, shared with clients (proto.bi in a real project)

struct Score { str name; int points; }

// ---- domain: plain data and functions, no I/O

enum ScoreError { BadName(str why), BadPoints(int points), NotFound(str name) }

struct Board { Map<str, int> best; }

fn validate(Score s) : Score ! ScoreError {
    if s.name.isEmpty() || s.name.len() > 16 { return ScoreError.BadName("names are 1 to 16 characters"); }
    if s.points < 0 { return ScoreError.BadPoints(s.points); }
    s
}

fn record(ref Board b, Score s) : int {
    let old = b.best.get(s.name) ?? 0;
    let best = s.points > old ? s.points : old;
    ref b.best.set(s.name, best);
    best
}

// ---- transport: decode, call the domain, encode; errors become statuses here

fn toResponse(ScoreError e) : http.Response {
    match e {
        BadName(why) => http.Response.text(400, why),
        BadPoints(p) => http.Response.text(400, "points can't be negative: {p}"),
        NotFound(name) => http.Response.text(404, "no score for {name}"),
    }
}

fn postScore(Mutex<Board> board, view http.Request req) : http.Response {
    let s = match json.decode<Score>(req.body) {
        Ok(s) => s,
        Err(e) => { return http.Response.text(400, "not a score: {e.message()}"); },
    };
    let checked = match validate(s) {
        Ok(v) => v,
        Err(e) => { return toResponse(e); },
    };
    var best = 0;
    board.lock(b => { best = record(ref b, checked); });   // the lock is held only here
    http.Response.json(200, json.encode(Score { name: checked.name, points: best }))
}

fn getScore(Mutex<Board> board, view http.Request req) : http.Response {
    let name = req.param("name") ?? "";
    var int? best = null;
    board.lock(b => { best = b.best.get(name); });
    let found = best;                    // the lambda assigned best; check a plain copy
    if found == null { return toResponse(ScoreError.NotFound(name)); }
    http.Response.json(200, json.encode(Score { name: name, points: found }))
}

// ---- a client

enum ClientError { from net.NetError, from http.HttpError, from json.JsonError, Refused(int status, str why) }

async fn submit(str base, Score s) : Score ! ClientError {
    let r = await http.post("{base}/scores", json.encode(s), "application/json")?;
    if r.status != 200 { return ClientError.Refused(r.status, r.body); }
    json.decode<Score>(r.body)?
}

async fn lookup(str base, str name) : Score ! ClientError {
    let r = await http.get("{base}/scores/{name}")?;
    if r.status != 200 { return ClientError.Refused(r.status, r.body); }
    json.decode<Score>(r.body)?
}

fn report(Result<Score, ClientError> result) {
    match result {
        Ok(s) => print("{s.name}: {s.points}"),
        Err(e) => match e {
            Refused(status, why) => print("refused, {status}: {why}"),
            _ => print("failed: {e}"),
        },
    }
}

fn main() : void ! ClientError {
    let board = Mutex<Board>(Board { best: Map<str, int>() });
    var app = http.Server.new();
    ref app.post("/scores", req => postScore(board, req));
    ref app.get("/scores/:name", req => getScore(board, req));

    let l = net.tcpListen("127.0.0.1:0")?;
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn app.serve(l);

    report(await submit(base, Score { name: "ryan", points: 1200 }));
    report(await submit(base, Score { name: "ryan", points: 900 }));    // not a new best
    report(await submit(base, Score { name: "", points: 5 }));
    report(await lookup(base, "ryan"));
    report(await lookup(base, "alex"));
}
```

```
ryan: 1200
ryan: 1200
refused, 400: names are 1 to 16 characters
ryan: 1200
refused, 404: no score for alex
```

- `validate` and `record` know nothing about HTTP or locks, so a test
  can call them directly, and a WebSocket or UDP front end can reuse them.
- The `Mutex` is held only around `record`, never while decoding,
  encoding or waiting on the network. Copies of a `Mutex` share one
  board, so each handler gets it by value.
- `toResponse` is the one place statuses are chosen. Adding a variant to
  `ScoreError` makes `toResponse` stop compiling until the new case has a
  status.
- The client's `ClientError` absorbs the network, HTTP and JSON errors
  with `from`, and keeps refusals as their own variant, so callers can
  tell "the server said no" from "the server is down".

### One owner, many senders: actors

When state is bigger than a lock should guard, or changes must happen in
order, give it to one task. Other tasks send it commands, an enum, over
a `Chan`, and read replies from another channel. The owner needs no locks,
because no other task can reach its state. This fits a chat room, a game
match, a matchmaker, or the single writer to a database.

```bismuth
enum Command {
    Join(str name),
    Say(str name, str text),
    Leave(str name),
}

struct Room { List<str> members; }

// run owns the room. It ends when the inbox is closed and drained.
fn run(Chan<Command> inbox, Chan<str> outbox) {
    var room = Room { members: [] };
    for cmd in inbox {
        match cmd {
            Join(name) => {
                ref room.members.push(name);
                outbox.send("{name} joined ({room.members.len()} here)");
            },
            Say(name, text) => {
                if room.members.contains(name) {
                    outbox.send("{name}: {text}");
                } else {
                    outbox.send("{name} is not in the room");
                }
            },
            Leave(name) => {
                let i = room.members.indexOf(name);
                if i != null {
                    ref room.members.remove(i);
                    outbox.send("{name} left");
                }
            },
        }
    }
    outbox.close();
}

fn main() {
    let inbox = Chan<Command>(16);
    let outbox = Chan<str>(16);
    let room = spawn run(inbox, outbox);

    inbox.send(Command.Join("ann"));
    inbox.send(Command.Join("bob"));
    inbox.send(Command.Say("ann", "hi bob"));
    inbox.send(Command.Say("cy", "anyone here?"));
    inbox.send(Command.Leave("bob"));
    inbox.close();

    for line in outbox { print(line); }
    await room;
}
```

```
ann joined (1 here)
bob joined (2 here)
ann: hi bob
cy is not in the room
bob left
```

In a server, each connection's task sends `Command`s into the room's
inbox and the room broadcasts what it produces. Bounded channels
(`Chan<T>(capacity)`) give backpressure: a sender blocks when the owner
falls behind, instead of queueing without limit.

### Game servers

- **Authoritative server.** Clients send inputs (`Command`s), not
  positions; the server runs the same fixed-step simulation as the
  [engine](#a-complete-engine-loop) and sends back state. The simulation
  lives in a module that both sides import, so a client can predict its own
  movement with the server's own code.
- **Packed structs on the wire.** `struct PlayerState packed(be)` goes
  over the network as its exact bytes, with `comptime assert sizeof(...)`
  to catch a layout change at build time. Put a version or tick number in
  every message.
- **The right transport per message.** State snapshots that are
  replaced every tick go over plain UDP, where a lost one doesn't matter.
  Events that must arrive (a chat line, a kill) use `reliable: true`.
  See [Networking](Networking.md#typed-messages).

### Clients that expect failure

Give every call a deadline, and retry only what is safe to retry, with
growing waits:

```bismuth
async fn getWithRetry(str url, int tries = 4) : http.Response ! http.HttpError {
    var attempt = 1;
    var wait = 100.ms;
    loop {
        match await http.send({ url: url, timeout: 2.s }) {
            Ok(r) => { if r.status < 500 || attempt == tries { return r; } },
            Err(e) => { if attempt == tries { return e; } },
        }
        sleep(wait);
        wait = wait * 2;                      // 100 ms, 200 ms, 400 ms
        attempt += 1;
    }
}
```

`race(timeout(d), task)` puts a deadline on anything that has no
timeout option. A long-lived connection (a WebSocket, a game session)
reconnects in a loop like this one, and pushes what it receives into a
`Chan` that the rest of the client reads. The
[GUI section](#long-work-off-the-frame) shows that side.

## GUI applications

[`std.ui`](User-Interfaces.md) is immediate-mode: the interface is a
function that runs every frame and reads your state directly. There are no
widget objects to keep in sync, so the patterns are about how your **state**
is shaped:

1. **Model, messages, update.** The application's state is one struct
   (the model). The frame function draws it and returns what the user
   asked for as messages, an enum. `update(ref Model, Msg)` is the only
   code that changes the model. This is the Elm architecture, and
   immediate mode fits it naturally.
2. **Undo by snapshots.** Structs copy, so a snapshot of the document is
   `let before = doc;`. An undo stack is a `List<Doc>`; there is no command
   class per action and no inverse operation to get wrong.
3. **Document state and view state.** What gets saved and undone (the
   document) lives apart from what doesn't (selection, scroll position,
   which panel is open).
4. **Long work off the frame.** Loading, saving and searching run in tasks
   that report progress over a `Chan`; the frame polls it without
   blocking.
5. **Custom widgets are functions.** A widget is a function taking the
   `Ui` and your value by `ref`, built on `reserve`, `interact` and the
   draw calls. See [User interfaces](User-Interfaces.md).

### Model, messages and undo

The model and its `update` don't need a window, so they can be written
and tested on their own:

```bismuth
struct Shape { str kind; vec2 pos; f32 size = 1.0; }

// the document: what is saved, and what undo restores
struct Doc { List<Shape> shapes; }

enum Msg {
    Add(str kind, vec2 pos),
    Resize(int index, f32 size),
    Delete(int index),
    Undo,
    Redo,
}

struct Editor {
    Doc       doc;
    List<Doc> past;         // snapshots to go back to
    List<Doc> future;       // snapshots undone, to redo
    int?      selected = null;   // view state: not saved, not undone
}

// edit applies one change to the document and says whether it changed
fn edit(ref Doc d, Msg msg) : bool {
    match msg {
        Add(kind, pos) => {
            ref d.shapes.push(Shape { kind: kind, pos: pos });
            true
        },
        Resize(i, size) => {
            if i >= d.shapes.len() || d.shapes[i].size == size { return false; }
            d.shapes[i].size = size;
            true
        },
        Delete(i) => {
            if i >= d.shapes.len() { return false; }
            ref d.shapes.remove(i);
            true
        },
        _ => false,
    }
}

fn update(ref Editor ed, Msg msg) {
    match msg {
        Undo => {
            let prev = ref ed.past.pop();
            if prev != null {
                ref ed.future.push(ed.doc);
                ed.doc = prev;
            }
        },
        Redo => {
            let next = ref ed.future.pop();
            if next != null {
                ref ed.past.push(ed.doc);
                ed.doc = next;
            }
        },
        _ => {
            let before = ed.doc;                  // the snapshot is a copy
            if edit(ref ed.doc, msg) {
                ref ed.past.push(before);
                ref ed.future.clear();            // a new edit ends the redo chain
            }
        },
    }
    ed.selected = null;
}

fn label(Msg m) : str {
    match m {
        Add(kind, pos) => "add {kind} at {pos}",
        Resize(i, size) => "resize {i} to {size:.0}",
        Delete(i) => "delete {i}",
        Undo => "undo",
        Redo => "redo",
    }
}

fn describe(view Doc d) : str {
    d.shapes.map(s => "{s.kind}:{s.size:.0}").join(" ")
}

fn main() {
    var ed = Editor { doc: Doc { shapes: [] }, past: [], future: [] };
    let List<Msg> script = [
        Msg.Add("circle", vec2(10, 10)),
        Msg.Add("square", vec2(40, 10)),
        Msg.Resize(0, 3.0),
        Msg.Delete(1),
        Msg.Undo,
        Msg.Undo,
        Msg.Redo,
        Msg.Add("star", vec2(0, 0)),
        Msg.Redo,
    ];
    for m in script {
        update(ref ed, m);
        print("{label(m)}: {describe(ed.doc)} (undo {ed.past.len()}, redo {ed.future.len()})");
    }
}
```

```
add circle at (10.0, 10.0): circle:1 (undo 1, redo 0)
add square at (40.0, 10.0): circle:1 square:1 (undo 2, redo 0)
resize 0 to 3: circle:3 square:1 (undo 3, redo 0)
delete 1: circle:3 (undo 4, redo 0)
undo: circle:3 square:1 (undo 3, redo 1)
undo: circle:1 square:1 (undo 2, redo 2)
redo: circle:3 square:1 (undo 3, redo 1)
add star at (0.0, 0.0): circle:3 square:1 star:1 (undo 4, redo 0)
redo: circle:3 square:1 star:1 (undo 4, redo 0)
```

Snapshots copy the whole document, which is fine for most editors: a
`List` of a thousand small structs copies in microseconds. For a large
document, keep the snapshots coarse (one per finished drag, not one per
frame of it), or cap the history at a fixed number of steps.

### The frame: widgets in, messages out

The frame function reads the editor by `view` and returns messages. It
never changes the document itself, so every change goes through `update`
and can be undone:

```bismuth
fn frame(ui.Ui gui, view Editor ed, ref List<Msg> out) {
    if gui.beginWindow("Shapes", ui.Rect.new(10.0, 10.0, 280.0, 320.0)) {
        if gui.button("Circle") { ref out.push(Msg.Add("circle", vec2(100, 100))); }
        gui.sameLine();
        if gui.button("Square") { ref out.push(Msg.Add("square", vec2(100, 100))); }
        gui.sameLine();
        if gui.button("Undo") && !ed.past.isEmpty() { ref out.push(Msg.Undo); }
        gui.sameLine();
        if gui.button("Redo") && !ed.future.isEmpty() { ref out.push(Msg.Redo); }
        gui.separator();
        for i, s in ed.doc.shapes {
            gui.pushId("{i}");
            var size = s.size;                          // a copy for the slider to change
            if gui.sliderFloat(s.kind, ref size, 0.5, 10.0) { ref out.push(Msg.Resize(i, size)); }
            gui.sameLine();
            if gui.button("Delete") { ref out.push(Msg.Delete(i)); }
            gui.popId();
        }
        gui.endWindow();
    }
}

// in the window loop
var msgs = List<Msg>();
gui.beginFrame(dev.width(), dev.height());
frame(gui, ed, ref msgs);
let drawn = gui.endFrame();
for m in msgs { update(ref ed, m); }          // after the frame: the frame saw one consistent model
ref msgs.clear();
```

A slider sends `Resize` on every frame of a drag, which would make an
undo step per frame. To keep one step per drag, add a flag to `Editor`
that `update` sets on the first `Resize` and clears when the mouse is
released (`gui.isMouseReleased(window.MouseButton.Left)`), and take the
snapshot only when the flag was clear.

### Long work off the frame

The frame must never block. Start slow work as a task, have it report
over a channel, and poll the channel each frame with `tryRecv`, which
returns at once:

```bismuth
fn indexFiles(str root, Chan<int> progress) : List<str> {
    var found = List<str>();
    // ... walk root, push paths into found ...
    // every 100 files: progress.send(found.len());
    progress.close();
    found
}

// when the user clicks "Index"
let progress = Chan<int>(64);
let job = spawn indexFiles(root, progress);

// every frame
loop {
    let n = progress.tryRecv();
    if n == null { break; }
    ed.indexed = n;
}
gui.progressBar(f32(ed.indexed) / f32(expected), "{ed.indexed} files");
if job.done() {
    let files = await job;                    // finished: this doesn't wait
    // ... turn files into a Msg and update ...
}
```

Keep the task in a scope that lives as long as the work (the window
loop's, not one frame's): a task that is never awaited is cancelled when
the scope that spawned it ends. `job.cancel()` stops it early, for a
Cancel button.

### Testing the interface

Because the interface is a function of the model, tests don't need a
window: script the mouse and keyboard (`gui.mouseMove`, `mouseDown`,
`typeText`), run a few frames, and check the model or render the frame on
the CPU and compare a checksum. The to-do list in
[User interfaces](User-Interfaces.md#a-complete-program) is tested this
way in CI.

## Patterns to avoid

| Pattern | Why it fights Bismuth | Instead |
|---|---|---|
| `Shared<T>` for everything, as if it were a garbage-collected reference | reference counting everywhere, cycles that leak, and objects that tasks may not write through | one owner, with handles or indices for the rest; `Shared` only for real shared ownership |
| Deep inheritance trees | one base per struct, and virtual methods only from the family's first struct | a shallow base with hooks, plus composition and enums |
| Getters and setters | fields are already the interface, and `priv` hides what shouldn't be touched | public fields, or methods that keep an invariant |
| Global mutable state | can't be shared with tasks safely, hard to test | a context struct passed by `ref`, or an owner task |
| Stringly-typed errors and states (`"not found"`, `state == "paused"`) | the compiler can't check them, and they're easy to misspell | enums, matched exhaustively |
| `.expect()` on input you don't control | a crash where an error value was wanted | `?`, `.or(...)`, or `match` |
| Long work in a frame or a request handler | the frame stalls; the connection's task is tied up | `spawn` it, and report back over a `Chan` |
| Locking around I/O | other tasks wait on the network too | lock only around the state change; copy what you need out |

## Next

- [Inheritance and components](Inheritance-and-Components.md): the
  component pattern in full
- [Memory management](Memory-Management.md): ownership, `Shared`, `Weak` and
  arenas from scratch
- [Concurrency](Concurrency.md): tasks, `parallel for` and channels
- [Networking](Networking.md) and [User interfaces](User-Interfaces.md): the
  libraries the server and GUI examples use
