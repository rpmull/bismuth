# Tutorials: small projects, built the Bismuth way

These tutorials build four small, complete programs, one file at a time.
Each is a lesson in how to think about a project in Bismuth, written for
people who are used to designing with classes and objects (Java, C#, C++,
Python, TypeScript) and keep reaching for them.

| Tutorial | What you build | What it teaches |
|---|---|---|
| [A UDP tunnel](Tutorial-UDP-Tunnel.md) | an entry and an exit that carry datagrams between machines inside frames of their own | packed structs for wire formats, a session table as plain data, two tasks sharing one `Mutex`, one task owning its state outright |
| [A little HTTP server](Tutorial-HTTP-Server.md) | a notes service with JSON, HTML and five routes | the domain / transport split, errors turned into statuses in one place, handlers as functions instead of controller classes |
| [A model inspector](Tutorial-Model-Inspector.md) | a command-line tool that summarizes and checks FBX, OBJ and STL files | data in, data out: a summary struct, findings as an enum, reports as strings, a function value where an interface would go |
| [A chat server and client](Tutorial-Chat.md) | a line-based chat, a terminal client and a scripted demo | a protocol module both sides import, rules that return decisions instead of acting on them, an actor that owns the room |

The code is in the repository under
[`examples/tutorials/`](../examples/tutorials). Every project runs with
`bic run main.bi` from its folder, has a demo that needs no second
machine, and has a test program (`*_test.bi`). The pages show every file
in full.

