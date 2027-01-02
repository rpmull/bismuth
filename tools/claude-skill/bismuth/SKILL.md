---
name: bismuth
description: The Bismuth programming language (.bi files) and its compiler bic. Use whenever you read, write, review, debug or explain Bismuth code or any .bi file, run bic (build, run, check, fmt, ts, shader, bindgen, transpile, c2bi, go2bi, rs2bi, --target web for WebAssembly), program ESP32 microcontrollers (--target esp32, esp32s3, esp32c3, esp32c6, esp32h2; std.esp; ESP-IDF projects), build EFI applications and kernels (--target uefi, std.uefi), write GPU shaders (@vertex, @fragment, @compute: workgroup memory, subgroups, f16, cooperative matrices, core.bitcast, @precise), or the user mentions Bismuth. Bismuth looks like Rust, C#, Go and Swift but differs in ways that break code written from memory of them (types before names, ref at call sites, T ! E results without Ok/Err, escaped braces in strings, f32 float literals), so load this before writing any.
---

# Bismuth

Bismuth (`.bi`) is a strictly typed, brace-delimited, compiled language for
games, engines, tools and servers. `bic` compiles a program and the
standard library (embedded in bic) straight to a native executable: ELF on
Linux, PE on Windows, Mach-O on macOS, cross-compiling with `--target`;
`--target web` makes WebAssembly with a JS runtime and an HTML page.
No garbage collector: values live on the stack or inline, heap objects are
reference counted, and there are arenas for bulk data.

Write Bismuth from this guide. Rust and C# habits break Bismuth code in the
ways listed below. When unsure, write a small file and run `bic check` on
it: the compiler's errors are specific and usually say what to write instead.

## The rules that trip people up

| Wrong (habit from elsewhere) | Right in Bismuth |
|---|---|
| `let x: i32 = 1;` `fn f(x: i32) -> i32` | Types go **before** names: `let i32 x = 1;`, `fn f(i32 x) : i32 { ... }` |
| `fn f() -> T { }` | `:` before the return type; the body is always a block |
| `return Ok(v);` / `Err(e)` | There are no `Ok`/`Err` constructors: return the value (`v`) or the error (`return MyError.Bad;`). `Ok(v)`/`Err(e)` exist only as **match patterns** |
| `let int ! str r = 5;`, `f(5)` for a `T ! E` parameter | Only a function's result turns a bare value or error into a result; elsewhere write `.Ok(5)` / `.Err("no")`: `let int ! str r = .Ok(5);` |
| `xs.push(1);` | A call that mutates its receiver is marked: `ref xs.push(1);` |
| `heal(player)` for a `ref` parameter | The caller writes `ref` too: `heal(ref player, 10);` |
| `"{"` or `"a {} b"` in a string | `{` starts interpolation: write `\{` and `\}` for literal braces, in every string, including JSON text (`"\{\"a\": 1\}"`) |
| `"a" + b` | No string `+`: interpolate, `"a{b}"` |
| `let x = 1.5;` used as f64 | Untyped float literals are `f32` (`float`); write `let f64 x = 1.5;` or `f64(...)` when you need f64. Untyped integers are `int` (= `i64`) |
| `7.0 / 2`, `i32 + i64`, `f32 = int` | No implicit conversions, even between literals: `7.0 / 2.0`, `f32(n)`, `i64(x)`, `int(f)` (truncates) |
| `print(x)`, `print("a", b)` | `print` takes one `str`: `print("{x}")`; `eprint` for stderr |
| `[256]u8 mem;` field left to zero itself, `[4]u8{}` | A field with no default must be given in every literal; write `[256]u8 mem = [0; 256];` (`[value; count]`; the element type comes from the field) |
| `xs.len` on a `List` then `.len()` on an array | `List`/`Map`/`str` have `len()` (and `.len` works on them too); fixed arrays `[3]int` only have `.len`, and no list methods |
| `let xs = [1]; ref xs.push(2);` | `let` bindings are fully immutable (fields, elements): `var xs`. A `Shared` handle fixes only the handle: `let p = new P {}; p.hp = 5;` is fine, `p = new P {};` is not |
| `null` in a plain `T` | Only `T?` can be null; check it (`if x != null`, `x?.f`, `x ?? d`) before use |
| `var count = 0;` or `let x = ...` outside a function | The top level holds only `fn`, `struct`, `enum`, `impl`, `type`, `const` and `import`. Keep state in a struct that you pass by `ref`, or behind a `Shared` handle |
| `for p in Beast {}.parts() {`, `if x == Hit {} {` | A `{` in the head of `for`/`if`/`while`/`match` opens the body: put the struct literal in parentheses, `(Beast {}).parts()`, or bind it with `let` first |
| Ignoring a returned `T ! E` | An unused result is an error: `?`, `.or(v)`, `.expect("why")` or `match` |
| `for x in xs { ref xs.push(..) }` | A loop over a collection can't grow or shrink it; collect changes, apply after. `for x in g.items { step(ref g); }` is the same error when `step` may change `g.items` |
| `match` without all cases | Matches on enums must be exhaustive or end with `_ => ...` |
| `if let Some(x) = ...` | Narrow with `if x != null { ... }` (x is a plain `T` inside, so `x!` there is an error) |
| `s.chars()[0]`, `s.chars().len()` | `chars()` is for `for c in s.chars()` only: `s.charCount()`, `s.byteAt(i)`, `s.sub(a, b)` |
| `const PAIRS = [("a", 1)];` | A constant can't hold tuples: `const [2]str NAMES = ["a", "b"];`, or a function that returns the list |
| `for i, x in 3..6`, `for (a, b) in ref pairs`, `(a, b) = (b, a);` | A range gives one variable. A loop by reference binds the element (`for p in ref pairs { p.0 += 1; }`). A tuple can't be assigned to: `swap(ref a, ref b);`, or one statement each |
| `import std.os;` and `fn os()` | A function can't have the name of an imported module: rename one, or `import std.os as sys;` |
| `ref xs.take()` to move a `List` out | Only `StrBuf` has `take()`: copy and reset, `let out = xs; xs = List<int>();` |
| `r.mapErr(e => ...)`, `r.map(...)` on a result | Results have `or`, `orElse`, `expect`, `ok`, `err`, `isOk`, `isErr`: change an error with `match` (`Err(e) => "failed: {e}"`), or `from` and `?` |
| `impl Trait for T`, interfaces | No traits/interfaces: generic bounds (`T: Ord`), single struct inheritance with `virtual fn`, and duck-typed generics |
| `use`, `#include`, `from x import` | `import std.io.fs;` then `fs.readText(...)`; your own `game/world.bi` is `import game.world;` |
| `var loop = -1;`, `var self = false;`, a variable named `ref`, `view`, `match`, `type`, `in`, `new` or `spawn` | These are keywords and can't name a variable or parameter: pick another name (`lb`, `isSelf`, `kind`) |
| `[other.N]int xs` with `N` a constant of another module | An array size must be a constant of the same file (or a literal): `const N = 4;` here, and `comptime assert other.N <= N;` to keep two in step |
| `core.fnAddr(mod.f)` | `core.fnAddr` takes a bare function name of this module: put a helper beside `f`, `fn fAddr() : *u8 { core.fnAddr(f) }`, and call `mod.fAddr()` |
| `let r = [0x3B].asSlice();`, `[1, 2].toList()` | An array literal has no `asSlice()` or `toList()`: give it a type first (`let List<u8> r = [0x3B];`), or pass the literal where a `List<u8>` parameter is expected |
| `NAMES.asSlice()` on a `const [3]str` | A fixed array has no `asSlice()` either: loop over it (`for n in NAMES`) or push it into a `List` |
| `const vec3 UP = vec3(0.0, 1.0, 0.0);`, `const (int, str) P = (1, "a");` | A `const` can't hold a vector or a tuple: write a function (`fn up() : vec3 { vec3(0.0, 1.0, 0.0) }`), in shaders too |
| `ref b.a?.add();` | A mutating method can't be called through `?.`: `var a = b.a; if a != null { ref a.add(); }` (a `Shared` handle's copy changes the same object) |
| `if m.get(k) == "b"`, `if n > 2` with an `int? n` | A nullable can't be compared with a plain value: `if (m.get(k) ?? "") == "b"`, or narrow first, `if n != null && n > 2` |
| `t[0]` on a tuple, `s[0]` on a `str` | A tuple has `t.0` or `let (a, b) = t;`; a string has `s.byteAt(0)`, `s.sub(0, 1)` and `s.chars()` |
| `m.get(k)?.items.has(x) ?? false` | `?.` guards one step, the rest of the chain sees a nullable value: repeat it, `m.get(k)?.items?.has(x) ?? false` |
| `struct A { List<int> xs; }` then `A {}` | A `List` or `Map` field has no default of its own: `List<int> xs = List<int>();` makes it one that a literal may leave out |
| `st().count += 1;` through a call returning `*T` | A call's result can't be assigned through: bind it first, `var p = st(); p.count += 1;` |

