// AF_UNIX sockets on OSMX: std.net's unixListen and unixConnect over init's
// socket descriptors. Run in an OSMX guest (built with --target osmx):
// echoes both ways from several clients at once, 1 MiB each way, a client
// close the server sees, round-trip latency, and a client in another
// process. Prints UNIXSOCK PASS at the end.
import std.net;
import std.io.fs;
import std.os;
import std.os.process;

const BIG = 1048576;

fn pattern(int n) : List<u8> {
    var List<u8> out = List<u8>.withCapacity(n);
    for i in 0..n { ref out.push(u8.wrap((i * 7 + 3) & 255)); }
    out
}

fn checksum(view List<u8> d) : int {
    var s = 0;
    for b in d { s = (s * 31 + int(b)) & 0xffffffff; }
    s
}

// handle serves one connection: "big N" takes N bytes, answers their
// checksum and sends N bytes back; "bye" ends it; any other line is echoed
async fn handle(net.Stream s, Atomic<int> closed) {
    loop {
        let line = match await s.readLine() {
            Ok(l) => l,
            Err(e) => {
                closed.add(1);
                return;
            },
        };
        if line.startsWith("big ") {
            let n = line.sub(4, line.len()).parseInt().or(0);
            let data = match await s.readExact(n) {
                Ok(d) => d,
                Err(e) => {
                    closed.add(1);
                    return;
                },
            };
            if !(await s.writeText("got {data.len()} {checksum(data)}\n")).isOk() { return; }
            if !(await s.writeAll(pattern(n))).isOk() { return; }
        } else if !(await s.writeText("echo {line}\n")).isOk() {
            return;
        }
    }
}

async fn serve(net.Listener l, Atomic<int> closed) {
    var conns = List<Task<void>>();
    loop {
        match await l.accept() {
            Ok(s) => ref conns.push(spawn handle(s, closed)),
            Err(e) => { return; },
        }
    }
}

async fn chatter(str path, int id, int rounds) : int {
    let s = (await net.unixConnect(path)).expect("connect");
    var ok = 0;
    for i in 0..rounds {
        (await s.writeText("c{id} m{i}\n")).expect("write");
        let r = (await s.readLine()).expect("read");
        if r == "echo c{id} m{i}" { ok += 1; }
    }
    s.close();
    ok
}

fn child(str path) : int {
    let n = await chatter(path, 99, 20);
    print("child: {n} of 20 echoed");
    n == 20 ? 0 : 1
}

fn main() : void ! str {
    let args = os.args();
    if args.len() >= 3 && args[1] == "child" { os.exit(child(args[2])); }
    let dir = fs.exists("/tmp") ? "/tmp" : "/disk";
    let path = "{dir}/unixsock-{core.nowNanos()}.sock";
    let l = match net.unixListenFresh(path) {
        Ok(v) => v,
        Err(e) => { return "listen {path}: {e}"; },
    };
    let closed = Atomic<int>(0);
    let srv = spawn serve(l.clone(), closed);
    var fails = 0;

    // several clients at once, both ways
    var cs = List<Task<int>>();
    for i in 0..8 { ref cs.push(spawn chatter(path, i, 50)); }
    var total = 0;
    for c in cs { total += await c; }
    print("concurrent: {total} of 400 echoed");
    if total != 400 { fails += 1; }

    // the server sees each client's close
    var waited = 0;
    while closed.load() < 8 && waited < 500 {
        sleep(10.ms);
        waited += 1;
    }
    print("closes seen: {closed.load()} of 8");
    if closed.load() != 8 { fails += 1; }

    // 1 MiB each way
    let s = (await net.unixConnect(path)).expect("connect");
    let data = pattern(BIG);
    let t0 = core.nowNanos();
    (await s.writeText("big {BIG}\n")).expect("write");
    (await s.writeAll(data)).expect("write big");
    let ack = (await s.readLine()).expect("ack");
    let t1 = core.nowNanos();
    let back = (await s.readExact(BIG)).expect("read big");
    let t2 = core.nowNanos();
    let up = f64(BIG) / (f64(t1 - t0) / 1000000000.0) / 1048576.0;
    let down = f64(BIG) / (f64(t2 - t1) / 1000000000.0) / 1048576.0;
    let ackOk = ack == "got {BIG} {checksum(data)}";
    let backOk = back.len() == BIG && checksum(back) == checksum(data);
    print("1 MiB up: {ackOk} ({up:.1} MiB/s), down: {backOk} ({down:.1} MiB/s)");
    if !ackOk || !backOk { fails += 1; }

    // round trips
    var List<int> rtts = [];
    for i in 0..200 {
        let a = core.nowNanos();
        (await s.writeText("p{i}\n")).expect("write");
        let r = (await s.readLine()).expect("read");
        if r != "echo p{i}" { fails += 1; break; }
        ref rtts.push((core.nowNanos() - a) / 1000);
    }
    ref rtts.sort();
    if rtts.len() == 200 { print("round trip: median {rtts[100]} us, p90 {rtts[180]} us"); }
    s.close();

    // names
    let c2 = (await net.unixConnect(path)).expect("connect");
    print("refused when nobody listens: {(await net.unixConnect("{path}.none")).isErr()}");
    c2.close();

    // a client in another process
    match process.run([args[0], "child", path]) {
        Ok(o) => {
            print(o.stdout.trim());
            if !o.status.success() { fails += 1; }
        },
        Err(e) => {
            print("spawn: {e}");
            fails += 1;
        },
    }

    srv.cancel();
    l.close();
    let ignored = fs.remove(path);
    if fails == 0 { print("UNIXSOCK PASS"); } else { print("UNIXSOCK FAIL ({fails})"); }
}
