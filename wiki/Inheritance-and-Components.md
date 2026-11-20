# Inheritance and components

Bismuth has single inheritance between structs and virtual methods, sized
for one job above all: the component systems game engines are built on. A
base struct holds what every component has (an entity, an enabled flag)
and declares hooks (`start`, `update`); each script extends it and fills
in the hooks it needs; the engine keeps a list of components and calls the
hooks without knowing which script is which.

What it deliberately leaves out: classes, constructors, `protected`,
multiple inheritance, interfaces, and anything that changes a struct
behind your back. A struct that extends another is still a struct, built
with a literal, copied and printed like any other.

This page walks through it with one program. The rules are in the
[language spec](../docs/spec.md#inheritance-and-virtual-methods); how
calls compile is in the
[compiler internals](../docs/compiler.md#inheritance-and-virtual-methods-check_virtualgo-lower_virtualgo).

- [A base and its hooks](#a-base-and-its-hooks)
- [Extending it](#extending-it)
- [Replacing a hook](#replacing-a-hook)
- [A scene of components](#a-scene-of-components)
- [The whole program](#the-whole-program)
- [Finding a component: `is` and `as`](#finding-a-component-is-and-as)
- [Cleaning up](#cleaning-up)
- [Values and handles](#values-and-handles)
- [Reusing data without virtual methods](#reusing-data-without-virtual-methods)
- [What it costs](#what-it-costs)
- [Errors you'll meet](#errors-youll-meet)
- [Coming from Unity, Godot or C#](#coming-from-unity-godot-or-c)
- [When to use something else](#when-to-use-something-else)

## A base and its hooks

```bismuth
struct Component {
    int  entity;
    bool started = false;

    virtual fn start(ref self) { }
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;      // required: every component names itself

    // not virtual: the same for every component, and it calls the hooks
    fn tick(ref self, f32 dt) {
        if !self.started {
            ref self.start();
            self.started = true;
        }
        ref self.update(dt);
    }
}
```

- Methods can be written in the struct's body, as here, or in an
  `impl Component { ... }` block; both mean the same.
- **`virtual fn`** marks a hook: a method the structs extending this one
  may replace. `start` and `update` have empty defaults, so a component
  only writes the ones it uses.
- **A `virtual fn` ending in `;`** has no body: it is *required*. `name`
  must be given by every component, and `Component` itself can't be built
  (`Component { entity: 1 }` is an error) because it has none.
- **`tick` is an ordinary method.** It isn't virtual, so nobody replaces
  it, but the hooks it calls run the component's own versions. This is
  the "template method" pattern: the base fixes the order, the
  components fill in the steps.

## Extending it

```bismuth
struct Health : Component {
    int hp = 100;
    fn name(view self) : str { "health" }
    fn hit(ref self, int dmg) { self.hp -= dmg; }
}
```

`Health` starts with all of `Component`'s fields and methods, then adds
its own. Its literal names the base's fields too, with their defaults
filled in as usual:

```bismuth
var h = Health { entity: 1 };          // started = false, hp = 100
ref h.tick(0.5);                       // Component's tick, on a Health
print("{h.entity} {h.hp}");
```

A `Health` can be passed wherever a `Component` is expected by `view` or
`ref`: `fn show(view Component c)` takes it as it is, with no copy,
because a `Health` begins with a `Component`.

## Replacing a hook

```bismuth
struct Poison : Component {
    int ticks = 3;
    fn name(view self) : str { "poison" }
    fn start(ref self) { print("poison takes hold of {self.entity}"); }
    fn update(ref self, f32 dt) {
        if self.ticks > 0 {
            self.ticks -= 1;
            print("  poison ticks, {self.ticks} left");
        }
    }
}
```

There's no `override` keyword. A method with the name of a virtual one
replaces it, and the compiler checks that it fits: same receiver
(`ref self`), same parameters, same result. Get one wrong and you're told
what differs:

```
Poison.update does not match Component.update: parameter dt is f64, not f32
```

Writing a method with the name of a base method that *isn't* virtual is
also an error, so a component can't silently hide a method of its base.

Levels stack. A struct can extend one that extends another, and
`super.update(dt)` calls the version of the struct above, with no
dispatch:

```bismuth
struct Spinner : Component {
    f32 angle = 0.0;
    f32 speed = 90.0;
    fn name(view self) : str { "spinner" }
    fn update(ref self, f32 dt) { self.angle += self.speed * dt; }
}

// a spinner that turns twice as fast: it keeps Spinner's name
struct Turbo : Spinner {
    int frames = 0;
    fn update(ref self, f32 dt) {
        ref super.update(dt * 2.0);
        self.frames += 1;
    }
}
```

## A scene of components

Components of different kinds have different sizes, so a list of them
holds *handles*: `Shared<Component>`. `new Turbo { ... }` makes a
`Shared<Turbo>`, which converts to a `Shared<Component>` by itself:

```bismuth
var List<Shared<Component>> scene = [];
ref scene.push(new Health { entity: 1 });
ref scene.push(new Poison { entity: 1 });
ref scene.push(new Turbo { entity: 2 });

for frame in 0..4 {
    for c in scene { ref c.tick(0.5); }
}
```

Each `tick` calls the `start` and `update` of whatever `c` really is: the
poison prints, the turbo spinner turns, the health does nothing.
[Memory management](Memory-Management.md#7-sharing-one-object-new-and-shared)
explains `Shared` handles from the beginning.

## The whole program

```bismuth
struct Component {
    int  entity;
    bool started = false;

    virtual fn start(ref self) { }
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;      // required: every component names itself

    // not virtual: the same for every component, and it calls the hooks
    fn tick(ref self, f32 dt) {
        if !self.started {
            ref self.start();
            self.started = true;
        }
        ref self.update(dt);
    }
}

struct Health : Component {
    int hp = 100;
    fn name(view self) : str { "health" }
    fn hit(ref self, int dmg) { self.hp -= dmg; }
}

struct Poison : Component {
    int ticks = 3;
    fn name(view self) : str { "poison" }
    fn start(ref self) { print("poison takes hold of {self.entity}"); }
    fn update(ref self, f32 dt) {
        if self.ticks > 0 {
            self.ticks -= 1;
            print("  poison ticks, {self.ticks} left");
        }
    }
}

struct Spinner : Component {
    f32 angle = 0.0;
    f32 speed = 90.0;
    fn name(view self) : str { "spinner" }
    fn update(ref self, f32 dt) { self.angle += self.speed * dt; }
}

// a spinner that turns twice as fast: it keeps Spinner's name
struct Turbo : Spinner {
    int frames = 0;
    fn update(ref self, f32 dt) {
        ref super.update(dt * 2.0);
        self.frames += 1;
    }
}

// the first component of type T (or extending it), like GetComponent<T>()
fn firstOf<T: Component>(view List<Shared<Component>> scene) : Shared<T>? {
    for c in scene {
        let t = c as T;
        if t != null { return t; }
    }
    null
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Health { entity: 1 });
    ref scene.push(new Poison { entity: 1 });
    ref scene.push(new Turbo { entity: 2 });

    for frame in 0..4 {
        for c in scene { ref c.tick(0.5); }
    }

    var h = firstOf<Health>(scene);
    if h != null {
        ref h.hit(30);
        print("health {h.hp}");
    }
    let s = firstOf<Spinner>(scene);
    if s != null { print("{s.name()} at {s.angle:.1} degrees"); }
    for c in scene { print("{c.name()} on {c.entity}: spinner? {c is Spinner}"); }
}
```

```
poison takes hold of 1
  poison ticks, 2 left
  poison ticks, 1 left
  poison ticks, 0 left
health 70
spinner at 360.0 degrees
health on 1: spinner? false
poison on 1: spinner? false
spinner on 2: spinner? true
```

(It is also [`tests/run/wiki_components.bi`](../tests/run/wiki_components.bi),
which CI runs on every platform.)

## Finding a component: `is` and `as`

- **`x is Spinner`** is a `bool`: is the object a `Spinner`, or a struct
  extending it? `x` can be a handle or a struct reached by `view`/`ref`.
  In the program, the `Turbo` answers `true`.
- **`x as Spinner`** turns a `Shared<Component>` (or `Shared<Component>?`)
  into a `Shared<Spinner>?`: the same object when it is one, `null` when
  it isn't. Check it against `null` and use it:

```bismuth
let s = scene[2] as Spinner;
if s != null { print("{s.angle:.1}"); }
```

- **A struct name is a generic bound.** `fn firstOf<T: Component>(...)`
  accepts `Component` and every struct extending it, so `firstOf<Health>`
  works and `firstOf<int>` is an error. With `as T` inside, it is
  `GetComponent<T>()`.

## Cleaning up

A component can define `drop`, like any struct. When the last
`Shared<Component>` to an object goes, the object is dropped as what it
really is: every level's `drop` runs, the most derived first, then all of
its fields (the derived struct's own strings and lists included). There's
no `virtual` to forget on a destructor.

## Values and handles

Inheritance never turns a struct into a smaller one behind your back:

```bismuth
let t = Turbo { entity: 3 };
let Component c = t;          // error: type mismatch: expected Component, got Turbo
show(t);                      // fine: fn show(view Component c) borrows it whole
```

- Passing by `view` or `ref` lends the whole object; virtual calls through
  it run its own methods.
- A base method that takes `self` *by copy* gets a copy of the base part
  only, which is a real `Component` (its virtual calls run `Component`'s
  methods). That's the one place a copy is cut down, and it's written in
  the method's signature.
- Assigning a whole base value through a reference
  (`fn reset(ref Spinner s) { s = Spinner { entity: 0 }; }`, given a
  `Turbo`) replaces the `Spinner` part and leaves it a `Turbo`, with its
  own fields untouched.

## Reusing data without virtual methods

A struct with no virtual methods can be extended too, just to reuse its
fields and methods:

```bismuth
struct Point {
    f32 x;
    f32 y;
    fn sum(view self) : f32 { self.x + self.y }
}

struct Named : Point { str name; }

let n = Named { x: 3.0, y: 4.0, name: "corner" };
print("{n.name}: {n.sum():.1}");      // corner: 7.0
```

Such a family has no vtable at all: `Named` is laid out exactly as
`Point` followed by `name`. Virtual methods have to start in the
family's first struct, so a struct extending `Point` can't add one.

## What it costs

- **8 bytes per object**, the vtable pointer, and only in structs that
  have virtual methods. `sizeof(Component)` includes it.
- **Calls are direct whenever they can be.** The whole program is
  compiled at once, so a call of `update` on a `Health` (or on anything
  nothing extends) is a plain call, inlined if small. When a few kinds of
  struct could be behind a handle, as in the scene loop, the call checks
  which one it is and calls its method directly; only with more than six
  does it go through the vtable.
- **Measured:** 20 million `update` calls over 1000 mixed components run
  in 21 ms, against 107 ms for C's function-pointer tables and 94 ms for
  Rust's `Box<dyn Trait>` (`bench/dispatch.bi`, see
  [Performance](Performance.md)).

## Errors you'll meet

| Message | What to do |
|---|---|
| `cannot build a Component: name is required (declared in Component without a body) and Component doesn't define it` | Build a struct that extends it and defines `name`, or give `name` a body. |
| `X.update does not match Component.update: ...` | Make the parameters, receiver and result match the virtual method exactly. |
| `X.tick replaces Component.tick, which is not virtual` | Rename your method, or mark the base's `virtual fn` if structs should replace it. |
| `field entity is already in Component, which X extends` | A derived struct can't redeclare a base field; use the one it has. |
| `virtual fn f takes view self or ref self, not a copy` | Virtual methods work on the object itself. |
| `X extends Point, which has no virtual methods, so X can't add any` | Declare the virtual method in the family's first struct. |
| `super is only valid in methods of a struct that extends another` | `super` means the struct above; plain structs have none. |
| `as needs a Shared handle (Shared<T> or Shared<T>?)` | Use `as` on a handle; on a struct you hold by `view`/`ref`, test with `is`. |
| `Rc is now called Shared` (warning) | `Rc<T>` was renamed; `bic fmt --fix -w .` rewrites it. |

## Coming from Unity, Godot or C#

| C# / Unity | Bismuth |
|---|---|
| `public abstract class ScriptComponent` | `struct Component { ... }` with a required `virtual fn ...;` |
| `class Spinner : ScriptComponent` | `struct Spinner : Component` |
| `public virtual void OnUpdate(float dt) { }` | `virtual fn update(ref self, f32 dt) { }` |
| `public abstract string Name();` | `virtual fn name(view self) : str;` |
| `public override void OnUpdate(float dt)` | `fn update(ref self, f32 dt)` (checked, no keyword) |
| `base.OnUpdate(dt)` | `ref super.update(dt);` |
| `this.speed` | `self.speed` |
| `List<ScriptComponent>` | `List<Shared<Component>>` |
| `new Spinner()` (constructor) | `new Spinner { entity: 1 }` (a literal; defaults fill the rest) |
| `c is Spinner`, `c as Spinner` | the same: `c is Spinner`, `c as Spinner` (`null` if not) |
| `GetComponent<T>() where T : ScriptComponent` | `fn firstOf<T: Component>(...)` with `as T` |
| `~Spinner()` / `IDisposable` | `fn drop(ref self)`, run at each level |
| `interface IDamageable` | not yet: a base struct, a generic bound, or a function-typed field |

The [C++ guide](Coming-From-CPP.md#inheritance-and-virtual-functions) has
the same mapping from `virtual`, `override` and `dynamic_cast`.

## When to use something else

- **A fixed set of kinds that you `match` on** (shapes, messages, AI
  states): an [`enum` with data](Language-Tour.md#enums-and-match). The
  compiler checks you handled every kind.
- **One function for many unrelated types**:
  [generics](Language-Tour.md#generics); `T: Ord`-style bounds, or a base
  struct as the bound.
- **Behavior picked per object without a type per behavior** (callbacks,
  tuning): a field of function type, `fn(int) : int damage;`.
- **Sharing code between structs that aren't the same kind of thing**:
  composition, a struct field holding the shared part.

Inheritance is the right tool when the things really are one kind, a
component, an entity, a UI widget, and the engine handles them through
their common part.
