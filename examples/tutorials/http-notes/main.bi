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
