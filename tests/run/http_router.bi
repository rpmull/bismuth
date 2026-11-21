// The HTTP router over loopback: middleware (logging, auth that answers
// itself, one that changes the response), nested routers with their own
// middleware, method routing with 405, Allow and OPTIONS, a fallback,
// typed query strings and forms, JSON in and out, static files with Range
// requests, and handlers called without a connection.
import std.net;
import std.net.http;
import std.io.fs;

enum Sort { Asc, Desc }

struct Page {
    int page = 1;
    int size = 20;
    str? q;
    bool exact = false;
    Sort sort = .Asc;
    List<int> ids = [];
    f64 ratio = 1.0;
}

struct Login {
    str user;
    str password;
}

struct Item {
    str name;
    int count;
    List<str> tags = [];
}

fn main() : void ! http.HttpError {
    let log = Mutex<List<str>>(List<str>());
    var api = http.Server.new();
    ref api.use((req, next) => {
        if (req.header("x-token") ?? "") != "secret" { return http.Response.text(401, "no token\n"); }
        next.run(req)
    });
    ref api.get("/items/:id", req => http.Response.jsonOf(200, Item { name: "item {req.param("id") ?? "?"}", count: 3, tags: ["a", "b"] }));
    ref api.post("/items", req => match req.readJson<Item>() {
        Ok(it) => http.Response.jsonOf(201, Item { name: it.name.toUpper(), count: it.count * 2, tags: it.tags }),
        Err(e) => http.Response.text(400, "bad json: {e.message()}"),
    });
    ref api.get("/", req => http.Response.text(200, "api root"));

    var app = http.Server.new();
    ref app.use((req, next) => {
        let resp = next.run(req);
        log.lock((ref List<str> l) => { ref l.push("{req.method} {req.path} -> {resp.status}"); });
        resp
    });
    ref app.use((req, next) => next.run(req).withHeader("X-Served-By", "bismuth"));
    ref app.nest("/api", api);
    ref app.get("/search", req => match req.queryAs<Page>() {
        Ok(p) => http.Response.text(200, "{p}"),
        Err(e) => http.Response.text(400, e.message()),
    });
    ref app.post("/login", req => match req.formAs<Login>() {
        Ok(f) => http.Response.text(200, "user {f.user} ({f.password.len} chars)"),
        Err(e) => http.Response.text(400, e.message()),
    });
    ref app.get("/things", req => http.Response.text(200, "list"));
    ref app.post("/things", req => http.Response.text(201, "made"));
    ref app.delete("/things/:id", req => http.Response.text(204, ""));
    ref app.routeWith("GET", "/admin", { middleware: [(req, next) => http.Response.text(403, "admins only\n")] }, req => http.Response.text(200, "secret"));
    ref app.get("/stream", req => req.stream(http.Response.new(200, "", "text/plain"), w => {
        for i in 0..3 { await w.writeText("part {i};")?; }
    }));
    ref app.static("/files", ".");
    ref app.fallback(req => http.Response.text(404, "nothing at {req.path}\n"));
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let base = "http://127.0.0.1:{port}";
    let server = spawn app.serve(l);
    let c = http.Client.new();

    // middleware and nested routers
    let noTok = await c.get("{base}/api/items/7")?;
    print("no token: {noTok.status} {noTok.body.trim()} served-by {noTok.header("x-served-by")}");
    var tok = http.Request { url: "{base}/api/items/7" };
    ref tok.headers.set("X-Token", "secret");
    let it = await c.send(tok)?;
    print("with token: {it.status} {it.body} {it.header("content-type")}");
    let typed = await it.readJson<Item>()?;
    print("  decoded: {typed}");
    var post = http.Request { method: "POST", url: "{base}/api/items", body: "{{\"name\": \"bolt\", \"count\": 21}}" };
    ref post.headers.set("X-Token", "secret");
    ref post.headers.set("Content-Type", "application/json");
    let made = await c.send(post)?;
    print("json in and out: {made.status} {made.body}");
    post.body = "{{\"name\": 5}}";
    let bad = await c.send(post)?;
    print("bad json: {bad.status} {bad.body}");
    var root = http.Request { url: "{base}/api" };
    ref root.headers.set("X-Token", "secret");
    print("nested root: {((await c.send(root))?).body}");
    let admin = await c.get("{base}/admin")?;
    print("route middleware: {admin.status} {admin.body.trim()}");

    // methods
    let wrong = await c.send({ method: "PUT", url: "{base}/things" })?;
    print("405: {wrong.status} allow {wrong.header("allow")}");
    let opts = await c.send({ method: "OPTIONS", url: "{base}/things" })?;
    print("OPTIONS: {opts.status} allow {opts.header("allow")}");
    let hd = await c.head("{base}/things")?;
    print("HEAD through GET: {hd.status} length {hd.header("content-length")} body [{hd.body}]");
    let del = await c.delete("{base}/things/4")?;
    print("DELETE: {del.status}");
    let nf = await c.get("{base}/nowhere")?;
    print("fallback: {nf.status} {nf.body.trim()}");

    // typed queries and forms
    for q in ["", "page=3&q=hello+world&exact=yes&sort=Desc&ids=4,5,6&ratio=0.25", "size=-5&q=", "page=x", "sort=sideways", "page=1&page=2", "ids=1,x", "extra=ignored&size=7"] {
        let r = await c.get("{base}/search?{q}")?;
        print("query [{q}]: {r.status} {r.body}");
    }
    let login = await c.post("{base}/login", http.formEncode([http.Header { name: "user", value: "ryan" }, http.Header { name: "password", value: "p&ss=word" }]), "application/x-www-form-urlencoded")?;
    print("form: {login.body}");
    let noPass = await c.post("{base}/login", "user=ryan", "application/x-www-form-urlencoded")?;
    print("form missing a field: {noPass.status} {noPass.body}");
    print("decodeForm directly: {http.decodeForm<Page>("page=2&ids=")}");

    // JSON helpers on the client
    let echoJson = await http.postJson("{base}/api/items", Item { name: "x", count: 1 })?;
    print("postJson without the token: {echoJson.status}");

    // static files
    let me = fs.read("http_router.bi").or(List<u8>());
    let whole = await c.get("{base}/files/http_router.bi")?;
    print("static: {whole.status} {whole.header("content-type")} length ok {(whole.header("content-length") ?? "") == "{me.len}"} same {whole.body == http.bytesToStr(me)} ranges {whole.header("accept-ranges")}");
    var rg = http.Request { url: "{base}/files/http_router.bi" };
    ref rg.headers.set("Range", "bytes=3-12");
    let part = await c.send(rg)?;
    print("range 3-12: {part.status} {(part.header("content-range") ?? "") == "bytes 3-12/{me.len}"} [{part.body}]");
    ref rg.headers.set("Range", "bytes=-6");
    let tail = await c.send(rg)?;
    print("last 6: {tail.status} [{tail.body.replace("\n", "|")}]");
    ref rg.headers.set("Range", "bytes={me.len + 10}-");
    let past = await c.send(rg)?;
    print("past the end: {past.status} {(past.header("content-range") ?? "") == "bytes */{me.len}"}");
    ref rg.headers.set("Range", "bytes=0-1,5-6");
    print("several ranges: whole file {((await c.send(rg))?).status}");
    print("not there: {((await c.get("{base}/files/no-such-file.txt"))?).status}");
    print("escaping the root: {((await c.get("{base}/files/%2e%2e/run/http_router.bi"))?).status}");
    print("a directory without index.html: {((await c.get("{base}/files/"))?).status}");
    let hf = await c.head("{base}/files/http_router.bi")?;
    print("HEAD of a file: {hf.status} length ok {(hf.header("content-length") ?? "") == "{me.len}"} body [{hf.body}]");

    // handlers without a connection
    let direct = app.handle({ method: "GET", url: "/stream", path: "/stream" });
    print("handle() with a streamed response: {direct.status} {direct.body}");
    let directDenied = app.handle({ method: "GET", path: "/api/items/1" });
    print("handle() through middleware: {directDenied.status} {directDenied.header("x-served-by")}");

    c.close();
    server.cancel();
    let ignored = await server;
    var lines = List<str>();
    log.lock((ref List<str> l) => { ref lines.append(l); });
    print("log: {lines.len} entries, first {lines[0]}, has the HEAD {lines.contains("HEAD /files/http_router.bi -> 200")} and handle()'s {lines.contains("GET /api/items/1 -> 401")}");
    var params = List<http.Header>();
    print("pattern helper: {http.matchPath("/a/:b/*", "/a/x/y/z", ref params)} {params}");
}
