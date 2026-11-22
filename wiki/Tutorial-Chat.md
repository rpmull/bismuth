# Tutorial: a chat server and client

A chat room over TCP, one line of text per message, with a terminal
client. People pick a name, talk, rename themselves and leave; everyone
else sees it happen. The client is the main event here (a connection you
can reuse, a terminal front end, a scripted front end for the demo), and
the server shows how to share state between many connections without
locks.

It's part of the [tutorials](Tutorials.md); the code is in
[`examples/tutorials/chat/`](../examples/tutorials/chat).

```bash
cd examples/tutorials/chat
bic run main.bi demo                               # a server and two scripted people
bic run room_test.bi                               # the room's rules and the protocol
bic run main.bi serve --addr :7300                 # a real server; then, in two terminals:
bic run main.bi join --addr 127.0.0.1:7300 --name ann
bic run main.bi join --addr 127.0.0.1:7300 --name bob
```

The demo plays a short conversation. `>` is what someone typed, `|` is
what their client showed:

```
ann | * welcome, ann (1 online)
bob | * welcome, bob (2 online)
ann | * bob joined
ann > hi bob
ann | <ann> hi bob
bob | <ann> hi bob
bob > /nick robert
bob | * bob is now robert
ann | * bob is now robert
ann > /nick robert
ann | ! robert is taken
cy  | can't join as ann: ann is taken
bob > bye!
bob > /quit
ann | <robert> bye!
ann | * robert left
bob | <robert> bye!
bob | (disconnected)
```