## Commands

```sh
bic run main.bi [args...]      # compile and run; arguments after the file go to the program
bic build main.bi              # write ./main (main.exe for --target windows); -o path
bic build --debug main.bi      # -Og -g; --release (= default -O2); -O0..-O3, -Os; --unchecked drops checks
bic build --target windows main.bi   # cross: linux, windows or macos; --arch arm64 (Linux, macOS, uefi)
bic build --target web main.bi # main.html + main.js + main.wasm (-o x.js: no page); serve over HTTP
bic build --target uefi k.bi   # k.efi: x86-64 EFI application, no OS or C library (docs/uefi.md); --arch arm64: AArch64
bic build --target osmx main.bi  # an OSMX program (std runs there; std.os.osmx for its own IPC); --arch arm64 for the Pi
bic run --target esp32c3 main.bi  # flash an ESP32 board (espflash) and show its output; build writes main.elf + main.bin
bic build --library --target esp32s3 -o app.o app.bi   # an object for an ESP-IDF project (Wi-Fi, sockets, files)
bic run --target web main.bi   # run the WebAssembly under node (24+ for tasks)
bic check main.bi              # type-check only, fastest feedback; use it constantly
bic ir main.bi                 # print the optimized IR
bic fmt -w .                   # format every .bi file under . (-l lists, --check fails CI)
bic ts -o api.d.ts api.bi      # TypeScript declarations for types marked @ts
bic bindgen lib.h -o lib.bi    # Bismuth declarations for a C header
bic transpile . -o out/        # transpile a C++ project to optimized Bismuth (alias: cpp2bi)
bic go2bi . -o out/            # a Go module to Bismuth (--file x.go for one file)
bic rs2bi . -o out/            # a Cargo crate to Bismuth (--file x.rs for one file)
bic c2bi a.c b.c -o lib.bi     # C kept exact: unsafe Bismuth over raw pointers, libc from std.crt
bic shader -o out game.bi      # compile @vertex/@fragment/@compute stages to SPIR-V, MSL, HLSL, WGSL
bic lsp                        # language server on stdio (also the bils binary)
bic version                    # this bic and the installed one
```

Flags may go before or after the file, except with `bic run`, where what
follows the file is the program's. `--no-lint` silences naming warnings.
There is no `bic test`: a test is a program whose `main` checks with
`assert(cond, "msg")` (or returns an error), run with `bic run`; a failed
assert panics and the program exits non-zero. One file is the entry point;
it imports the rest.

On the web (`--target web`, docs/tooling.md "The web target") pointers are
32 bits, vectors are simd128, tasks run on one thread (JSPI fibers), `startThread` is a Worker
on shared memory (the page must be served with COOP same-origin and COEP
require-corp), and processes, sockets and `dl` are not there (C from `clang --target=wasm32 -c` links by
`@link(static: "lib.a")`/`--link-static`, JavaScript by `@link(js: "f.js")`/
`--link-js`, a file setting `env.NAME = function`); std.window is the page's canvas and
std.audio is Web Audio (silent until the page is clicked or typed in), and
std.gfx is WebGPU (`Backend.WebGPU`), running each stage's WGSL. A stage
using subgroups, f16, cooperative matrices or storage images can't run
there: its pipeline fails naming why.

