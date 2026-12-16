// An idle Bismuth TCP server on OSMX costs no CPU: the scheduler's poller
// waits in init's poll set until a socket is ready, with no looks on a
// timer. Run in an OSMX guest (built with --target osmx): starts itself
// as a server on 127.0.0.1, checks it echoes, then reads the server's CPU
// time from /proc/<pid>/stat (utime, field 14, in ticks of 10 ms) before
// and after SECS seconds of nothing, and checks one more echo after. A
// waiting accept, a connection waiting in a read and a timer a minute
// away are what it holds meanwhile. Then it holds HOLD more connections
// open, idle, and times round trips on one more: the cost of a wait that
// grows with the descriptors a program has. Prints IDLE PASS at the end.
import std.io.fs;
import std.net;
import std.os;
import std.os.process;

const SECS = 60;
const HOLD = 50;
const TRIPS = 400;

async fn echo(net.Stream s) {
    loop {
        let line = match await s.readLine() {
            Ok(l) => l,
            Err(e) => { return; },
        };
        if !(await s.writeText("echo {line}\n")).isOk() { return; }
    }
}

async fn later() {
    sleep(10.s * 6);
}

fn server(int port) : int {
    let l = match net.tcpListen("127.0.0.1:{port}") {
        Ok(v) => v,
        Err(e) => {
            print("server: listen: {e}");
            return 1;
        },
    };
    let timer = spawn later();
    var conns = List<Task<void>>();
    loop {
        match await l.accept() {
            Ok(s) => ref conns.push(spawn echo(s)),
            Err(e) => { return 1; },
        }
    }
    0
}

// ticks: the process's user and system CPU time, in ticks
fn ticks(int pid) : int {
    let text = fs.readText("/proc/{pid}/stat").or("");
    let close = text.rfind(")") ?? -1;
    if close < 0 { return -1; }
    let f = text.sub(close + 2, text.len()).split(" ");
    // after the name: state is field 3, utime 14 and stime 15
    if f.len() < 13 { return -1; }
    f[11].parseInt().or(0) + f[12].parseInt().or(0)
}

async fn roundTrip(int port, str what) : bool {
    let s = match await net.tcpConnect("127.0.0.1:{port}") {
        Ok(v) => v,
        Err(e) => {
            print("{what}: connect: {e}");
            return false;
        },
    };
    let ok = (await s.writeText("{what}\n")).isOk() && (await s.readLine()).or("") == "echo {what}";
    s.close();
    ok
}

// busy: the median round trip on one connection, in microseconds, and the
// server's CPU ticks over TRIPS of them (-1 when one fails)
async fn busy(int port, int pid) : (int, int) {
    let s = match await net.tcpConnect("127.0.0.1:{port}") {
        Ok(v) => v,
        Err(e) => { return (-1, 0); },
    };
    var List<int> us = [];
    let t0 = ticks(pid);
    for i in 0..TRIPS {
        let n0 = core.nowNanos();
        if !(await s.writeText("{i}\n")).isOk() { return (-1, 0); }
        if (await s.readLine()).or("") != "echo {i}" { return (-1, 0); }
        ref us.push((core.nowNanos() - n0) / 1000);
    }
    let t1 = ticks(pid);
    s.close();
    ref us.sort();
    (us[us.len() / 2], t1 - t0)
}

fn main() : void ! str {
    let args = os.args();
    if args.len() >= 3 && args[1] == "server" { os.exit(server(args[2].parseInt().or(0))); }
    let port = 7341;
    let c = match process.start([args[0], "server", "{port}"]) {
        Ok(v) => v,
        Err(e) => { return "spawn: {e}"; },
    };
    var up = false;
    var tries = 0;
    while !up && tries < 50 {
        sleep(100.ms);
        up = await roundTrip(port, "first");
        tries += 1;
    }
    // a connection that stays, its server task waiting in a read
    let held = (await net.tcpConnect("127.0.0.1:{port}")).expect("connect");
    sleep(1.s);
    let pid = c.pid();
    let t0 = ticks(pid);
    let n0 = core.nowNanos();
    sleep(1.s * SECS);
    let t1 = ticks(pid);
    let ms = (core.nowNanos() - n0) / 1000000;
    let after = await roundTrip(port, "after");
    let (quiet, quietTicks) = await busy(port, pid);
    var List<net.Stream> many = [];
    for i in 0..HOLD {
        match await net.tcpConnect("127.0.0.1:{port}") {
            Ok(v) => ref many.push(v),
            Err(e) => { break; },
        }
    }
    sleep(500.ms);
    let (crowd, crowdTicks) = await busy(port, pid);
    print("busy: round trip median {quiet} us ({quietTicks} ticks for {TRIPS}); with {many.len()} more idle connections {crowd} us ({crowdTicks} ticks)");
    for m in many { m.close(); }
    held.close();
    let used = t1 - t0;
    print("idle: server pid {pid} used {used} ticks ({used * 10} ms of CPU) in {ms} ms idle; echo before {up}, after {after}");
    let _ = c.kill();
    let _ = c.wait();
    if up && after && quiet >= 0 && crowd >= 0 && t0 >= 0 && used <= 5 { print("IDLE PASS"); } else { print("IDLE FAIL"); }
}
