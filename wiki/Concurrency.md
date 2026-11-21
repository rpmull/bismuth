# Concurrency

Bismuth has two built-in models, made for the two kinds of concurrent work a
game or server does:

| Model | For | Syntax |
|---|---|---|
| **Tasks** | waiting: sockets, files, timers, background jobs | `async fn`, `spawn`, `await`, `all`, `race`, `timeout` |
| **Data parallelism** | crunching: particles, pixels, physics, big arrays | `parallel for`, `reduce`, `chunk:`, `tile:` |

For the state they share there are `Atomic<T>`, `Mutex<T>` and channels
(`Chan<T>`). All of these are prelude types: no import needed.

## Tasks: `async`, `spawn`, `await`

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

fn main() : void ! str {
    let t = spawn crunch(1_000_000);                       // starts now, in the background
    let a = await slowSquare(4)?;                          // wait for one result
    let (b, c) = await all(slowSquare(5), slowSquare(6))?; // wait for both; fails if either fails
    print("a {a}, b {b}, c {c}, crunch {await t}");

    let slow = spawn slowSquare(9);
    let winner = await race(timeout(1.ms), slow);          // the index of whichever finished first
    print(winner == 0 ? "timed out" : "finished");
}
```

```
a 16, b 25, c 36, crunch 2999997
timed out
```

- `spawn f(args)` starts `f` in the background and returns a `Task<T>`. Any
  function can be spawned, `async` or not.
- `await task` waits for its result. `await f(args)` calls an `async fn`
  and waits in one step.
- `all(a, b)` waits for both result tasks and gives a tuple of their values,
  or an error if either failed (`a`'s first); `join(a, b)` is the same for
  tasks that don't return results. `race(a, b)` gives
  the index (0 or 1) of the first to finish. `timeout(d)` is a task that
  finishes after `d`.
- `task.done()` asks without waiting; `task.cancel()` asks it to stop.

**Structured lifetime:** a task that's never awaited is cancelled when the
scope that spawned it exits, so no task outlives the code that created it.
Cancellation is cooperative: blocking standard-library operations (`sleep`,
channel receives, every socket wait) check for it and return promptly, with
`NetError.Cancelled` for network calls.

Today each task runs on its own OS thread, so spawning thousands of tasks
at once is expensive. A server handling many connections should use the
`http` server or one task per connection, which is what the std server does.

### Async streams

`for await` consumes a stream of values as they arrive, such as messages on
a server:

```bismuth
async fn runServer() : void ! net.NetError {
    let server = net.listen(":7777", { proto: .udp })?;
    for await msg in server.messages<PlayerState>() {
        print("player {msg.id} at {msg.pos.xz}");
        server.broadcast(msg)?;
    }
}
```

## `parallel for`

Each iteration of a `parallel for` runs as a job on a shared thread pool
sized to the machine. The compiler **checks that the iterations are
independent**: each one may write only to its own element, and shared data
can only be read.

```bismuth
import std.gfx.image;

struct Particle { vec3 pos; vec3 vel; f32 life; }

fn main() {
    var ps = List<Particle>();
    for i in 0..10_000 {
        ref ps.push(Particle { pos: vec3(0), vel: vec3(f32(i % 10), 5, 0), life: f32(i % 3) });
    }

    let dt = 0.1;
    parallel for p in ref ps {          // p is this iteration's own element
        p.vel.y -= 9.8 * dt;
        p.pos += p.vel * dt;
        p.life -= dt;
    }

    parallel for p in ps reduce (+) alive = 0 {   // each job counts; the counts are summed
        if p.life > 0.0 { alive += 1; }
    }
    print("alive {alive} of {ps.len()}");

    var img = image.Image.new(64, 32);
    parallel for x in 0..img.w, y in 0..img.h {   // 2D: one job per tile
        img[x, y] = image.Color.gray(f32(x + y) / 94.0);
    }
    print("corner {img[63, 31]}");
}
```

```
alive 6666 of 10000
corner Color { r: 255, g: 255, b: 255, a: 255 }
```

Writing to anything shared is a compile error that suggests the fix:

```bismuth
var total = 0;
parallel for i in 0..100 {
    total += i;   // error: parallel for: iterations may only write to their own element;
}                 //        total is shared (use reduce, Atomic<T>, Mutex<T> or Chan<T>)
```

### Reductions

`reduce (op) name = init` gives each job its own copy of `name`, starting
at `init`, and merges the copies with `op` at the end. That's how to
combine results without a lock:

```bismuth
parallel for p in particles reduce (+) alive = 0 {
    if p.life > 0 { alive += 1; }
}
```

### Tuning granularity

The defaults split the range sensibly for the machine. When profiling shows
jobs are too small or too large:

```bismuth
parallel(chunk: 256) for i in 0..n { /* 256 iterations per job */ }
parallel(tile: 16x16) for x in 0..w, y in 0..h { /* 16×16 tiles per job */ }
```

## Shared state

When work doesn't fit those patterns, use the synchronized types. The
compiler rejects writes to plain shared data from a parallel body or a
spawned task, so these are the only ways to share mutable state. That
includes objects behind a `Shared` handle: a task may read a `Shared` handle it is given, but a
write through it, in the task or in any function it calls, is an error
("spawn f: the task writes to the Score behind a Shared handle that other
threads also hold"). See
[Memory management](Memory-Management.md#11-memory-and-threads).

```bismuth
fn produce(Chan<str> ch, int n) {
    for i in 1..=n { ch.send("job {i}"); }
    ch.close();
}

fn main() {
    let hits = Atomic<int>(0);
    let log = Mutex<List<int>>(List<int>());
    parallel for i in 0..100 {
        hits.add(1);
        if i % 25 == 0 { log.lock(l => { ref l.push(i); }); }
    }
    print("hits {hits.load()}, logged {log.get().len()}");

    let ch = Chan<str>(4);                 // a bounded channel, capacity 4
    let producer = spawn produce(ch, 3);
    for job in ch { print("got {job}"); }  // ends when the channel is closed and drained
    await producer;
}
```

```
hits 100, logged 4
got job 1
got job 2
got job 3
```

| Type | Methods |
|---|---|
| `Atomic<T>` (integers) | `load` `store` `add` `sub` `swap` `compareSwap` |
| `Mutex<T>` | `lock(fn(ref T))` runs the lambda with the lock held; `get` (a copy) and `set` |
| `Chan<T>` | `Chan<T>(capacity = 64)`, `send` (blocks when full; false once closed), `recv : T?` (null once closed and empty), `tryRecv`, `close`, `len`, `for x in ch` |

Copies of an `Atomic`, `Mutex` or `Chan` share the same underlying object,
so pass them to tasks by value.

**Don't share changing state through a `Shared` handle.** The compiler
rejects writes through a shared object from a `parallel for` body or a
`spawn`ed task, but it doesn't see what a closure handed to a task
captures, or the spawning code writing to an object while a task reads it.
Use a `Mutex<T>` for state that changes. See
[Memory management](Memory-Management.md#11-memory-and-threads).

## How it runs

- `parallel for` jobs run on a shared pool with one worker per core.
  Spawned tasks run on their own OS threads for now; the spec's single
  scheduler for both models isn't built yet.
- Reference counts (`Shared`) are plain increments until the program starts its
  second thread, then atomic. Single-threaded programs pay nothing for
  thread safety.
- stdout skips its lock until a second thread starts.

## Next

- [Networking](Networking.md): where `async` does most of its work
- [Performance](Performance.md): measuring and tuning
