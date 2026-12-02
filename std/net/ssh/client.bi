// The client: connecting, user authentication (RFC 4252: none, password,
// publickey, and keyboard-interactive from RFC 4256), sessions and port
// forwarding (RFC 4254 sections 6 and 7).

import std.net;

// Config for connect. Every field has a default.
struct Config {
    // checkHostKey decides whether to trust the server's key: by default
    // it must be in ~/.ssh/known_hosts (checkKnownHosts).
    fn(str, int, PublicKey) : bool checkHostKey = checkKnownHosts;
    Algorithms algorithms = {};
    Duration timeout = 15.s;      // to connect and finish the key exchange
    Duration keepalive = 0.s;     // send keepalive@openssh.com after this long quiet (0.s: never)
    int keepaliveMax = 3;         // unanswered keepalives before giving up
    str version = VERSION;        // our identification line
    int rekeyBytes = REKEY_BYTES; // rekey after this many bytes each way
    Duration rekeyTime = 3600.s;
}

// AuthResult is a server's answer to one authentication attempt: success,
// or the methods that can go on and whether this one was a partial
// success (more methods are needed).
struct AuthResult {
    bool success = false;
    List<str> methods = [];
    bool partial = false;
}

// Prompt is one question of keyboard-interactive authentication.
struct Prompt {
    str text;
    bool echo;
}

// ExecOutput is what a command printed and how it ended.
struct ExecOutput {
    str stdout = "";
    str stderr = "";
    int status = -1;        // the exit status; -1 when a signal ended it or none came
    str signal = "";        // the signal's name, if one ended it

    fn success(view self) : bool { self.status == 0 }
}

// Forwarded is a connection that arrived on a remote forward.
struct Forwarded {
    Channel channel;
    str addr;           // the forward's address and port, as the server reports them
    int port;
    str originAddr;     // who connected there
    int originPort;
}

// splitTarget splits "host", "host:port" or "[v6]:port" into a host and
// a port (22 when none is given).
fn splitTarget(view str addr) : (str, int) ! SshError {
    if addr.startsWith("[") {
        let close = addr.find("]");
        if close == null { return SshError.Protocol("bad address {addr}"); }
        let host = addr.sub(1, close);
        if close + 1 >= addr.len() { return (host, 22); }
        if addr.byteAt(close + 1) != 58 { return SshError.Protocol("bad address {addr}"); }
        let port = addr.sub(close + 2, addr.len()).parseInt();
        if port.isErr() { return SshError.Protocol("bad port in {addr}"); }
        return (host, port.unwrap());
    }
    let colon = addr.rfind(":");
    if colon == null { return (addr, 22); }
    if (addr.find(":") ?? -1) != colon { return (addr, 22); }    // a bare IPv6 address
    let port = addr.sub(colon + 1, addr.len()).parseInt();
    if port.isErr() { return SshError.Protocol("bad port in {addr}"); }
    (addr.sub(0, colon), port.unwrap())
}

fn joinHostPort(view str host, int port) : str { host.contains(":") ? "[{host}]:{port}" : "{host}:{port}" }

// connect opens a connection to "host" or "host:port" (22 by default),
// checks the server's host key and finishes the first key exchange.
// Authenticate next (authPublicKey, authPassword, ...).
async fn connect(str addr, Config cfg = {}) : Client ! SshError {
    let (host, port) = splitTarget(addr)?;
    let s = match await net.tcpConnect(joinHostPort(host, port), cfg.timeout) {
        Ok(x) => x,
        Err(e) => { return netError(e); },
    };
    await connectStream(s, host, port, cfg)
}

