# Tutorial: a little HTTP server

A notes service: create, list, read and delete notes as JSON, and an HTML
page that lists them. It's the shape of most small web services (a few
routes in front of some state), and it's where OOP habits are strongest:
controllers, services, repositories, DTOs, an exception filter, a DI
container. This tutorial builds the same thing with structs, functions
and one lock, in five small files.

It's part of the [tutorials](Tutorials.md); the code is in
[`examples/tutorials/http-notes/`](../examples/tutorials/http-notes).
For the HTTP API itself, see [Networking](Networking.md#http).

```bash
cd examples/tutorials/http-notes
bic run main.bi --demo                  # serve on a free port, call every route, exit
bic run notes_test.bi                   # the domain on its own
bic run main.bi --addr 127.0.0.1:8080   # serve for real, then:
curl -d '{"title": "buy milk"}' http://127.0.0.1:8080/notes
```

The demo calls each route from a client in the same program:

```
POST a note                201  {"id":1,"title":"buy milk","body":""}
POST another               201  {"id":2,"title":"call <mum>","body":"sunday"}
POST without a title       400  a note needs a title
POST something else        400  expected a JSON note: 1:1: unexpected character 'h'
GET /notes/2               200  {"id":2,"title":"call <mum>","body":"sunday"}
GET /notes/abc             400  "abc" is not a note id
DELETE /notes/1            204
DELETE /notes/1 again      404  no note 1
GET /notes                 200  [{"id":2,"title":"call <mum>","body":"sunday"}]
GET / gives text/html; charset=utf-8:
<!doctype html>
<title>notes</title>
<h1>Notes</h1>
<ul>
  <li><a href="/notes/2">call &lt;mum&gt;</a></li>
</ul>
```

- [Thinking about it](#thinking-about-it)
- [The files](#the-files)
- [notes.bi: the domain](#notesbi-the-domain)
- [routes.bi: the transport](#routesbi-the-transport)
- [pages.bi: HTML](#pagesbi-html)
- [server.bi: wiring](#serverbi-wiring)
- [demo.bi and main.bi](#demobi-and-mainbi)
- [Testing it](#testing-it)
- [Expanding it](#expanding-it)
- [What changed from the OOP version](#what-changed-from-the-oop-version)

## Thinking about it

A typical OOP layout:

```
class NoteDto { ... }                       class Note { ... }
interface INoteRepository { ... }           class InMemoryNoteRepository implements INoteRepository
class NoteService { INoteRepository repo; Note create(NoteDto d) throws ValidationException; ... }
class NotesController { NoteService svc; @Post("/notes") ResponseEntity create(@Body NoteDto d); ... }
class GlobalExceptionHandler { ResponseEntity handle(ValidationException e); ... }
```

Much of that structure is good, and Bismuth keeps it: the domain doesn't
know about HTTP, the transport doesn't know the rules, statuses are chosen
in one place. What goes is the machinery that holds it together:

- **The DTO and the entity** become two plain structs, `Draft` and `Note`.
  JSON encoding and decoding is generated for both.
- **The repository interface** has one implementation, so it's not an
  interface: it's `Notebook`, a struct with a `Map` in it. If it ever gets
  a second implementation (SQLite), its methods are already the seam.
- **The service** is the `Notebook`'s methods plus a `check` function.
  They return `T ! NoteError` instead of throwing.
- **The controller** is a handful of functions, `fn(state, request) :
  response`. There's no object to construct.
- **The exception handler** is `toResponse(NoteError)`: one `match`, which
  stops compiling when a new error has no status.
- **The DI container** is `server.bi`: one function that makes the
  server and says which route calls which handler with which state.
- **Thread safety.** The server runs each connection on its own task, so
  handlers run at the same time. The notebook goes in a `Mutex`, and the
  handlers hold it only for the duration of one domain call.

## The files

```
http-notes/
├── main.bi        flags; serve or demo
├── notes.bi       Note, Draft, NoteError, Notebook: the rules          (no I/O)
├── pages.bi       HTML from a list of notes                            (no I/O)
├── routes.bi      one function per route; errors -> statuses
├── server.bi      the route table, middleware, serving
├── demo.bi        the server and a client in one process
└── notes_test.bi  asserts over notes.bi
```

```
main ──▶ server ──▶ routes ──▶ notes
  │                   └─────▶ pages ──▶ notes
  └────▶ demo ───▶ server
```

## notes.bi: the domain

```bismuth
// notes.bi: the domain. What a note is, which notes are valid, and the
// notebook that holds them. No HTTP, no JSON, no locks: everything here
// can be called straight from a test.

const MAX_TITLE = 80;

struct Note {
    int id;
    str title;
    str body = "";
}

// Draft is what a client asks for: a note without an id yet.
struct Draft {
    str title;
    str body = "";
}

enum NoteError {
    EmptyTitle,
    TitleTooLong(int len),
    NotFound(int id),
    BadId(str text),
}

// check trims a draft and says whether it can become a note.
fn check(Draft d) : Draft ! NoteError {
    let title = d.title.trim();
    if title.isEmpty() { return NoteError.EmptyTitle; }
    if title.charCount() > MAX_TITLE { return NoteError.TitleTooLong(title.charCount()); }
    Draft { title: title, body: d.body.trim() }
}

fn parseId(str text) : int ! NoteError {
    match text.parseInt() {
        Ok(n) => n > 0 ? n : NoteError.BadId(text),
        Err(_) => NoteError.BadId(text),
    }
}

struct Notebook {
    Map<int, Note> byId = Map<int, Note>();
    int nextId = 1;
}

impl Notebook {
    fn add(ref self, Draft d) : Note ! NoteError {
        let ok = check(d)?;
        let note = Note { id: self.nextId, title: ok.title, body: ok.body };
        ref self.byId.set(note.id, note);
        self.nextId += 1;
        note
    }

    fn get(view self, int id) : Note ! NoteError {
        let n = self.byId.get(id);
        if n == null { return NoteError.NotFound(id); }
        n
    }

    fn remove(ref self, int id) : Note ! NoteError {
        let n = self.get(id)?;
        ref self.byId.remove(id);
        n
    }

    // all lists the notes oldest first.
    fn all(view self) : List<Note> {
        self.byId.values().sortBy((a, b) => a.id < b.id)
    }
}
```

- **Validation returns a cleaned value.** `check` doesn't just say yes or
  no: it returns the trimmed `Draft`, so code after it can't accidentally
  use the untrimmed one. "Parse, don't validate."
- **`?` inside the domain.** `add` calls `check(d)?`, and the error goes
  back to the caller unchanged; `remove` reuses `get` the same way.
- **Errors carry what the client needs to hear**: `TitleTooLong(int
  len)`, `NotFound(int id)`. The HTTP layer decides the words and the
  status; the domain only decides what went wrong.
- **`match` as a value.** `parseId` answers in one expression: a valid
  positive id, or `BadId`. The value and the error convert to `int !
  NoteError` on their own; there's no `Ok(...)` to write.
- **No lock, no `Mutex`.** `Notebook` is ordinary data. The test uses it
  directly; the server wraps it.

## routes.bi: the transport

```bismuth
// routes.bi: the transport. Each handler decodes the request, calls the
// domain while holding the lock, and encodes the answer. Statuses are
// chosen in one place, toResponse.

import std.net.http;
import notes;
import pages;

fn toResponse(notes.NoteError e) : http.Response {
    match e {
        EmptyTitle => http.Response.text(400, "a note needs a title"),
        TitleTooLong(n) => http.Response.text(400, "titles are at most {notes.MAX_TITLE} characters, not {n}"),
        NotFound(id) => http.Response.text(404, "no note {id}"),
        BadId(text) => http.Response.text(400, "{text:?} is not a note id"),
    }
}

fn home(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    var List<notes.Note> all = [];
    book.lock(b => { all = b.all(); });
    http.Response.html(200, pages.index(all))
}

fn list(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    var List<notes.Note> all = [];
    book.lock(b => { all = b.all(); });
    http.Response.jsonOf(200, all)
}

fn create(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let draft = match req.readJson<notes.Draft>() {
        Ok(d) => d,
        Err(e) => { return http.Response.text(400, "expected a JSON note: {e.message()}"); },
    };
    var Result<notes.Note, notes.NoteError> made = .Err(notes.NoteError.EmptyTitle);
    book.lock(b => { made = ref b.add(draft); });
    match made {
        Ok(n) => http.Response.jsonOf(201, n).withHeader("Location", "/notes/{n.id}"),
        Err(e) => toResponse(e),
    }
}

fn show(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let id = match notes.parseId(req.param("id") ?? "") {
        Ok(id) => id,
        Err(e) => { return toResponse(e); },
    };
    var Result<notes.Note, notes.NoteError> found = .Err(notes.NoteError.NotFound(id));
    book.lock(b => { found = b.get(id); });
    match found {
        Ok(n) => http.Response.jsonOf(200, n),
        Err(e) => toResponse(e),
    }
}

fn remove(Mutex<notes.Notebook> book, view http.Request req) : http.Response {
    let id = match notes.parseId(req.param("id") ?? "") {
        Ok(id) => id,
        Err(e) => { return toResponse(e); },
    };
    var Result<notes.Note, notes.NoteError> gone = .Err(notes.NoteError.NotFound(id));
    book.lock(b => { gone = ref b.remove(id); });
    match gone {
        Ok(_) => http.Response.new(204),
        Err(e) => toResponse(e),
    }
}
```

- **Each handler has the same three steps**: decode (`readJson`,
  `param`, `parseId`), call the domain under the lock, encode
  (`jsonOf`, `toResponse`). If a handler grows a fourth kind of step, it
  probably belongs in the domain.
- **The lock covers one domain call.** `book.lock(b => { made = ref
  b.add(draft); })` runs the lambda with the notebook locked and assigns
  the result to a local declared just before. Decoding JSON and building
  the response happen outside it, so a slow client never holds the lock.
- **A result in a variable** is declared with its full type and an
  initial value: `var Result<notes.Note, notes.NoteError> made =
  .Err(...)`. A plain `NoteError` value won't do there, because nothing
  says which result type to convert it to.
- **`toResponse` is the only place statuses live.** Add a variant to
  `NoteError` and this file stops compiling until the variant has one.
- Handlers take the `Mutex` by value. Copies of a `Mutex` share one
  notebook, so this is cheap and every handler sees the same data.

## pages.bi: HTML

```bismuth
// pages.bi: HTML. Functions from data to text; nothing here knows where
// the data came from or where the text goes.

import notes;

// escape makes text safe to put between HTML tags or in a quoted
// attribute.
fn escape(str s) : str {
    var b = StrBuf.new();
    for c in s.chars() {
        match c {
            '&' => ref b.write("&amp;"),
            '<' => ref b.write("&lt;"),
            '>' => ref b.write("&gt;"),
            '"' => ref b.write("&quot;"),
            '\'' => ref b.write("&#39;"),
            _ => ref b.writeChar(c),
        }
    }
    b.str()
}

fn index(view List<notes.Note> all) : str {
    var b = StrBuf.new();
    ref b.write("<!doctype html>\n<title>notes</title>\n<h1>Notes</h1>\n");
    if all.isEmpty() {
        ref b.write("<p>No notes yet.</p>\n");
    }
    ref b.write("<ul>\n");
    for n in all {
        ref b.write("  <li><a href=\"/notes/{n.id}\">{escape(n.title)}</a></li>\n");
    }
    ref b.write("</ul>\n");
    b.str()
}
```

Plain functions from data to text, built with a `StrBuf`. `escape` keeps
a title like `call <mum>` from becoming markup; the demo's last request
shows it arriving as `call &lt;mum&gt;`. In a string, `\"` is a quote and
`{...}` interpolates; a literal brace would be `\{`.

## server.bi: wiring

```bismuth
// server.bi: wiring. The one place that knows which path goes to which
// handler. The notebook and the server live in the same function, so the
// route lambdas can capture the notebook.

import std.net;
import std.net.http;
import notes;
import routes;

struct Options {
    bool log = true;           // a line on stderr per request
}

async fn serve(net.Listener l, Mutex<notes.Notebook> book, Options opts = {}) : void ! http.HttpError {
    var app = http.Server.new();
    ref app.get("/", req => routes.home(book, req));
    ref app.get("/notes", req => routes.list(book, req));
    ref app.post("/notes", req => routes.create(book, req));
    ref app.get("/notes/:id", req => routes.show(book, req));
    ref app.delete("/notes/:id", req => routes.remove(book, req));
    if opts.log {
        ref app.use((req, next) => {
            let r = next.run(req);
            eprint("{req.method} {req.path} -> {r.status}");
            r
        });
    }
    await app.serve(l)?;
}
```

- **Why the notebook is a parameter here, and not captured somewhere
  else.** Route lambdas capture variables by reference, and a lambda
  stored in the server must not outlive what it captures. A function that
  *returned* a configured `http.Server` with lambdas capturing its
  parameters would be rejected:

  ```
  error: this lambda captures store by reference and is stored in app,
  which outlives store; pass store as a parameter of the lambda or keep it in a Shared
  ```

  So `serve` makes the server, registers the routes and runs it, all in
  one function whose parameters outlive the server. That's the
  composition root an OOP framework builds for you, written out.
- **Middleware is a function** `(req, next) => ...` that calls
  `next.run(req)` and can look at both sides. Logging goes to stderr, so
  stdout stays clean for the program's own output.
- **Options as a struct with defaults.** `Options { log: true }` grows
  with new settings without breaking callers, and the demo passes
  `{ log: false }`.

## demo.bi and main.bi

```bismuth
// demo.bi: the server on a free loopback port, called by a client in the
// same program.

import std.net;
import std.net.http;
import notes;
import server;

enum DemoError { from net.NetError, from http.HttpError }

fn show(str what, view http.Response r) {
    let body = r.body.trim();
    print(body.isEmpty() ? "{what:<26} {r.status}" : "{what:<26} {r.status}  {body}");
}

async fn run() : void ! DemoError {
    let book = Mutex<notes.Notebook>(notes.Notebook {});
    let l = net.tcpListen("127.0.0.1:0")?;
    let base = "http://127.0.0.1:{l.port()}";
    let s = spawn server.serve(l, book, { log: false });

    show("POST a note", await http.post("{base}/notes", "\{\"title\": \"buy milk\"\}", "application/json")?);
    show("POST another", await http.post("{base}/notes", "\{\"title\": \"  call <mum>  \", \"body\": \"sunday\"\}", "application/json")?);
    show("POST without a title", await http.post("{base}/notes", "\{\"title\": \" \"\}", "application/json")?);
    show("POST something else", await http.post("{base}/notes", "hello", "text/plain")?);
    show("GET /notes/2", await http.get("{base}/notes/2")?);
    show("GET /notes/abc", await http.get("{base}/notes/abc")?);
    show("DELETE /notes/1", await http.delete("{base}/notes/1")?);
    show("DELETE /notes/1 again", await http.delete("{base}/notes/1")?);
    show("GET /notes", await http.get("{base}/notes")?);

    let page = await http.get("{base}/")?;
    print("GET / gives {page.header("content-type") ?? "-"}:");
    printRaw(page.body);
}
```

The demo listens on port `0`, spawns the server, and uses the real HTTP
client against it: every byte goes through the real parser and router.
JSON request bodies in strings need their braces escaped: `"\{\"title\":
\"buy milk\"\}"`.

```bismuth
// main.bi: flags, then either serve for real or run the demo.
//
//   bic run main.bi --addr 127.0.0.1:8080
//   bic run main.bi --demo

import std.cli;
import std.net;
import std.net.http;
import notes;
import server;
import demo;

enum MainError { from net.NetError, from http.HttpError, from demo.DemoError }

fn main() : void ! MainError {
    var c = cli.Command.new("notes", "A small notes service over HTTP.");
    ref c.strFlag("addr", help: "address to listen on", def: "127.0.0.1:8080");
    ref c.boolFlag("demo", help: "serve on a free port and call it, then exit");
    let m = c.parseOs();

    if m.bool("demo") {
        await demo.run()?;
        return;
    }
    let l = net.tcpListen(m.str("addr"))?;
    print("notes: http://{m.str("addr")}/");
    await server.serve(l, Mutex<notes.Notebook>(notes.Notebook {}))?;
}
```

`DemoError` and `MainError` absorb the network and HTTP errors with
`from`, so `?` works on every call.

## Testing it

```bismuth
// notes_test.bi: the domain on its own, no server. Run it with
// `bic run notes_test.bi`.

import notes;

fn main() {
    var book = notes.Notebook {};
    let a = (ref book.add(notes.Draft { title: "  first  " })).expect("a fine draft");
    assert(a.id == 1 && a.title == "first", "trimmed, numbered from 1");

    assert((ref book.add(notes.Draft { title: "   " })).isErr(), "a blank title is refused");
    assert((ref book.add(notes.Draft { title: "x".repeat(81) })).isErr(), "so is a long one");

    let b = (ref book.add(notes.Draft { title: "second", body: "more" })).expect("fine");
    let List<int> ids = [1, 2];
    assert(book.all().map(n => n.id) == ids, "oldest first");

    (ref book.remove(1)).expect("note 1 is there");
    assert(book.get(1).isErr(), "and now it isn't");
    assert(notes.parseId("0").isErr() && notes.parseId("x").isErr(), "ids are positive numbers");

    print("notes: ok");
}
```

```
notes: ok
```

Two things to notice in the test:

- `(ref book.add(...)).expect("...")`: `ref` marks the call that changes
  `book`, and it applies to the last call in a chain, so the parentheses
  say which call that is. Without them, bic reads it as `ref` on
  `expect` and asks for the `ref` on `add`.
- `let List<int> ids = [1, 2];`: a bare `[1, 2]` is a fixed array
  `[2]int`; where a `List` is expected (an annotated `let`, a parameter),
  the same literal builds a `List`, which compares with `==` against
  another `List`.

## Expanding it

- **Edit a note.** Add `fn update(ref self, int id, Draft d) : Note !
  NoteError` to `Notebook` (reusing `check` and `get`), a `routes.edit`
  handler, and `ref app.put("/notes/:id", ...)` in `server.bi`. Three
  files, each change in the layer it belongs to.
- **Keep notes on disk.** Add `storage.bi` with `load(path) : Notebook !
  StoreError` and `save(path, view Notebook)` using `json.encode` and
  `fs.write` (write to `path.tmp`, then `fs.rename`, so a crash never
  leaves half a file). Load in `main.bi`; save in the handlers that change
  the notebook, inside the lock. When saving gets slow, give the notebook
  to an owner task instead (the [chat tutorial](Tutorial-Chat.md) shows
  one) and save from there.
- **Use SQLite.** Replace the `Map` inside `Notebook` with an
  `std.db.sqlite` database ([Databases](Databases.md)). If `add`, `get`,
  `remove` and `all` keep their signatures, `routes.bi` doesn't change.
- **Search.** `GET /notes?q=milk`: read `req.queryParam("q")` in
  `routes.list` and add `fn search(view self, str q) : List<Note>` to
  `Notebook`. Or decode all the query parameters into a struct with
  `req.queryAs<Query>()`.
- **A form in the HTML page.** Add a `<form method=post action=/notes>`
  to `pages.index`, and let `routes.create` accept
  `application/x-www-form-urlencoded` with `req.formAs<notes.Draft>()`:
  the same `Draft` struct decodes from JSON or from a form.
- **Static files and auth.** `ref app.static("/assets", "./public");`
  serves a folder; a middleware that checks an `Authorization` header and
  answers 401 itself protects every route. Both go in `server.bi`.
- **An API under a prefix.** Build the JSON routes on a second
  `http.Server` and mount them with `ref app.nest("/api", api);`.

## What changed from the OOP version

| OOP | Here |
|---|---|
| `NoteDto`, `Note` entity, mapping code | `Draft`, `Note`; JSON generated |
| `INoteRepository` + one implementation | `Notebook`, a struct; its methods are the seam if a second store comes |
| `NoteService` throwing `ValidationException` | `check` and `Notebook`'s methods returning `T ! NoteError` |
| `NotesController` with annotated methods | one function per route in `routes.bi` |
| a global exception filter | `toResponse(NoteError)`: one exhaustive `match` |
| a DI container | `server.serve`: the route table, written out |
| `synchronized` or a concurrent map | `Mutex<Notebook>`, held for one domain call |
| mocking the repository in tests | calling `Notebook` directly; the demo for the HTTP layer |

Next: [a model inspector](Tutorial-Model-Inspector.md), or back to the
[tutorials](Tutorials.md).