- [Thinking about it](#thinking-about-it)
- [The files](#the-files)
- [proto.bi: one protocol, two sides](#protobi-one-protocol-two-sides)
- [room.bi: rules that return decisions](#roombi-rules-that-return-decisions)
- [server.bi: an owner and its inbox](#serverbi-an-owner-and-its-inbox)
- [client.bi: a connection as three calls](#clientbi-a-connection-as-three-calls)
- [terminal.bi: what people type and see](#terminalbi-what-people-type-and-see)
- [main.bi and demo.bi: two front ends](#mainbi-and-demobi-two-front-ends)
- [Testing it](#testing-it)
- [Expanding it](#expanding-it)
- [What changed from the OOP version](#what-changed-from-the-oop-version)

## Thinking about it

The classic OOP chat:

```
abstract class Message { abstract String serialize(); static Message parse(String line); }
class SayMessage extends Message { ... }   class NickMessage extends Message { ... }   ...
class ChatRoom { synchronized void broadcast(Message m); synchronized void join(ClientHandler c); ... }
class ClientHandler extends Thread { Socket s; ChatRoom room; String name; void run(); void send(Message m); }
class ChatClient { Socket s; MessageListener listener; ... }
interface MessageListener { void onMessage(Message m); }
```

The trouble spots: `ChatRoom` is called from every `ClientHandler`
thread, so every method is `synchronized`, and `broadcast` calls `send`
on other handlers while holding the room's lock (one slow client stalls
the room; two rooms calling each other deadlock). The rules of the room
are spread across `ChatRoom` and `ClientHandler`, and testing them needs
sockets or mocks of `ClientHandler`.

In Bismuth:

1. **What crosses the boundary?** Lines of text. `proto.bi` turns them
   into two enums, `ToServer` and `ToClient`, and back. Both programs
   import it.
2. **What are the rules?** Who may say what, who hears what, which names
   are taken. `room.bi` has them as `handle(ref Room, id, msg) :
   List<Delivery>`: given a message from a connection, it returns who
   should receive which message. It sends nothing itself.
3. **Who owns the room?** One task, the **owner**. Connections send it
   `Event`s over a channel; it applies them one at a time, in order, then
   carries out the deliveries. Nothing else can reach the room, so there
   is no lock to hold while sending.
4. **Where does it talk to the world?** `server.bi` (accept, a reader and
   a writer task per connection), `client.bi` (connect, send, next) and
   `terminal.bi` (typing in, text out).
5. **How will you see it work?** `demo.bi` scripts two people through
   the real server, and `room_test.bi` checks the rules with no sockets.

## The files

```
chat/
├── main.bi        serve, join or demo
├── proto.bi       ToServer, ToClient, parse and encode both ways   (no I/O; both sides import it)
├── room.bi        the room's rules: events in, deliveries out      (no I/O)
├── server.bi      accept, the owner task, a reader and writer per connection
├── client.bi      Conn: connect, send, next
├── terminal.bi    typed text -> Input, ToClient -> text            (no I/O)
├── demo.bi        a server and two scripted clients
└── room_test.bi   asserts over room.bi and proto.bi
```

```
main ──▶ server ──▶ room ──▶ proto
  ├────▶ client ──▶ proto
  ├────▶ terminal ─▶ proto
  └────▶ demo ───▶ server, client, terminal
```

The server and the client share only `proto.bi`. A client in another
language needs only the comment at the top of it.

## proto.bi: one protocol, two sides

```bismuth
// proto.bi: the chat protocol, imported by the server and the client so
// the two can't disagree. One message per line, a word and then its
// arguments:
//
//   client -> server   NICK ann | SAY hello there | QUIT
//   server -> client   WELCOME ann 2 | JOINED bob | LEFT bob | MSG ann hello there
//                      RENAMED bob robert | PROBLEM that name is taken
//
// Text comes in as lines and leaves as lines; everywhere in between it is
// one of the enums below.

enum ToServer {
    Nick(str name),
    Say(str text),
    Quit,
}

enum ToClient {
    Welcome(str name, int online),
    Joined(str name),
    Left(str name),
    Msg(str from, str text),
    Renamed(str from, str to),
    Problem(str why),
}

enum ProtoError {
    Empty,
    UnknownWord(str word),
    Missing(str word),
    BadNumber(str text),
}

// word splits "SAY hello there" into ("SAY", "hello there").
fn word(str line) : (str, str) {
    let t = line.trim();
    let sp = t.find(" ");
    if sp == null { return (t, ""); }
    (t.sub(0, sp), t.sub(sp + 1, t.len()).trim())
}

fn needs(str w, str arg) : str ! ProtoError {
    if arg.isEmpty() { return ProtoError.Missing(w); }
    arg
}

fn parseToServer(str line) : ToServer ! ProtoError {
    let (w, rest) = word(line);
    match w {
        "" => ProtoError.Empty,
        "NICK" => ToServer.Nick(needs(w, rest)?),
        "SAY" => ToServer.Say(needs(w, rest)?),
        "QUIT" => ToServer.Quit,
        _ => ProtoError.UnknownWord(w),
    }
}

fn encodeToServer(ToServer m) : str {
    match m {
        Nick(name) => "NICK {name}",
        Say(text) => "SAY {text}",
        Quit => "QUIT",
    }
}

fn parseToClient(str line) : ToClient ! ProtoError {
    let (w, rest) = word(line);
    match w {
        "" => ProtoError.Empty,
        "WELCOME" => {
            let (name, count) = word(needs(w, rest)?);
            match count.parseInt() {
                Ok(n) => ToClient.Welcome(name, n),
                Err(_) => ProtoError.BadNumber(count),
            }
        },
        "JOINED" => ToClient.Joined(needs(w, rest)?),
        "LEFT" => ToClient.Left(needs(w, rest)?),
        "MSG" => {
            let (from, text) = word(needs(w, rest)?);
            ToClient.Msg(from, text)
        },
        "RENAMED" => {
            let (from, to) = word(needs(w, rest)?);
            ToClient.Renamed(from, needs(w, to)?)
        },
        "PROBLEM" => ToClient.Problem(rest),
        _ => ProtoError.UnknownWord(w),
    }
}

fn encodeToClient(ToClient m) : str {
    match m {
        Welcome(name, online) => "WELCOME {name} {online}",
        Joined(name) => "JOINED {name}",
        Left(name) => "LEFT {name}",
        Msg(from, text) => "MSG {from} {text}",
        Renamed(from, to) => "RENAMED {from} {to}",
        Problem(why) => "PROBLEM {why}",
    }
}

// validName is shared too: the client can refuse a bad name before
// sending it, and the server refuses it regardless.
fn validName(str name) : bool {
    if name.isEmpty() || name.len() > 16 { return false; }
    for c in name.chars() {
        if !(c.isAlnum() || c == '_' || c == '-') { return false; }
    }
    true
}
```

- **Messages are enums.** `ToServer.Say(str text)` instead of a
  `SayMessage` class; `match` on a message must handle every kind, so a
  new kind can't be silently ignored by either side.
- **Parsing returns a result, encoding can't fail.** `parseToServer`
  returns `ToServer ! ProtoError`; `encodeToServer` returns `str`. The
  types say which direction can go wrong.
- **`match` on strings.** `match w { "NICK" => ..., "SAY" => ..., _ =>
  ... }` dispatches on the first word. Inside an arm, `needs(w, rest)?`
  returns early with `ProtoError.Missing` when an argument is missing.
- **Tuples for small, local results.** `word` returns `(str, str)` and
  callers destructure it: `let (w, rest) = word(line);`. A named struct
  would be overkill for a pair used two lines later.
- **`validName` is shared** so the client can refuse a bad name before
  sending it, while the server still refuses it regardless.

## room.bi: rules that return decisions

```bismuth
// room.bi: the chat room's rules. It decides who hears what and returns
// the decisions as a list of deliveries; it never touches a socket or a
// channel. The server carries the deliveries out.

import proto;

struct Delivery {
    int to;                   // a connection id
    proto.ToClient msg;
}

struct Room {
    Map<int, str> names = Map<int, str>();     // every connection; "" until it picks a name
}

impl Room {
    fn connect(ref self, int id) { ref self.names.set(id, ""); }

    fn online(view self) : int { self.names.values().countWhere(n => !n.isEmpty()) }

    fn taken(view self, str name) : bool { self.names.values().contains(name) }

    // everyone lists a message for every named connection.
    fn everyone(view self, proto.ToClient msg) : List<Delivery> {
        var List<Delivery> out = [];
        for id, name in self.names {
            if !name.isEmpty() { ref out.push(Delivery { to: id, msg: msg }); }
        }
        out
    }

    fn handle(ref self, int id, proto.ToServer msg) : List<Delivery> {
        let me = self.names.get(id) ?? "";
        match msg {
            Nick(name) => {
                if !proto.validName(name) {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("names are 1 to 16 letters, digits, _ or -") }];
                }
                if self.taken(name) {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("{name} is taken") }];
                }
                let others = self.everyone(proto.ToClient.Joined(name));
                ref self.names.set(id, name);
                if me.isEmpty() {
                    var out = others;
                    ref out.push(Delivery { to: id, msg: proto.ToClient.Welcome(name, self.online()) });
                    return out;
                }
                self.everyone(proto.ToClient.Renamed(me, name))
            },
            Say(text) => {
                if me.isEmpty() {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("pick a name first: NICK <name>") }];
                }
                self.everyone(proto.ToClient.Msg(me, text))
            },
            Quit => ref self.disconnect(id),
        }
    }

    fn disconnect(ref self, int id) : List<Delivery> {
        let me = self.names.get(id);
        if me == null { return []; }                 // already gone
        ref self.names.remove(id);
        if me.isEmpty() { return []; }
        self.everyone(proto.ToClient.Left(me))
    }
}
```

- **The room never sends anything.** `handle` returns a `List<Delivery>`
  ("send this to connection 2"), and the caller carries it out. This is
  the most useful idea in the tutorial: decide in plain code, act at the
  edge. The rules can be tested by comparing lists, and the same `Room`
  would work behind WebSockets or in a game server.
- **State is one `Map<int, str>`**: every connection, with `""` until it
  picks a name. There's no `Member` class with a socket in it; the room
  knows connections only by id.
- **Order is part of the rules.** When a name is first picked, the others
  are told before the name is set (so the newcomer isn't told about
  themselves), and the welcome counts the newcomer.
- **Early `return` for refusals**, and the value of the last expression
  for the normal path: `self.everyone(...)` with no `return` and no `;`.
- `ref self.disconnect(id)` inside `handle`: calling another `ref self`
  method still says `ref`.

## server.bi: an owner and its inbox

```bismuth
// server.bi: sockets and tasks around the room. One task owns the room
// (no locks: nothing else can reach it). Each connection has a reader
// task that turns lines into events, and a writer task that sends the
// lines the room addresses to it.

import std.net;
import proto;
import room;

enum Event {
    Connected(int id, Chan<str> out),
    Got(int id, proto.ToServer msg),
    Gone(int id),
}

// owner runs the room until the inbox is closed.
fn owner(Chan<Event> inbox) {
    var r = room.Room {};
    var outs = Map<int, Chan<str>>();
    for ev in inbox {
        var List<room.Delivery> todo = [];
        var int? hangUp = null;
        match ev {
            Connected(id, out) => {
                ref outs.set(id, out);
                ref r.connect(id);
            },
            Got(id, msg) => {
                todo = ref r.handle(id, msg);
                match msg {
                    Quit => { hangUp = id; },
                    _ => {},
                }
            },
            Gone(id) => {
                todo = ref r.disconnect(id);
                hangUp = id;
            },
        }
        for d in todo {
            let out = outs.get(d.to);
            if out != null { out.send(proto.encodeToClient(d.msg)); }
        }
        let gone = hangUp;
        if gone != null {
            let out = outs.get(gone);
            if out != null {
                out.close();                  // its writer finishes, then the socket closes
                ref outs.remove(gone);
            }
        }
    }
}

async fn serve(net.Listener l) : void ! net.NetError {
    let inbox = Chan<Event>(64);
    let room = spawn owner(inbox);
    var conns = List<Task<void>>();
    var nextId = 1;
    loop {
        let s = await l.accept()?;
        conns = conns.filter(t => !t.done());     // forget finished connections
        ref conns.push(spawn connection(nextId, s, inbox));
        nextId += 1;
    }
}

async fn connection(int id, net.Stream s, Chan<Event> inbox) {
    let out = Chan<str>(32);
    inbox.send(Event.Connected(id, out));
    let writer = spawn writeLines(s, out);
    loop {
        let line = match await s.readLine() {
            Ok(l) => l,
            Err(_) => { break; },                  // closed or failed: either way, gone
        };
        match proto.parseToServer(line) {
            Ok(msg) => inbox.send(Event.Got(id, msg)),
            Err(e) => out.send(proto.encodeToClient(proto.ToClient.Problem("can't read that: {e}"))),
        }
    }
    inbox.send(Event.Gone(id));
    let ignored = await writer;
    s.close();
}

async fn writeLines(net.Stream s, Chan<str> out) : void ! net.NetError {
    for line in out { await s.writeText("{line}\n")?; }
    s.shutdown(.Write)?;                           // tell the client we're done
}
```

The tasks, for two connected people:

```
              ┌──────────── owner (owns Room, outs) ◀──── inbox: Chan<Event> ◀───┐
              │                                                                   │
   out(1): Chan<str> ──▶ writer 1 ──▶ socket 1 ──▶ reader 1 ── Got/Gone ─────────┤
   out(2): Chan<str> ──▶ writer 2 ──▶ socket 2 ──▶ reader 2 ── Got/Gone ─────────┘
```

- **`owner` is an ordinary function** run as a task. `for ev in inbox`
  receives events until the channel is closed. The `Room` and the map of
  outgoing channels are its locals: no other task can name them, so the
  compiler has nothing to object to and no lock is needed.
- **Each connection is two tasks.** The reader turns lines into `Event`s
  for the owner; the writer copies lines from the connection's own
  `Chan<str>` to the socket. The owner never touches a socket, so a slow
  client slows only its own writer, up to the 32 lines its channel holds.
- **Hanging up is closing a channel.** On `Quit` or `Gone`, the owner
  closes that connection's channel; the writer's `for` loop ends, it
  half-closes the socket (`shutdown(.Write)`), and the client reads the
  end of the stream.
- **Handles everywhere.** `Chan`, `net.Stream` and `net.Listener` are
  handles; passing one to a spawned task gives it the same channel or
  socket. That's why `connection(nextId, s, inbox)` takes them by value.
- **Tasks are kept.** A task that's never awaited is cancelled when the
  scope that spawned it ends, so `serve` keeps each connection's `Task`
  in `conns`, and forgets the finished ones as new connections arrive.
- **`match` arms with `break`** need braces: `Err(_) => { break; },`.

## client.bi: a connection as three calls

```bismuth
// client.bi: a connection to a chat server, as three calls: connect
// (which also picks the name), send and next. The terminal and the demo
// are both built on these.

import std.net;
import proto;

enum ChatError {
    from net.NetError,
    from proto.ProtoError,
    Refused(str why),
}

struct Conn {
    net.Stream s;
    str name;
    int online = 0;           // people in the room when we arrived
}

// message is an error as a person should read it.
fn message(ChatError e) : str {
    match e {
        Refused(why) => why,
        _ => "{e}",
    }
}

// connect opens a connection and asks for a name; it returns once the
// server has welcomed us, or with Refused when it said no.
async fn connect(str addr, str name) : Conn ! ChatError {
    if !proto.validName(name) { return ChatError.Refused("{name:?} isn't a valid name"); }
    let s = await net.tcpConnect(addr, 5.s)?;
    let c = Conn { s: s, name: name };
    await send(c, proto.ToServer.Nick(name))?;
    match await next(c)? {
        Welcome(_, online) => Conn { s: s, name: name, online: online },
        Problem(why) => {
            s.close();
            ChatError.Refused(why)
        },
        _ => ChatError.Refused("the server didn't welcome us"),
    }
}

async fn send(view Conn c, proto.ToServer m) : void ! ChatError {
    await c.s.writeText("{proto.encodeToServer(m)}\n")?;
}

async fn next(view Conn c) : proto.ToClient ! ChatError {
    let line = await c.s.readLine()?;
    proto.parseToClient(line)?
}
```

- **`connect` does the handshake.** It returns a `Conn` only once the
  server has said `WELCOME`, so every other function can assume a named
  connection. A refusal is a value (`ChatError.Refused("ann is taken")`),
  not an exception.
- **`ChatError` absorbs the layers below** with `from`: socket errors,
  protocol errors, and its own `Refused`. `?` works on all of them, and
  `message` turns any of them into a sentence.
- **No listener interface.** `next` returns the next message; whoever
  calls it decides what to do with it. The terminal front end calls it in
  a loop in a spawned task; the demo calls it exactly when it expects a
  message. A callback-based client would have to serve both with one
  `MessageListener`.
- `Conn` is a struct holding a `Stream` handle, so it can be passed by
  value to a task (`spawn listen(c)`) and shares the socket.

## terminal.bi: what people type and see

```bismuth
// terminal.bi: what the person at the keyboard types and sees. Typing
// becomes an Input; a server message becomes a line of text. Both are
// plain functions, so the demo and a test can use them without a
// terminal.

import proto;

enum Input {
    Send(proto.ToServer msg),
    Help,
    Nothing,
    Unknown(str command),
}

const HELP = "type to talk; /nick <name> renames you, /quit leaves, /help shows this";

fn parse(str typed) : Input {
    let t = typed.trim();
    if t.isEmpty() { return Input.Nothing; }
    if !t.startsWith("/") { return Input.Send(proto.ToServer.Say(t)); }
    let (w, rest) = proto.word(t);
    match w {
        "/nick" => rest.isEmpty() ? Input.Unknown("/nick needs a name") : Input.Send(proto.ToServer.Nick(rest)),
        "/quit" => Input.Send(proto.ToServer.Quit),
        "/help" => Input.Help,
        _ => Input.Unknown(w),
    }
}

fn show(proto.ToClient m) : str {
    match m {
        Welcome(name, online) => "* welcome, {name} ({online} online)",
        Joined(name) => "* {name} joined",
        Left(name) => "* {name} left",
        Msg(from, text) => "<{from}> {text}",
        Renamed(from, to) => "* {from} is now {to}",
        Problem(why) => "! {why}",
    }
}
```

The person at the keyboard has a protocol too: plain text is a message,
`/nick`, `/quit` and `/help` are commands. `parse` turns a typed line
into an `Input`, and `show` turns a `ToClient` into a line of text. Both
are pure, so the scripted demo uses exactly the same code as the
terminal. Keeping this out of `client.bi` means a GUI client could reuse
`client.bi` with its own `show`.

## main.bi and demo.bi: two front ends

```bismuth
// main.bi: the three ways to run it.
//
//   bic run main.bi serve --addr :7300
//   bic run main.bi join --addr 127.0.0.1:7300 --name ann
//   bic run main.bi demo

import std.cli;
import std.net;
import std.io.stdin;
import client;
import terminal;
import server;
import demo;

fn app() : cli.Command {
    var c = cli.Command.new("chat", "A small line-based chat server and client.");
    var s = cli.Command.new("serve", "Run a chat server.");
    ref s.strFlag("addr", help: "address to listen on", def: ":7300");
    ref c.command(s);
    var j = cli.Command.new("join", "Join a chat server from this terminal.");
    ref j.strFlag("addr", help: "the server", def: "127.0.0.1:7300");
    ref j.strFlag("name", short: 'n', help: "your name", required: true);
    ref c.command(j);
    ref c.command(cli.Command.new("demo", "Run a server and two scripted people here."));
    c
}

// listen prints what the server sends until it hangs up.
async fn listen(client.Conn c) {
    loop {
        match await client.next(c) {
            Ok(m) => print(terminal.show(m)),
            Err(e) => {
                print("* disconnected");
                return;
            },
        }
    }
}

async fn join(str addr, str name) : void ! client.ChatError {
    let c = await client.connect(addr, name)?;
    print("* connected as {name}, {c.online} online; {terminal.HELP}");
    let incoming = spawn listen(c);
    loop {
        // reading the keyboard blocks, so it runs off the task scheduler
        let typed = blocking(() => stdin.readLine());
        if typed == null {                          // end of input
            await client.send(c, .Quit)?;
            break;
        }
        match terminal.parse(typed) {
            Send(msg) => {
                await client.send(c, msg)?;
                match msg {
                    Quit => { break; },
                    _ => {},
                }
            },
            Help => print(terminal.HELP),
            Unknown(what) => print("! unknown command {what}; /help lists them"),
            Nothing => {},
        }
    }
    await incoming;                                 // prints the goodbyes
}

fn main() : void ! client.ChatError {
    let m = app().parseOs();
    let sub = m.sub();
    if sub == null { return; }
    match m.command {
        "serve" => {
            let l = net.tcpListen(sub.str("addr"))?;
            print("chat server on {sub.str("addr")}");
            await server.serve(l)?;
        },
        "join" => await join(sub.str("addr"), sub.str("name"))?,
        _ => await demo.run()?,
    }
}
```

- **Two directions at once.** `join` spawns `listen`, which prints
  incoming messages until the server hangs up, while the main loop reads
  the keyboard and sends. They share the connection by holding copies of
  the same `Conn`.
- **Blocking input off the scheduler.** `stdin.readLine()` waits for the
  keyboard in a system call, which would hold up the task scheduler, so
  it runs inside `blocking(() => ...)`. It returns `str?`: `null` at the
  end of input (Ctrl-D, or the end of a pipe), which sends `QUIT`.
- **`match` on the parsed input** covers all four cases; the nested
  `match msg { Quit => { break; }, _ => {} }` leaves the loop after
  sending `QUIT`.
- After the loop, `await incoming` waits for the listener to print the
  last messages and notice the hang-up, so the program never exits
  half-way through a reply.

```bismuth
// demo.bi: a server and two scripted people in one program. Each step
// reads exactly the messages it expects, so the output is the same on
// every run.

import std.net;
import client;
import terminal;
import server;

// see reads one message and prints it as `who` would see it.
async fn see(str who, view client.Conn c) {
    match await client.next(c) {
        Ok(m) => print("{who:<4}| {terminal.show(m)}"),
        Err(e) => print("{who:<4}| (disconnected)"),
    }
}

// welcomed prints the welcome that connect read for us.
fn welcomed(str who, view client.Conn c) {
    print("{who:<4}| {terminal.show(.Welcome(c.name, c.online))}");
}

// say types a line as `who` would.
async fn say(str who, view client.Conn c, str typed) : void ! client.ChatError {
    print("{who:<4}> {typed}");
    match terminal.parse(typed) {
        Send(msg) => await client.send(c, msg)?,
        _ => {},
    }
}

async fn run() : void ! client.ChatError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let addr = "127.0.0.1:{l.port()}";
    let srv = spawn server.serve(l);

    let ann = await client.connect(addr, "ann")?;
    welcomed("ann", ann);
    let bob = await client.connect(addr, "bob")?;
    welcomed("bob", bob);
    await see("ann", ann);                         // bob joined

    await say("ann", ann, "hi bob")?;
    await see("ann", ann);
    await see("bob", bob);

    await say("bob", bob, "/nick robert")?;
    await see("bob", bob);
    await see("ann", ann);

    await say("ann", ann, "/nick robert")?;
    await see("ann", ann);                         // taken

    match await client.connect(addr, "ann") {
        Ok(_) => print("cy  | connected as ann?"),
        Err(e) => print("cy  | can't join as ann: {client.message(e)}"),
    }

    await say("bob", bob, "bye!")?;
    await say("bob", bob, "/quit")?;
    await see("ann", ann);
    await see("ann", ann);                         // robert left
    await see("bob", bob);
    await see("bob", bob);                         // the server hung up
}
```

The demo's people are scripts: `say` types a line through the same
`terminal.parse`, and `see` reads exactly one message and shows it
through the same `terminal.show`. Because each step reads exactly the
messages it expects, the output is the same on every run, even though
the server is fully concurrent.

## Testing it

```bismuth
// room_test.bi: the room's rules and the protocol, with no sockets.
// Run it with `bic run room_test.bi`.

import proto;
import room;

// expect checks deliveries against the lines they should become.
fn expect(view List<room.Delivery> ds, List<str> want) {
    let got = ds.map(d => "{d.to}: {proto.encodeToClient(d.msg)}");
    assert(got == want, "got {got}, want {want}");
}

fn main() {
    var r = room.Room {};
    ref r.connect(1);
    ref r.connect(2);

    let said = ref r.handle(1, proto.ToServer.Say("too early"));
    expect(said, ["1: PROBLEM pick a name first: NICK <name>"]);

    let a = ref r.handle(1, proto.ToServer.Nick("ann"));
    expect(a, ["1: WELCOME ann 1"]);
    let b = ref r.handle(2, proto.ToServer.Nick("bob"));
    expect(b, ["1: JOINED bob", "2: WELCOME bob 2"]);

    let taken = ref r.handle(2, proto.ToServer.Nick("ann"));
    expect(taken, ["2: PROBLEM ann is taken"]);

    let left = ref r.disconnect(1);
    expect(left, ["2: LEFT ann"]);

    // every message survives the trip through text
    let List<proto.ToServer> up = [.Nick("cy"), .Say("hello there"), .Quit];
    for m in up {
        assert(proto.parseToServer(proto.encodeToServer(m)).expect("parses") == m, "{m}");
    }
    assert(proto.parseToServer("SAY").isErr(), "SAY needs text");
    assert(!proto.validName("a b"), "no spaces in names");

    print("room and protocol: ok");
}
```

```
room and protocol: ok
```

The room's whole behaviour is checked by comparing lists of strings:
connect two ids, feed in messages, look at the deliveries. `expect`
takes `List<str> want`, so the literals at the call sites build `List`s
(a bare `["a"]` elsewhere is a fixed array). The protocol test encodes
and parses each kind of message and compares with `==`, generated for
every enum.

## Expanding it

- **`/who`.** A `Who` variant in `ToServer` and a `People(List<str>
  names)` variant in `ToClient` (`proto.bi`), a case in `Room.handle`
  that replies to the asker only (`room.bi`), `/who` in `terminal.parse`
  and a line in `terminal.show`. The compiler points at each `match` to
  update; `server.bi` and `client.bi` don't change.
- **Private messages.** `/msg bob hi`: `ToServer.Whisper(str to, str
  text)`, and in the room, find bob's id by name and return one
  `Delivery` to him and one to the sender. Still no I/O in the room.
- **Several rooms.** `ToServer.Join(str room)`; the owner keeps a
  `Map<str, room.Room>` and a map from connection to room name. For many
  busy rooms, give each room its own owner task and inbox, and let a
  small lobby task route connections to them.
- **History.** Keep the last 50 lines in the `Room` (a
  `collections.Deque<str>`), and include them in the deliveries for a
  newcomer. Saving them to SQLite belongs in the owner, after the
  deliveries, not in `room.bi`.
- **Reconnecting clients.** Wrap `client.connect` in a loop with growing
  waits (see [Clients that expect failure](Design-Patterns.md#clients-that-expect-failure))
  in a new function in `client.bi`; `join` calls it instead.
- **Slow readers.** Today a client that stops reading eventually fills
  its 32-line channel and the owner waits on it. Use `out.trySend(...)`
  in the owner and hang up on a connection whose channel is full: one
  slow client can then never stall the room. Only `server.bi` changes.
- **A browser client.** Serve the same room over WebSockets with
  `http.Server.websocket` ([Networking](Networking.md#websocket)): a new
  edge file whose handler sends `Event`s to the same owner. `room.bi` and
  `proto.bi` don't change.
- **TLS.** `tls.connect` in `client.bi` and `cfg.accept(stream)` in
  `server.bi`; both still speak `net.Stream`, so nothing else changes.

## What changed from the OOP version

| OOP | Here |
|---|---|
| `Message` base class + subclasses, `serialize` / `parse` | `ToServer` and `ToClient` enums, `encode` / `parse` functions in a shared module |
| `synchronized ChatRoom` | `Room`, plain data, owned by one task; no locks at all |
| `broadcast` calling `send` on other handlers | `handle` returning `List<Delivery>`; the owner sends after deciding |
| `ClientHandler extends Thread` | a reader task and a writer task per connection, joined by a `Chan<str>` |
| `MessageListener` callbacks | `next(conn)`: the caller pulls messages when it wants them |
| mocking sockets to test the room | comparing the deliveries `handle` returns |
| `IOException` and `ProtocolException` | `NetError`, `ProtoError`, absorbed into `ChatError` with `from` |

Back to the [tutorials](Tutorials.md), or on to
[Design patterns](Design-Patterns.md) for the same ideas at larger scale.