// connectStream runs SSH over a stream already connected to host:port
// (a proxy, a tunnel, a test's loopback).
async fn connectStream(net.Stream s, str host, int port, Config cfg = {}) : Client ! SshError unsafe {
    let c = coreNew(s, false)?;
    let client = Client { c: c };
    c[0].host = host;
    c[0].port = port;
    c[0].hostCheck = cfg.checkHostKey;
    c[0].algs = cfg.algorithms;
    c[0].localVersion = cfg.version;
    c[0].keepaliveNs = cfg.keepalive.nanos;
    c[0].keepaliveMax = cfg.keepaliveMax;
    c[0].rekeyBytes = cfg.rekeyBytes;
    c[0].rekeyNs = cfg.rekeyTime.nanos;
    let deadline = deadlineOf(cfg.timeout);
    match handshake(c, deadline) {
        Ok(v) => {},
        Err(e) => {
            fail(c, e);
            return e;
        },
    }
    c[0].reader = spawn readerMain(c);
    waitFirstKex(c, deadline)?;
    client
}

// Client is a connection to an SSH server. Copies share it; it closes
// with close() or when the last copy (and the last Channel on it) goes.
struct Client {
    priv *Core c;

    fn clone(view self) : Client unsafe {
        coreRetain(self.c);
        Client { c: self.c }
    }

    fn drop(ref self) unsafe { coreRelease(self.c); }
}

impl Client {
    // hostKey is the server's host key.
    fn hostKey(view self) : PublicKey ! SshError unsafe { PublicKey.decode(self.c[0].hostKeyBlob) }

    // serverVersion is the server's identification line.
    fn serverVersion(view self) : str unsafe { self.c[0].remoteVersion }

    // algorithms are what the last key exchange settled on.
    fn algorithms(view self) : Negotiated unsafe {
        wlock(self.c);
        let a = self.c[0].alg;
        wunlock(self.c);
        a
    }

    // sessionId is the first exchange hash, which signatures for public
    // key authentication cover.
    fn sessionId(view self) : List<u8> unsafe { self.c[0].sessionId }

    // banner is what the server showed before authentication (SSH_MSG_USERAUTH_BANNER).
    fn banner(view self) : str unsafe {
        core.syncLock(self.c[0].sync);
        let b = self.c[0].banner;
        core.syncUnlock(self.c[0].sync);
        b
    }

    // serverSigAlgorithms is the server's server-sig-algs list (RFC
    // 8308), empty when it sent none.
    fn serverSigAlgorithms(view self) : List<str> unsafe {
        core.syncLock(self.c[0].sync);
        let l = self.c[0].serverSigAlgs;
        core.syncUnlock(self.c[0].sync);
        l
    }

    fn isAuthenticated(view self) : bool unsafe { authedNow(self.c) }

    // isClosed reports whether the connection has ended.
    fn isClosed(view self) : bool unsafe {
        core.syncLock(self.c[0].sync);
        let d = self.c[0].dead;
        core.syncUnlock(self.c[0].sync);
        d
    }

    // error is why the connection ended (SshError.Closed after close()).
    fn error(view self) : SshError? unsafe {
        core.syncLock(self.c[0].sync);
        let d = self.c[0].dead;
        let e = self.c[0].failure;
        core.syncUnlock(self.c[0].sync);
        if !d { return null; }
        e
    }

    // close ends the connection (SSH_MSG_DISCONNECT, then the socket).
    fn close(view self) unsafe {
        shutdown(self.c, DISCONNECT_BY_APPLICATION, "closed by the user");
        joinTasks(self.c);
    }

    // rekey starts a new key exchange now.
    async fn rekey(view self) : void ! SshError unsafe { rekeyNow(self.c) }

    // authNone tries the "none" method, which also lists the methods the
    // server takes.
    async fn authNone(view self, str user) : AuthResult ! SshError unsafe {
        authBegin(self.c)?;
        var w = authRequest(user, "none");
        send(self.c, w)?;
        authAnswer(self.c)
    }

    // authPassword tries a password.
    async fn authPassword(view self, str user, str password) : AuthResult ! SshError unsafe {
        authBegin(self.c)?;
        var w = authRequest(user, "password");
        ref w.boolean(false);
        ref w.text(password);
        send(self.c, w)?;
        let m = nextAuthMessage(self.c)?;
        if m[0] == MSG_USERAUTH_PK_OK {
            // SSH_MSG_USERAUTH_PASSWD_CHANGEREQ: the password has expired
            return AuthResult { success: false, methods: ["password"], partial: false };
        }
        authResultOf(m)
    }

