// A handler that panics gets a 500 (panicResponse's); the server and its
// other requests go on.
import std.net;
import std.net.http;

fn main() : void ! http.HttpError {
    var app = http.Server.new();
    let logged = Mutex<List<str>>.new(List<str>());
    let log = logged.clone();
    app.onPanic = (http.Request req, str msg) => { log.lock((ref List<str> xs) => { ref xs.push("{req.path}: {msg}"); }); };
    app.panicResponse = req => http.Response.text(500, "sorry about {req.path}\n");
    ref app.get("/ok", req => http.Response.text(200, "fine"));
    ref app.get("/boom/:n", req => {
        let xs = [1, 2, 3];
        let i = (req.param("n") ?? "0").parseInt().or(0);
        if i >= 3 { panic("no item {i}"); }
        http.Response.text(200, "item {xs[i]}")
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}";
    let server = spawn app.serve(l);
    // results are printed at the end, after the server's panic log lines
    var out = List<str>();
    let a = await http.get("{base}/boom/9")?;
    ref out.push("{a.status} {a.body.trim()}");
    let b = await http.get("{base}/boom/1")?;
    ref out.push("{b.status} {b.body}");
    // a kept-alive client after a panic still gets answers
    let c = http.Client.new();
    for path in ["/boom/5", "/ok", "/boom/2"] {
        let r = await c.get("{base}{path}")?;
        ref out.push("{path}: {r.status}");
    }
    c.close();
    server.cancel();
    for line in out { print(line); }
    print("panics reported: {logged.get()}");
}
