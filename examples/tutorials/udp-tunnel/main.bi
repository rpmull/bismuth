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