    // authPublicKey signs in with a private key. RSA keys sign with
    // rsa-sha2-512 or rsa-sha2-256 when the server lists them in
    // server-sig-algs, and with ssh-rsa otherwise.
    async fn authPublicKey(view self, str user, view PrivateKey key) : AuthResult ! SshError unsafe {
        authBegin(self.c)?;
        let alg = self.signatureAlgorithm(key.publicKey());
        let blob = key.publicKey().encode();
        let data = signedData(self.c[0].sessionId, user, alg, blob);
        let sig = key.sign(alg, data)?;
        var w = authRequest(user, "publickey");
        ref w.boolean(true);
        ref w.text(alg);
        ref w.string(blob);
        ref w.string(sig);
        send(self.c, w)?;
        authAnswer(self.c)
    }

    // authAgent signs in with each key the agent holds until one is
    // taken, asking the server first whether it would take a key before
    // having the agent sign.
    async fn authAgent(view self, str user, view Agent agent) : AuthResult ! SshError unsafe {
        authBegin(self.c)?;
        let ids = agent.identities()?;
        var last = AuthResult {};
        for id in ids {
            let alg = self.signatureAlgorithm(id.key);
            var q = authRequest(user, "publickey");
            ref q.boolean(false);
            ref q.text(alg);
            ref q.string(id.blob);
            send(self.c, q)?;
            let m = nextAuthMessage(self.c)?;
            if m[0] != MSG_USERAUTH_PK_OK {
                last = authResultOf(m)?;
                if last.success { return last; }
                continue;
            }
            let data = signedData(self.c[0].sessionId, user, alg, id.blob);
            let sig = agent.sign(id.blob, data, agentFlags(alg))?;
            var w = authRequest(user, "publickey");
            ref w.boolean(true);
            ref w.text(alg);
            ref w.string(id.blob);
            ref w.string(sig);
            send(self.c, w)?;
            last = authAnswer(self.c)?;
            if last.success { return last; }
        }
        last
    }

    // authKeyboardInteractive runs keyboard-interactive authentication:
    // respond gets each round's name, instruction and prompts and returns
    // one answer per prompt.
    async fn authKeyboardInteractive(view self, str user, fn(str, str, List<Prompt>) : List<str> respond) : AuthResult ! SshError unsafe {
        authBegin(self.c)?;
        var w = authRequest(user, "keyboard-interactive");
        ref w.text("");
        ref w.text("");
        send(self.c, w)?;
        for round in 0..32 {
            let m = nextAuthMessage(self.c)?;
            if m[0] != MSG_USERAUTH_PK_OK { return authResultOf(m); }
            var r = Reader.over(m);
            ref r.byte()?;
            let name = ref r.text()?;
            let instruction = ref r.text()?;
            ref r.text()?;
            let n = ref r.uint32()?;
            if n > 64 { return SshError.Protocol("{n} keyboard-interactive prompts"); }
            var prompts = List<Prompt>();
            for i in 0..n {
                let text = ref r.text()?;
                let echo = ref r.boolean()?;
                ref prompts.push(Prompt { text: text, echo: echo });
            }
            let answers = respond(name, instruction, prompts);
            // respond waited and unwound (the task was cancelled): its
            // answers are a zeroed list, so send none (#661)
            if core.taskUnwinding() { return SshError.Cancelled; }
            var a = Writer.msg(MSG_USERAUTH_INFO_RESPONSE);
            ref a.uint32(n);
            for i in 0..n { ref a.text(i < answers.len() ? answers[i] : ""); }
            send(self.c, a)?;
        }
        SshError.Protocol("too many keyboard-interactive rounds")
    }

    // signatureAlgorithm picks how a key signs for this server.
    priv fn signatureAlgorithm(view self, view PublicKey key) : str {
        let alg = key.algorithm();
        if alg != ALG_RSA { return alg; }
        let algs = self.serverSigAlgorithms();
        if hasName(algs, ALG_RSA_SHA512) { return ALG_RSA_SHA512; }
        if hasName(algs, ALG_RSA_SHA256) { return ALG_RSA_SHA256; }
        ALG_RSA
    }