- [The shift in one table](#the-shift-in-one-table)
- [How to think about a small project](#how-to-think-about-a-small-project)
- [How to lay out the files](#how-to-lay-out-the-files)
- [Who owns what](#who-owns-what)
- [Errors, layer by layer](#errors-layer-by-layer)
- [Testing without mocks](#testing-without-mocks)
- [Growing a project](#growing-a-project)
- [A checklist for your next project](#a-checklist-for-your-next-project)

## The shift in one table

| You'd write, in an OOP language | You write in Bismuth | Why |
|---|---|---|
| a class with fields and methods | a `struct` with fields, and methods on it where they read naturally | the same, minus constructors, inheritance by default and hidden `this` |
| a class hierarchy (`Message` > `ChatMessage`, `JoinMessage`) | one `enum` whose variants carry their data | the set of kinds is closed and `match` must handle all of them |
| an interface with one implementation per backend | a function value (`fn(str) : bool`), a generic, or nothing at all | one-method interfaces are just functions; most interfaces only ever have one implementation |
| a `Service` class that does I/O and holds logic | pure functions over data, called by a thin layer that does the I/O | the logic can be tested with plain values and reused by another front end |
| a singleton or a static registry | a value made in `main` and passed down | dependencies show in the signatures |
| a `Manager` object shared by threads | a `Mutex<T>` for small state, or one task that owns the state and receives commands over a `Chan` | the compiler rejects unsynchronized writes from tasks |
| exceptions | `T ! E` with one error enum per layer, converted with `from` | failure shows in the type, and `?` passes it up |
| `null` | `T?`, checked before use | a plain `T` is never null |
| a constructor that also opens sockets and starts threads | an `open` function that returns a struct, and a separate `serve` | each step can fail on its own, and a test can look in between |
| `toString()`, `equals()`, `hashCode()`, serializers | generated for every struct and enum | printing, `==`, map keys and JSON need no code |
| a mock object in a test | a real value: a fake clock as an `int`, a lambda for the file system, a socket on loopback | the parts are already plain data and functions |

The [C++ page](Coming-From-CPP.md) maps class features one by one;
[Design patterns](Design-Patterns.md) has the patterns at length. These
tutorials put them to work.

## How to think about a small project

Start from the **data and the messages**, not from the nouns. An OOP
design usually begins with a list of classes (`Server`, `Connection`,
`Session`, `Packet`, `Handler`) and then works out which object calls
which. In Bismuth, ask these questions in this order:

1. **What crosses the boundary?** Bytes on a socket, lines of text, files,
   HTTP requests, flags. Write those formats down first, as types: a
   packed header, an enum of messages, a struct of flags. The rest of the
   program never sees raw input again.
2. **What are the rules?** Which inputs are valid, what state changes, what
   comes out. Write the rules as functions from data to data: `check(Draft)
   : Draft ! NoteError`, `handle(ref Room, id, msg) : List<Delivery>`.
   They do no I/O, so they're the easiest code to get right.
3. **Who owns the state that changes?** Each piece of mutable state gets
   exactly one owner: a local in a loop, a `Mutex` shared by a few tasks,
   or a task that owns it and takes commands. Decide this before writing
   any task code.
4. **Where does it talk to the world?** Sockets, files, the terminal and
   the clock belong at the edges, in thin functions that decode, call the
   rules and encode.
5. **How will you see it work?** A demo mode that runs every part in one
   process, and a test program that calls the rules directly.

A program designed this way has a small middle that knows nothing about
the outside, and edges that know nothing about the rules.

```
  input  --decode-->  data  --rules-->  data  --encode-->  output
 (edges)            (types)  (pure fns)  (types)          (edges)
```

## How to lay out the files

A module is one file, and `import name;` reads `name.bi` beside the main
file (`import game.world;` would read `game/world.bi`). There are no headers,
and a file's top-level names are public unless marked `priv`. Every
project in these tutorials uses the same shape:

| File | Holds | Imports |
|---|---|---|
| `main.bi` | flags, choosing what to run, the exit status | everything it wires together |
| a protocol or format file (`wire.bi`, `proto.bi`) | the types that cross the boundary, with `encode` and `decode` / `parse` | nothing of yours |
| one domain file per area (`notes.bi`, `room.bi`, `sessions.bi`, `checks.bi`) | data types, rules, the error enum | the protocol file at most |
| one edge file per transport (`routes.bi`, `server.bi`, `client.bi`, `entry.bi`) | sockets, tasks, locks, files | the domain and protocol |
| a presentation file (`pages.bi`, `report.bi`, `terminal.bi`) | turning data into text for people | the domain |
| `demo.bi` | every part running in one process | the edges |
| `*_test.bi` | asserts over the domain | the domain |

Imports go from the edges inward, never back out. If a domain file wants
to import `std.net.http`, the code you're about to write belongs in an
edge file.

A file is a good size when you can say what it is for in one sentence
without "and". When one grows past that, split it along the same lines:
data and rules in one file, the code that moves them in another.

## Who owns what

Every value in Bismuth has one owner, and arguments are copies unless the
signature says `ref` or `view` (see [Memory management](Memory-Management.md)).
For a small project, mutable state almost always takes one of three forms:

- **A local in a loop.** The exit side of the tunnel keeps its session
  table in a `var` inside its receive loop. Nothing else can touch it, so
  it needs no lock and no comment explaining who may.
- **A `Mutex<T>` shared by a few tasks.** The tunnel's entry has two tasks
  (one per direction) that both read the session table; the HTTP server's
  handlers share the notebook. Copies of a `Mutex` share one value, so each
  task gets it by value, and the lock is held only around the call to the
  rules, never while waiting on the network.
- **An owner task with an inbox.** The chat room is changed by every
  connection and must apply changes in order, so one task owns it and the
  connections send it `Event`s over a `Chan`. This is the actor pattern;
  it replaces the synchronized `ChatRoom` object you'd write elsewhere.

Handles (`net.UdpSocket`, `net.Stream`, `Chan<T>`, `Mutex<T>`, `Shared<T>`)
are cheap to copy and every copy refers to the same thing. That's why
`Entry` and `Exit` in the tunnel are plain structs that can be passed by
value to each task.

## Errors, layer by layer

Each layer has one error enum that says what can go wrong *there*:
`WireError` for bad frames, `NoteError` for bad notes, `ProtoError` for
bad lines. The layer above either handles them (a bad frame is logged and
dropped) or absorbs them with `from`:

```bismuth
enum ChatError {
    from net.NetError,
    from proto.ProtoError,
    Refused(str why),
}
```

so `?` works on calls from every layer below. Errors are turned into
something a person or a client sees in exactly one function per edge
(`toResponse` in the HTTP server, `describe` in the inspector, `message`
in the chat client). Adding a variant then stops those functions
compiling until it has a status or a sentence: the compiler keeps the
list of failures and the list of answers in step.

A malformed packet, a bad request or a missing texture is **data**, not
an exceptional event: return it, count it, show it. Panics (`expect`,
`!`, failed `assert`) are for bugs in your own program.

## Testing without mocks

Because the rules are functions of plain values, tests just call them:

- **The clock is a parameter.** `Sessions.open(client, nowMs)` takes the
  time, so a test passes `0` and `500` instead of sleeping.
- **The file system is a function.** `checks.check(scene, fileExists)`
  takes `fn(str) : bool`; the program passes `fs.exists`, a test passes
  `p => false`.
- **Decisions are return values.** The chat room returns a
  `List<Delivery>`; a test compares it with the lines it expects, with no
  sockets.
- **The network is loopback.** Each demo listens on port `0` (any free
  port), runs the server in a spawned task and talks to it from the same
  program.

There is no test framework to learn: a test is a program whose `main`
calls `assert`, run with `bic run name_test.bi`.

## Growing a project

Each tutorial ends with ways to extend it, and for each one which file
changes. The pattern is always the same:

- **A new kind of message or finding** is a new enum variant. The
  compiler then lists every `match` that has to learn about it.
- **A new transport or front end** (WebSocket next to TCP, a GUI next to
  the terminal) is a new edge file calling the same rules.
- **New state** gets an owner first: decide whether it lives in a loop, a
  `Mutex` or an owner task, then write the code.
- **A file that grows two jobs** gets split along the line between data
  and rules on one side, I/O on the other.

## A checklist for your next project

1. Write the boundary types first: formats, messages, flags.
2. Write the rules as functions over those types, and a `_test.bi` for
   them before any I/O.
3. Name the owner of every piece of mutable state.
4. Write the edges: one file per transport, thin, with errors mapped in
   one function.
5. Give `main.bi` a demo mode that runs everything on loopback.
6. Run `bic check main.bi` often, and `bic fmt -w .` before you commit.

Start with the one closest to what you want to build:
[UDP tunnel](Tutorial-UDP-Tunnel.md) ·
[HTTP server](Tutorial-HTTP-Server.md) ·
[Model inspector](Tutorial-Model-Inspector.md) ·
[Chat](Tutorial-Chat.md)
