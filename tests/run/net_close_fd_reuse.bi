// Closing a listener that another task is accepting on never touches a
// socket opened after it (#747): close() wakes the accept, which ends on
// another thread and closes the descriptor; the number then goes to a
// connection made meanwhile, which close()'s shutdown and poller close
// must not reach. Listeners with accepts in progress are closed while
// other tasks connect to a server that stays up and talk to it.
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
    loop {
        match await c.readLine() {
            Ok(line) => { if (await c.writeText("{line}\n")).isErr() { break; } },
            Err(e) => { break; },
        }
    }
    c.close();
}

// waits in accept until its listener is closed
fn idle(net.Listener l) : bool {
    match await l.accept() {
        Ok(c) => { c.close(); false },
        Err(e) => true,
    }
}

fn closeAll(List<net.Listener> ls) {
    for l in ls { l.close(); }
}

fn talk(int port) : bool {
    match await net.tcpConnect("127.0.0.1:{port}", 5.s) {
        Ok(c) => {
            var ok = true;
            for i in 0..4 {
                if (await c.writeText("line {i}\n")).isErr() { ok = false; break; }
                let got = match await c.readLine() {
                    Ok(line) => line == "line {i}",
                    Err(e) => false,
                };
                if !got { ok = false; break; }
            }
            c.close();
            ok
        },
        Err(e) => false,
    }
}

fn main() {
    let server = net.tcpListen("127.0.0.1:0").expect("listen");
    (spawn serve(server.clone())).detach();
    let port = server.port();
    var failed = 0;
    var woken = 0;
    for round in 0..200 {
        var List<net.Listener> ls = [];
        var List<Task<bool>> idles = [];
        for i in 0..8 {
            let l = net.tcpListen("127.0.0.1:0").expect("listen");
            ref idles.push(spawn idle(l.clone()));
            ref ls.push(l);
        }
        sleep(1.ms);
        var List<Task<bool>> talks = [];
        for i in 0..4 { ref talks.push(spawn talk(port)); }
        let closer = spawn closeAll(ls);
        for i in 0..4 { ref talks.push(spawn talk(port)); }
        await closer;
        for t in talks { if !(await t) { failed += 1; } }
        for t in idles { if await t { woken += 1; } }
    }
    server.close();
    print("{failed} of 1600 failed, {woken} of 1600 accepts ended by close");
}