With `--target uefi` (docs/uefi.md) there is no operating system: one
thread (no `spawn`/`async`), no `std.os`/`std.io.fs`/`std.net`; `print`
goes to the firmware console, then COM1 after `uefi.exitBootServices()`.
`import std.uefi;` has the boot services (`memoryMap`, `allocatePages`,
`framebuffer`, `acpiRsdp`, `readFile("dir/f")` from the boot volume), hooks (`setWriteHook(core.fnAddr(f))` with `f`
an `export c fn`) and CPU instructions as `unsafe extern c fn`s
(`uefi.outb(port, v)`, `uefi.wrmsr`, `uefi.lidt`, `uefi.cli()`); an
`export c fn` named like an `extern c fn` (`@cname("memcpy")`) defines it.
An OS written in Bismuth starts such programs with a `uefi.HostedTable`
(heap, hooks, and C's `argc`/`argv`/`envp`, which `core.getenv` reads).
With `--arch arm64` (`BOOTAA64.EFI`) the x86 helpers keep their names
(ports and CRs read 0, `cli` masks DAIF, `rdtsc` is the generic timer),
there is no COM1, and `std.uefi` adds the system registers (`currentEl()`,
`unsafe { uefi.writeVbar(v) }`, `readSctlr`, `writeTtbr0`, `hvc`/`smc` for
PSCI, `tlbiAll`) and `mmioRead32(p)`/`mmioWrite32(p, v)` for devices.

With `--target esp32|esp32s3|esp32c3|esp32c6|esp32h2` (docs/esp32.md) the
program has the chip to itself: tasks (one core, cooperative, 6 KB stacks:
`esp.setTaskStack(32.kb)` before TLS or public-key crypto), `print` to the
serial port, no files, sockets or Wi-Fi (those need `--library` and an
ESP-IDF project: `@cname("app_main") export c fn appMain()`). A few hundred
KB of heap: prefer `i32`/`f32` in tight loops and `-Os`. `std.esp` has `chip`
`heap` `resetReason` `restart` `setTime` `spin`; devices are
`std.esp.gpio` `.uart` `.i2c` `.spi` `.pwm` `.adc` `.rmt` `.leds`
`.watchdog` `.irq`:

```bismuth
import std.esp.gpio;
import std.esp.i2c;
import std.esp.uart;

fn main() : void ! i2c.I2cError {
    let led = gpio.output(4);
    var button = gpio.input(9, .Up).watch(.Falling);      // edges by interrupt
    let port = uart.open(1, uart.Config { tx: 6, rx: 7, baud: 9600 });
    let bus = i2c.open(8, 18, 400000);                     // SDA, SCL
    loop {
        if ref button.wait(1.s) { led.toggle(); }         // other tasks run meanwhile
        let raw = bus.writeRead(0x68, [0x3B], 6)?;        // List<u8>
        port.write("{raw:hex} {port.readLine(100.ms) ?? "-"}\n");
    }
}
```

## Program shape

```bismuth
import std.os;

const GREETING = "hello";             // constants: SCREAMING_CASE

fn shout(str s) : str { s.toUpper() }  // the last expression without ; is the value

fn main() {
    let args = os.args();             // args[0] is the program
    var count = 0;                    // var: reassignable; let: fixed
    for a in args {
        count += 1;
    }
    print("{shout(GREETING)}, {count} args");
}
```

- Every statement ends in `;`. A brace-bodied construct (`fn`, `struct`,
  `if`, `for`, `while`, `match` as a statement) needs none after `}`.
- A block's value is its last expression written without `;`; a block
  ending in `;` is `void`. So `fn f() : int { 1 }`, and `return` is only
  for early exits.
- `fn main()` may return `void ! E`: an error that reaches the top is
  printed and the program exits with a failure status. `os.exit(code)`
  exits at once.
- Naming is linted: types and enum variants PascalCase, functions,
  variables and fields camelCase, constants SCREAMING_CASE, modules
  lowercase.

## Types and literals

| | |
|---|---|
| Integers | `i8 i16 i32 i64 u8 u16 u32 u64`; `int` = `i64`; `byte` = `u8`. Arithmetic wraps; `T.max`, `T.min` |
| Floats | `f32 f64`; `float` = `f32` |
| Other | `bool`, `char` (`'x'`, `'\n'`), `str` (UTF-8, immutable), `void` |
| Math | `vec2 vec3 vec4 ivec2 ivec3 mat3 mat4 quat`, `Angle` (`90.deg`, `1.57.rad`), `Duration` (`2.s`, `16.ms`, `5.us`), `4.kb`/`4.mb`/`1.gb` (int) |
| Literals | `42`, `0xFF`, `0b1010`, `1_000_000`, `3.14`, `1e-6`, `2.0f32`, `r"raw \{no interpolation}"`, ranges `0..10` and `0..=10` |
| Arrays and lists | `[1, 2, 3]` alone is a fixed array `[3]int`; where a `List<T>` is expected (annotated `let`, parameter, field) the same literal builds a `List`. `[0; 256]` is a fixed array of 256 copies (constant count, value evaluated once; never a `List`) |
| Tuples | `(int, str)`, `(1, "one")`, `.0` `.1`, `let (a, b) = t;` |
| Nullable | `T?`; `null` |
| Result | `T ! E` (= `Result<T, E>`) |
| Functions | `fn(int, str) : bool` |

Conversions are explicit and checked: `f32(n)`, `int(x)` (float to int
truncates toward zero, panics if it doesn't fit), `u8(300)` is a compile
error for a constant and a panic at run time; `u8.wrap(300)` is 44,
`u8.clamp(x)` (saturates; a float's NaN gives the minimum), `u8.check(x)`
returns `u8 ! RangeError`. Integer `+ - *` wrap at run time in every build;
`/` and `%` panic on zero. Never-panicking forms: `a.wrapDiv(b)`
`a.wrapRem(b)` (by zero: 0, `a`), `a.shlWide(n)` `a.shrWide(n)` (counts past
the width give 0 or the sign; `<<` takes counts modulo the width), and
`wrapAdd` `wrapSub` `wrapMul` `wrapNeg`. Ranged and distinct types:

```bismuth
type Hp = int in 0..=100;          // checked wherever a value enters it
distinct type EntityId = u16;      // same layout, can't be mixed with u16

fn main() {
    let Hp full = 100;
    let hp = Hp.clamp(250);        // 100
    let EntityId id = 7;
    let n = u16(id);               // leaving the distinct type is explicit
    print("{full} {hp} {id} {n} {Hp.check(-1).isErr()}");
}
```

## Strings and interpolation

```bismuth
fn main() {
    let name = "ryan";
    let hp = 70;
    let pi = 3.14159;
    print("{name} has {hp} hp");                 // any expression inside { }
    print("{pi:.2} {hp:>5} {255:x} {5:b} {0.256:.1%} {name:?}");
    print("literal braces: \{ and \}");         // \{ \} for { }
    print("json: \{\"name\": \"{name}\"\}");    // so JSON text needs them too
    print("quote \" backslash \\ tab \t end");   // also \n, \r, \0
    let path = r"C:\temp\{raw}";                // raw: no escapes, no interpolation
    let multi = "a string may
span lines";
    print("{path} {multi.lines().len()} {"nested {name}".len()}");
}
```

- Format spec after `:` is `[[fill]align][+][#][0][width][.precision][kind]`:
  `.2`, `>8`, `<8`, `*^9`, `05`, `+`, kinds `x X b o e f g %`, `hex` for
  byte lists, `?` for the debug form (strings quoted).
- Every type prints: structs, enums, lists, maps, tuples, nullables and
  vectors have generated formatting (`"{player}"`).
- `str` methods: `len` `isEmpty` `byteAt` `sub(a, b)` (byte offsets) `find`
  (`int?`) `rfind` `contains` `startsWith` `endsWith` `split(sep)` `lines`
  `trim` `trimStart` `trimEnd` `toUpper` `toLower` `replace(a, b)` `repeat`
  `chars` `charCount` `bytes` `parseInt` (`int ! ParseError`)
  `parseFloat` `cstr`. `==` compares contents; `<` orders.
- Build text with `StrBuf`: `var b = StrBuf.new(); ref b.write("x");
  ref b.writeChar('y'); let s = b.str();` (`ref b.take()` moves it out).
- `char`: `isDigit` `isAlpha` `isAlnum` `isSpace` `isUpper` `toUpper`
  `code`.

## Variables, copies, `ref` and `view`

Every argument is a **copy** unless it says otherwise, and a call that can
change the caller's data says so at the call site.

| Parameter | Meaning | Call |
|---|---|---|
| `T x` | a copy the function owns and may change | `f(x)` |
| `ref T x` | mutable reference to the caller's value | `f(ref x)` |
| `view T x` | read-only reference, no copy (large structs) | `f(x)` |

```bismuth
struct Player { str name; int hp = 50; }

fn heal(ref Player p, int amount) { p.hp += amount; }
fn healed(Player p, int amount) : Player { p.hp += amount; p }   // changes its copy
fn describe(view Player p) : str { "{p.name} ({p.hp} hp)" }

fn main() {
    var player = Player { name: "ryan" };
    let preview = healed(player, 10);
    heal(ref player, 5);
    print("{describe(preview)} {describe(player)}");   // ryan (60 hp) ryan (55 hp)
}
```

- Assigning a struct, `List`, `Map` or `str` copies it (`let q = p;`), so
  pass big ones by `view` (the compiler warns over 64 bytes when the body
  only reads the parameter; one it changes or hands on whole, by return,
  a field or a push, rightly stays a copy) and clone explicitly where you
  mean it (`xs.clone()`). A `T` handed to a `view T?` parameter is viewed
  in place only for `Shared`, `Weak` and `str`; a `List`, `Map` or struct
  is copied into a `T?` for the call, so take `view T` when never null.
  The last use of a local or by-value parameter moves it, so giving a list
  away (`Box { items: xs }` with `xs` not read after) costs no copy.
- Two `ref` arguments of one call must not overlap (`f(ref xs, ref xs[0])`
  is an error).
- `ref` method calls: `ref p.takeHit(3);`, `ref m.set(k, v);`. A `?` after
  one applies to its result: `ref f.write(text)?`.

## Structs, methods, enums, match

```bismuth
enum Team { Red, Blue, Spectator }

struct Player {
    str  name;
    Team team = .Spectator;          // defaults; .Variant where the type is known
    int  hp   = 100;
    int? target = null;
    priv int secret = 0;             // priv: hidden outside this module

    fn isAlive(view self) : bool { self.hp > 0 }
    fn takeHit(ref self, int dmg) { self.hp = max(self.hp - dmg, 0); }
}

impl Player {                        // methods can also go in impl blocks
    fn named(str name) : Player { Player { name: name } }   // no self: static
}

enum Shape {
    Circle(f32 r),
    Rect(f32 w, f32 h),
}

fn area(Shape s) : f32 {
    match s {
        Circle(r) => PI * r * r,
        Rect(w, h) => w * h,
    }
}

fn main() {
    var p = Player.named("ann");
    ref p.takeHit(30);
    let List<Shape> shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.0)];
    for s in shapes { print("{s}: {area(s):.2}"); }
    let label = match p.hp {
        0 => "dead",
        1..=25 => "critical",
        _ => "ok",
    };
    print("{p} {label} {p == Player.named("ann")}");
}
```

- Struct literals name fields: `Player { name: "x", hp: 3 }`; fields with
  defaults may be left out. `==`, hashing, printing and copying are
  generated for every struct, so structs work as `Map` keys.
- Receivers are explicit: `self` (copy), `view self`, `ref self`.
- `match` is an expression; arms are separated by `,`; an arm body can be
  a block (`Err(e) => { log(e); 0 },`). Patterns: literals, ranges,
  strings, `null`, `_`, enum variants binding their fields, `Ok(v)`/`Err(e)`
  on results, and constants. No nested destructuring.
- Operators are methods with known names: `opAdd opSub opMul opDiv opMod
  opNeg`; `opRAdd opRSub opRMul opRDiv` take the left operand when it is
  a number (`2.0 * v` is `v.opRMul(2.0)`; vectors have them all, so
  `2.0 * v`, `1.0 / v`, `1.0 - v` work); `opCmp(self, T o) : int` for
  `< <= > >=`, `format(view self, ref StrBuf b, str spec)` for printing,
  `next(ref self) : T?` to be iterated with `for`, `drop(ref self)` runs
  at end of scope.
- Inheritance: `struct Spinner : Component { ... }` extends one struct.
  `virtual fn update(ref self, f32 dt) { }` may be overridden by declaring
  the same method; `virtual fn name(view self) : str;` must be. Families
  live in `List<Shared<Component>>`; `x is Spinner`, `x as Spinner`
  (`Shared<Spinner>?`; after an unwrap too, `slot.item! is Spinner`),
  `super.update(dt)`.

## Control flow

```bismuth
fn main() {
    for i in 0..3 { print("i = {i}"); }               // 0..n exclusive, 0..=n inclusive
    let List<str> names = ["ann", "bob"];
    for i, name in names { print("{i}: {name}"); }   // index and element
    var List<int> xs = [1, 2, 3];
    for x in ref xs { x *= 10; }                      // by reference: change elements
    var m = Map<str, int>();
    ref m.set("a", 1);
    for k, v in m { print("{k}={v}"); }
    var n = 0;
    while n < 10 {
        n += 3;
        if n == 6 { continue; }
        if n > 7 { break; }
    }
    loop { n -= 1; if n < 0 { break; } }              // loop until break
    let kind = n % 2 == 0 ? "even" : "odd";           // ternary
    let size = if xs.len() > 2 { "big" } else { "small" };   // if is an expression
    print("{xs} {kind} {size}");
}
```

`defer stmt;` runs when the scope exits, on every path (`return`, `?`,
`break`).

Labels (Go style, no `'`): `rows: for ...` then `break rows;` or
`continue rows;` from nested loops; `done: { ... break done; ... }`
leaves a block. `goto name;` jumps only forward to a mark `name:` later in
the same or an enclosing block, never past a `let`/`var` of that block.

## Errors and nulls

```bismuth
enum ParseErr { Empty, NotANumber(str text) }
enum AppError { from ParseErr, TooBig }      // `from`: ? converts ParseErr into AppError

fn parseCount(str text) : int ! ParseErr {
    let t = text.trim();
    if t == "" { return ParseErr.Empty; }    // return the error value itself
    match t.parseInt() {
        Ok(n) => n,                          // and the plain value for success
        Err(e) => ParseErr.NotANumber(t),
    }
}

fn total(str a, str b) : int ! AppError {
    let x = parseCount(a)?;                  // ? returns the error to the caller
    let y = parseCount(b)?;
    if x + y > 1000 { return AppError.TooBig; }
    x + y
}

struct User { str name; str? nickname = null; }

fn main() {
    print("{total("40", "2").or(0)} {total("x", "1").isErr()}");
    match total("", "1") {
        Ok(n) => print("total {n}"),
        Err(e) => print("error {e}"),        // error ParseErr.Empty
    }
    let List<User> users = [User { name: "ann", nickname: "a" }, User { name: "bob" }];
    let bob = users.find(u => u.name == "bob");   // User?
    print(bob?.nickname ?? "no nickname");        // ?. short-circuits, ?? defaults
    if bob != null {
        print("found {bob.name}");                // narrowed: bob is a User here
    }
}
```

- Results: `f()?`, `.or(fallback)`, `.orElse(e => ...)`, `.expect("msg")`
  (panics), `.isOk()`, `.isErr()`, `.ok()` (`T?`), `.err()`, `match`.
- The error type can be any type: an enum (usual), or `str` for quick
  code (`fn f() : int ! str { return "bad input"; }`). When the value and
  the error are the same type (`str ! str`), a bare value is taken as the
  value and bic warns: write `.Ok(v)` or `.Err(e)`.
- `?` only converts between error types that declare it with `from`.
- A panic ends the program. `core.panicTrap(() => { ... })` returns its
  message (`str?`, null when the body returned) instead, skipping the
  abandoned frames' defers and drops; `core.panicTrapped()` says a trap is
  set; a `--library` has its own runtime, so it hands its panics to its
  host with `core.panicForward(hook)` (the host's `export c fn` that
  panics). `docs/stdlib.md`, Panics.
- `x!` unwraps a nullable or crashes (the linter flags it). Of a nullable
  variable, field or element it is the storage itself, so it can be written
  through: `w.target!.hp = 5;`, `w.count! += 1;`, `ref w.items!.push(x);`,
  `heal(ref w.target!);` (each panics when it is null). Narrowing works
  for locals and copy parameters in `if x != null`, `while x != null`, the
  else of `if x == null`, and after `if x == null { return; }`.

## Generics and lambdas

```bismuth
fn largest<T: Ord>(T a, T b) : T { a > b ? a : b }

struct Stack<T> {
    List<T> items;
}

impl<T> Stack<T> {
    fn new() : Stack<T> { Stack<T> { items: List<T>() } }
    fn push(ref self, T item) { ref self.items.push(item); }
    fn pop(ref self) : T? { ref self.items.pop() }
}

fn apply(fn(int) : int f, int x) : int { f(x) }

fn main() {
    var s = Stack<str>.new();
    ref s.push("a");
    let top = ref s.pop();
    let k = 10;
    let add = (int a, int b) => { let sum = a + b; sum * 2 };   // block body
    print("{largest(3, 9)} {largest("fig", "pear")} {top ?? "-"} {apply(n => n + k, 1)} {add(1, 2)}");
}
```

- Bounds: `Ord`, `Eq`, `Hash`, `Num`, `Int`, `Float`, `Copy`, or a struct
  name (that struct or one extending it). Without a bound, a generic body
  is checked per instance, so `T x` can use whatever the type has.
- Generics are monomorphized; `f<int>(...)` gives type arguments
  explicitly, leading ones may be given and the rest inferred.
- `type Name = T;` is an alias, the very same type; it may be generic
  (`type Grid<T> = List<List<T>>;`, used as `Grid<int>` with every
  argument given), which is how a module re-exports another's generic
  type: `type Ref<T> = refs.Ref<T>;`. `distinct` and ranged types can't
  take type parameters.
- Lambdas: `x => expr`, `(a, b) => expr`, `(int a) => { ...; value }`.
  They capture locals by reference, so a lambda must not outlive what it
  captures (returning or storing one that does is an error).
- Subscribable actions: `std.actions` has `Action<T>`, usually a field
  (`actions.Action<int> scored = {};`: fields need their default written)
  with `ref s.scored.subscribe(fn(view T)) : u64`, `ref s.scored.unsubscribe(id)`
  and `s.scored.emit(value)`. A listener outlives the subscribing call, so
  it can't capture locals or a method's `self`: keep shared state in a
  `Shared`.

```bismuth
import std.actions;

struct Player {
    int points = 0;
    actions.Action<int> scored = {};

    fn score(ref self, int n) {
        self.points += n;
        self.scored.emit(n);
    }
}

struct Hud { int shown = 0; }

fn main() {
    var p = Player {};
    var hud = new Hud {};
    let id = ref p.scored.subscribe(n => { hud.shown += n; });
    ref p.score(10);
    ref p.scored.unsubscribe(id);
    ref p.score(5);
    print("{p.points} {hud.shown}");   // 15 10
}
```

## Collections

```bismuth
import std.collections;

fn main() {
    var List<int> xs = [3, 1, 2];
    ref xs.push(4);
    ref xs.sort();
    let evens = xs.filter(x => x % 2 == 0);           // a new List
    let total = xs.map(x => x * 10).sum();
    let first = xs.find(x => x > 1);                  // int?
    let desc = xs.sortBy((a, b) => a > b);            // a sorted copy; the lambda is "a before b"
    print("{xs} {evens} {total} {first ?? -1} {desc} {xs.contains(2)} {xs[0]} {xs.len()}");
    let last = ref xs.pop();                          // int?, removes it

    var ages = Map<str, int>();
    ref ages.set("ann", 31);
    let a = ages.get("ann") ?? 0;                     // get returns V?
    print("{a} {ages.has("bob")} {ages.keys()} {last ?? 0}");

    var seen = collections.Set<str>();
    ref seen.add("x");
    print("{seen.has("x")} {xs.asSlice().sub(1, 3).toList()}");

    // a Slice only reads; writing the elements takes a MutSlice
    xs.asMutSlice().sortInPlace((a, b) => a > b);
    zero(xs.asMutSlice().sub(0, 1));
    print("{xs} {sumOf(xs.asMutSlice())}");       // a MutSlice passes as a Slice
}

fn zero(MutSlice<int> s) { for x in ref s { x = 0; } }
fn sumOf(Slice<int> s) : int { s.sum() }
```

- `List<T>`: `push` `pop` `get` (`T?`) `set` `insert` `remove` `swapRemove`
  `clear` `truncate` `append` `drain(a, b)` (removes [a, b), returns
  them) `reverse` `sort` `sortByInPlace` `stableSort`
  `stableSortByInPlace` `first` `last` `clone` `asSlice` `asMutSlice`,
  plus every `Slice` method:
  `filter` `map` `each` `fold(init, f)` `find` `findIndex` `any` `all`
  `contains` `indexOf` `count` `countWhere` `sum` `min` `max` `sortBy`
  `stableSortBy` `sorted` `reversed` `join(sep)` `sub(a, b)` (a `Slice` view) `toList`.
  `xs[i]` is bounds-checked (panics when out of range).
- `Slice<T>` (`xs.asSlice()`, `xs.sub(a, b)`) is a read-only view:
  `s[i] = v` and `for x in ref s` through it are errors, wherever it came
  from. `MutSlice<T>` (`xs.asMutSlice()`) is the writable one: element
  writes, `for x in ref s`, `reverseInPlace`, `sortInPlace`, a `sub` that
  stays a `MutSlice`, and every `Slice` method. `asMutSlice()` needs a list
  that may change (`var`, `ref` or by-value parameter), not a view
  parameter or let binding. A `MutSlice<T>` passes as a `Slice<T>`
  implicitly, never the reverse: take `Slice<T>` to read, `MutSlice<T>` to
  write. In shaders they are read-only and read-write storage buffers.
- `Map<K, V>`: `set` `get` (`V?`) `has` `remove` `keys` `values` `len`
  `clear`; `for k, v in m`.
- `std.collections`: `Set` `Deque` `Queue` `Stack` `PriorityQueue`
  `LinkedList` `SortedMap` `SortedSet` `BitSet` `Counter` `MultiMap`.
  `std.linq` adds lazy queries: `xs.query().where(...).select(...).toList()`;
  on a `List` or `Slice`, `xs.where(...)` starts one too, and
  `firstOrDefault(fallback)` / `firstOrDefault(pred, fallback)` give `T`
  (no `default(T)`: pass the fallback; `firstOrNull` gives `T?`).

## Memory

| Kind | Lives | Freed when |
|---|---|---|
| primitives, structs, vectors | stack or inline in their container | scope ends |
| `List`, `Map`, `str`, `StrBuf` contents | a heap buffer the value owns | the owner is dropped |
| `new T { ... }` | heap, reference counted: `Shared<T>` | the last handle drops |
| `arena.alloc<T>(n)` | an `Arena` you own (plain data only) | `arena.reset()` / `arena.free()` |
| `mem.alloc<T>(n)` | raw heap, inside `unsafe` | `mem.free(p)` |

```bismuth
struct Node {
    str name;
    List<Shared<Node>> children;
    Weak<Node>? parent = null;            // Weak breaks reference cycles
}

struct Particle { vec3 pos; f32 life; }

fn main() {
    let root = new Node { name: "root", children: List<Shared<Node>>() };
    let leaf = new Node { name: "leaf", children: List<Shared<Node>>(), parent: root.weak() };
    leaf.name = "leaf2";                  // writes the object; the let fixes only the handle
    print("{leaf.name}'s parent: {leaf.parent?.get()?.name ?? "none"}");

    let frame = Arena(1.mb);
    defer frame.free();                   // runs on every exit path
    var ps = frame.alloc<Particle>(256);  // ArenaSlice<Particle>
    for p in ref ps { p.life = 1.0; }
    print("{ps.len()} {ps.asSlice().countWhere(p => p.life > 0.5)}");
    frame.reset();                        // using ps after this panics
}
```

Copies of a `Shared<T>` share one object: `a == b` and `a.ptrEq(b)` are
true for handles to the same object. A `Shared<T>` passes where a
`view T` or `view T?` is expected, and a `Shared<T>` place as `ref T`
(`bump(ref w.h)`), so helpers take `ref T`/`view T?` and leave the handle to
the caller (one taking a `Shared<T>` by value that it only reads, never reassigns, returns or captures, costs no
count updates: the caller lends it). A view into an object behind a handle
(`g(w.q.items[0], ref w)`, `for s in w.q.items`) that the call or body
could free through another handle to it reads a copy; a `for` over a `Map`
or `for x in ref` there is refused: loop over a copy. Raw pointers `*T`, pointer
arithmetic, `mem.alloc` and unsafe C calls go inside `unsafe { }`;
`fn f() : T unsafe { ... }` makes a body unsafe but stays safe to call,
`unsafe fn f()` makes callers need `unsafe`.

`@inline` before `fn` inlines a small hot helper at every call (bic
otherwise inlines only within a budget at `-O2`/`-O3`/`-Os`); `@noinline`
keeps a rare path (a cache fill, an error) a call so the function around
it stays small enough to inline.

## Concurrency

```bismuth
async fn slowSquare(int x) : int ! str {
    sleep(20.ms);
    if x < 0 { return "negative input"; }
    x * x
}

fn crunch(int n) : int {
    var s = 0;
    for i in 0..n { s += i % 7; }
    s
}

fn produce(Chan<str> ch, int n) {
    for i in 1..=n { ch.send("job {i}"); }
    ch.close();
}

fn main() : void ! str {
    let t = spawn crunch(1000);                             // any function; returns Task<int>
    let a = await slowSquare(4)?;                           // call an async fn and wait
    let (b, c) = await all(slowSquare(5), slowSquare(6))?;  // both, or the first error
    let winner = await race(timeout(1.ms), spawn slowSquare(9));   // index of the first done
    print("{a} {b} {c} {await t} {winner}");

    let ch = Chan<str>(4);                                  // bounded channel
    let producer = spawn produce(ch, 2);
    for job in ch { print(job); }                           // ends when closed and drained
    await producer;

    let hits = Atomic<int>(0);
    let log = Mutex<List<int>>(List<int>());
    parallel for i in 0..100 {                              // iterations run on all cores
        hits.add(1);
        if i % 50 == 0 { log.lock(l => { ref l.push(i); }); }
    }
    var List<f32> vals = [1.0, 2.0, 3.0];
    parallel for v in ref vals { v *= 2.0; }                // each iteration writes its own element
    parallel for v in vals reduce (+) big = 0 {             // per-job copies, merged
        if v > 2.0 { big += 1; }
    }
    print("{hits.load()} {log.get().len()} {big}");
}
```

- `spawn f(args)` starts a task; a task never awaited is cancelled when its
  scope exits. `task.done()`, `task.cancel()`; `join(a, b)` is `all` for
  tasks whose values aren't results; `select(tasks)` gives the index of the
  first done; `blocking(() => ...)` around blocking C
  calls; `yieldNow()`.
- A cancelled task unwinds at its next wait (`sleep`, `await`, a `Chan`'s
  `send`/`recv`, `std.sync` waits such as `Semaphore.acquire`), as a
  dropped Rust future: the code after the wait never runs, defers and drops
  do, and the task it awaits is cancelled too. So release with `defer`
  (`sem.acquire(); defer sem.release();`), since a cancelled task may
  never reach a call after the work;
  a `loop { sleep(1.s); poll(); }` ends by itself. `task.cancelled()` says it ended so (awaiting it then panics). Socket
  waits return `Cancelled` errors instead, for `?` to carry out. An
  `unsafe` body gets no such stops: it runs on, each call of a safe
  function that may wait returning at once with a zeroed result, so a
  loop in one ends itself with `if core.taskUnwinding() { return; }`.
- An async method that changes its receiver: `await ref conn.read()`.
  `for await msg in server.messages<T>()` consumes a stream.
- The compiler rejects writes to shared data from a `parallel for` body or
  a spawned task (including through a `Shared` handle): use `reduce`,
  `Atomic<T>` (`load` `store` `add` `sub` `swap` `compareSwap`),
  `Mutex<T>` (`lock(fn(ref T))` `get` `set`) or `Chan<T>` (`send` `recv`
  `tryRecv` `close`, `sender()`). Copies of these share one object, so pass
  them to tasks by value. `std.sync` has `Oneshot` `Notify` `Semaphore`
  `RwLock` `Watch` `Broadcast` `CancelToken` `WaitGroup` `Barrier`.

## Modules and the standard library

A file is a module; a folder path is a dotted name. `import game.world;`
reads `game/world.bi` beside the main file and is used as `world.f()`;
`import std.collections as c;` renames. An imported module's types may
also be named bare (`Tile` for `world.Tile`, `Biome.Desert`) unless the
file, the prelude or another import has the name; functions and constants
always take the prefix. Top-level names are public unless `priv`. When there is no `world.bi`, `world_linux.bi` / `world_windows.bi` /
`world_darwin.bi` (or `world_unix.bi`) is taken for the target. Names
under `std` are always the standard library.

The program root is the folder of the file you build or run: every import
resolves from there (then from each `-I dir`), never from the importing
file's own folder. So a project's programs (the app,
its test runner, a build script, benches) all sit in that root folder,
and the modules they share sit in folders under it. By convention the
entry is `main.bi` (or the program's name), a module's tests are
`name_test.bi` beside `name.bi` with the data they read in `testdata/`
beside them, and one test program at the root imports and runs them,
since there is no `bic test`.

A project of several executables and libraries can be built with
**bimake** (`bic make`): a `BiMakeLists.txt` at its root, in CMake's
language (`project(app)`, `add_executable(app main.bi)`,
`add_library(engine STATIC engine/api.bi)`, `target_link_libraries(app
PRIVATE engine)`), then `bimake -S . -B build && bimake --build build`.
A linked library's folder becomes an import folder (`-I`); the first
source of a target is the file bic builds. `docs/bimake.md` has the
commands.

The prelude (`std.core`) needs no import: `print` `eprint` `printRaw`,
`panic` `assert` `unreachable` `todo`, `List` `Slice` `Map` `str`
`StrBuf`, `Shared` `Weak` `Arena`, `Result`, number methods (`abs` `min`
`max` `clampTo` `pow` `sqrt` `floor` `round` `roundEven` `trunc`, generic `min` `max` `clamp`
`lerp` `swap`, `fma(a, b, c)` rounded once on every target (plain `a * b + c` is never fused), `PI` `TAU` `E`), vectors and matrices (`dot` `cross`
`length` `normalized` `distance`, swizzles `v.xz`), `Angle` and trig,
`Duration`, `Task` `spawn` `await` `all` `join` `race` `timeout` `sleep`
`Atomic` `Mutex` `Chan`.

| Import | For |
|---|---|
| `std.os` | `args()`, `env(name) : str?`, `setEnv`, `exit(code)`, `cpuCount()` |
| `std.os.process` | `run(["git", "status"]) : Output ! ProcessError` (`status.code`, `stdout`, `stderr`), `start` for a `Child`; `Options.passFds` hands sockets to the child (`net.streamFromFd` there) |
| `std.os.signal`, `std.os.unix`, `std.os.windows`, `std.os.windows.d3d11`/`.dxgi`, `std.os.dbus`, `std.os.osmx` | signals, ioctl/TUN (`std.os.unix` on `--target osmx`: processes, users, limits only; ioctl is ENOSYS), registry/services, Direct3D 11 and DXGI, D-Bus, OSMX IPC, shared memory and desktop windows |
| `std.io.fs` | `readText(path) : str ! IoError`, `read` (bytes), `write(path, text)`, `writeBytes`, `append`, `exists`, `listDir`, `makeDirAll`, `remove`, `removeAll`, `rename`, `stat`, `open` (a `File`: `read` `write` `writeBytes` `seek` `position` `close`) |
| `std.io.stdin` | `readLine() : str?`, `lines()`, `readAll()`, `prompt(q)` |
| `std.time` | `now()` (`.elapsed()`), `unixMillis()`, `Date` `DateTime` `Zone`, RFC 3339, `strftime` |
| `std.cli` | flag parsing: `Command.new(name, about)`, `boolFlag` `strFlag` `intFlag` `arg`, `parseOs()` |
| `std.encoding.json` | `json.encode(value)`, `json.decode<T>(text) : T ! JsonError`, `parse(text) : Value` (`v["k"][0].int() ?? 0`; binding a `Value` copies the tree), `parseDocument(text) : Document` to read big or hot documents flat, no allocation per node (`doc.root().get("k").at(0).int() ?? 0`, `for x in n.items()`, `toValue()`) |
| `std.encoding.*` | `csv` `toml` `yaml` `hex` `base64` `pem` `der`; `shape.of<T>()` lists a type's fields, enum variants and element types as its JSON form sees them, with no value needed |
| `std.net` | messages (`listen`, `connect`, `send`, `messages<T>()`), TCP/UDP streams; `std.net.http` (client `http.get(url)` and `Server`), `std.net.tls`, `std.net.ws`, `std.net.url`, `std.net.ssh`, `std.net.quic`, `std.net.http3` |
| `std.db.sqlite` | `open(path) : Db ! SqlError`, `db.exec(sql, args...)`, `db.query<T>(sql, args...) : List<T>` (rows into a struct by column name) |
| `std.crypto`, `std.crypto.x509`, `std.uuid`, `std.rand` | hashes, HMAC, AEADs, keys, certificates, UUIDs, random numbers |
| `std.collections`, `std.linq`, `std.text.regex` | more collections, lazy queries, regular expressions |
| `std.sync`, `std.stream` | more task coordination, stream utilities |
| `std.actions` | subscribable actions: an `Action<T>` field with `subscribe` `unsubscribe` `emit` |
| `std.io.compression.*` | `deflate` `zlib` `gzip` `lz4` |
| `std.esp`, `std.esp.*` | ESP32 chips: pins, serial ports, I2C, SPI, PWM, ADC, LEDs, watchdog (above, docs/esp32.md) |
| `std.window`, `std.gfx`, `std.gfx.image`, `std.gfx.model`, `std.ui`, `std.audio`, `std.gamepad`, `std.noise`, `std.collision` | windows and input (OSMX: a shared-memory surface the program draws, `NATIVE_OSMX` and `w.present()`), GPU rendering (Vulkan, D3D11/12, Metal, WebGPU), images (`Image.load`: PNG, JPEG, BMP, TGA, PSD, GIF, PNM, HDR), 3D models, immediate-mode GUI, audio, gamepads, noise, collision |
| `std.interop.dl`, `std.interop.com`, `std.interop.winrt`, `std.interop.objc` | C libraries at run time, COM (calling and implementing), WinRT, Objective-C |

## C interop, layout, shaders

- `@link("m") extern c fn cos(f64 x) : f64;` declares a C function (no
  `@link`: the C library). `bic bindgen lib.h -o lib.bi` writes the
  declarations; check them in. `str` arguments go to C as `const char*`.
  `export c fn tick(f32 dt) { }` is callable from C. Functions taking raw
  pointers are `unsafe extern c fn`, called inside `unsafe`.
- `struct S packed { ... }`, `packed(be)` / `packed(le)` for wire formats;
  `S.fromBytes(bytes)` and `s.bytes()`; `comptime assert sizeof(S) == 14;`;
  `@align(16)` and `@pad(4)` per field.
- `@vertex`, `@fragment` and `@compute(x, y, z)` functions are GPU shader
  stages in a subset of the language; `core.shader(f)` gives their
  compiled code. Uniform blocks (`@uniform U u`) and storage buffers
  (`Slice<T>`) are read in place, also in helpers the stage passes them to
  as they are (`walk(u, k)`, `sum(words, k)`): no copy per pixel. A local
  `var [16]vec4 r;` starts zeroed.
- `core.bitcast<u32>(f)` / `core.bitcast<f32>(u)` (also `i32`) reinterpret
  bits between numbers of one width, the same on the CPU and in shaders
  (no `asuint`/`floatBitsToUint`). GPUs fuse `a * b + c` and reorder float
  math; `@precise` on a fn (or a stage, covering what it calls) stops that,
  so its float results match the CPU's bit for bit:
  `@precise fn key(vec4 v) : u32 { core.bitcast<u32>(v.x * v.y + v.z) }`.
- Compute stages (docs/shaders.md §2, Compute): `@workgroup(n) MutSlice<T>`
  parameters are memory the workgroup shares (no binding);
  `workgroupBarrier()`; subgroup built-ins (`subgroupAdd(x)`,
  `subgroupShuffleXor(x, m)`, `subgroupBallotCount(b)`, ...);
  `i8`/`u8`/`i16`/`u16` and `f16` (a prelude struct: `f16(1.5)`,
  `h.toF32()`) in buffers and values; `dot4I8Packed(u32, u32) : i32`;
  cooperative matrices `CoopMatA<E, [rows][cols]E>`, `CoopMatB`,
  `CoopMatAcc` (`load`, `acc.mulAdd(a, b)`, `store`);
  `@compute(64, subgroupSize: 32)`. On the CPU a stage with barriers,
  subgroups or matrices runs under `cpuDispatch(groups, size, inv => ...)`,
  never by calling it per invocation; on the GPU, `dev.computeFeatures()`
  says what the device has and `computePipeline` refuses what it lacks.

```bismuth
@compute(64)
fn sums(@localIndex i32 li, @groupId ivec3 gid, Slice<f32> xs, MutSlice<f32> out, @workgroup(64) MutSlice<f32> part) {
    let s = subgroupAdd(xs[int(gid.x) * 64 + int(li)]);
    if subgroupElect() { part[int(subgroupId())] = s; }
    workgroupBarrier();
    if li == 0 {
        var t = 0.0;
        for k in 0..int(numSubgroups()) { t += part[k]; }
        out[int(gid.x)] = t;
    }
}

fn main() {
    var List<f32> xs = [];
    for i in 0..128 { ref xs.push(f32(i)); }
    var List<f32> out = [0.0, 0.0];
    var List<f32> part = [];
    for i in 0..64 { ref part.push(0.0); }
    let x = xs.asSlice();
    var o = out.asMutSlice();
    var p = part.asMutSlice();
    cpuDispatch(ivec3(2, 1, 1), ivec3(64, 1, 1), inv => sums(inv.localIndex, inv.groupId, x, o, p));
    print("{out}");     // [2016.0, 6112.0]
}
```
- `std.gfx` buffers copy their data. `dev.importBuffer({ memory: bytes })`
  makes one over the program's own memory instead (Vulkan with
  `VK_EXT_external_memory_host`; elsewhere `GfxError.Unavailable`): start
  and length multiples of `dev.hostImport().alignment`, kept mapped and
  unchanged until `destroyBuffer` returns, read-only to shaders unless
  `writable: true`. RADV imports only anonymous writable memory and refuses file
  mappings, and Intel's driver refuses read-only pages (`GfxError.Failed`: read
  the file into anonymous memory and import that). `hostImport().span(offset, size)` is the aligned range
  around unaligned bytes; `BindingsDesc.storageOffsets`/`storageSizes`
  bind part of a storage buffer (limits: `dev.storageLimits()`).

```bismuth
import std.gfx;

// pages: page-aligned memory the program keeps while the buffer lives
fn tensor(gfx.Device dev, Slice<u8> pages, int off, int size, gfx.Buffer out) : gfx.Bindings ! gfx.GfxError {
    let buf = dev.importBuffer({ memory: pages })?;    // no copy
    dev.bindings({ storage: [buf, out], storageOffsets: [off], storageSizes: [size] })
}
```
- `core.includeStr("file.txt")` is a file's text, read at compile time
  (path relative to the source file); it can initialise a `const`.
- Attributes: `@ts` (TypeScript declarations), `@serde(...)` (JSON/YAML
  field options), `@allocator` (a program's own heap). `@ts` gives a type
  with its own `serialize<W>` as `unknown`: put `@ts(as: "...")` on the
  type to give its shape (braces in it escaped, `\{ ... \}`).
- In the spec but not implemented yet: hot reload (`@hot` compiles as a
  plain function, with a warning), `net`'s `codec: .json` and `tickRate`,
  HTTP/2, native arm64 code for Windows. `docs/compiler.md` lists what is
  missing.

## Pitfalls checklist

Before finishing Bismuth code, check:

1. Types before names everywhere; `:` before return types.
2. `ref` on mutating method calls and on `ref` arguments.
3. Every `{` or `}` meant literally inside a string is `\{` / `\}`.
4. No `Ok(...)` / `Err(...)` calls (a value or an error converts; `.Ok(v)` /
   `.Err(e)` only where both sides have its type); no `+` on strings.
5. Float literals are `f32` unless typed; no int/float mixing; explicit
   conversions between every numeric type.
6. Results are handled; nullables are checked before use.
7. `var` for anything assigned or mutated after creation, handles included.
8. Collections aren't changed while a `for` loop walks them.
9. Each `std` module used is imported (`import std.io.fs;`); prelude items
   aren't.
10. `bic check file.bi` passes (and `bic fmt -w` for layout).

## More

The full documentation is in `docs/` beside this file when the skill was
installed by `bic install`, or `docs/` at the root of the Bismuth
repository (https://git.philab.io/ryan/bismuth):

- `docs/spec.md`: the language definition
- `docs/stdlib.md`: every std module, type and function
- `docs/tooling.md`: bic's commands, install/upgrade, fmt, ts, the language server
- `docs/c-interop.md`, `docs/shaders.md`, `docs/graphics.md`, `docs/compiler.md`

Read the relevant one before using an API this guide doesn't show; don't
guess std signatures. The repository's `samples/` and `wiki/` have
complete, runnable programs.
