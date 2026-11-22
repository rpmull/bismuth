# Tutorial: a UDP tunnel

A tunnel carries datagrams between two machines inside packets of its
own. Programs on one side send to the **entry** as if it were the real
server; the entry wraps each datagram in a frame and sends it to the
**exit**, which unwraps it and sends it to the **target**. Replies come
back the same way. Real tunnels (WireGuard, game relays, VPNs) add
encryption and much more; this one is small enough to read in one
sitting and has the same bones.

```
 client ──datagram──▶ entry ══frame══▶ exit ──datagram──▶ target
 client ◀─datagram─── entry ◀═frame═══ exit ◀─datagram─── target
```

It's part of the [tutorials](Tutorials.md); the code is in
[`examples/tutorials/udp-tunnel/`](../examples/tutorials/udp-tunnel).

```bash
cd examples/tutorials/udp-tunnel
bic run main.bi demo                    # target, exit, entry and two clients, in one process
bic run sessions_test.bi                # the session table and frame format

# for real, on two machines:
bic run main.bi exit  --listen :7000 --target 127.0.0.1:9000
bic run main.bi entry --listen 127.0.0.1:5000 --exit tunnel.example:7000
```

The demo's target answers in capitals, and the clients only know the
entry's address:

```
ann sent "hello", got "HELLO"
bob sent "tunnels are fun", got "TUNNELS ARE FUN"
ann sent "same session again", got "SAME SESSION AGAIN"
the entry has 2 sessions
```

