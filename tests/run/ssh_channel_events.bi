// std.net.ssh's channel events and request decisions: a server refuses
// an exec or subsystem through onRequest (the channel stays open for
// another request), sees a pty's pixel size, and takes window changes,
// signals and EOF from Channel.next in order; a client takes output,
// error output, EOF, the exit status and the close from next in the order
// they came, EOF told apart from the close.
import std.net;
import std.net.ssh;

const HOST_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    s.str()
}

fn allow(view ssh.SessionRequest q) : bool { q.command != "forbidden" && !(q.mode == "subsystem" && q.command == "nope") && q.env("BLOCK") == null }

fn handle(view ssh.Session s) {
    let ch = s.channel;
    if s.command == "mixed" {
        // stdout, stderr, stdout, then exit 3 (exit-status, EOF, close)
        let a = await ch.writeText("a");
        let b = await ch.writeStderrText("bb");
        let c = await ch.writeText("ccc");
        let ignored = await ch.exit(3);
    } else if s.command == "eof-first" {
        let a = await ch.writeText("x");
        let b = await ch.eof();
        sleep(50.ms);
        let ignored = await ch.exit(0);
    } else if s.mode == "shell" {
        // report the terminal, then each event until the client's EOF
        let a = await ch.writeText("pty {s.pty} {s.term} {s.cols}x{s.rows} {s.pxWidth}x{s.pxHeight}\n");
        var buf = List<u8>();
        loop {
            match await ch.next(ref buf, 5.s) {
                Ok(e) => match e {
                    Data(n) => { let w = await ch.writeText("data {strOf(buf)}\n"); ref buf.clear(); },
                    Resize(c, r, pw, ph) => { let w = await ch.writeText("resize {c}x{r} {pw}x{ph}\n"); },
                    Signal(name) => { let w = await ch.writeText("signal {name}\n"); },
                    Eof => {
                        let w = await ch.writeText("eof\n");
                        break;
                    },
                    _ => {
                        let w = await ch.writeText("other {e}\n");
                        break;
                    },
                },
                Err(err) => {
                    let w = await ch.writeText("error {err.message()}\n");
                    break;
                },
            }
        }
        let ignored = await ch.exit(0);
    } else {
        let ignored = await ch.exit(0);
    }
}

// events reads a channel's events until Closed, as text
async fn events(ssh.Channel ch) : str ! ssh.SshError {
    var out = StrBuf.new();
    var buf = List<u8>();
    loop {
        let e = await ch.next(ref buf, 5.s)?;
        match e {
            Data(n) => { ref out.write("out {strOf(buf)}; "); ref buf.clear(); },
            Stderr(n) => { ref out.write("err {strOf(buf)}; "); ref buf.clear(); },
            Eof => ref out.write("eof; "),
            Exit(st) => ref out.write("exit {st.status}; "),
            Closed => {
                ref out.write("closed");
                return out.str();
            },
            _ => ref out.write("{e}; "),
        }
    }
}

fn main() : void ! ssh.SshError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    var cfg = ssh.ServerConfig.new([ssh.PrivateKey.parse(HOST_ED25519).expect("key")]);
    ref cfg.onPassword((str u, str p) => u == "ryan" && p == "hunter2");
    ref cfg.onRequest(allow);
    ref cfg.onSession(handle);
    let server = spawn ssh.serve(l, cfg);
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let auth = await c.authPassword("ryan", "hunter2")?;
    print("authenticated {auth.success}");

    // refused, then granted on the same channel
    let ch = await c.openSession()?;
    match await ch.exec("forbidden") {
        Ok(v) => print("forbidden: granted"),
        Err(e) => print("forbidden: {e.message()}"),
    }
    match await ch.subsystem("nope") {
        Ok(v) => print("subsystem nope: granted"),
        Err(e) => print("subsystem nope: {e.message()}"),
    }
    await ch.exec("mixed")?;
    print("mixed: {await events(ch)?}");

    // an environment the server refuses
    let ch2 = await c.openSession()?;
    await ch2.setEnv("BLOCK", "1")?;
    match await ch2.exec("mixed") {
        Ok(v) => print("with BLOCK: granted"),
        Err(e) => print("with BLOCK: {e.message()}"),
    }

    // EOF before the exit status and the close
    let ch3 = await c.openSession()?;
    await ch3.exec("eof-first")?;
    print("eof-first: {await events(ch3)?}");

    // a shell with a pty: the server sees its pixels, a resize, a signal
    // and EOF through next, in order
    let ch4 = await c.openSession()?;
    await ch4.requestPty("xterm", 80, 24, 640, 480)?;
    await ch4.shell()?;
    await ch4.resize(100, 40, 800, 600)?;
    await ch4.signal("INT")?;
    await ch4.writeText("hi")?;
    await ch4.resize(120, 50)?;
    await ch4.eof()?;
    var text = List<u8>();
    loop {
        match await ch4.next(ref text, 5.s)? {
            Exit(st) => print("shell exit {st.status}"),
            Closed => { break; },
            _ => {},
        }
    }
    for line in strOf(text).lines() { print("shell: {line}"); }

    // next after the close keeps returning Closed
    var buf = List<u8>();
    print("after close: {await ch4.next(ref buf, 1.s)?}");
    c.close();
    server.cancel();
}
