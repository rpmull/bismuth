# System modules

The modules for talking to the machine: `std.os`, `std.os.process`,
`std.io.fs`, `std.io.stdin`, `std.time`, `std.rand` and `std.gfx.image`
(used in code as `os`, `process`, `fs`, `stdin`, `time`, `rand` and
`image`). They behave the same on Linux, Windows and macOS. Per-OS details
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
| `os.setEnv(name, value) : bool`, `os.unsetEnv(name) : bool` | change this process's environment (and its children's); false for a name that is empty or has `=` |
| `os.envVars() : List<(str, str)>` | the whole environment, as (name, value) pairs |
| `os.exit(code) : never` | exit now, after flushing stdout; pending `defer`s don't run |
| `os.pid()`, `os.hostname()`, `os.cpuCount()` | process and machine facts |

## process

`std.os.process` runs other programs: give it the arguments as a list,
and they reach the program exactly as written. There is no shell in
between, so spaces, quotes and `*` in an argument need no escaping (and
pipes and redirections aren't available: do them with the streams below).

```bismuth
let r = process.run(["git", "status", "--short"])?;
print("git said {r.stdout} and exited with {r.status}");
```

`run` waits for the program and returns an `Output`: its `status`, and
everything it wrote to `stdout` and `stderr` (it always pipes those two,
whatever the options say). For more control, `start`
returns a `Child` while the program runs. `Options` say what each
standard stream is connected to (`.inherit`, the default; `.pipe`; or
`.discard`), the working directory (`cwd`) and the environment
(`setEnv`, `removeEnv`, and `clearEnv: true` to start from an empty one):

```bismuth
var opts = process.Options { stdout: .pipe, cwd: "build" };
ref opts.setEnv("CC", "clang");
ref opts.removeEnv("CFLAGS");
let make = process.start(["make", "-j8"], opts)?;
var List<u8> chunk = [];
while make.readStdout(ref chunk)? > 0 {
    print("{chunk.len} bytes of output so far");
}
print("make: {make.wait()?}");
```

| `Child` | |
|---|---|
| `pid()` | the process id |
| `writeStdin(text)`, `writeStdinBytes(bytes)`, `closeStdin()` | feed a piped stdin; closing it ends the child's input |
| `readStdout(ref buf, max)`, `readStderr(ref buf, max)` | append what has arrived (waiting for some); 0 at the end |
| `readStdoutText()`, `readStderrText()` | read one stream to its end |
| `output(input = "")` | feed stdin, read stdout and stderr together, wait: an `Output` |
| `wait()`, `tryWait()` | the `ExitStatus`; `tryWait` returns null while it runs |
| `kill()` | end it now (SIGKILL; `TerminateProcess` on Windows) |

An `ExitStatus` has `code` (an `int?`), `signal` (set instead of `code`
when a signal ended it, on Linux and macOS) and `success()`. Errors are
`process.ProcessError`: `NotFound`, `PermissionDenied`, `InvalidInput`,
`NotPiped` and `Io`.

When both stdout and stderr are piped, read them with `output`: reading
one to its end while the program fills the other pipe would leave both
waiting. `output` serves whichever is ready.

A complete program that runs itself as the child, so it works anywhere:

```bismuth
import std.os;
import std.os.process;

// As the child, it shouts back its input, says where the greeting came
// from, and fails on purpose.
fn child() unsafe {
    var [256]u8 buf;
    let n = core.read(0, mem.cast<u8>(mem.addr(buf)), 256);
    let input = n > 0 ? core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n) : "";
    print("{os.env("GREETING") ?? "hi"}, {input.toUpper()}!");
    eprint("a warning on stderr");
    os.exit(3);
}

fn main() : void ! process.ProcessError {
    let args = os.args();
    if args.len > 1 && args[1] == "--child" {
        unsafe { child(); }
    }

    var opts = process.Options { stdin: .pipe, stdout: .pipe, stderr: .pipe };
    ref opts.setEnv("GREETING", "hello");
    let c = process.start([args[0], "--child"], opts)?;
    let out = c.output("world")?;
    print("stdout: {out.stdout.trimEnd()}");
    print("stderr: {out.stderr.trimEnd()}");
    print("status: {out.status}, success: {out.status.success()}");

    match process.run(["surely-not-installed-anywhere"]) {
        Ok(r) => print("it ran?"),
        Err(e) => print("error: {e}"),
    }
}
```

```
stdout: hello, WORLD!
stderr: a warning on stderr
status: exit code 3, success: false
error: ProcessError.NotFound("surely-not-installed-anywhere")
```

## fs

Paths are strings; `/` works as a separator on every OS. Every call that
can fail returns `T ! fs.IoError`, which is `NotFound(path)`,
`PermissionDenied(path)`, `Exists(path)` or `Other(message)`.

| Function | |
|---|---|
| `fs.readText(path) : str` | a whole file as text |
| `fs.read(path) : List<u8>` | a whole file as bytes |
| `fs.write(path, text)`, `fs.append(path, text)` | create/truncate, or append |
| `fs.writeBytes(path, bytes)` | write a `List<u8>` |
| `fs.exists(path) : bool`, `fs.remove(path)`, `fs.setExecutable(path)` | `remove` deletes a file or a link; `setExecutable` sets mode 0755 and does nothing on Windows |
| `fs.makeDir(path, perm = 0o755)`, `fs.makeDirAll(path, perm)` | one directory, or it and the parents it lacks (existing ones are fine) |
| `fs.removeDir(path)`, `fs.removeAll(path)` | an empty directory, or a whole tree (links are removed, not followed) |
| `fs.listDir(path) : List<str>` | entry names, sorted |
| `fs.stat(path) : FileInfo`, `fs.lstat(path)` | `kind` (`.file` `.dir` `.symlink` `.other`), `size`, `mode`, `mtimeNanos`, `atimeNanos`, `inode`, `device`, `nlink`, `uid`, `gid`; `lstat` describes a link itself |
| `fs.rename(from, to)` | move, replacing a file at `to` (atomic on one file system) |
| `fs.realPath(path) : str` | absolute, with links, `.` and `..` resolved |
| `fs.symlink(target, link)`, `fs.readLink(path) : str` | make and read symbolic links (Windows needs Developer Mode) |
| `fs.setTimes(path, atimeNanos, mtimeNanos)` | access and modification times, nanoseconds since 1970 |
| `fs.chmod(path, mode)`, `fs.chown(path, uid, gid)` | permission bits (on Windows only the owner's write bit: read-only or not); owner and group, -1 to keep one (not on Windows) |
| `fs.syncDir(path)` | make the entries of a directory durable, after a create or rename in it |
| `fs.open(path, mode, perm = 0o644) : File` | streaming access; `mode` is `.read` (default), `.write`, `.append`, `.readWrite` or `.createNew` (must not exist yet: `Exists` otherwise) |

On Windows paths go to the wide (UTF-16) calls, so names outside the code
page work.

A durable, atomic replacement writes a temporary file, syncs it, renames
it over the old one and syncs the directory:

```bismuth
var f = fs.open("state.json.tmp", .createNew)?;
ref f.write(json)?;
ref f.sync()?;
ref f.close();
fs.rename("state.json.tmp", "state.json")?;
fs.syncDir(".")?;
```

A `File` has `read(ref buf, max)`, `readAll()`, `write(text)`, `sync()` and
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

## stdin

`std.io.stdin` reads the program's standard input: what someone types at
the terminal, or what another program pipes in.

```bismuth
import std.io.stdin;

fn main() {
    let name = stdin.prompt("Your name: ") ?? "nobody";
    let age = (stdin.prompt("Age: ") ?? "").trim().parseInt().or(0);
    print("Hello {name}, next year you'll be {age + 1}.");

    for line in stdin.lines() {          // the rest, until the end of input
        print("> {line}");
    }
}
```

| Function | |
|---|---|
| `stdin.readLine() : str?` | the next line, without `\n` or `\r\n`; `""` for an empty line, null at the end of input |
| `stdin.prompt(question) : str?` | prints `question` without a newline, then `readLine()` |
| `stdin.lines()` | each line in turn: `for line in stdin.lines()` |
| `stdin.readAll() : str` | everything left, up to the end of input |

They share one buffer, so they can be mixed without losing input between
them, and anything printed without a newline shows before the program
waits. The end of input is Ctrl+D at a terminal (Ctrl+Z, Enter on
Windows), or the end of whatever was piped in. Bytes come through
unchanged, so UTF-8 stays UTF-8. Read from one thread at a time.

## time

| | |
|---|---|
| `time.now() : Instant` | a monotonic clock reading |
| `instant.elapsed() : Duration`, `a - b`, `a.since(b)`, `instant + d` | intervals |
| `time.unixMillis() : int` | wall-clock time |
| `time.sleep(d)` (also `sleep(d)` in the prelude) | wait; a cancelled task unwinds here instead (see [Concurrency](Concurrency.md)) |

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
| `rng.next() : u64`, `rng.range(lo, hi)` (both ends inclusive), `rng.index(n)` in [0, n), `rng.float() : f64` in [0, 1), `rng.uniform(lo, hi) : f64`, `rng.chance(p) : bool` | |
| `rand.range(lo, hi)`, `rand.float()`, `rand.seed(s)` | a global generator, for quick use |

Use your own seeded `Rng` for anything that must replay deterministically,
such as procedural generation or lockstep simulations.

Ranges are unbiased (`below(n)` uses Lemire's method). There are also
`normal`, `exponential`, `poisson`, `shuffle`, `choose`, weighted choice
with `rand.Weighted`, and random points in and on circles, spheres and
discs: see [Game maths](Game-Math.md#randomness).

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
`savePpm(path)`, `checksum()` (a quick fingerprint of the pixels, for
tests). `normalAt(x, y)` is the normal of a built-in bumpy height field
sized to the image, for lighting demos; it doesn't read the pixels.
`Color.new(r, g, b, a = 255)`, `Color.gray(f32)`,
`Color.rgbf(f32, f32, f32)`.

PNG files load with `Image.loadPng(path)` and save with `savePng(path)`;
see [Compression and images](Compression-and-Images.md#png).

## Loading libraries at run time

`dl` is covered on the [C interop](C-Interop.md#loading-libraries-at-run-time)
page.
