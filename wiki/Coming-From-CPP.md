# Bismuth for C++ programmers

If you write C++, most of Bismuth will look familiar: braces, semicolons,
value types, templates-style generics, operator overloading, destructors.
The part that usually looks strange is that **there are no classes**.
Instead of `class`, Bismuth has a `struct` for the data and a separate
`impl` block for the functions that work on it. This is a guide to that
split, and to what Bismuth uses for every part of a C++ class:
constructors, `this`, `const` methods, access control, destructors, copy
constructors, operators, inheritance, virtual functions and templates.

Every Bismuth program on this page runs with `bic run` and prints the
output shown.

- [The short version](#the-short-version)
- [A class, side by side](#a-class-side-by-side)
- [Reasons for the split](#reasons-for-the-split)
- [Constructors](#constructors)
- [`this`, `const` methods and the receiver](#this-const-methods-and-the-receiver)
- [Static members](#static-members)
- [Access control](#access-control)
- [Destructors, copies and moves](#destructors-copies-and-moves)
- [Operator overloading](#operator-overloading)
- [Inheritance and virtual functions](#inheritance-and-virtual-functions)
- [Templates](#templates)
- [More `impl` tricks](#more-impl-tricks)
- [Surprises](#surprises)
- [Cheat sheet](#cheat-sheet)

## The short version

| C++ | Bismuth |
|---|---|
| `class Player { ... };` with fields and methods together | `struct Player { ... }` with fields and methods together (or the methods in `impl Player { ... }`) |
| `this->hp` (or just `hp`) | `self.hp`, always written out |
| `int getHp() const` | `fn getHp(view self) : int` |
| `void takeHit(int)` (non-const) | `fn takeHit(ref self, int dmg)`, called as `ref p.takeHit(5);` |
| `static Player make()` | `fn make() : Player` inside `impl`, called as `Player.make()` |
| constructor | a struct literal `Player { name: "ann" }`, with field defaults, or a static `fn new(...)` |
| `~Player()` | `fn drop(ref self)` |
| copy constructor | `fn clone(view self) : Player` |
| `private:` | `priv`, which means private to the **file** (module); other code in the same file can still use the member |
| `operator+` | `fn opAdd(self, Player o) : Player` |
| `class Spinner : public Component` + `virtual` | `struct Spinner : Component` + `virtual fn`; overriding needs no keyword and is checked |
| `template<typename T>` | `fn f<T>(T x)` / `struct Box<T>`, with `impl<T> Box<T>` |
| header + source file | one `.bi` file; no declarations, no forward declarations |

## A class, side by side

Here's a small C++ class:

```cpp
#include <iostream>
#include <string>
#include <algorithm>

class Player {
public:
    Player(std::string name) : name_(std::move(name)) {}

    bool isAlive() const { return hp_ > 0; }
    int hp() const { return hp_; }
    const std::string& name() const { return name_; }

    void takeHit(int dmg) { hp_ = std::clamp(hp_ - dmg, 0, MAX_HP); }

    static Player guest() { return Player("guest"); }

private:
    static constexpr int MAX_HP = 100;
    std::string name_;
    int hp_ = MAX_HP;
};

int main() {
    Player p("ryan");
    p.takeHit(30);
    std::cout << p.name() << " has " << p.hp() << " hp, alive: " << p.isAlive() << "\n";
    Player g = Player::guest();
    std::cout << g.name() << "\n";
}
```

And the same thing in Bismuth:

```bismuth
const MAX_HP = 100;

struct Player {
    str name;
    int hp = MAX_HP;           // a field default stands in for the constructor's initializer
}

impl Player {
    fn isAlive(view self) : bool { self.hp > 0 }

    fn takeHit(ref self, int dmg) {
        self.hp = clamp(self.hp - dmg, 0, MAX_HP);
    }

    fn guest() : Player { Player { name: "guest" } }   // no self: a static function
}

fn main() {
    var p = Player { name: "ryan" };
    ref p.takeHit(30);                  // `ref` marks a call that changes p
    print("{p.name} has {p.hp} hp, alive: {p.isAlive()}");
    let g = Player.guest();
    print(g.name);
}
```

```
ryan has 70 hp, alive: true
guest
```

What changed:

- **The data and the functions are in two blocks.** `struct Player` lists
  the fields. `impl Player` ("implementation for Player") lists the
  methods. Together they're what C++ calls the class.
- **No getters.** Fields are read directly (`p.hp`, `p.name`). Bismuth
  doesn't need accessors to stay safe, because a caller can only change
  `p` through a `var` binding and a visible `ref`. When you do want to hide
  a field, mark it `priv` (see [Access control](#access-control)).
- **No constructor.** `Player { name: "ryan" }` builds the struct field by
  field, and `hp` takes its default.
- **`self` is a written-out parameter.** It's `this`, made explicit, and
  its kind (`view`, `ref` or a copy) replaces `const`.
- **`ref p.takeHit(30)`.** A method that changes its object has to be
  called with `ref` in front, so you can see mutation at the call site.
- **Types come first** in fields and parameters (`int hp`, `str name`), as
  in C++, but the return type follows the parameters after `:`.

## Reasons for the split

In C++, a class bundles several separate ideas: a memory layout, a set of
functions, access rules, construction and destruction, and (with
`virtual`) a runtime dispatch table. Bismuth keeps them apart:

- A **`struct` is data first.** Its layout is plain, predictable and
  C-compatible (natural alignment, like a C struct), there's no hidden
  vtable pointer unless the struct has `virtual` methods, and you can make
  it `packed` to remove padding. A struct is what you send over the
  network, write to a file or hand to a GPU. Its methods can be written in
  its body, as in C++, and they change nothing about its layout.
- An **`impl` block is only functions.** It adds methods to a type from
  outside its body. You can have several `impl` blocks for one type, put
  them in different files, and even add methods to types you didn't write,
  including built-in ones like `str` (see [More `impl` tricks](#more-impl-tricks)).
- **Dynamic dispatch is opt-in, per method** (`virtual fn`), and calls
  that can't reach an override compile to direct calls (see
  [Inheritance and virtual functions](#inheritance-and-virtual-functions)).

If you've used Rust, Go or Swift extensions, this is the same model. In
C++ terms, think of a plain-old-data `struct` plus free functions whose
first parameter is that struct, with the language letting you call them
as `p.method()`.

## Constructors

There are no constructors. You build a struct with a **struct literal**,
naming every field that has no default:

```bismuth
struct Weapon {
    str  name;
    int  damage;
    f32  range = 1.5;      // optional in the literal
    bool twoHanded = false;
}

impl Weapon {
    // the convention for a "constructor" with logic is a static fn named new
    fn new(str name, int damage) : Weapon {
        Weapon { name: name, damage: damage, twoHanded: damage > 50 }
    }
}

fn main() {
    let dagger = Weapon { name: "dagger", damage: 8 };
    let axe = Weapon.new("great axe", 60);
    print("{dagger}");
    print("{axe}");
}
```

```
Weapon { name: "dagger", damage: 8, range: 1.5, twoHanded: false }
Weapon { name: "great axe", damage: 60, range: 1.5, twoHanded: true }
```

- Leaving out a field that has no default is a compile error, so there's no
  uninitialized memory. There's no default constructor either: the closest
  thing is giving every field a default and writing `Weapon {}`.
- A static function named `new` is only a convention (the standard library
  uses it: `StrBuf.new()`, `http.Server.new()`). You can have several,
  with different names (`Weapon.fromConfig(...)`, `Player.guest()`) or
  overloaded by their parameters, as `vec3.new(f32)` and
  `vec3.new(f32, f32, f32)` are.
- Printing a struct (`"{dagger}"`), comparing two with `==` and hashing
  them work automatically, with no code to write.

**Don't confuse `new T { }` with C++ `new`.** In Bismuth, writing `new`
before a struct literal allocates the object on the heap and gives you a
reference-counted handle to it (`Shared<T>`), like a `std::shared_ptr<T>`
made with `std::make_shared`. You only need it for objects that several
places share. See [Memory management](Memory-Management.md#7-sharing-one-object-new-and-shared).

## `this`, `const` methods and the receiver

The first parameter of a method is its receiver, `self`, and you choose how
it's passed exactly as for any other parameter:

| Receiver | C++ equivalent | The method can... | Called as |
|---|---|---|---|
| `view self` | `const` member function (`this` is `const T*`) | read the object | `p.isAlive()` |
| `ref self` | non-`const` member function | change the object | `ref p.takeHit(5)` |
| `self` | a member function that takes `*this` by value | change its own copy only | `p.withHp(5)` |

```bismuth
struct Vec2i { int x; int y; }

impl Vec2i {
    fn length2(view self) : int { self.x * self.x + self.y * self.y }   // reads
    fn scale(ref self, int k) { self.x *= k; self.y *= k; }            // changes
    fn scaled(self, int k) : Vec2i {                                    // a modified copy
        self.x *= k;
        self.y *= k;
        self
    }
}

fn main() {
    var v = Vec2i { x: 3, y: 4 };
    let w = v.scaled(10);
    print("v {v.x},{v.y} (len2 {v.length2()}), w {w.x},{w.y}");
    ref v.scale(2);
    print("v {v.x},{v.y}");
}
```

```
v 3,4 (len2 25), w 30,40
v 6,8
```

Two differences from C++ that catch people out:

- **`self.` is never implied.** Inside a method, `x` on its own is an error
  (`undefined: x`); write `self.x`. There's no member name lookup.
- **The call site says `ref`.** In C++ you can't tell from `p.takeHit(5)`
  whether `p` changes. In Bismuth a changing call is written
  `ref p.takeHit(5);`, and leaving out `ref` is a compile error. The same
  applies to free functions: `heal(ref p, 10)`.

## Static members

A function in an `impl` block without a `self` parameter is a **static
function**, called through the type: `Player.guest()`, `Weapon.new(...)`.

There are no static data members or constants inside `impl`. Put constants
at module level:

```bismuth
const MAX_HP = 100;          // instead of `static constexpr int MAX_HP` in the class
```

Constants are visible to everything in the file, and to importers as
`module.MAX_HP`. For mutable shared state, prefer passing it explicitly; a
`static` global variable in C++ usually becomes a struct you own in `main`
and pass by `ref`.

## Access control

C++ controls access per class. Bismuth controls it **per file**.
Everything is public by default, and `priv` hides a field or function from
other modules (other `.bi` files):

```bismuth
// bank.bi
struct Account {
    str owner;
    priv int cents = 0;      // only code in bank.bi can touch this
}

impl Account {
    fn new(str owner) : Account { Account { owner: owner } }
    fn deposit(ref self, int n) { self.cents += n; }
    fn balance(view self) : int { self.cents }
}
```

```bismuth
// main.bi
import bank;

fn main() {
    var a = bank.Account.new("ryan");
    ref a.deposit(500);
    print("{a.owner} has {a.balance()}");
    // a.cents = 1000;   // error: field cents of Account is private
}
```

```
ryan has 500
```

- A private field can't be read, written or set in a struct literal from
  another file. That last point means a type with private fields can only
  be built through the functions its own file provides, which is how you
  enforce invariants (the role a C++ constructor plays).
- Everything in the same file can see private members. That's like every
  function in the file being a `friend`, so keep a type and the code that
  maintains its invariants together.
- There's no `protected`. A struct that extends another gets no extra
  access: in another file, the base's `priv` fields are as hidden from it
  as from any other code.
- `priv fn` hides a function from other files, at the top level of a file
  and on a **method** or static function inside an `impl` block:
  `a.audit()` from another file is an error (`Account.audit is private to
  module bank`).

Also consider whether you need privacy at all. Because nothing can change
your value without a visible `ref`, much of what C++ getters and setters
protect against can't happen. [Ranged types](Language-Tour.md#ranged-and-distinct-types)
(`type Hp = int in 0..=100;`) enforce many invariants without any
encapsulation.

## Destructors, copies and moves

Bismuth structs are **value types, exactly like C++ structs without
pointers**: assignment and pass-by-value copy the whole thing, including
any `List`, `Map` or `str` inside (a `List` copy is a deep copy, like
`std::vector`'s). You don't write copy constructors, assignment operators
or `==` for ordinary types; they're generated.

When a type owns something that needs custom cleanup, give it RAII-style
methods:

| C++ | Bismuth |
|---|---|
| `~T()` | `fn drop(ref self)`, run automatically when the value is freed |
| `T(const T&)` (copy constructor) | `fn clone(view self) : T` |
| `T& operator=(const T&)` | nothing: assignment frees the old value (running `drop`) and copies with `clone` |
| `T(T&&)`, `std::move` | nothing: returning a value or passing a temporary moves it without a copy |
| deleted copy constructor (`T(const T&) = delete`) | define `drop` without `clone`: copying is then a compile error |

```bismuth
struct Handle {
    str name;
}

impl Handle {
    fn drop(ref self) { print("  close {self.name}"); }
    fn clone(view self) : Handle { Handle { name: "{self.name}'" } }
}

fn open(str name) : Handle { Handle { name: name } }   // returned by move, no clone

fn useCopy(Handle h) { print("  using {h.name}"); }

fn main() {
    let a = open("a.txt");
    useCopy(a);                 // the parameter is a clone, closed when useCopy returns
    {
        let b = open("b.txt");
    }                           // b closed here: end of scope, like a C++ destructor
    print("end of main");
}
```

```
  using a.txt'
  close a.txt'
  close b.txt
end of main
  close a.txt
```

Values are destroyed at the end of their scope in reverse order of
creation, as in C++. Without `clone`, `useCopy(a)` would be an error
(`cannot copy a value of type Handle: it defines drop but not clone`), and
you'd pass it as `view Handle h` instead. That's the equivalent of a
move-only type such as `std::unique_ptr`.

Pointers and lifetime work differently from C++, and the
[Memory management](Memory-Management.md) tutorial covers them: `ref` and
`view` are like C++ references but can't be stored, `new T { }` gives a
shared-ownership handle, and raw pointers exist only inside `unsafe`.

## Operator overloading

Operators are methods with reserved names:

| C++ | Bismuth method |
|---|---|
| `operator+ - * / %` | `opAdd` `opSub` `opMul` `opDiv` `opMod` |
| unary `operator-` | `opNeg` |
| `friend T operator*(float, T)` (scalar on the left) | `opRMul` (also `opRAdd` `opRSub` `opRDiv`) |
| `operator<=>` / `operator<` | `opCmp`, returning negative, zero or positive |
| `operator==`, `std::hash` | generated; nothing to write |
| `operator<<(std::ostream&, const T&)` | `fn format(view self, ref StrBuf b, str spec)` |
| `operator[]` | `fn slot(view self, int i) : *T` with an `unsafe` body: `x[i]` (or `x[i, j]` with two indices) reads and writes through the pointer it returns |
| `operator++`, `operator()`, conversion operators | not available |

```bismuth
struct Money { int cents; }

impl Money {
    fn opAdd(self, Money o) : Money { Money { cents: self.cents + o.cents } }
    fn opMul(self, int k) : Money { Money { cents: self.cents * k } }
    fn opCmp(self, Money o) : int { self.cents - o.cents }
    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("${self.cents / 100}.{self.cents % 100:02}");
    }
}

fn main() {
    let price = Money { cents: 1250 };
    let total = price * 3 + Money { cents: 99 };
    print("total {total}, more than price: {total > price}, equal: {total == price}");
}
```

```
total $38.49, more than price: true, equal: false
```

## Inheritance and virtual functions

Bismuth has single inheritance and `virtual`. It has no constructors to
chain, no `protected`, no multiple or virtual inheritance, and no slicing
by accident. It is designed for the component systems game engines use, in
which a base has shared fields and hooks and scripts fill the hooks in.

### Base structs and virtual methods

```cpp
class Component {
public:
    int entity = 0;
    virtual ~Component() = default;
    virtual void update(float dt) {}
    virtual std::string name() const = 0;
};

class Spinner : public Component {
public:
    float speed = 90, angle = 0;
    void update(float dt) override { angle += speed * dt; }
    std::string name() const override { return "spinner"; }
};

std::vector<std::shared_ptr<Component>> scene;
scene.push_back(std::make_shared<Spinner>());
for (auto& c : scene) c->update(0.016f);
```

```bismuth
struct Component {
    int entity = 0;
    virtual fn update(ref self, f32 dt) { }
    virtual fn name(view self) : str;          // = 0: required
}

struct Spinner : Component {
    f32 speed = 90.0;
    f32 angle = 0.0;
    fn update(ref self, f32 dt) { self.angle += self.speed * dt; }
    fn name(view self) : str { "spinner" }
}

fn main() {
    var List<Shared<Component>> scene = [];
    ref scene.push(new Spinner { });
    for c in scene { ref c.update(0.016); }
}
```

What changes:

- **No `override` keyword, but the same checks.** A method with the name of
  a base's virtual method replaces it, and must take and return exactly
  what it does. One with the name of a base's *non*-virtual method is an
  error, where C++ would silently hide the base's method.
- **Destructors are virtual by themselves.** The last `Shared<Component>`
  to go drops the whole `Spinner`; each level's `drop` runs, the most
  derived first.
- **`Base::update()` is `super.update()`**, and `dynamic_cast` is
  `c as Spinner` (a `Shared<Spinner>?`) or `c is Spinner` (a `bool`).
- **A derived struct converts to its base only by `view`/`ref`** (like
  `const Base&` / `Base&`) and as a handle (`Shared<Spinner>` to
  `Shared<Component>`). `Component c = spinner;` doesn't compile, so
  nothing is sliced without you asking for it.
- **Calls are devirtualized for you.** The whole program is compiled at
  once, so a virtual call is direct whenever no struct that could be
  behind the receiver replaces the method. The effect is that of C++'s
  `final`, without having to write it.

[Inheritance and components](Inheritance-and-Components.md) walks through
a whole scene of components, with the error messages you'll meet.

A family of structs isn't always the best fit. In C++ you'd also use a base
class for a fixed set of kinds, or for code that works on many types, and
Bismuth has a separate tool for each. It has another for when you want
per-object behavior without a type per behavior.

### A fixed set of kinds: an enum with data

This is what C++17's `std::variant` does, built into the language. Use it
when you know all the variants up front (shapes, AST nodes, network
messages, game events), which is most of the time:

```cpp
// C++
struct Shape { virtual ~Shape() = default; virtual float area() const = 0; };
struct Circle : Shape { float r; float area() const override { return 3.14159f * r * r; } };
struct Rect : Shape { float w, h; float area() const override { return w * h; } };
```

```bismuth
enum Shape {
    Circle(f32 r),
    Rect(f32 w, f32 h),
}

impl Shape {
    fn area(view self) : f32 {
        match self {
            Circle(r) => PI * r * r,
            Rect(w, h) => w * h,
        }
    }
}

fn main() {
    let List<Shape> shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0)];
    var total = 0.0;
    for s in shapes { total += s.area(); }
    print("total area {total:.2}");
}
```

```
total area 9.14
```

There's no heap allocation per shape, no vtable, and a `List<Shape>` stores
the shapes inline. The compiler checks that every `match` covers every
variant, so adding a `Triangle` makes it list every place you need to
update, which a missing `override` in C++ wouldn't.

### Code that works on many types: generics

When the goal is "this function works on anything that has an `area()`",
use a generic function. Like a C++ template, a generic body is checked
separately for each type it's used with, so it simply calls the method:

```bismuth
struct Circle { f32 r; }
struct Square { f32 side; }

impl Circle { fn area(view self) : f32 { PI * self.r * self.r } }
impl Square { fn area(view self) : f32 { self.side * self.side } }

fn describe<T>(view T shape) : str { "area {shape.area():.2}" }

fn main() {
    print(describe(Circle { r: 1.0 }));
    print(describe(Square { side: 2.0 }));
}
```

```
area 3.14
area 4.00
```

Using it with a type that has no `area` fails at compile time, at the
call inside the generic (`Box has no method area`), much as a template
instantiation would. To require a base struct instead, name it as the
bound: `fn describe<T: Shape>(view T shape)` accepts `Shape` and the
structs extending it. There's no interface without fields yet; see
[Templates](#templates).

### Behavior chosen per object: function-typed fields

For an open set of behaviors chosen at run time (plugins, callbacks,
scripted enemies), store functions in a struct. A field of type
`fn(int) : int` holds any matching function or lambda, including one that
captures variables, like a `std::function<int(int)>`:

```bismuth
struct Enemy {
    str name;
    fn(int) : int damage;      // like std::function<int(int)>
}

fn main() {
    let rage = 3;
    let List<Enemy> enemies = [
        Enemy { name: "goblin", damage: lvl => lvl * 2 },
        Enemy { name: "dragon", damage: lvl => lvl * lvl * rage },
    ];
    for e in enemies { print("{e.name} hits for {e.damage(4)}"); }
}
```

```
goblin hits for 8
dragon hits for 48
```

### Reusing code: composition

For the "inherit to reuse the base class's fields and methods" use of
inheritance, embed the shared part as a field:

```bismuth
struct Transform { vec3 pos; f32 scale = 1.0; }

impl Transform {
    fn move(ref self, vec3 by) { self.pos += by; }
}

struct Player { str name; Transform t; }
struct Crate { int loot; Transform t; }

fn main() {
    var p = Player { name: "ryan", t: Transform { pos: vec3(0) } };
    ref p.t.move(vec3(1, 0, 2));
    print("{p.name} at {p.t.pos}");
}
```

```
ryan at (1.0, 0.0, 2.0)
```

There's no automatic forwarding, so you have to write `p.t.move(...)`, and
`p.move(...)` doesn't compile. Where a method comes from is always visible.

## Templates

Generics use angle brackets, as in C++, and are compiled separately for
each type they're used with (monomorphized), so they cost nothing at run
time:

```bismuth
struct Stack<T> {
    List<T> items;
}

impl<T> Stack<T> {                       // template<typename T> ... Stack<T>::
    fn new() : Stack<T> { Stack<T> { items: List<T>() } }
    fn push(ref self, T item) { ref self.items.push(item); }
    fn pop(ref self) : T? { ref self.items.pop() }
    fn size(view self) : int { self.items.len }
}

fn largest<T: Ord>(T a, T b) : T { a > b ? a : b }

fn main() {
    var s = Stack<str>.new();
    ref s.push("first");
    ref s.push("second");
    print("popped {(ref s.pop()) ?? "-"}, {s.size()} left");
    print("{largest(3, 9)} {largest("apple", "pear")}");
}
```

```
popped second, 1 left
9 pear
```

- `impl<T> Stack<T>` gives the methods for every `Stack<T>`.
- A constraint after `:` (`T: Ord`) checks the type up front, so a wrong
  type gives a clear error at the call site. Without one, the error is
  reported inside the body. The available constraints are a fixed set:
  `Int`, `Float`, `Num`, `Ord` (numbers, `char`, `str`, and any type that
  defines `opCmp`), `Eq`, `Hash`, `Vec` and `Copy` (no `drop` needed), or a
  struct name, which accepts that struct and the structs extending it.
- There are no user-defined concepts or interfaces, no specialization,
  no variadic templates and no non-type template parameters yet.

## More `impl` tricks

Because methods aren't part of the type's definition, `impl` is more
flexible than a C++ class body:

```bismuth
// several impl blocks for one type
struct Circle { f32 r; }
impl Circle { fn area(view self) : f32 { PI * self.r * self.r } }
impl Circle { fn diameter(view self) : f32 { self.r * 2.0 } }

// methods on built-in types: an extension method on str
impl str {
    fn shout(view self) : str { "{self.toUpper()}!" }
}

// methods on enums
enum Dir { North, South }
impl Dir {
    fn flip(self) : Dir { match self { North => Dir.South, South => Dir.North } }
}

fn main() {
    let c = Circle { r: 2.0 };
    print("{c.area():.2} {c.diameter()}");
    print("hello".shout());
    print("{Dir.North.flip()}");
}
```

```
12.57 4.0
HELLO!
South
```

You can also add methods to a type from another module, with
`impl bank.Account { ... }` in your own file. Adding methods never changes
the type's size or layout.

## Surprises

- **`int` is 64-bit** (`i64`), and **`float` is 32-bit** (`f32`). Write
  `i32` or `f64` when you mean those. `char` is a Unicode scalar value (4
  bytes). For a byte, use `u8` (also called `byte`).
- **No implicit conversions**, not even `int` to `float`, or between
  integer sizes: write `f32(n)`, `i32(x)`. Narrowing conversions are
  checked (`u8(300)` is an error; `u8.wrap(300)` wraps).
- **Integer overflow wraps**: it's defined behavior, never UB.
- **Out-of-bounds indexing panics** with a clear message, in release
  builds too. `--unchecked` turns the checks off.
- **No null in ordinary types.** Only `T?` can be null, and the compiler
  makes you check it.
- **No exceptions.** Fallible functions return `T ! E`, and `?` passes the
  error up. See [Errors and nulls](Language-Tour.md#errors-and-nulls).
- **No overloading of free functions.** Two top-level functions with the
  same name are an error (`f is already declared`). Use default and named
  arguments (`fn spawn(vec3 at, int count = 1)`, `spawn(p, count: 3)`) or
  different names. Methods and static functions of a type can be
  overloaded by their parameters (`vec3.new(f32)`, `vec3.new(f32, f32,
  f32)`), except virtual methods.
- **No header files, no forward declarations.** Functions and types can be
  used before they're defined, in any order. A module is one file.
- **References can't be stored.** `ref` and `view` exist only as
  parameters, so they can never dangle. For shared objects use
  `new T { }`; see [Memory management](Memory-Management.md).
- **Strings are joined with interpolation**: `"{a}{b}"`. `+` doesn't join
  strings.
- **The ternary, `match` and blocks are expressions.** A block's last
  expression without a `;` is its value, so a function body can be
  `{ a + b }` with no `return`.

## Cheat sheet

| C++ | Bismuth |
|---|---|
| `class T { public: ... private: ... };` | `struct T { ...; priv ...; fn ... }` |
| `T x{a, b};` / `T x(a, b);` | `let x = T { f1: a, f2: b };` or `T.new(a, b)` |
| `auto x = ...;` / `const auto x = ...;` | `var x = ...;` / `let x = ...;` |
| `int f(int a) const` | `fn f(view self, int a) : int` |
| `void f(int a)` (member, non-const) | `fn f(ref self, int a)`; call `ref obj.f(1)` |
| `static T make()` | `fn make() : T` (no `self`); call `T.make()` |
| `this->x` | `self.x` |
| `void f(T& t)` / `void f(const T& t)` | `fn f(ref T t)` / `fn f(view T t)` |
| `~T()` / copy constructor | `fn drop(ref self)` / `fn clone(view self) : T` |
| `std::unique_ptr<T>` | a plain `T` value (it's owned), or a type with `drop` and no `clone` |
| `std::shared_ptr<T>` / `std::weak_ptr<T>` | `Shared<T>` (from `new T { }`) / `Weak<T>` |
| `T*` / `nullptr` | `T?` / `null` for "maybe absent"; raw `*T` only in `unsafe` |
| `std::vector<T>` / `std::unordered_map<K, V>` | `List<T>` / `Map<K, V>` |
| `std::optional<T>` / `std::expected<T, E>` | `T?` / `T ! E` |
| `std::variant<A, B>` + `std::visit` | `enum { A(...), B(...) }` + `match` |
| `std::function<R(A)>` | a field or parameter of type `fn(A) : R` |
| `[&](int x) { return x * 2; }` | `x => x * 2` |
| `template<typename T> T f(T)` | `fn f<T>(T x) : T` |
| `class D : public B`, `virtual` + `override` | `struct D : B`, `virtual fn` in `B`, the same `fn` in `D` |
| `B::f()` / `dynamic_cast<D*>(b)` | `super.f()` / `b as D` (a `Shared<D>?`), `b is D` |
| `namespace game { ... }` | a module (file); see [Imports](Standard-Library.md#imports) |
| `#include "x.h"` | `import x;` |
| `std::cout << x << "\n";` | `print("{x}");` |
| `throw` / `try` / `catch` | `return Err;` / `?` / `match` or `.or(...)` |
| `static_assert(sizeof(T) == 8)` | `comptime assert sizeof(T) == 8;` |
| `#pragma pack(1)` / `alignas(16)` | `struct T packed { }` / `@align(16)` |
| `extern "C"` | `extern c fn` / `export c fn`; see [C interop](C-Interop.md) |

## Next

- [Language tour](Language-Tour.md): everything else, in order
- [Memory management](Memory-Management.md): ownership, `Shared`, `drop`, arenas
- [Best features](Best-Features.md): why it's designed this way
