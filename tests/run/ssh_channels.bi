// std.net.ssh with many channels on one connection: each channel's
// readers and writers are woken by what concerns that channel only, so
// channels streaming at once each get their own data intact, readers
// waiting on idle channels stay asleep until their own data, EOF or
// close, a read timeout on an idle channel ends while others stream, and
// a reader parked on a channel can be cancelled.
import std.net;
import std.net.ssh;

const HOST_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";

fn pattern(int n, int seed) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(i * 31 + seed * 7 + (i >> 9))); }
    b
}

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    s.str()
}

// handle: "cat" echoes its input until EOF, "big N S" sends pattern(N, S)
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
        let ignored = await ch.exit(0);
    } else if cmd.startsWith("big ") {
        let parts = cmd.split(" ");
        let n = parts[1].parseInt().or(0);
        let seed = parts[2].parseInt().or(0);
        let ignored = await ch.write(pattern(n, seed));
        let ignored2 = await ch.exit(0);
    }
}

async fn writeAll(ssh.Channel ch, List<u8> data) : void ! ssh.SshError {
    var off = 0;
    while off < data.len() {
        let end = min(off + 100000, data.len());
        await ch.write(data.asSlice().sub(off, end).toList())?;
        off = end;
    }
    await ch.eof()
}

async fn readAllOf(ssh.Channel ch) : List<u8> ! ssh.SshError { await ch.readAll() }

// idleRead waits on a channel nothing is sent on until it ends
async fn idleRead(ssh.Channel ch) : int ! ssh.SshError {
    var buf = List<u8>();
    await ch.read(ref buf)
}

fn main() : void ! ssh.SshError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    var cfg = ssh.ServerConfig.new([ssh.PrivateKey.parse(HOST_ED25519).expect("key")]);
    ref cfg.onPassword((str u, str p) => u == "ryan" && p == "hunter2");
    ref cfg.onSession(handle);
    let server = spawn ssh.serve(l, cfg);
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let auth = await c.authPassword("ryan", "hunter2")?;
    print("authenticated {auth.success}");

    // idle channels with readers parked on them
    var idle = List<ssh.Channel>();
    var parked = List<Task<int ! ssh.SshError>>();
    for i in 0..4 {
        let ch = await c.openSession()?;
        await ch.exec("cat")?;
        ref idle.push(ch);
        ref parked.push(spawn idleRead(ch));
    }

    // four channels echoing at once, each its own data
    var chans = List<ssh.Channel>();
    var writers = List<Task<void ! ssh.SshError>>();
    var readers = List<Task<List<u8> ! ssh.SshError>>();
    for i in 0..4 {
        let ch = await c.openSession()?;
        await ch.exec("cat")?;
        ref chans.push(ch);
        ref writers.push(spawn writeAll(ch, pattern(3000000 + i * 1000, i)));
        ref readers.push(spawn readAllOf(ch));
    }
    for i in 0..4 {
        await writers[i]?;
        let back = await readers[i]?;
        print("echo {i}: {back.len()} bytes, intact {back == pattern(3000000 + i * 1000, i)}");
    }
    // and four streams from the server at once
    var bigs = List<Task<List<u8> ! ssh.SshError>>();
    for i in 0..4 {
        let ch = await c.openSession()?;
        await ch.exec("big {2000000 + i} {i + 10}")?;
        ref bigs.push(spawn readAllOf(ch));
    }
    for i in 0..4 {
        let got = await bigs[i]?;
        print("stream {i}: {got.len()} bytes, intact {got == pattern(2000000 + i, i + 10)}");
    }
    var still = 0;
    for t in parked { if !t.done() { still += 1; } }
    print("idle readers still waiting: {still}");

    // each idle reader wakes for its own channel's data and EOF only
    await idle[0].writeText("ping")?;
    let one = await parked[0]?;
    still = 0;
    for t in parked { if !t.done() { still += 1; } }
    print("idle 0 read {one} bytes; still waiting: {still}");
    await idle[1].eof()?;
    let two = await parked[1]?;
    print("idle 1 after EOF: read {two}");
    // a read timeout on an idle channel
    idle[2].setReadTimeout(50.ms);
    var buf = List<u8>();
    match await idle[2].read(ref buf) {
        Ok(n) => print("idle 2 read {n} bytes"),
        Err(e) => print("idle 2: {e.message()}"),
    }
    // a parked reader cancelled
    parked[3].cancel();
    match await parked[3] {
        Ok(n) => print("idle 3 read {n} bytes"),
        Err(e) => print("idle 3: {e.message()}"),
    }
    parked[2].cancel();
    let ignored = await parked[2];
    // closing a channel wakes its reader
    let late = spawn idleRead(idle[2]);
    let ignored2 = await idle[2].close();
    match await late {
        Ok(n) => print("idle 2 after close: read {n}"),
        Err(e) => print("idle 2 after close: {e.message()}"),
    }
    let after = await c.exec("cat")?;
    print("the connection still works: status {after.status}");
    c.close();
    server.cancel();
}
