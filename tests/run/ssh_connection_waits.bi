// std.net.ssh's waits on the whole connection park the task and are woken
// by the connection's reader (or the writer that ends a key exchange):
// many connections finishing their key exchange, authentication and exec
// at once; writers on several channels waiting out frequent rekeys; global
// requests; a cancelled acceptForwarded ending at once rather than at the
// next 50 ms check; cancel-tcpip-forward closing the server's listener;
// and the server's authentication timeout ending a connection that never
// authenticates.
import std.net;
import std.net.ssh;
import std.time;

const HOST_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";

fn pattern(int n, int seed) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(i * 31 + seed * 7 + (i >> 9))); }
    b
}

// handle: "cat" echoes its input until EOF, "echo X" prints X
fn handle(view ssh.Session s) {
    let ch = s.channel;
    let cmd = s.command;
    if cmd == "cat" {
        var buf = List<u8>();
        loop {
            ref buf.clear();
            let n = (await ch.read(ref buf, 65536)).or(0);
            if n == 0 { break; }
            match await ch.write(buf) {
                Ok(v) => {},
                Err(e) => { break; },
            }
        }
    } else if cmd.startsWith("echo ") {
        let ignored = await ch.writeText(cmd.sub(5, cmd.len()).concat("\n"));
    }
}

async fn session(int port, int i) : bool ! ssh.SshError {
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let r = await c.authPassword("ryan", "hunter2")?;
    let out = await c.exec("echo {i}")?;
    c.close();
    r.success && out.stdout == "{i}\n"
}

async fn writeAll(ssh.Channel ch, List<u8> data) : void ! ssh.SshError {
    var off = 0;
    while off < data.len() {
        let end = min(off + 50000, data.len());
        await ch.write(data.asSlice().sub(off, end).toList())?;
        off = end;
    }
    await ch.eof()
}

async fn readAllOf(ssh.Channel ch) : List<u8> ! ssh.SshError { await ch.readAll() }

async fn acceptOne(ssh.Client c) : str {
    match await c.acceptForwarded() {
        Ok(f) => "a connection",
        Err(e) => e.message(),
    }
}

fn main() : void ! ssh.SshError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    var cfg = ssh.ServerConfig.new([ssh.PrivateKey.parse(HOST_ED25519).expect("key")]);
    ref cfg.onPassword((str u, str p) => u == "ryan" && p == "hunter2");
    ref cfg.onSession(handle);
    ref cfg.onTcpipForward((str a, int p) => true);
    cfg.authTimeout = 300.ms;
    let server = spawn ssh.serve(l, cfg);

    // key exchange, authentication and exec on many connections at once
    var ts = List<Task<bool ! ssh.SshError>>();
    for i in 0..32 { ref ts.push(spawn session(port, i)); }
    var ok = 0;
    for t in ts { if await t? { ok += 1; } }
    print("connections at once: {ok} of 32");

    // writers on four channels wait out a rekey every 64 kB
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey, rekeyBytes: 65536 })?;
    print("authenticated {(await c.authPassword("ryan", "hunter2")?).success}");
    var writers = List<Task<void ! ssh.SshError>>();
    var readers = List<Task<List<u8> ! ssh.SshError>>();
    for i in 0..4 {
        let ch = await c.openSession()?;
        await ch.exec("cat")?;
        ref writers.push(spawn writeAll(ch, pattern(1000000 + i, i)));
        ref readers.push(spawn readAllOf(ch));
    }
    for i in 0..4 {
        await writers[i]?;
        let back = await readers[i]?;
        print("echo {i} through rekeys: {back.len()} bytes, intact {back == pattern(1000000 + i, i)}");
    }

    // global requests, and the server's listener closing on cancel
    var fwd = 0;
    for i in 0..20 {
        let p = await c.requestRemoteForward("127.0.0.1", 0)?;
        await c.cancelRemoteForward("127.0.0.1", p)?;
        var refused = false;
        for k in 0..100 {
            match await net.tcpConnect("127.0.0.1:{p}", 1.s) {
                Ok(s) => {
                    s.close();
                    sleep(10.ms);
                },
                Err(e) => {
                    refused = true;
                    break;
                },
            }
        }
        if refused { fwd += 1; }
    }
    print("remote forwards asked for, cancelled and closed: {fwd} of 20");

    // a task waiting on the connection is cancelled at once
    let p = await c.requestRemoteForward("127.0.0.1", 0)?;
    var best = 1000000000;
    var why = "";
    for i in 0..5 {
        let a = spawn acceptOne(c);
        sleep(5.ms);
        let t0 = time.now();
        a.cancel();
        why = await a;
        best = min(best, t0.elapsed().nanos);
    }
    print("cancelled acceptForwarded: {why}, within 20 ms {best < 20000000}");
    await c.cancelRemoteForward("127.0.0.1", p)?;
    print("still works: {(await c.exec("echo yes")?).stdout.trim()}");
    c.close();

    // a connection that never authenticates is ended by the server
    let idle = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let t1 = time.now();
    sleep(800.ms);
    match await idle.authPassword("ryan", "hunter2") {
        Ok(r) => print("authenticated after the timeout: {r.success}"),
        Err(e) => print("unauthenticated connection ended: {e.message().contains("authentication timed out") || e.message().contains("closed")}"),
    }
    idle.close();
    server.cancel();
}
