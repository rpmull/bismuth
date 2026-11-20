# System modules

The modules for talking to the machine: `std.os`, `std.io.fs`, `std.time`,
`std.rand` and `std.gfx.image` (used in code as `os`, `fs`, `time`, `rand`
and `image`). They behave the same on Linux, Windows and macOS. Per-OS details
live in `*_linux.bi`, `*_windows.bi`, `*_darwin.bi` and `*_unix.bi` files
inside `std/`.

```bismuth
import std.io.fs;
import std.os;
import std.time;
import std.rand;

fn main() : void ! fs.IoError {
    let start = time.now();

    if !fs.exists("out") { fs.makeDir("out")?; }
    fs.write("out/notes.txt", "first line\n")?;
    fs.append("out/notes.txt", "second line\n")?;
    let text = fs.readText("out/notes.txt")?;
    for line in text.lines() { print("> {line}"); }
    print("files in out: {fs.listDir("out")?}");
    fs.remove("out/notes.txt")?;

    print("user's home is set: {os.env("HOME") != null}, cpus: {os.cpuCount() > 0}");

    var rng = rand.Rng.new(42);                 // seeded: the same numbers every run
    let roll = ref rng.range(1, 6);             // 1 to 6, inclusive
    print("rolled a die: {roll >= 1 && roll <= 6}");

    print("took under a second: {start.elapsed() < 1.s}");
}
```

```
> first line
> second line
files in out: ["notes.txt"]
user's home is set: true, cpus: true
rolled a die: true
took under a second: true
```

## os

| Function | |
|---|---|
| `os.args() : List<str>` | the command line; `args[0]` is the program |
| `os.env(name) : str?` | an environment variable, or null |
| `os.exit(code) : never` | exit now; pending `defer`s don't run |
| `os.pid()`, `os.hostname()`, `os.cpuCount()` | process and machine facts |

## fs

Paths are strings; `/` works as a separator on every OS. Every call that
can fail returns `T ! fs.IoError`.

| Function | |
|---|---|
| `fs.readText(path) : str` | a whole file as text |
| `fs.read(path) : List<u8>` | a whole file as bytes |
| `fs.write(path, text)`, `fs.append(path, text)` | create/truncate, or append |
| `fs.writeBytes(path, bytes)` | write a `List<u8>` |
| `fs.exists(path) : bool`, `fs.remove(path)`, `fs.makeDir(path)` | |
| `fs.listDir(path) : List<str>` | entry names |
| `fs.open(path, mode) : File` | streaming access; `mode` is `.read` (default), `.write`, `.append` or `.readWrite` |

A `File` has `read(ref buf, max)`, `readAll()`, `write(text)` and
`close()`. They change the file handle, so they're called with `ref`;
`?` applies to the whole `ref` call:

```bismuth
var f = fs.open("log.txt", .append)?;
defer ref f.close();
ref f.write("started\n")?;
```

Packed structs read and write as raw bytes with no copying beyond the
buffer: `Header.fromBytes(bytes)?` and `header.bytes()`. For other types,
`core.encode`/`core.decode` give a compact binary format, handy for save
files ([Standard library overview](Standard-Library.md#compiler-intrinsics)).

## time

| | |
|---|---|
| `time.now() : Instant` | a monotonic clock reading |
| `instant.elapsed() : Duration`, `a - b`, `a.since(b)` | intervals |
| `time.unixMillis() : int` | wall-clock time |
| `time.sleep(d)` (also `sleep(d)` in the prelude) | wait; returns early if the task is cancelled |

`Duration` is a prelude type: write durations as `16.ms`, `2.s`, `5.us`,
`100.ns` or `3.minutes`; compare them with `<`; convert with `.secs()`
(`f64`) and `.millis()` (`int`). They print as `16.0ms`.

Dates, times of day, wall-clock `Timestamp`s, time zones and formatting
are on their own page: [Dates and times](Dates-and-Times.md).

A frame loop:

```bismuth
var last = time.now();
while running {
    let now = time.now();
    let dt = f32((now - last).secs());
    last = now;
    update(dt);
}
```

## rand

A fast, seedable generator (xoshiro256**, seeded through splitmix64).

| | |
|---|---|
| `rand.Rng.new(seed)`, `rand.Rng.fromTime()` | your own generator; call its methods with `ref` |
| `rng.next() : u64`, `rng.range(lo, hi)` (both ends inclusive), `rng.float() : f64` in [0, 1), `rng.chance(p) : bool` | |
| `rand.range(lo, hi)`, `rand.float()`, `rand.seed(s)` | a global generator, for quick use |

Use your own seeded `Rng` for anything that must replay deterministically,
such as procedural generation or lockstep simulations.

## image

A simple CPU-side RGBA image, mostly for tools, tests and procedural
textures:

```bismuth
import std.gfx.image;

fn main() {
    var img = image.Image.new(256, 256);
    parallel for x in 0..img.w, y in 0..img.h {
        img[x, y] = image.Color.rgbf(f32(x) / 255.0, f32(y) / 255.0, 0.5);
    }
    img.savePpm("gradient.ppm").expect("write");
    print("wrote {img.w}x{img.h}");
}
```

`Image.new(w, h)`, `img[x, y]` (read and write), `w`, `h`,
`normalAt(x, y)` (a surface normal from the image as a height map),
`savePpm(path)`. `Color.new(r, g, b, a = 255)`, `Color.gray(f32)`,
`Color.rgbf(f32, f32, f32)`.

## Loading libraries at run time

`dl` is covered on the [C interop](C-Interop.md#loading-libraries-at-run-time)
page.
