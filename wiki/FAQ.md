# FAQ and troubleshooting

## Compile errors you'll meet early

**`type mismatch: expected f32, got i32 (convert explicitly: f32(x))`**
There are no implicit conversions. Write the conversion: `f32(a)`. For
narrowing, `u8(x)` is checked; use `u8.wrap(x)` or `u8.clamp(x)` when
that's what you mean.

**`parameter p takes a reference: pass `ref p``**
The function takes `ref`, so the call site must say so: `heal(ref p, 10)`.

**`close mutates f: mark the call with ref (`ref f.close(...)`)`**
Methods declared with `ref self` are called as `ref f.close()`. The same
goes for `defer ref f.close();`.

**`unhandled result of type i64 ! E: use ?, .or(...), .expect(...) or match`**
A result can't be ignored. Propagate it with `?`, give a fallback with
`.or(x)`, assert with `.expect("why")`, or `match` on it.

**`error type NetError does not convert to HttpError (declare `from NetError` in HttpError)`**
`?` only converts errors that the function's error type declares with
`from`. Define your own error enum that absorbs the ones you use:

```bismuth
enum AppError { from net.NetError, from http.HttpError }
fn main() : void ! AppError { ... }
```

**`me may be null: use ?.name or check it against null first`**
`T?` must be checked: `me?.name ?? "nobody"`, or `if me != null { ... }`
(inside, `me` is a plain `T`).

**`match on Team is not exhaustive: missing [Spectator]`**
Cover every variant, or add `_ => ...`.

**`call to async fn tcpConnect must be awaited or spawned`**
Every socket operation is `async`. Write `await net.tcpConnect(...)`, or
`spawn` it to run in the background. `await` works in any function, not
only in `async fn`s; mark a function `async` when callers should be able to
run it as a task and wait for it.

