// Unix domain sockets: a server and clients on one machine.
import std.net;
import std.io.fs;

async fn serve(net.Listener l) {
    var conns = List<Task<void>>();
    loop {
        match await l.accept() {
            Ok(s) => ref conns.push(spawn echo(s)),
            Err(e) => { return; },
        }
    }
}

async fn echo(net.Stream s) {
    loop {
        match await s.readLine() {
            Ok(line) => { if !(await s.writeText("echo {line}\n")).isOk() { return; } },
            Err(e) => { return; },
        }
    }
}

async fn client(str path, int id) : str {
    let s = (await net.unixConnect(path)).expect("connect");
    (await s.writeText("hello from {id}\n")).expect("write");
    (await s.readLine()).expect("read")
}

fn main() {
    let path = "/tmp/bismuth-unix-test-{core.nowNanos()}.sock";
    let l = net.unixListenFresh(path).expect("listen");
    let srv = spawn serve(l.clone());
    var cs = List<Task<str>>();
    for i in 0..5 { ref cs.push(spawn client(path, i)); }
    for c in cs { print(await c); }
    print("refused when nobody listens: {(await net.unixConnect("{path}.none")).isErr()}");
    srv.cancel();
    fs.remove(path).expect("remove");
    // the abstract namespace: no file
    let name = "@bismuth-abstract-{core.nowNanos()}";
    let a = net.unixListen(name).expect("abstract");
    let srv2 = spawn serve(a.clone());
    print("abstract: {await client(name, 9)}, no file: {!fs.exists(name)}");
    srv2.cancel();
}