    // openSession opens a session channel, for exec, shell or a
    // subsystem.
    async fn openSession(view self) : Channel ! SshError unsafe {
        needAuth(self.c)?;
        let id = openChannel(self.c, "session", List<u8>(), 0)?;
        channelOf(self.c, id)
    }

    // exec runs a command to its end with no input and returns what it
    // printed and its exit status; timeout (0.s: none) stops waiting and
    // closes the channel, which ends the command.
    async fn exec(view self, str command, Duration timeout = 0.s) : ExecOutput ! SshError {
        let ch = await self.openSession()?;
        await ch.exec(command)?;
        await ch.eof()?;
        let deadline = deadlineOf(timeout);
        var out = List<u8>();
        var err = List<u8>();
        loop {
            if deadline != 0 {
                let left = deadline - core.nowNanos();
                if left <= 0 {
                    let ignored = await ch.close();
                    return SshError.Timeout;
                }
                ch.setReadTimeout(Duration { nanos: left });
            }
            match await ch.readAny(ref out, ref err, 1048576) {
                Ok(more) => { if !more { break; } },
                Err(e) => {
                    let ignored = await ch.close();
                    return e;
                },
            }
        }
        let left = deadline == 0 ? 0 : max(deadline - core.nowNanos(), 1);
        let st = match await ch.wait(Duration { nanos: left }) {
            Ok(s) => s,
            Err(e) => {
                let ignored = await ch.close();
                return e;
            },
        };
        ExecOutput { stdout: strOf(out), stderr: strOf(err), status: st.status, signal: st.signal }
    }

    // openDirectTcpip opens a channel to host:port through the server
    // (local port forwarding, ssh -L); origin says who asked.
    async fn openDirectTcpip(view self, str host, int port, str originHost = "127.0.0.1", int originPort = 0) : Channel ! SshError unsafe {
        needAuth(self.c)?;
        var w = Writer.new();
        ref w.text(host);
        ref w.uint32(port);
        ref w.text(originHost);
        ref w.uint32(originPort);
        let id = openChannel(self.c, "direct-tcpip", w.bytes(), 0)?;
        channelOf(self.c, id)
    }

    // forwardLocal serves a local listener: each connection goes to
    // host:port through the server, until the task is cancelled or the
    // listener closes (ssh -L).
    async fn forwardLocal(self, net.Listener l, str host, int port) : void ! SshError {
        var pumps = List<Task<void>>();
        loop {
            var i = 0;
            while i < pumps.len() {
                if pumps[i].done() { ref pumps.swapRemove(i); } else { i += 1; }
            }
            let s = match await l.accept() {
                Ok(x) => x,
                Err(e) => match e {
                    Cancelled => { return; },
                    _ => { return netError(e); },
                },
            };
            var oh = "127.0.0.1";
            var op = 0;
            match s.peerAddr() {
                Ok(a) => {
                    oh = a.ip();
                    op = a.port();
                },
                Err(e) => {},
            }
            match await self.openDirectTcpip(host, port, oh, op) {
                Ok(ch) => ref pumps.push(spawn pump(ch, s)),
                Err(e) => {
                    s.close();
                    match e {
                        OpenFailed(r, m) => {},
                        _ => { return e; },
                    }
                },
            }
        }
    }

    // requestRemoteForward asks the server to listen on addr:port and
    // send connections back (ssh -R); port 0 lets it choose. It returns
    // the port it listens on. Take connections with acceptForwarded or
    // serveRemoteForward.
    async fn requestRemoteForward(view self, str addr, int port) : int ! SshError unsafe {
        needAuth(self.c)?;
        let c = self.c;
        core.syncLock(c[0].sync);
        ref c[0].forwards.push(ForwardSpec { addr: addr, port: port });
        let slot = c[0].forwards.len() - 1;
        core.syncUnlock(c[0].sync);
        var w = Writer.msg(MSG_GLOBAL_REQUEST);
        ref w.text("tcpip-forward");
        ref w.boolean(true);
        ref w.text(addr);
        ref w.uint32(port);
        let rep = globalRequest(c, w, 0)?;
        var bound = port;
        if rep.ok && port == 0 && rep.data.len() >= 4 { bound = be32At(dataOf(rep.data)); }
        core.syncLock(c[0].sync);
        if rep.ok {
            c[0].forwards[slot].port = bound;
        } else {
            ref c[0].forwards.remove(slot);
        }
        core.syncUnlock(c[0].sync);
        if !rep.ok { return SshError.Refused("tcpip-forward {addr}:{port}"); }
        bound
    }

