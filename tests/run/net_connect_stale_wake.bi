// tcpConnect returns a connected stream even when a stale readiness report
// wakes its wait (#746): connections opened and closed on several threads
// at once, the server closing first, each used as soon as it is made.
import std.net;

fn serve(net.Listener l) {
    loop {
        match await l.accept() {
            Ok(c) => (spawn echo(c)).detach(),
            Err(e) => { return; },
        }
    }
}

fn echo(net.Stream c) {
    match await c.readLine() {
        Ok(line) => {
            (await c.writeText("{line}\nmore\n")).or({});
            c.shutdown().or({});
        },
        Err(e) => {},
    }
    c.close();
}

fn pair(int port) : bool { ask(port) && ask(port) }

fn ask(int port) : bool {
    match await net.tcpConnect("127.0.0.1:{port}", 5.s) {
        Ok(c) => {
            if (await c.writeText("hi\n")).isErr() { return false; }
            let ok = match await c.readLine() {
                Ok(line) => line == "hi",
                Err(e) => false,
            };
            c.close();
            ok
        },
        Err(e) => false,
    }
}

fn main() {
    var failed = 0;
    for round in 0..150 {
        var List<net.Listener> ls = [];
        var List<Task<bool>> asks = [];
        for i in 0..8 {
            let l = net.tcpListen("127.0.0.1:0").expect("listen");
            (spawn serve(l.clone())).detach();
            ref asks.push(spawn pair(l.port()));
            ref ls.push(l);
        }
        for t in asks { if !(await t) { failed += 1; } }
        for l in ls { l.close(); }
    }
    print("{failed} of 1200 failed");
}