**`parallel for: iterations may only write to their own element; total is shared`**
Use `reduce (+) total = 0` on the loop, or an `Atomic<T>`, `Mutex<T>` or
`Chan<T>`. See [Concurrency](Concurrency.md#reductions). Writing
`list[i]` where `i` is the loop variable counts as the iteration's own
element; computed indices like `list[y * w + x]` don't, so use an
`image.Image` (`img[x, y]`) for 2D data, or a 1D loop.

**`spawn f: the task writes to the Score behind a Shared handle that other threads also hold`**
A spawned task (or a `parallel for` body) can read a `Shared` handle it is given,
but not write through it, in its own code or in any function it calls:
other threads hold the same object. Put the shared state in a
`Mutex<Score>` (`s.lock(sc => { sc.points += 1; })`), an `Atomic<int>`,
or send results back over a `Chan<T>`; or give the task its own copy.

**`strings are not concatenated with +; use interpolation "{a}{b}"`**
As it says. In loops, use a `StrBuf` or collect into a `List<str>` and
`join`.

**`cannot assign to name: it is a let binding (use var)`**
`let` is fixed; `var` can be reassigned.

**`[3]str has no method sorted`**
An untyped `[a, b, c]` literal is a fixed array, which only has `.len` and
indexing. Give it a `List` type to get the list methods:
`let List<str> words = ["a", "b", "c"];`.

**`t2.target may be null: use ?.name or check it against null first`, after checking it**
A null check narrows a field only when the field belongs to a local
variable or copy parameter and the checked code can't change that variable
(no assignment to it, no `ref` pass or `ref` method call on it, no lambda
assigning it). Fields reached through a `Shared` handle, a `ref`/`view` parameter
(including `ref self`) or a pointer aren't narrowed, since other code could
change them in between. Copy the field into a local first:
`let target = t2.target; if target != null { ... }`.

**`cannot assign a nullable value to cur here`**
After a null check (`if cur != null { ... }`, `while cur != null`, or
`if cur == null { break; }`), `cur` is a plain `T` and you can assign it:
`cur = cur.next;` makes it nullable again for the rest of that block,
while a non-null value keeps it narrowed. What's refused is assigning a
nullable value inside a loop (or lambda) that sits inside the check, since
the loop's next turn would use the null. Check inside the loop instead:

```bismuth
var cur = head;
while cur != null {
    print("{cur.value}");
    cur = cur.next;
}
```

A variable that some lambda assigns is never narrowed: calling the lambda
could set it to null between the check and the use.

**`cannot copy a value of type X: it defines drop but not clone`**
A type with a `drop` method can't be copied silently, or the cleanup would
run twice. Pass it as `view`/`ref`, or give it a `clone` method. See
[Memory management](Memory-Management.md#9-cleaning-up-drop-and-defer).

**`mem.alloc requires unsafe`**
Raw memory is only available in `unsafe { }`. You rarely need it: use
`List`, an `Arena`, or `new T { }`.

**`?.` after `?`**
`fs.readText(p)?.len` reads as a null-safe access. To take a field of an
unwrapped result, use parentheses: `(fs.readText(p)?).len`.

**`fn f() : T -> { ... }` is an error**
That's the pre-November-2026 function syntax. Run `bic fmt --fix -w .` to
rewrite it.

**`Rc is now called Shared` (warning)**
`Rc<T>` was renamed `Shared<T>`; `bic fmt --fix -w .` rewrites it too.

**`@hot: hot reload is not implemented yet`**
A warning, not an error: the function compiles normally. See the
[Roadmap](Roadmap.md#in-the-spec-not-implemented-yet).

## Running programs

**How do I pass arguments to my program?**
Put them after the file: `bic run game.bi --level 3`. Read them with
`os.args()` (`args[0]` is the program).

**Where's my executable?**
`bic build game.bi` writes `./game` (`game.exe` for Windows) in the current
directory; `-o path` chooses another.

**My program can't find a shared library.**
Put `libfoo.so` / `foo.dll` / `libfoo.dylib` beside the executable (or
beside the `.bi` file for `bic run`). Linux executables search their own
directory first (RUNPATH `$ORIGIN`).

**TLS fails with "certificate verify failed: unknown issuer".**
The server's certificate does not chain to a CA the system trusts (a
private CA, or a self-signed certificate). Give the CA with `caFile` or
`roots`, or pin the server's key with `tls.Verifier.pinned`. TLS itself
needs no library: it is written in Bismuth.

**`gfx.open` fails with `Unavailable`.**
The GPU driver or API isn't present (no Vulkan loader on Linux, for
example). The error says which. Try `BISMUTH_GFX=d3d11` on Windows, which
also works in VMs through WARP.

**`window.open` fails with `NoDisplay`.**
There's no display server (an SSH session or a container). On Linux,
`window` uses Wayland when `WAYLAND_DISPLAY` is set and X11 otherwise
(`BISMUTH_WINDOW=x11` or `wayland` forces one). Set `WAYLAND_DISPLAY` or
`DISPLAY`, or run under `Xvfb` for testing.

**Output from a C library and from `print` comes out of order.**
They use separate buffers. Let one side do the printing, or flush C's
`stdout` where order matters.

**On Apple Silicon, does it run natively?**
Yes: on Apple Silicon `bic` is an arm64 executable and builds arm64
Mach-O by default (`--arch amd64` still builds x86-64, which runs through
Rosetta 2). See [#9](https://git.philab.io/ryan/bismuth/issues/9).

## Language questions

**Is there a garbage collector?**
No. Values are owned by their scope; shared objects are reference-counted
(`new T { }`), with `Weak<T>` to break cycles; arenas handle bulk
allocations. The [Memory management](Memory-Management.md) tutorial
explains it from the beginning.

**Can I overload operators?**
Yes: define `opAdd`, `opSub`, `opMul`, `opCmp` and friends as methods. See
[Operators and protocols](Language-Tour.md#operators-and-protocols).

**Are there classes, inheritance or interfaces?**
Structs with methods, and single inheritance between structs:
`struct Spinner : Component` takes `Component`'s fields and methods, and
replaces the ones `Component` marks `virtual fn` (a game engine's script
components, in a few lines). There are no classes, constructors,
`protected` or multiple inheritance, and no interfaces without fields yet.
Enums with data, generics with constraints (`T: Ord`, or `T: Component`
for a base struct) and protocol methods (`format`, `next`, `drop`, the
`op*` methods) cover the rest. See
[Inheritance](Language-Tour.md#inheritance-and-virtual-methods).

**Are there exceptions?**
No. Recoverable errors are `T ! E` values; unrecoverable bugs `panic`
(or fail an `assert`, `expect` or bounds check), which ends the program
with a message.

**What does integer overflow do?**
Arithmetic wraps. Conversions between types are checked, and ranged types
check their range. Use `T.check(x)` when you want an error instead.

**Is there a package manager?**
Not yet. Share modules as `.bi` files or git submodules beside your
program; `import name;` finds `name.bi` next to the main file, and
`import vendor.lib;` finds `vendor/lib.bi`. A
project manifest is on the [Roadmap](Roadmap.md#toolchain-and-compiler).

**How stable is the language?**
It's young (versions are `0.1.x`). Syntax changes come with a
`bic fmt --fix` rewrite, as the November 2026 function-syntax change did.
The [open questions](Roadmap.md#open-design-questions) are where change is
most likely.

## Reporting a problem

Open an issue at <https://git.philab.io/ryan/bismuth/issues> with the
smallest program that shows it, the command you ran, and `bic version`.
An "internal compiler error" is always a compiler bug.