    // cancelRemoteForward stops a remote forward.
    async fn cancelRemoteForward(view self, str addr, int port) : void ! SshError unsafe {
        let c = self.c;
        var w = Writer.msg(MSG_GLOBAL_REQUEST);
        ref w.text("cancel-tcpip-forward");
        ref w.boolean(true);
        ref w.text(addr);
        ref w.uint32(port);
        let rep = globalRequest(c, w, 0)?;
        core.syncLock(c[0].sync);
        var i = 0;
        while i < c[0].forwards.len() {
            if c[0].forwards[i].port == port { ref c[0].forwards.remove(i); } else { i += 1; }
        }
        core.syncUnlock(c[0].sync);
        if !rep.ok { return SshError.Refused("cancel-tcpip-forward {addr}:{port}"); }
    }

    // acceptForwarded waits for the next connection on a remote forward
    // (timeout 0.s: no limit).
    async fn acceptForwarded(view self, Duration timeout = 0.s) : Forwarded ! SshError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        core.syncLock(c[0].sync);
        while c[0].incoming.len() == 0 {
            match waitConn(c, deadline) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        let inc = ref c[0].incoming.remove(0);
        core.syncUnlock(c[0].sync);
        // the queue's handle passes to the Channel
        coreRetain(c);
        Forwarded { channel: Channel { c: c, id: inc.id }, addr: inc.addr, port: inc.port, originAddr: inc.originAddr, originPort: inc.originPort }
    }

    // serveRemoteForward connects each forwarded connection to target
    // ("host:port") and copies both ways, until cancelled.
    async fn serveRemoteForward(self, str target) : void ! SshError {
        var pumps = List<Task<void>>();
        loop {
            var i = 0;
            while i < pumps.len() {
                if pumps[i].done() { ref pumps.swapRemove(i); } else { i += 1; }
            }
            let f = match await self.acceptForwarded() {
                Ok(x) => x,
                Err(e) => match e {
                    Cancelled => { return; },
                    _ => { return e; },
                },
            };
            match await net.tcpConnect(target, 10.s) {
                Ok(s) => ref pumps.push(spawn pump(f.channel, s)),
                Err(e) => { let ignored = await f.channel.close(); },
            }
        }
    }
}

fn strOf(view List<u8> b) : str unsafe { core.strFromBytes(dataOf(b), b.len()) }

// agentFlags are SSH_AGENT_RSA_SHA2_256 (2) or _512 (4) for RSA.
fn agentFlags(view str alg) : int {
    if alg == ALG_RSA_SHA256 { return 2; }
    if alg == ALG_RSA_SHA512 { return 4; }
    0
}

fn needAuth(*Core c) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    let ok = c[0].authed;
    let dead = c[0].dead;
    let e = c[0].failure;
    core.syncUnlock(c[0].sync);
    if dead { return e; }
    if !ok { return SshError.Auth("not authenticated"); }
}

// authRequest starts a USERAUTH_REQUEST for ssh-connection.
fn authRequest(view str user, view str method) : Writer {
    var w = Writer.msg(MSG_USERAUTH_REQUEST);
    ref w.text(user);
    ref w.text("ssh-connection");
    ref w.text(method);
    w
}

