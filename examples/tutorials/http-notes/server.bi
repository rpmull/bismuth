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
