// A detached task runs on after the function that spawned it returns, so a
// lambda it keeps (here a route of the http.Server it serves) must not
// capture that function's locals: lambdas capture by reference, and the
// handler used to read the dead frame on the first request (#518).
// error: detached_task_lambda.bi:22:25: error: this task keeps a lambda that captures st by reference, and detached it runs on after st is gone
// error: detached_task_lambda.bi:31:6: error: this task keeps a lambda that captures greeting by reference
// error: detached_task_lambda.bi:37:12: error: this lambda captures n by reference and is returned
import std.net;
import std.net.http;

struct State { Mutex<List<str>> names; Atomic<int> hits; }

fn server(State st) : int {
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    var srv = http.Server.new();
    ref srv.get("/x", req => {
        let s = st;
        s.hits.add(1);
        http.Response.text(200, "{s.names.get().len()} {s.hits.load()}")
    });
    (spawn srv.serve(l)).detach();
    port
}

fn named(net.Listener l) {
    let greeting = "hi";
    var srv = http.Server.new();
    ref srv.get("/", req => http.Response.text(200, greeting));
    let t = spawn srv.serve(l);
    t.detach();
}

fn later(net.Listener l, int n) : Task<void ! http.HttpError> {
    var srv = http.Server.new();
    ref srv.get("/", req => http.Response.text(200, "{n}"));
    return spawn srv.serve(l);
}

fn main() {
    let List<str> names = ["a", "b"];
    let port = server(State { names: Mutex<List<str>>.new(names), hits: Atomic<int>(0) });
    named(net.tcpListen("127.0.0.1:0").expect("listen"));
    let t = later(net.tcpListen("127.0.0.1:0").expect("listen"), 1);
    print("{port}");
}
