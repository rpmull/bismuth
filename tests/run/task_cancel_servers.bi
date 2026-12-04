// Servers cancelled while a handler waits end (#661). A cancelled task
// unwinds at its next wait, but std's servers run in functions whose
// bodies are unsafe, which get no unwind checks: after a handler unwinds
// they go on with every safe call returning at once with a zeroed
// result, and a loop that took such a result for "not yet" spun forever
// (std.net.http's serveConn did, #656). Each case starts a server, has a
// handler (or a connection of the server's) wait, cancels the server and
// checks that awaiting it ends: within 10 s, or the test fails instead of
// hanging.
import std.os;
import std.net;
import std.net.http;
import std.net.ssh;
import std.net.ssh.sftp;

// stops cancels t once log says its handler waits, and checks that t
// ends.
fn stops<T>(str what, Task<T> t, Chan<str> log) {
    let m = log.recvTimeout(10.s);
    if m == null {
        print("{what}: the handler never waited");
        os.exit(1);
    }
    t.cancel();
    if await race(timeout(10.s), t) == 0 {
        print("{what}: still running 10 s after its cancel");
        os.exit(1);
    }
    // what the handler logged on its way out, before the server ended
    var after = List<str>();
    loop {
        let x = log.tryRecv();
        if x == null { break; }
        ref after.push(x);
    }
    print("{what}: {m}, cancelled, ended{after.len() > 0 ? "; " : ""}{after.asSlice().join("; ")}");
}

// ------------------------------------------------------------ std.net.http

async fn getWait(int port) : bool { (await http.get("http://127.0.0.1:{port}/wait")).isOk() }

fn httpHandlerSleeping() {
    let log = Chan<str>.new(16);
    var app = http.Server.new();
    ref app.get("/wait", req => {
        defer log.send("handler unwound");
        log.send("handler sleeps");
        sleep(60.s);
        http.Response.text(200, "late")
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let port = l.port();
    let server = spawn app.serve(l);
    let client = spawn getWait(port);
    stops("http, a handler sleeping", server, log);
    print("  the client got a response: {await client}");
}

// ------------------------------------------------------------- std.net.ssh

fn sshConfig() : ssh.ServerConfig {
    var cfg = ssh.ServerConfig.new([ssh.PrivateKey.generateEd25519().expect("key")]);
    ref cfg.onPassword((str u, str p) => p == "pw");
    ref cfg.onDirectTcpip((str host, int port) => true);
    ref cfg.onTcpipForward((str host, int port) => true);
    cfg
}

async fn sshClient(int port) : ssh.Client ! ssh.SshError {
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let auth = await c.authPassword("me", "pw")?;
    if !auth.success { return ssh.SshError.Auth("refused"); }
    c
}

// a session's handler (runSession) sleeping, or reading a channel nothing
// is sent on
fn sshSession(bool reading) : void ! ssh.SshError {
    let log = Chan<str>.new(16);
    var cfg = sshConfig();
    ref cfg.onSession((view ssh.Session s) => {
        defer log.send("handler ended");
        if reading {
            log.send("handler reads");
            var buf = List<u8>();
            let ignored = await s.channel.read(ref buf);
        } else {
            log.send("handler sleeps");
            sleep(60.s);
        }
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, cfg);
    let c = await sshClient(l.port())?;
    let ch = await c.openSession()?;
    await ch.exec("wait")?;
    stops(reading ? "ssh, a session reading" : "ssh, a session sleeping", server, log);
}

async fn authIn(ssh.Client c) : bool {
    match await c.authPassword("me", "pw") {
        Ok(a) => a.success,
        Err(e) => false,
    }
}

// a password check (called by serveConn's reader) sleeping
fn sshAuthSleeping() : void ! ssh.SshError {
    let log = Chan<str>.new(16);
    var cfg = sshConfig();
    ref cfg.onPassword((str u, str p) => {
        defer log.send("check unwound");
        log.send("password check sleeps");
        sleep(60.s);
        true
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, cfg);
    let c = await ssh.connect("127.0.0.1:{l.port()}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let auth = spawn authIn(c);
    stops("ssh, a password check sleeping", server, log);
    print("  the client was let in: {await auth}");
}

// a direct-tcpip channel (serveDirect) to a target that stays quiet
fn sshDirect() : void ! ssh.SshError {
    let log = Chan<str>.new(16);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, sshConfig());
    let c = await sshClient(l.port())?;
    let quiet = net.tcpListen("127.0.0.1:0").expect("listen");
    let ch = await c.openDirectTcpip("127.0.0.1", quiet.port())?;
    let target = await quiet.accept(5.s);
    log.send("the target is connected");
    stops("ssh, a direct-tcpip channel open", server, log);
}

// a remote forward (serveForward) waiting for connections
fn sshForward() : void ! ssh.SshError {
    let log = Chan<str>.new(16);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, sshConfig());
    let c = await sshClient(l.port())?;
    let port = await c.requestRemoteForward("127.0.0.1", 0)?;
    log.send("the forward listens");
    stops("ssh, a remote forward listening", server, log);
}

// a remote forward with one connection open, its pump running: the Core
// held serveForward's handle, and a pump freeing it joined serveForward
// from inside serveForward's own pumps, a wait on itself (#688)
fn sshForwardConnected() : void ! ssh.SshError {
    let log = Chan<str>.new(16);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, sshConfig());
    let c = await sshClient(l.port())?;
    let port = await c.requestRemoteForward("127.0.0.1", 0)?;
    let s = (await net.tcpConnect("127.0.0.1:{port}")).expect("connect");
    let fwd = await c.acceptForwarded(5.s)?;
    log.send("a forwarded connection is open");
    stops("ssh, a remote forward with a connection open", server, log);
}

// ------------------------------------------------------- std.net.ssh.sftp

// sftp's serve waiting for the client's next request
fn sftpIdle() : void ! sftp.SftpError {
    let log = Chan<str>.new(16);
    var cfg = sshConfig();
    ref cfg.onSession((view ssh.Session s) => {
        defer log.send("serve ended");
        log.send("serve waits for a request");
        let ignored = await sftp.serve(s.channel, ".");
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, cfg);
    let c = (await sshClient(l.port())).expect("ssh");
    let f = await sftp.open(c)?;
    stops("sftp, serve idle", server, log);
}

fn main() {
    httpHandlerSleeping();
    sshSession(false).expect("ssh session");
    sshSession(true).expect("ssh session reading");
    sshAuthSleeping().expect("ssh auth");
    sshDirect().expect("ssh direct-tcpip");
    sshForward().expect("ssh forward");
    sshForwardConnected().expect("ssh forward connected");
    sftpIdle().expect("sftp");
}
