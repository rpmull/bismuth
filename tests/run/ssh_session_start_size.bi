// std.net.ssh: a session handler's Session holds the terminal size of the
// request that started it, whatever window changes the connection read
// before the handler ran; those reach the handler as Resize events
// (#784: the Session was built when the handler's task started, so a
// window change sent right after the shell request could replace it).
import std.net;
import std.net.ssh;

const HOST_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    s.str()
}

fn handle(view ssh.Session s) {
    let ch = s.channel;
    let a = await ch.writeText("{s.cols}x{s.rows} {s.pxWidth}x{s.pxHeight}\n");
    var buf = List<u8>();
    loop {
        match await ch.next(ref buf, 5.s) {
            Ok(e) => match e {
                Resize(c, r, pw, ph) => { let w = await ch.writeText("resize {c}x{r}\n"); },
                Eof => { break; },
                Closed => { break; },
                _ => {},
            },
            Err(err) => { break; },
        }
    }
    let ignored = await ch.exit(0);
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
    var late = 0;
    for i in 0..100 {
        let ch = await c.openSession()?;
        await ch.requestPty("xterm", 80, 24, 640, 480)?;
        await ch.shell()?;
        await ch.resize(100, 40, 800, 600)?;
        await ch.eof()?;
        var text = List<u8>();
        loop {
            match await ch.next(ref text, 5.s)? {
                Closed => { break; },
                _ => {},
            }
        }
        if strOf(text) != "80x24 640x480\nresize 100x40\n" { late += 1; }
    }
    print("sessions whose handler saw a later size: {late} of 100");
    c.close();
    server.cancel();
}