// signedData is what a publickey signature covers (RFC 4252 section 7).
fn signedData(view List<u8> sid, view str user, view str alg, view List<u8> blob) : List<u8> {
    var w = Writer.new();
    ref w.string(sid);
    ref w.byte(MSG_USERAUTH_REQUEST);
    ref w.text(user);
    ref w.text("ssh-connection");
    ref w.text("publickey");
    ref w.boolean(true);
    ref w.text(alg);
    ref w.string(blob);
    w.bytes()
}

// authBegin asks for the ssh-userauth service once.
fn authBegin(*Core c) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    let done = c[0].serviceAccepted;
    let authed = c[0].authed;
    core.syncUnlock(c[0].sync);
    if authed { return SshError.Auth("already authenticated"); }
    if done { return; }
    var w = Writer.msg(MSG_SERVICE_REQUEST);
    ref w.text("ssh-userauth");
    send(c, w)?;
    let m = nextAuthMessage(c)?;
    if m[0] != MSG_SERVICE_ACCEPT { return SshError.Protocol("expected SERVICE_ACCEPT, got message {m[0]}"); }
    core.syncLock(c[0].sync);
    c[0].serviceAccepted = true;
    core.syncUnlock(c[0].sync);
}

// nextAuthMessage waits for the server's next authentication message.
fn nextAuthMessage(*Core c) : List<u8> ! SshError unsafe {
    core.syncLock(c[0].sync);
    while c[0].authInbox.len() == 0 {
        match waitConn(c, 0) {
            Ok(v) => {},
            Err(e) => {
                core.syncUnlock(c[0].sync);
                return e;
            },
        }
    }
    let m = ref c[0].authInbox.remove(0);
    core.syncUnlock(c[0].sync);
    m
}

fn authAnswer(*Core c) : AuthResult ! SshError unsafe { authResultOf(nextAuthMessage(c)?) }

fn authResultOf(view List<u8> m) : AuthResult ! SshError unsafe {
    if m[0] == MSG_USERAUTH_SUCCESS { return AuthResult { success: true }; }
    if m[0] != MSG_USERAUTH_FAILURE { return SshError.Protocol("unexpected authentication message {m[0]}"); }
    var r = Reader.over(m);
    ref r.byte()?;
    let methods = ref r.nameList()?;
    let partial = ref r.boolean()?;
    AuthResult { success: false, methods: methods, partial: partial }
}

// clientAuthMessage queues the server's authentication messages for the
// waiting call; banners are kept aside.
fn clientAuthMessage(*Core c, int t, *u8 p, int n) : void ! SshError unsafe {
    if t == MSG_USERAUTH_BANNER {
        var r = Reader.new(p, n);
        ref r.byte()?;
        let msg = ref r.text()?;
        core.syncLock(c[0].sync);
        c[0].banner = c[0].banner.concat(msg);
        core.syncUnlock(c[0].sync);
        return;
    }
    core.syncLock(c[0].sync);
    if t == MSG_USERAUTH_SUCCESS { c[0].authed = true; }
    ref c[0].authInbox.push(copyBytes(p, n));
    notifyConn(c);
    core.syncUnlock(c[0].sync);
}

// clientChannelOpen takes forwarded-tcpip channels for remote forwards
// this client asked for; it returns 0 or why it refused.
fn clientChannelOpen(*Core c, view str kind, int sender, int win, int maxp, ref Reader r) : int ! SshError unsafe {
    if kind != "forwarded-tcpip" { return OPEN_UNKNOWN_CHANNEL_TYPE; }
    let addr = ref r.text()?;
    let port = ref r.uint32()?;
    let oaddr = ref r.text()?;
    let oport = ref r.uint32()?;
    core.syncLock(c[0].sync);
    var known = false;
    for f in c[0].forwards { if f.port == port { known = true; } }
    core.syncUnlock(c[0].sync);
    if !known { return OPEN_ADMINISTRATIVELY_PROHIBITED; }
    let id = acceptChannel(c, kind, sender, win, maxp, true)?;
    core.syncLock(c[0].sync);
    ref c[0].incoming.push(Incoming { id: id, kind: kind, addr: addr, port: port, originAddr: oaddr, originPort: oport });
    notifyConn(c);
    core.syncUnlock(c[0].sync);
    0
}
