// Sockets handed to a child (std.os.process's Options.passFds): the
// parent accepts a TCP connection and a Unix domain one, starts itself as
// a child with their server sides and a second listener in passFds, and
// closes its own copies. The child takes them over (net.streamFromFd,
// net.listenerFromFd), echoes on both streams and on a connection it
// accepts; a socket not passed (the first listener) does not reach it.
// Runs on Linux and macOS too; on OSMX build it with --target osmx and
// run it in a guest. Prints PASSFD PASS at the end.
import std.io.fs;
import std.net;
import std.os;
import std.os.process;

const ROUNDS = 10;

async fn serve(net.Stream s, str tag) : int {
    var n = 0;
    loop {
        let line = match await s.readLine() {
            Ok(l) => l,
            Err(e) => { return n; },
        };
        if !(await s.writeText("{tag} {line}\n")).isOk() { return n; }
        n += 1;
    }
    n
}

// child: args are "child", the TCP stream's, the Unix stream's, the
// passed listener's and the kept listener's descriptors
fn child(List<str> args) : int {
    let tcpFd = args[2].parseInt().or(-1);
    let unixFd = args[3].parseInt().or(-1);
    let lisFd = args[4].parseInt().or(-1);
    let keptFd = args[5].parseInt().or(-1);
    if net.listenerFromFd(keptFd).isOk() {
        print("child: descriptor {keptFd}, not passed, reached it");
        return 1;
    }
    let tcp = match net.streamFromFd(tcpFd) {
        Ok(v) => v,
        Err(e) => {
            print("child: tcp {tcpFd}: {e}");
            return 1;
        },
    };
    let ux = match net.streamFromFd(unixFd) {
        Ok(v) => v,
        Err(e) => {
            print("child: unix {unixFd}: {e}");
            return 1;
        },
    };
    let l = match net.listenerFromFd(lisFd) {
        Ok(v) => v,
        Err(e) => {
            print("child: listener {lisFd}: {e}");
            return 1;
        },
    };
    let t1 = spawn serve(tcp, "tcp");
    let t2 = spawn serve(ux, "unix");
    let s = match await l.accept() {
        Ok(v) => v,
        Err(e) => {
            print("child: accept: {e}");
            return 1;
        },
    };
    let n3 = await serve(s, "accepted");
    let n1 = await t1;
    let n2 = await t2;
    print("child: echoed {n1} tcp, {n2} unix, {n3} accepted");
    n1 == ROUNDS && n2 == ROUNDS && n3 == ROUNDS ? 0 : 1
}

async fn rounds(net.Stream s, str tag) : int {
    var n = 0;
    for i in 0..ROUNDS {
        if !(await s.writeText("{i}\n")).isOk() { break; }
        if (await s.readLine()).or("") != "{tag} {i}" { break; }
        n += 1;
    }
    s.close();
    n
}

fn main() : void ! str {
    let args = os.args();
    if args.len() >= 6 && args[1] == "child" { os.exit(child(args)); }
    let l = match net.tcpListen("127.0.0.1:0") {
        Ok(v) => v,
        Err(e) => { return "listen: {e}"; },
    };
    let l2 = match net.tcpListen("127.0.0.1:0") {
        Ok(v) => v,
        Err(e) => { return "listen: {e}"; },
    };
    let tcpCli = match await net.tcpConnect("127.0.0.1:{l.port()}") {
        Ok(v) => v,
        Err(e) => { return "connect: {e}"; },
    };
    let tcpSrv = match await l.accept() {
        Ok(v) => v,
        Err(e) => { return "accept: {e}"; },
    };
    let dir = fs.exists("/tmp") ? "/tmp" : "/disk";
    let path = "{dir}/passfd-{core.nowNanos()}.sock";
    let ul = match net.unixListenFresh(path) {
        Ok(v) => v,
        Err(e) => { return "listen {path}: {e}"; },
    };
    let uxCli = match await net.unixConnect(path) {
        Ok(v) => v,
        Err(e) => { return "connect {path}: {e}"; },
    };
    let uxSrv = match await ul.accept() {
        Ok(v) => v,
        Err(e) => { return "accept {path}: {e}"; },
    };
    ul.close();
    let fds = [int(tcpSrv.rawFd()), int(uxSrv.rawFd()), int(l2.rawFd())];
    let List<int> pass = [fds[0], fds[1], fds[2]];
    let c = match process.start([args[0], "child", "{fds[0]}", "{fds[1]}", "{fds[2]}", "{l.rawFd()}"], { passFds: pass }) {
        Ok(v) => v,
        Err(e) => { return "start: {e}"; },
    };
    // the child holds them now
    tcpSrv.close();
    uxSrv.close();
    let port2 = l2.port();
    l2.close();
    let accCli = match await net.tcpConnect("127.0.0.1:{port2}") {
        Ok(v) => v,
        Err(e) => { return "connect to the passed listener: {e}"; },
    };
    let a = spawn rounds(tcpCli, "tcp");
    let b = spawn rounds(uxCli, "unix");
    let n3 = await rounds(accCli, "accepted");
    let n1 = await a;
    let n2 = await b;
    let st = match c.wait() {
        Ok(v) => v,
        Err(e) => { return "wait: {e}"; },
    };
    let _ = fs.remove(path);
    print("passfd: {n1} tcp, {n2} unix, {n3} accepted of {ROUNDS} each; child {st}");
    if n1 == ROUNDS && n2 == ROUNDS && n3 == ROUNDS && st.success() { print("PASSFD PASS"); } else { print("PASSFD FAIL"); }
}