- [Thinking about it](#thinking-about-it)
- [The files](#the-files)
- [wire.bi: the frame](#wirebi-the-frame)
- [sessions.bi: who is who](#sessionsbi-who-is-who)
- [entry.bi: two directions, one table](#entrybi-two-directions-one-table)
- [exit.bi: one owner, no locks](#exitbi-one-owner-no-locks)
- [demo.bi and main.bi](#demobi-and-mainbi)
- [Testing it](#testing-it)
- [Expanding it](#expanding-it)
- [What changed from the OOP version](#what-changed-from-the-oop-version)

## Thinking about it

An object-oriented first draft might look like this:

```
abstract class TunnelEndpoint { Socket socket; abstract void onPacket(Packet p); void start(); }
class Entry extends TunnelEndpoint { SessionManager sessions; ... }
class Exit  extends TunnelEndpoint { Map<Integer, UpstreamConnection> upstreams; ... }
class Packet { int type; int session; byte[] payload; byte[] serialize(); static Packet parse(byte[]); }
class SessionManager { synchronized int getOrCreate(Address a); synchronized void expire(); }
class UpstreamConnection extends Thread { ... }
```

It works, but the pieces are tangled: `Packet` both is data and does I/O
formatting, `SessionManager` mixes the table with its locking, the base
class exists only to share a socket field, and each `UpstreamConnection`
is a thread with its own lifecycle to get right.

In Bismuth, go through the questions from the [tutorials page](Tutorials.md#how-to-think-about-a-small-project):

1. **What crosses the boundary?** A frame: a six-byte header and the
   original datagram. That's a `packed(be)` struct and two functions,
   `encode` and `decode`. Nothing else in the program sees raw header
   bytes.
2. **What are the rules?** The entry needs to map client addresses to
   session ids and back, and forget clients that go quiet. That's a table
   with `open`, `clientOf` and `expire`: plain data, no sockets, and the
   time passed in.
3. **Who owns the state that changes?** The entry's table is read by two
   tasks (one per direction), so it goes in a `Mutex`. The exit's table is
   used by one loop only, so it's a local `var` in that loop: no lock.
4. **Where does it talk to the world?** Two files of sockets and tasks:
   `entry.bi` and `exit.bi`. There's no shared base: the two ends have
   nothing in common but the frame format, and they share that by
   importing `wire.bi`.
5. **How will you see it work?** `demo.bi` runs all four parties on
   loopback; `sessions_test.bi` checks the table and the frames.

## The files

```
udp-tunnel/
├── main.bi           flags; runs entry, exit or demo
├── wire.bi           the frame: header layout, encode, decode       (no I/O)
├── sessions.bi       the entry's client <-> session table           (no I/O)
├── entry.bi          sockets and tasks for the entry side
├── exit.bi           sockets and tasks for the exit side
├── demo.bi           everything in one process on loopback
└── sessions_test.bi  asserts over sessions.bi and wire.bi
```

```
main ──▶ entry ──▶ sessions
  │        └─────▶ wire
  ├────▶ exit ───▶ wire
  └────▶ demo ───▶ entry, exit
```

`wire.bi` and `sessions.bi` import nothing of ours. Everything with a
socket in it is in `entry.bi`, `exit.bi` and `demo.bi`.

## wire.bi: the frame

```bismuth
// wire.bi: the frame both ends of the tunnel speak. Nothing here does
// I/O; it turns frames into bytes and bytes into frames.

const MAGIC = 0xB17E;
const VERSION = 1;

// The kinds of frame, as they appear on the wire.
const KIND_DATA = 1;     // a client's datagram, either way
const KIND_CLOSE = 2;    // the entry forgot this session

// Header is the first six bytes of every frame, big-endian.
struct Header packed(be) {
    u16 magic;
    u8  version;
    u8  kind;
    u16 session;
}

comptime assert sizeof(Header) == 6;

enum FrameKind { Data, Close }

// Frame is a decoded frame: what the rest of the program works with.
struct Frame {
    FrameKind kind;
    u16 session;
    List<u8> payload = List<u8>();
}

enum WireError {
    TooShort(int len),
    BadMagic(u16 got),
    BadVersion(u8 got),
    BadKind(u8 got),
}

fn data(u16 session, List<u8> payload) : Frame {
    Frame { kind: .Data, session: session, payload: payload }
}

fn close(u16 session) : Frame {
    Frame { kind: .Close, session: session }
}

fn encode(view Frame f) : List<u8> {
    let kind = match f.kind {
        Data => u8(KIND_DATA),
        Close => u8(KIND_CLOSE),
    };
    let h = Header { magic: u16(MAGIC), version: u8(VERSION), kind: kind, session: f.session };
    var out = List<u8>.withCapacity(sizeof(Header) + f.payload.len());
    for b in h.bytes() { ref out.push(b); }
    ref out.append(f.payload);
    out
}

fn decode(view List<u8> bytes) : Frame ! WireError {
    if bytes.len() < sizeof(Header) { return WireError.TooShort(bytes.len()); }
    let h = Header.fromBytes(bytes).expect("length checked above");
    if h.magic != u16(MAGIC) { return WireError.BadMagic(h.magic); }
    if h.version != u8(VERSION) { return WireError.BadVersion(h.version); }
    let kind = match h.kind {
        KIND_DATA => FrameKind.Data,
        KIND_CLOSE => FrameKind.Close,
        _ => { return WireError.BadKind(h.kind); },
    };
    Frame { kind: kind, session: h.session, payload: bytes.sub(sizeof(Header), bytes.len()).toList() }
}
```

- **`struct Header packed(be)`** is the header exactly as it's sent: no
  padding, big-endian, six bytes, and `comptime assert` breaks the build if
  a change makes it some other size. `h.bytes()` and `Header.fromBytes`
  convert it without any serializer code.
- **Two types for one thing, on purpose.** `Header` is the wire layout,
  with the kind as a byte; `Frame` is what the program works with, with
  the kind as an enum. `decode` is the only place a byte becomes a
  `FrameKind`, so a bad byte is caught once, as `WireError.BadKind`,
  instead of in every `if (type == 1)` across the program.
- **`WireError` carries the evidence** (`BadMagic(u16 got)`), so the log
  line says what arrived, and printing it needs no code.
- `encode` and `decode` are free functions, not methods on `Frame`. Either
  would work; free functions read well here because `decode` has no
  `Frame` yet, and they keep "the wire format" in one place you can read
  top to bottom.

> **OOP habit:** a `Packet` class with `serialize()` and a static
> `parse()`. **Bismuth:** the layout as a packed struct, the meaning as a
> separate struct or enum, and two functions between them.

## sessions.bi: who is who

```bismuth
// sessions.bi: which local client owns which session id, on the entry
// side. Plain data and functions: no sockets, no clock. The caller passes
// the time in, so a test can drive it with made-up times.

import std.net;

struct Session {
    u16 id;
    net.Addr client;
    int lastSeenMs;
}

struct Sessions {
    Map<net.Addr, u16> byClient = Map<net.Addr, u16>();
    Map<u16, Session> byId = Map<u16, Session>();
    u16 nextId = 1;
    int idleMs = 30000;
}

impl Sessions {
    fn new(int idleMs) : Sessions { Sessions { idleMs: idleMs } }

    // open returns the client's session id, making one for a new client.
    fn open(ref self, view net.Addr client, int nowMs) : u16 {
        let known = self.byClient.get(client);
        if known != null {
            ref self.touch(known, nowMs);
            return known;
        }
        let id = self.nextId;
        self.nextId = self.nextId == u16.max ? 1 : self.nextId + 1;
        ref self.byClient.set(client, id);
        ref self.byId.set(id, Session { id: id, client: client, lastSeenMs: nowMs });
        id
    }

    fn touch(ref self, u16 id, int nowMs) {
        let s = self.byId.get(id);
        if s != null {
            ref self.byId.set(id, Session { id: id, client: s.client, lastSeenMs: nowMs });
        }
    }

    fn clientOf(view self, u16 id) : net.Addr? {
        self.byId.get(id)?.client
    }

    // expire forgets every session idle for longer than idleMs and
    // returns their ids, so the caller can tell the other end.
    fn expire(ref self, int nowMs) : List<u16> {
        var List<u16> gone = [];
        for id, s in self.byId {
            if nowMs - s.lastSeenMs > self.idleMs { ref gone.push(id); }
        }
        for id in gone { ref self.close(id); }   // not inside the loop above
        gone
    }

    fn close(ref self, u16 id) {
        let s = self.byId.get(id);
        if s == null { return; }
        ref self.byClient.remove(s.client);
        ref self.byId.remove(id);
    }

    fn len(view self) : int { self.byId.len() }
}
```

- **No clock inside.** Every function that cares about time takes
  `nowMs`. The entry passes `time.unixMillis()`; the test passes `0` and
  `500`. In an OOP design this is where an `IClock` interface and a mock
  would appear.
- **No lock inside.** `Sessions` doesn't know it will be shared. Whoever
  shares it wraps it in a `Mutex` (the entry does), so the same type works
  single-threaded in a test.
- **`ref self` marks the methods that change it**, and callers write
  `ref t.open(...)`. You can see which lines of the entry change the table
  without opening this file.
- **`expire` collects, then removes.** A loop over a `Map` may not change
  that map; the compiler says so. Gathering ids first is the usual fix,
  and the list doubles as the return value the entry needs.
- `net.Addr` is a struct, so it can be a `Map` key with no `hashCode`
  to write.

## entry.bi: two directions, one table

```bismuth
// entry.bi: the end of the tunnel that local programs talk to. Every
// datagram a local client sends it is wrapped in a frame and sent to the
// exit; every frame that comes back is unwrapped and sent to its client.

import std.net;
import std.time;
import wire;
import sessions;

// Entry holds the open sockets and the session table. Opening and running
// are separate steps: open can fail before anything starts, and a test
// can read the ports in between.
struct Entry {
    net.UdpSocket local;      // local clients send here
    net.UdpSocket tunnel;     // frames to and from the exit
    net.Addr exit;
    Mutex<sessions.Sessions> table;
}

fn open(str listen, str exit, int idleMs = 30000) : Entry ! net.NetError {
    Entry {
        local: net.udpBind(listen)?,
        tunnel: net.udpBind("0.0.0.0:0")?,
        exit: net.resolveAddr(exit)?,
        table: Mutex<sessions.Sessions>(sessions.Sessions.new(idleMs)),
    }
}

// serve runs both directions until a socket fails or the task is
// cancelled. Copies of an Entry share its sockets and its table.
async fn serve(Entry e) : void ! net.NetError {
    let back = spawn toClients(e);
    await toTunnel(e)?;
    await back
}

// toTunnel: local client -> frame -> exit.
async fn toTunnel(view Entry e) : void ! net.NetError {
    var lastSweep = time.unixMillis();
    loop {
        match await e.local.recvFrom(1.s) {
            Ok(d) => {
                let now = time.unixMillis();
                var u16 id = 0;
                e.table.lock(s => { id = ref s.open(d.from, now); });
                await e.tunnel.sendTo(wire.encode(wire.data(id, d.data)), e.exit)?;
            },
            Err(err) => match err {
                Timeout => {},                 // quiet second: fall through to the sweep
                _ => { return err; },
            },
        }
        let now = time.unixMillis();
        if now - lastSweep >= 1000 {
            lastSweep = now;
            var List<u16> gone = [];
            e.table.lock(s => { gone = ref s.expire(now); });
            for id in gone {
                await e.tunnel.sendTo(wire.encode(wire.close(id)), e.exit)?;
            }
        }
    }
}

// toClients: exit -> frame -> local client.
async fn toClients(Entry e) : void ! net.NetError {
    loop {
        let d = await e.tunnel.recvFrom()?;
        if d.from.str() != e.exit.str() { continue; }     // only the exit may answer
        let f = match wire.decode(d.data) {
            Ok(f) => f,
            Err(bad) => {
                eprint("entry: dropped a bad frame: {bad}");
                continue;
            },
        };
        var net.Addr? client = null;
        e.table.lock(s => { client = s.clientOf(f.session); });
        let to = client;
        if to == null { continue; }                        // expired meanwhile
        match f.kind {
            Data => { await e.local.sendTo(f.payload, to)?; },
            Close => { e.table.lock(s => { ref s.close(f.session); }); },
        }
    }
}
```

- **`open` and `serve` are separate.** `open` binds the sockets and can
  fail with a plain `NetError` before anything runs; `serve` is the
  long-running part. In between, a caller (the demo) can read the ports
  it was given. Compare a constructor that binds, spawns threads and
  throws from halfway through.
- **`Entry` is passed by value to both tasks.** Its fields are all
  handles (`UdpSocket`, `Mutex`), and copies of a handle share the
  socket or the lock, so both tasks see the same table. `toTunnel` takes
  `view Entry` because it's awaited, not spawned; the compiler suggests
  `view` when a by-value parameter would copy a large struct for nothing.
- **The lock is held only around the table.** `e.table.lock(s => { id =
  ref s.open(d.from, now); })` runs the lambda with the table locked;
  the send happens after, unlocked. The lambda assigns to `id`, a local of
  the enclosing function: lambdas capture by reference.
- **Timeouts are the timer.** `recvFrom(1.s)` returns `Timeout` after a
  quiet second, which is when the sweep runs. There's no timer thread.
- **Bad input is data.** A frame that fails to decode is logged and
  dropped; a frame from anyone but the exit is ignored. Only a socket
  failure ends the loop, through `?`.

## exit.bi: one owner, no locks

```bismuth
// exit.bi: the far end of the tunnel. It unwraps each frame and sends
// the datagram to the target from a socket of its own per session, so the
// target's replies can be told apart and sent back down the right session.

import std.net;
import std.time;
import wire;

struct Exit {
    net.UdpSocket tunnel;     // frames from and to the entry
    net.Addr target;          // where unwrapped datagrams go
    int idleMs = 60000;
}

// Upstream is one session's way to the target.
struct Upstream {
    net.UdpSocket sock;
    Task<void ! net.NetError> pump;    // reads the target's replies
    int lastSeenMs;
}

fn open(str listen, str target, int idleMs = 60000) : Exit ! net.NetError {
    Exit {
        tunnel: net.udpBind(listen)?,
        target: net.resolveAddr(target)?,
        idleMs: idleMs,
    }
}

// serve owns the upstream table: only this task touches it, so it needs
// no lock. Each pump task only reads its own socket and writes frames.
async fn serve(Exit x) : void ! net.NetError {
    var ups = Map<u16, Upstream>();
    var lastSweep = time.unixMillis();
    loop {
        match await x.tunnel.recvFrom(1.s) {
            Ok(d) => {
                match wire.decode(d.data) {
                    Ok(f) => await handle(x, ref ups, f, d.from)?,
                    Err(bad) => eprint("exit: dropped a bad frame: {bad}"),
                }
            },
            Err(err) => match err {
                Timeout => {},
                _ => { return err; },
            },
        }
        let now = time.unixMillis();
        if now - lastSweep >= 1000 {
            lastSweep = now;
            var List<u16> idle = [];
            for id, u in ups {
                if now - u.lastSeenMs > x.idleMs { ref idle.push(id); }
            }
            for id in idle { forget(ref ups, id); }
        }
    }
}

async fn handle(view Exit x, ref Map<u16, Upstream> ups, wire.Frame f, view net.Addr entry) : void ! net.NetError {
    match f.kind {
        Close => forget(ref ups, f.session),
        Data => {
            let now = time.unixMillis();
            let known = ups.get(f.session);
            let u = if known != null { known } else {
                let sock = net.udpBind("0.0.0.0:0")?;      // a new session
                Upstream { sock: sock, pump: spawn pump(sock, x.tunnel, entry, f.session), lastSeenMs: now }
            };
            ref ups.set(f.session, Upstream { sock: u.sock, pump: u.pump, lastSeenMs: now });
            await u.sock.sendTo(f.payload, x.target)?;
        },
    }
}

fn forget(ref Map<u16, Upstream> ups, u16 id) {
    let u = ups.get(id);
    if u == null { return; }
    u.pump.cancel();
    u.sock.close();
    ref ups.remove(id);
}

// pump: target -> frame -> entry, for one session.
async fn pump(net.UdpSocket up, net.UdpSocket tunnel, net.Addr entry, u16 session) : void ! net.NetError {
    loop {
        let d = await up.recvFrom()?;
        await tunnel.sendTo(wire.encode(wire.data(session, d.data)), entry)?;
    }
}
```

- **The table is a local.** `ups` lives in `serve`'s loop and is passed
  `ref` to `handle` and `forget`. Only this task can reach it, so it needs
  no `Mutex`, and the signatures show exactly which functions change it.
- **One socket per session.** The exit sends each session's datagrams
  from its own socket, so the target's replies arrive on the socket that
  identifies the session: the same trick a NAT uses. Each socket has a
  `pump` task that only reads its socket and writes frames to the tunnel:
  it touches no shared state, so it needs no lock either.
- **Tasks are values.** `Upstream` keeps its `Task`; `forget` cancels it
  and closes the socket. A task that's never awaited is cancelled when its
  owner goes, so keeping the handle in the table is what keeps the pump
  running.
- **`if` is an expression.** `let u = if known != null { known } else {
  ... }` either reuses the session or makes one, and inside the first
  branch `known` is a plain `Upstream`, narrowed from `Upstream?`.

## demo.bi and main.bi

```bismuth
// demo.bi: the whole tunnel in one process, over loopback. A target that
// shouts back what it hears, an exit in front of it, an entry, and two
// clients that only know the entry's address.

import std.net;
import entry;
import exit;

// upperEcho is the target: it answers each datagram in capitals.
async fn upperEcho(net.UdpSocket sock) : void ! net.NetError {
    loop {
        let d = await sock.recvFrom()?;
        await sock.sendTo(text(d.data).toUpper().bytes(), d.from)?;
    }
}

fn text(view List<u8> bytes) : str {
    var b = StrBuf.new();
    for x in bytes { ref b.writeByte(x); }
    b.str()
}

async fn ask(str who, net.UdpSocket sock, view net.Addr to, str msg) : void ! net.NetError {
    await sock.sendTo(msg.bytes(), to)?;
    let reply = await sock.recvFrom(2.s)?;
    print("{who} sent {msg:?}, got {text(reply.data):?}");
}

async fn run() : void ! net.NetError {
    let target = net.udpBind("127.0.0.1:0")?;
    let x = exit.open("127.0.0.1:0", "127.0.0.1:{target.port()}")?;
    let e = entry.open("127.0.0.1:0", "127.0.0.1:{x.tunnel.port()}")?;

    // the three servers run until run() returns, which cancels them
    let t1 = spawn upperEcho(target);
    let t2 = spawn exit.serve(x);
    let t3 = spawn entry.serve(e);

    let door = net.resolveAddr("127.0.0.1:{e.local.port()}")?;
    let ann = net.udpBind("127.0.0.1:0")?;
    let bob = net.udpBind("127.0.0.1:0")?;
    await ask("ann", ann, door, "hello")?;
    await ask("bob", bob, door, "tunnels are fun")?;
    await ask("ann", ann, door, "same session again")?;

    var open = 0;
    e.table.lock(s => { open = s.len(); });
    print("the entry has {open} sessions");
}
```

The demo binds everything to port `0` (any free port) on `127.0.0.1` and
reads the real ports back, so it runs anywhere, in parallel with itself,
with no configuration. The three servers are spawned and never awaited:
when `run` returns, they're cancelled.

```bismuth
// main.bi: the command line. It reads flags, opens one end of the tunnel
// and runs it. Everything else lives in the modules it imports.
//
//   bic run main.bi exit  --listen :7000 --target 127.0.0.1:9000
//   bic run main.bi entry --listen 127.0.0.1:5000 --exit tunnel.example:7000
//   bic run main.bi demo

import std.cli;
import std.net;
import entry;
import exit;
import demo;

fn app() : cli.Command {
    var c = cli.Command.new("tunnel", "Carries UDP datagrams between two machines.");

    var e = cli.Command.new("entry", "Accept local datagrams and send them to the exit.");
    ref e.strFlag("listen", help: "address local programs send to", def: "127.0.0.1:5000");
    ref e.strFlag("exit", help: "the exit's address", required: true);
    ref e.intFlag("idle", help: "forget a client after this many seconds", def: 30);
    ref c.command(e);

    var x = cli.Command.new("exit", "Receive frames and pass their datagrams to the target.");
    ref x.strFlag("listen", help: "address the entry sends frames to", def: ":7000");
    ref x.strFlag("target", help: "where datagrams finally go", required: true);
    ref x.intFlag("idle", help: "close a session after this many seconds", def: 60);
    ref c.command(x);

    ref c.command(cli.Command.new("demo", "Run a target, an exit, an entry and two clients here."));
    c
}

fn main() : void ! net.NetError {
    let m = app().parseOs();
    let sub = m.sub();
    if sub == null { return; }
    match m.command {
        "entry" => {
            let e = entry.open(sub.str("listen"), sub.str("exit"), sub.int("idle") * 1000)?;
            print("entry: {sub.str("listen")} -> {sub.str("exit")}");
            await entry.serve(e)?;
        },
        "exit" => {
            let x = exit.open(sub.str("listen"), sub.str("target"), sub.int("idle") * 1000)?;
            print("exit: {sub.str("listen")} -> {sub.str("target")}");
            await exit.serve(x)?;
        },
        _ => await demo.run()?,
    }
}
```

`main.bi` is only flags and dispatch. `std.cli` builds the help text and
the errors (`bic run main.bi entry` without `--exit` prints the usage
and exits with 2).

## Testing it

```bismuth
// sessions_test.bi: the session table and the frame format, tested with
// made-up addresses and times. No sockets are opened. Run it with
// `bic run sessions_test.bi`; a failed assert exits non-zero.

import std.net;
import sessions;
import wire;

fn main() : void ! net.NetError {
    let ann = net.resolveAddr("127.0.0.1:4001")?;
    let bob = net.resolveAddr("127.0.0.1:4002")?;

    var t = sessions.Sessions.new(1000);          // forget after 1 s idle
    let a = ref t.open(ann, 0);
    let b = ref t.open(bob, 0);
    assert(a != b, "two clients get two sessions");
    assert(ref t.open(ann, 500) == a, "a known client keeps its session");
    assert((t.clientOf(b)?.str() ?? "") == bob.str(), "a session finds its client");

    let gone = ref t.expire(1200);                // ann was seen at 500, bob at 0
    assert(gone.len() == 1 && gone[0] == b, "only the idle session expires");
    assert(t.len() == 1, "one left");

    let f = wire.data(a, "ping".bytes());
    let back = wire.decode(wire.encode(f)).expect("a frame survives the round trip");
    assert(back.session == a && back.payload == "ping".bytes(), "same frame back");
    assert(wire.decode([1, 2, 3]).isErr(), "three bytes are not a frame");

    print("sessions and frames: ok");
}
```

```
sessions and frames: ok
```

The table and the frame format are the parts most likely to have
off-by-one mistakes, and both are tested without a socket or a sleep:
made-up addresses, made-up times. The demo covers the sockets.

## Expanding it

Each idea says which file changes, and why it's that one.

- **Encrypt the frames.** Add `seal(key, frame) : List<u8>` and
  `unseal(key, bytes) : Frame ! WireError` to `wire.bi` with
  `crypto.ChaCha20Poly1305` from `std.crypto` (see
  [Hashing and encryption](Hashing-and-Random.md)), using the session id
  and a counter as the nonce. Only `wire.bi` and the two calls to
  `encode`/`decode` in each end change. A new `WireError.BadTag` variant
  makes the compiler point at every `match` on `WireError`.
- **Several entries per exit.** Session ids are chosen by the entry, so
  two entries can pick the same id. Key the exit's table by `(net.Addr,
  u16)` (tuples are hashable) instead of `u16`; only `exit.bi` changes.
- **Keepalives.** Add `KIND_PING` and `FrameKind.Ping` to `wire.bi`; the
  entry sends one per session during its sweep, and the exit's `handle`
  treats it like data without forwarding it. Adding the variant makes both
  `match f.kind` statements stop compiling until they handle it.
- **Statistics.** Count frames and bytes per session: add fields to
  `Session` (entry) and `Upstream` (exit), and a `stats` subcommand or a
  line printed every sweep. Shared counters read by another task would
  be `Atomic<int>`.
- **Throughput.** For many datagrams per second, swap `recvFrom`/`sendTo`
  for `recvBatch`/`sendBatch` with a reusable `net.Datagrams` (see
  [Networking](Networking.md#byte-streams-datagrams-and-dns)): one system
  call per batch, nothing allocated per datagram. The loops change shape;
  `wire.bi` and `sessions.bi` don't change at all.
- **A config file.** Read `tunnel.toml` with `std.encoding.toml` into a
  `struct Config` in a new `config.bi`, and let flags override it in
  `main.bi`. `entry.open` and `exit.open` already take plain values, so
  they don't care where those came from.

## What changed from the OOP version

| OOP draft | Here |
|---|---|
| `abstract class TunnelEndpoint` | nothing: the two ends share a format (`wire.bi`), not a base class |
| `Packet` with `serialize()` / `parse()` | `Header packed(be)` + `Frame` + `encode` / `decode` |
| `int type` compared against constants everywhere | `FrameKind`, decoded once; `match` must cover every kind |
| `synchronized SessionManager` | `Sessions` (plain data) inside a `Mutex` held by the one place that shares it |
| `IClock` and a mock clock | `int nowMs` parameters |
| a constructor that binds and starts threads | `open` (can fail, starts nothing) then `serve` |
| `UpstreamConnection extends Thread` | a `pump` function, spawned; its `Task` kept in the table |
| exceptions for bad packets | `WireError` values, logged and dropped |

Next: [a little HTTP server](Tutorial-HTTP-Server.md), or back to the
[tutorials](Tutorials.md).
