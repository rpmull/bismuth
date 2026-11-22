# Memory management

This tutorial explains how a Bismuth program uses memory: where your values
live, when they go away, how to share them, and how to avoid the few
mistakes that are still possible. It assumes no background in C, C++, Rust
or "smart pointers". If you've only used languages like Python, JavaScript,
Java or C#, you're exactly who it's for.

Every program on this page runs with `bic run`, and the output shown under
each one is what it prints.

- [1. What "memory management" means](#1-what-memory-management-means)
- [2. The one rule: every value has an owner](#2-the-one-rule-every-value-has-an-owner)
- [3. The stack and the heap](#3-the-stack-and-the-heap)
- [4. Assignment makes a copy](#4-assignment-makes-a-copy)
- [5. Lending values to functions: copy, `view` and `ref`](#5-lending-values-to-functions-copy-view-and-ref)
- [6. Returning values](#6-returning-values)
- [7. Sharing one object: `new` and `Shared`](#7-sharing-one-object-new-and-shared)
- [8. Loops of references, and `Weak`](#8-loops-of-references-and-weak)
- [9. Cleaning up: `drop` and `defer`](#9-cleaning-up-drop-and-defer)
- [10. Arenas: memory you free all at once](#10-arenas-memory-you-free-all-at-once)
- [11. Memory and threads](#11-memory-and-threads)
- [12. Raw memory, inside `unsafe`](#12-raw-memory-inside-unsafe)
- [13. What Bismuth protects you from](#13-what-bismuth-protects-you-from)
- [14. Choosing the right tool](#14-choosing-the-right-tool)
- [15. Exercises](#15-exercises)
- [Glossary](#glossary)

## 1. What "memory management" means

Every value your program works with (a number, a player's name, a list of
enemies) has to be stored somewhere in the computer's memory. Memory is
finite, so when a value is no longer needed, its memory must be handed back
so it can be reused. **Memory management is the question of who hands it
back, and when.**

Languages answer that question in roughly three ways:

| Approach | Used by | How it works | The catch |
|---|---|---|---|
| **Manual** | C | You ask for memory (`malloc`) and give it back yourself (`free`). | Forget to free and memory leaks away. Free too early and the program reads garbage or crashes. Free twice and it corrupts itself. These are the classic sources of crashes and security holes. |
| **Garbage collection** | Java, C#, Go, Python, JavaScript | A part of the runtime, the *garbage collector*, periodically pauses to find values nothing can reach any more, and frees them. | Easy to use, but you don't control when collection happens. In a game, a pause of a few milliseconds is a visible stutter. |
| **Ownership** | Bismuth (and C++, Rust, Swift in their own ways) | Each value belongs to a variable, and is freed the moment that variable goes away. Values that must be shared are counted, and freed when the count reaches zero. | You need to understand a few rules. That's what this page is for. |

Bismuth's goal is to feel almost as easy as a garbage-collected language,
with no pauses, and without ever making you call `free` yourself in
normal code.

## 2. The one rule: every value has an owner

**Every value belongs to exactly one owner: a variable, a struct field, a
list element, or a function parameter. When the owner goes away, the value
is freed.**

A variable goes away at the end of the *scope* it was declared in. A scope
is a pair of braces `{ ... }`: a function body, a loop body, an `if`
block, or just a bare block you write to group things.

To watch this happen, we'll give a struct a method named `drop`. Bismuth
calls `drop` automatically, right before a value is freed. (Section 9
explains `drop` properly; for now it just prints.)

```bismuth
struct Noisy {
    str name;
}

impl Noisy {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

fn main() {
    print("start");
    let a = Noisy { name: "a" };
    {
        let b = Noisy { name: "b" };
        print("inner block ends");
    }
    print("after inner block");
    let c = Noisy { name: "c" };
    print("end of main");
}
```

```
start
inner block ends
  [freed b]
after inner block
end of main
  [freed c]
  [freed a]
```

Notice three things:

1. `b` was freed as soon as its block closed, not at the end of the
   program.
2. At the end of `main`, values are freed in the **reverse** order they
   were created: `c` before `a`. Things created later may depend on things
   created earlier, so they're cleaned up first.
3. We never wrote anything to free them. There's no `free`, no `delete`,
   and no garbage collector deciding later.

When a struct is freed, its fields are freed with it. When a `List` is
freed, every element in it is freed. So freeing one owner can free a whole
tree of values, automatically and immediately.

## 3. The stack and the heap

You'll hear two words for where memory comes from. You don't have to
choose between them in Bismuth, but knowing the picture helps.

- **The stack** is each function's scratch space. When a function starts,
  it gets a block of memory for its local variables; when it returns, the
  whole block is released at once. It's extremely fast, but a value on the
  stack must have a size known in advance and can't outlive its function.
- **The heap** is a large pool of memory for everything else: things that
  grow (a list you keep adding to), things whose size isn't known in
  advance (a string read from a file), and things that must outlive the
  function that made them.

In Bismuth:

| Value | Where it lives |
|---|---|
| numbers, `bool`, `char`, vectors (`vec3`), plain structs | on the stack, or inside whatever contains them |
| the elements of a `List`, the entries of a `Map`, the text of a `str` | on the heap, in a buffer **owned** by the `List`, `Map` or `str` value |
| an object made with `new` (section 7) | on the heap, shared |

The important part is the word *owned*. A `List` variable is a small value
on the stack that owns a buffer on the heap. When the variable goes away,
it frees its buffer. So heap memory follows the same one-owner rule as
everything else.

## 4. Assignment makes a copy

In Bismuth, assigning a value to another variable gives you a **separate
copy**. Changing one doesn't affect the other:

```bismuth
struct Point { int x; int y; }

fn main() {
    let p = Point { x: 1, y: 2 };
    var q = p;              // q is a copy of p
    q.x = 99;
    print("p.x {p.x}, q.x {q.x}");

    let List<int> xs = [1, 2, 3];
    var ys = xs;            // ys is a copy of the whole list
    ref ys.push(4);
    print("xs {xs}, ys {ys}");
}
```

```
p.x 1, q.x 99
xs [1, 2, 3], ys [1, 2, 3, 4]
```

If you've used Python, JavaScript or Java, this may surprise you: there,
`ys = xs` makes both names refer to the *same* list, and pushing through
one shows up in the other. Bismuth copies instead, so **a variable you own
can never be changed behind your back**. When you do want two names for one
object, you ask for it explicitly (section 7).

Copies have a cost proportional to their size: copying a `vec3` is
trivial, copying a list of a million elements is not. Two things keep this
cheap in practice:

- **Strings are shared, not copied.** A `str` can never be changed once
  made, so copying one just shares the same text and bumps a counter.
- **Functions can borrow instead of copy**, which is the next section.

## 5. Lending values to functions: copy, `view` and `ref`

When you call a function, there are three ways to hand it a value. The
function's parameter list says which one it wants.

| Parameter | What the function gets | Can it change your value? | Call site |
|---|---|---|---|
| `Player p` | its own **copy** | no (it can change its copy) | `f(player)` |
| `view Player p` | a **read-only look** at your value, no copy | no | `f(player)` |
| `ref Player p` | **access to your actual value** | yes | `f(ref player)` |

```bismuth
struct Player { str name; int hp = 50; }

fn healedCopy(Player p, int n) : Player {   // works on its own copy
    p.hp += n;
    p
}

fn describe(view Player p) : str {           // looks, without copying
    "{p.name} has {p.hp} hp"
}

fn heal(ref Player p, int n) {               // changes the caller's player
    p.hp += n;
}

fn main() {
    var player = Player { name: "ryan" };

    let preview = healedCopy(player, 10);
    print("preview: {describe(preview)}");
    print("player:  {describe(player)}");

    heal(ref player, 10);
    print("after heal: {describe(player)}");
}
```

```
preview: ryan has 60 hp
player:  ryan has 50 hp
after heal: ryan has 60 hp
```

Why the call site has to say `ref` too: when you read `heal(ref player,
10)`, you can see that `player` might change without looking up `heal`.
Leave the `ref` off and the compiler stops you:

```
error: parameter p takes a reference: pass `ref player`
```

Methods follow the same rule. A method that changes its struct is
declared with `ref self` and called as `ref player.takeHit(5);`.

**Which to choose?**

- Small values (numbers, vectors, small structs): just copy. It's as fast
  as anything else.
- Big values you only need to read: `view`. The compiler warns when you
  copy something large:

  ```
  warning: parameter b copies 128 bytes; consider `view Big b`
  ```

- Values the function must change: `ref`.

**`view` and `ref` only last for the call.** You can't store one in a
struct field, keep it in a variable, or return it from the function. That
restriction is what makes them safe: a reference can never outlive the
value it refers to, so it can never point at memory that has already been
freed. (In C, that mistake is called a *dangling pointer*, and it's one of
the most common causes of crashes.)

## 6. Returning values

Returning a value hands it to the caller. Nothing is copied and nothing is
freed twice: the value simply changes owner.

```bismuth
struct Noisy { str name; }

impl Noisy {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

fn make(str name) : Noisy { Noisy { name: name } }

fn main() {
    let c = make("c");
    print("main has {c.name}");
}
```

```
main has c
  [freed c]
```

`make` created the value, but it was freed only once, when its new owner
`c` went away at the end of `main`. You can return lists, maps, strings and
large structs freely. This is the normal way to produce values in
Bismuth.

## 7. Sharing one object: `new` and `Shared`

Copies keep things simple, but sometimes you really need several places to
refer to **the same** object. Say two turrets are both aiming at the same
enemy, and damage done by one should be visible to the other.

Here's what happens if we use plain structs:

```bismuth
struct Enemy { str name; int hp; }
struct Turret { Enemy target; }

fn main() {
    let boss = Enemy { name: "boss", hp: 100 };
    var t1 = Turret { target: boss };
    var t2 = Turret { target: boss };
    t1.target.hp -= 30;
    print("t1 sees {t1.target.hp}, t2 sees {t2.target.hp}, boss has {boss.hp}");
}
```

```
t1 sees 70, t2 sees 100, boss has 100
```

Each turret got its own copy of the boss, so there are now three bosses.
That's not what we meant.

### `new` makes a shared object

Writing `new` in front of a struct literal puts the object on the heap and
gives you a **`Shared`** handle to it, written `Shared<Enemy>`. A `Shared` is a *handle*:
a small value that refers to the object rather than containing it. Copying
a `Shared` handle copies the handle, so both copies refer to the same object.

```bismuth
struct Enemy { str name; int hp; }
struct Turret { Shared<Enemy> target; }

fn main() {
    var boss = new Enemy { name: "boss", hp: 100 };   // boss is a Shared<Enemy>
    var t1 = Turret { target: boss };
    var t2 = Turret { target: boss };
    t1.target.hp -= 30;
    print("t1 sees {t1.target.hp}, t2 sees {t2.target.hp}, boss has {boss.hp}");
}
```

```
t1 sees 70, t2 sees 70, boss has 70
```

One boss, three handles to it. You use a `Shared` handle exactly like the object
itself (`boss.hp`), with no special syntax for following the handle.

### How `Shared` works: reference counting

**A `Shared` object is reference counted.** It keeps a count of
how many handles point at it:

- `new` creates the object with a count of 1.
- Copying a handle (assigning it, storing it in a field, passing it to a
  function) adds 1.
- When a handle goes away (its owner is freed, or it's overwritten), the
  count goes down by 1.
- **When the count reaches 0, nobody can reach the object any more, so it's
  freed immediately.**

You can watch the count with `refCount()`:

```bismuth
struct Enemy { str name; int hp; }

impl Enemy {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

struct Turret { Shared<Enemy>? target = null; }

fn main() {
    var boss = new Enemy { name: "boss", hp: 100 };
    print("after new:        {boss.refCount()}");
    var t1 = Turret { target: boss };
    var t2 = Turret { target: boss };
    print("two turrets aim:  {boss.refCount()}");
    t1.target = null;
    print("t1 stops aiming:  {boss.refCount()}");
    print("end of main");
}
```

```
after new:        1
two turrets aim:  3
t1 stops aiming:  2
end of main
  [freed boss]
```

At the end of `main`, `t2` and `boss` go away, the count drops to 0, and
the boss is freed. It happens at a predictable moment, the instant the last
handle disappears, not whenever a garbage collector gets round to it.

### Handles that may be empty: `Shared<T>?`

A plain `Shared<Enemy>` always refers to an enemy. When "no enemy" is a valid
state, as for a turret with no target, use `Shared<Enemy>?` (the `?` means
"or null"). The compiler then makes you check before using it:

```bismuth
print("t1 target hp: {t1.target?.hp ?? -1}");   // ?. and ?? handle the null case

if t2.target != null {                           // the check narrows the field
    print("t2 is aiming at {t2.target.name}");   // checked, so safe to use
}
```

A check narrows a variable, or a field of a local variable or copy
parameter, for as long as nothing in the checked code can change it (no
assignment to it, no `ref` pass or `ref` method call on it, and no lambda
that assigns it). A field reached through a `Shared` handle or a `ref`/`view`
parameter isn't narrowed, because code elsewhere could change it in
between; copy it into a local first: `let target = boss.target;`.

### Rules worth knowing

- **Changing a shared object needs a `var` handle.** With
  `let boss = new Enemy { ... }`, the line `boss.hp -= 30` is rejected.
- **Anyone holding a handle can change the object.** A function that
  receives a `Shared<Enemy>` can change the enemy without `ref` at the call
  site, because what was copied was the handle, not the enemy. The `ref`
  marker protects your *variables*; a shared object is, by design, shared.
  Use `Shared` deliberately, for things that really are shared.
- **It's cheap.** A handle is one machine word. The count updates are plain
  additions while your program has one thread (section 11).
- **A handle to a derived struct is a handle to its base.** With
  `struct Boss : Enemy`, a `Shared<Boss>` converts to a `Shared<Enemy>`
  (when `Enemy` has `virtual` methods), so one `List<Shared<Enemy>>` can
  hold every kind, and the last handle to go drops the object as the
  `Boss` it is. See [Inheritance and components](Inheritance-and-Components.md).

## 8. Loops of references, and `Weak`

Reference counting has one blind spot. If two objects hold handles to
**each other**, each keeps the other's count above zero. Even when nothing
else can reach them, neither count ever hits 0, so neither is ever freed.
That's a **memory leak**.

```bismuth
struct Person {
    str name;
    Shared<Person>? friend = null;
}

impl Person {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

fn makeFriends() {
    var ann = new Person { name: "ann" };
    var bob = new Person { name: "bob" };
    ann.friend = bob;
    bob.friend = ann;
    print("counts: ann {ann.refCount()}, bob {bob.refCount()}");
}

fn main() {
    makeFriends();
    print("after makeFriends: nothing was freed");
}
```

```
counts: ann 2, bob 2
after makeFriends: nothing was freed
```

When `makeFriends` returns, the variables `ann` and `bob` go away and each
count drops from 2 to 1. But each person still holds the other, so the
counts stay at 1 forever. No `[freed ...]` line ever appears. A loop like
this is called a **reference cycle**.

### `Weak` handles don't count

The fix is a second kind of handle, **`Weak`**, which refers to an object
*without* adding to its count. Make one with `.weak()`. Because a weak
handle doesn't keep the object alive, the object might be gone when you
look, so `.get()` gives you back a `Shared<T>?` that is null if it was freed.

The usual pattern is a tree: parents own their children with `Shared`, and
children point back at their parent with `Weak`.

```bismuth
struct Parent {
    str name;
    List<Shared<Child>> kids;
}

impl Parent {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

struct Child {
    str name;
    Weak<Parent>? parent = null;
}

impl Child {
    fn drop(ref self) { print("  [freed {self.name}]"); }
}

fn family() {
    var mum = new Parent { name: "mum", kids: List<Shared<Child>>() };
    var kid = new Child { name: "kid", parent: mum.weak() };
    ref mum.kids.push(kid);
    print("counts: mum {mum.refCount()}, kid {kid.refCount()}");
    print("kid's parent is {kid.parent?.get()?.name ?? "gone"}");
}

fn main() {
    family();
    print("after family()");
}
```

```
counts: mum 1, kid 2
kid's parent is mum
  [freed mum]
  [freed kid]
after family()
```

`mum`'s count stays at 1 because the child's back-pointer is weak. When
`family` returns, `mum` reaches 0 and is freed, which frees her list of
kids, which brings the kid to 0 too.

And when the object behind a weak handle is gone, `get()` says so instead
of handing you freed memory:

```bismuth
struct Node { str name; }

fn main() {
    var Weak<Node>? w = null;
    {
        let n = new Node { name: "temp" };
        w = n.weak();
        print("inside:  {w?.get()?.name ?? "gone"}");
    }
    print("outside: {w?.get()?.name ?? "gone"}");
}
```

```
inside:  temp
outside: gone
```

**Rule of thumb:** handles that point "down" or "forward" (owner to the
things it owns) are `Shared`. Handles that point "back" or "up" (child to
parent, `prev` in a doubly linked list, an observer to what it observes)
are `Weak`.

## 9. Cleaning up: `drop` and `defer`

Memory isn't the only thing that needs giving back. Open files, network
connections and GPU resources must be closed too. Bismuth gives you two
tools.

### `drop`: cleanup that belongs to a type

A method named `drop(ref self)` runs automatically just before a value of
that type is freed, whenever and however that happens. It's how a type
cleans up after itself. The standard library's file, socket and window
types use it so that forgetting to close one doesn't leak it.

A type with a `drop` method can't be copied casually, because two copies
would both run the cleanup (closing the same file twice, for example).
Copying one is a compile error unless the type also says how to copy
itself, with a `clone` method:

```
error: cannot copy a value of type Noisy: it defines drop but not clone (pass it by ref/view instead)
```

```bismuth
struct Noisy { str name; }

impl Noisy {
    fn drop(ref self) { print("  [freed {self.name}]"); }
    fn clone(view self) : Noisy { Noisy { name: "{self.name}-copy" } }
}

fn keep(Noisy n) { print("  function got {n.name}"); }

fn main() {
    let a = Noisy { name: "a" };
    keep(a);                          // the parameter is a clone
    print("back in main");
}
```

```
  function got a-copy
  [freed a-copy]
back in main
  [freed a]
```

### `defer`: cleanup that belongs to a scope

`defer` schedules a statement to run when the current scope ends, **on
every path out of it**: falling off the end, `return`, `break`, or an
error passed up with `?`. Write it right after acquiring something, and
you can't forget to release it.

```bismuth
import std.io.fs;

fn firstLine(str path) : str ! fs.IoError {
    var f = fs.open(path)?;
    defer ref f.close();               // runs however we leave this function
    let text = ref f.readAll()?;         // ? applies to the ref call
    text.lines().first() ?? ""
}
```

If the scope has several `defer`s, they run in reverse order, just like
values being freed.

## 10. Arenas: memory you free all at once

Games create huge numbers of short-lived values: particles, collision
pairs, path-finding nodes, all thrown away at the end of the frame. Freeing
them one by one is wasted work. An **arena** is a block of memory you
allocate from quickly and then wipe clean in one step, like a whiteboard.

```bismuth
struct Particle { vec3 pos; f32 life; }

fn main() {
    let frame = Arena(64.kb);         // reserve 64 KB up front
    defer frame.free();               // give it back when main ends

    for f in 0..3 {
        var ps = frame.alloc<Particle>(100);   // 100 zeroed particles
        for p in ref ps { p.life = 1.0; }
        print("frame {f}: {ps.len()} particles, {frame.used()} of {frame.capacity()} bytes used");
        frame.reset();                // wipe the whiteboard: O(1), no per-particle work
    }
}
```

```
frame 0: 100 particles, 1600 of 65536 bytes used
frame 1: 100 particles, 1600 of 65536 bytes used
frame 2: 100 particles, 1600 of 65536 bytes used
```

`alloc<T>(n)` returns an `ArenaSlice<T>`: `n` values of type `T`, side by
side, starting at zero. It indexes, loops and has `len()` like a `Slice<T>`,
and the other `Slice` methods (`filter`, `map`, ...) are reached through
`asSlice()`; `asMutSlice()` gives a `MutSlice` for `sortInPlace` and friends. `reset()` makes all the arena's memory available again instantly,
and `free()` gives the whole block back.

Arenas trade some flexibility for speed, so they come with rules:

- **Plain data only.** A type that needs cleanup when freed (one with a
  `str`, `List`, `Shared` or `drop` inside) can't live in an arena, because
  `reset()` doesn't run anyone's cleanup. `alloc` stops the program with a
  message naming the type if you try.
- **Fixed size.** An arena doesn't grow. Asking for more than it has left
  stops the program with an "out of memory" message saying how much was
  needed. Size it for your worst frame.
- **Slices end at `reset()` and `free()`.** After a `reset()`, the next
  `alloc` hands the same bytes out again, and after `free()` they no longer
  belong to the program. So every `ArenaSlice` remembers which "generation"
  of its arena it came from, and each access checks it. Using a slice from
  before a `reset()` or `free()` stops the program instead of reading
  someone else's data:

  ```bismuth
  struct Particle { vec3 pos; f32 life; }

  fn main() {
      let frame = Arena(1.kb);
      defer frame.free();
      var old = frame.alloc<Particle>(1);
      old[0].life = 1.0;
      frame.reset();
      var fresh = frame.alloc<Particle>(1);
      fresh[0].life = 42.0;
      print("the old slice now reads {old[0].life}");
  }
  ```

  ```
  panic: arena slice used after reset/free
  ```

  `slice.live()` tells you whether a slice is still valid. The check costs
  a load and a compare per access, only on arena slices (ordinary `Slice`
  and `List` access is unchanged), and `--unchecked` builds leave it out
  like bounds checks. One way around it remains: `slice.asSlice()` (or
  `asMutSlice()`) gives a plain view that isn't checked again, so don't
  keep one past the `reset()`.

## 11. Memory and threads

When work runs on several threads at once (see [Concurrency](Concurrency.md)),
two threads changing the same memory at the same moment can lose updates.
This is called a **data race**. Bismuth's defaults avoid it:

- **Copies are safe.** A spawned task or a `parallel for` iteration that
  gets its own copy can do anything with it.
- **`parallel for` is checked.** Each iteration may only write to its own
  element. Writing to anything shared, including through a `Shared` handle, is a
  compile error:

  ```
  error: parallel for: iterations may only write to their own element; score is shared (use reduce, Atomic<T>, Mutex<T> or Chan<T>)
  ```

- **Reference counts are thread-safe.** While a program has one thread,
  counts use plain additions. When it starts a second thread, they switch
  to atomic operations, so handles can be copied and dropped from any
  thread.

- **Tasks can't write through a shared object.** A task started with
  `spawn`, like a `parallel for` body, can be given a `Shared` handle and read the
  object, but writing to it would race with the other threads holding a
  handle. The compiler follows the task's code, including every function it
  calls, and rejects the write:

```bismuth
struct Score { int points; }

fn bumpMany(Shared<Score> s, int n) { for i in 0..n { s.points += 1; } }

fn main() {
    var score = new Score { points: 0 };
    let a = spawn bumpMany(score, 1_000_000);
    let b = spawn bumpMany(score, 1_000_000);
    await a;
    await b;
    print("points {score.points}");
}
```

```
error: spawn bumpMany: the task writes to the Score behind a Shared handle that other threads also hold (in bumpMany, main.bi:3); share writable state through Mutex<T>, Atomic<T> or Chan<T>, or give the task its own copy
```

  The check looks at every `Shared` reachable from what the task is given
  (arguments, fields, lists of handles, a `parallel for`'s captured
  variables) and at every write through a `Shared` handle in the code the task runs.
  A task that receives a function value and calls it is rejected too when
  it also gets a `Shared` handle, since the function could write through it. Objects
  a task creates with `new` itself are its own to change. Two things it
  doesn't see: what a closure handed to a task captures, and the spawning
  code writing to an object while a task reads it; keep shared objects
  read-only while tasks run.

Share changing state between tasks through the types made for it instead:
`Mutex<T>` (one thread at a time), `Atomic<T>` (single numbers) or
`Chan<T>` (send values from one task to another).

```bismuth
struct Score { int points; }

fn bumpMany(Mutex<Score> s, int n) {
    for i in 0..n { s.lock(sc => { sc.points += 1; }); }
}

fn main() {
    let score = Mutex<Score>(Score { points: 0 });
    let a = spawn bumpMany(score, 200_000);
    let b = spawn bumpMany(score, 200_000);
    await a;
    await b;
    print("points {score.get().points}");
}
```

```
points 400000
```

A `Mutex`, `Atomic` or `Chan` is itself a handle: copies share the same
underlying object, so pass them to tasks by value, as above.

## 12. Raw memory, inside `unsafe`

Everything so far is *safe* Bismuth. For the rare cases that need it,
calling C libraries or building a new kind of container, Bismuth also has
C-style raw memory: pointers (`*T`), addresses, manual allocation and
freeing. All of it is only allowed inside an `unsafe { }` block, so every
place where a mistake could corrupt memory is marked in the source.

```bismuth
fn main() {
    var int x = 5;
    unsafe {
        let p = mem.addr(x);            // a *int: the address of x
        p[0] = 7;                       // write through the pointer
        let buf = mem.alloc<int>(4);    // 4 ints on the heap, freed by hand
        defer mem.free(buf);
        for i in 0..4 { buf[i] = i * 10; }
        let third = mem.offset(buf, 2); // the address two ints further on
        print("x {x}, third {third[0]}");
    }
}
```

```
x 7, third 20
```

Inside `unsafe`, the compiler trusts you: nothing stops you from freeing
twice or reading past the end. The standard library's `List`, `Map` and
`LinkedList` are written this way, carefully, so that you don't have to.
Most programs never contain the word `unsafe`.

## 13. What Bismuth protects you from

The classic memory bugs, and where each stands in safe Bismuth:

| Bug | What it is | In Bismuth |
|---|---|---|
| **Use after free** | using memory that has already been given back | Prevented: references can't outlive their value, `Weak` handles report null, and arena slices used after `reset()`/`free()` stop the program (section 10). *Exception:* a plain `Slice` view taken with `asSlice()` and kept past the `reset()`, and `--unchecked` builds. |
| **Double free** | giving the same memory back twice | Prevented: each value has one owner; shared objects are freed once, when the count hits 0; types with `drop` can't be copied without `clone`. |
| **Memory leak** | memory never given back | Prevented for owned values. *Possible* with `Shared` cycles (use `Weak`), or an arena you never `free()`. |
| **Out-of-bounds access** | reading past the end of a list | Caught at run time: `panic: index 10 out of range for length 3`. (`--unchecked` builds remove this check.) |
| **Null pointer** | using a pointer that points at nothing | Prevented at compile time: only `T?` types can be null, and they must be checked. |
| **Data race** | two threads changing the same memory at once | Prevented for plain variables, and for writes through a `Shared` handle from a spawned task or a `parallel for` body, including in the functions they call (section 11). *Not caught:* writes made by a closure handed to a task, or by the spawning side while a task reads. |
| **GC pause** | the program freezing while memory is collected | Doesn't happen: there's no garbage collector. |

## 14. Choosing the right tool

Go down the list and take the first one that fits:

1. **A plain value**, owned by a variable, field or list. This is the
   default, and the right answer most of the time: numbers, structs,
   `List`, `Map`, `str`.
2. **`view` or `ref` parameters**, when a function needs to read or change
   a value someone else owns.
3. **`Shared<T>` (made with `new`)**, when several places must share one object
   and see each other's changes: game entities referenced from several
   systems, nodes in a graph or tree, a shared resource.
4. **`Weak<T>`**, for references that point back towards an owner, so that
   shared objects don't keep each other alive forever.
5. **An `Arena`**, for large numbers of short-lived plain values that die
   together, such as per-frame data.
6. **`Mutex<T>`, `Atomic<T>` or `Chan<T>`**, for anything that changes and
   is shared between tasks or threads.
7. **Raw pointers in `unsafe`**, only for C libraries or low-level
   containers.

## 15. Exercises

**1. Predict the output.** Work out the order of the lines before running
it.

```bismuth
struct Noisy { str name; }

impl Noisy {
    fn drop(ref self) { print("freed {self.name}"); }
}

fn main() {
    let a = Noisy { name: "a" };
    for i in 0..2 {
        let b = Noisy { name: "b{i}" };
    }
    let c = Noisy { name: "c" };
    print("done");
}
```

<details>
<summary>Answer</summary>

```
freed b0
freed b1
done
freed c
freed a
```

Each `b` is freed at the end of its own loop iteration; `c` and `a` at the
end of `main`, in reverse order.
</details>

**2. Fix the leak.** This doubly linked list never frees its nodes. Change
one line so that it does.

```bismuth
struct Link {
    str name;
    Shared<Link>? next = null;
    Shared<Link>? prev = null;
}

impl Link {
    fn drop(ref self) { print("freed {self.name}"); }
}

fn build() {
    var first = new Link { name: "first" };
    var second = new Link { name: "second", prev: first };
    first.next = second;
}

fn main() {
    build();
    print("built and dropped");
}
```

<details>
<summary>Answer</summary>

`prev` points backwards, so it should be weak: change the field to
`Weak<Link>? prev = null;` and build the node with `prev: first.weak()`.
Now `first` is held only by the variable, and is freed when `build`
returns, which frees `second`:

```
freed first
freed second
built and dropped
```
</details>

**3. Choose the parameter.** For each function, pick a copy, `view` or
`ref` parameter: (a) `fn totalWeight(... List<Item> items) : int` that
adds up weights; (b) `fn addItem(... List<Item> items, Item it)` that
pushes onto the caller's list; (c) `fn withoutBroken(... List<Item> items)
: List<Item>` that removes broken items and returns the result, leaving
the caller's list alone.

<details>
<summary>Answer</summary>

(a) `view`: it only reads, and the list could be big. (b) `ref`: it must
change the caller's list (called as `addItem(ref items, it)`). (c) a plain
copy: the function needs its own list to change and return, and the caller
must keep theirs.
</details>

## Glossary

| Term | Meaning |
|---|---|
| **Allocate / free** | take memory for a value / give it back |
| **Arena** | a block of memory you allocate from quickly and wipe in one step |
| **Data race** | two threads changing the same memory at once, so updates get lost |
| **Dangling pointer** | a reference to memory that has already been freed |
| **`defer`** | run a statement when the current scope ends, on every path |
| **`drop`** | a method Bismuth calls automatically just before a value is freed |
| **Garbage collector** | a runtime component (not in Bismuth) that finds and frees unreachable memory in periodic pauses |
| **Handle** | a small value that refers to an object instead of containing it, like `Shared<T>` |
| **Heap** | the large pool of memory for values that grow or outlive a function |
| **Leak** | memory that is never freed |
| **Owner** | the variable, field, list or parameter a value belongs to |
| **`Shared<T>`** | a reference-counted handle to a shared object, made with `new` |
| **Reference count** | how many handles point at a shared object; at 0 it's freed |
| **Reference cycle** | shared objects that hold handles to each other, so their counts never reach 0 |
| **Scope** | a `{ ... }` block; variables declared in it are freed when it ends |
| **Stack** | each function's scratch memory, released when the function returns |
| **`unsafe`** | a block where raw pointers are allowed and the compiler stops checking memory safety |
| **`view` / `ref`** | a read-only / changeable reference to a value, for the length of a call |
| **`Weak<T>`** | a handle that doesn't keep its object alive; `.get()` returns null once the object is freed |

## Next

- [Language tour](Language-Tour.md): the rest of the language
- [Collections and queries](Collections-and-Queries.md): the containers that own your data
- [Concurrency](Concurrency.md): tasks, `parallel for`, and sharing between threads
