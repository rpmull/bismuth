// The server: host keys, authentication through callbacks, session
// channels handed to a handler task each, direct-tcpip (ssh -L) and
// tcpip-forward (ssh -R) when allowed.
//
//   var cfg = ssh.ServerConfig.new([hostKey]);
//   ref cfg.onPublicKey((str user, ssh.PublicKey k) => ssh.isAuthorized(keys, k));
//   ref cfg.onSession((view ssh.Session s) => { ... await s.channel.writeText("hi") ...; await s.channel.exit(0) ... });
//   spawn ssh.serve(listener, cfg);

import std.net;

// ServerConfig says how a server identifies itself, whom it lets in and
// what it does for them. Authentication methods are offered only once
// their callback is set.
struct ServerConfig {
    List<PrivateKey> hostKeys;
    Algorithms algorithms = {};
    str version = VERSION;
    str banner = "";                 // shown before authentication, if set
    int maxAuthTries = 6;
    Duration authTimeout = 120.s;    // to finish the key exchange and authentication
    Duration keepalive = 0.s;        // keepalive@openssh.com after this long quiet (0.s: never)
    int keepaliveMax = 3;
    priv List<str> methods = [];
    priv fn(str) : bool noneAuth = (str u) => false;
    priv fn(str, str) : bool passwordAuth = (str u, str p) => false;
    priv fn(str, PublicKey) : bool publicKeyAuth = (str u, PublicKey k) => false;
    priv str kbdName = "";
    priv str kbdInstruction = "";
    priv List<Prompt> kbdPrompts = [];
    priv fn(str, List<str>) : bool kbdAuth = (str u, List<str> a) => false;
    priv fn(view Session) session = (view Session s) => {};
    priv fn(view SessionRequest) : bool request = (view SessionRequest q) => true;
    priv fn(str, int) : bool directTcpip = (str h, int p) => false;
    priv fn(str, int) : bool tcpipForward = (str a, int p) => false;

    fn new(List<PrivateKey> hostKeys) : ServerConfig { ServerConfig { hostKeys: hostKeys } }

    // onNone lets users in with no credentials at all when f says so.
    fn onNone(ref self, fn(str) : bool f) {
        self.noneAuth = f;
        ref self.offer("none");
    }

    // onPassword checks (user, password).
    fn onPassword(ref self, fn(str, str) : bool f) {
        self.passwordAuth = f;
        ref self.offer("password");
    }

    // onPublicKey checks (user, key); the signature is checked first.
    fn onPublicKey(ref self, fn(str, PublicKey) : bool f) {
        self.publicKeyAuth = f;
        ref self.offer("publickey");
    }

    // onKeyboardInteractive asks prompts and checks (user, answers).
    fn onKeyboardInteractive(ref self, str name, str instruction, List<Prompt> prompts, fn(str, List<str>) : bool f) {
        self.kbdName = name;
        self.kbdInstruction = instruction;
        self.kbdPrompts = prompts;
        self.kbdAuth = f;
        ref self.offer("keyboard-interactive");
    }

    // onSession runs for each session channel once the client asks for
    // exec, shell or a subsystem, on a task of its own. When it returns
    // the session ends (exit status 0 unless it called exit).
    fn onSession(ref self, fn(view Session) f) { self.session = f; }

    // onRequest decides whether a client may start what it asks for on a
    // session channel: exec (a command), shell or a subsystem, with the
    // terminal and environment it asked for before. Refused, the client
    // gets a failure reply and the channel stays open for another
    // request; granted, onSession runs. Without it everything is granted.
    // It runs on the connection's reader: decide quickly.
    fn onRequest(ref self, fn(view SessionRequest) : bool f) { self.request = f; }

    // onDirectTcpip decides whether a client may open a connection to
    // (host, port) through the server; the server connects and copies.
    fn onDirectTcpip(ref self, fn(str, int) : bool f) { self.directTcpip = f; }

    // onTcpipForward decides whether a client may have the server listen
    // on (address, port) and forward what connects there.
    fn onTcpipForward(ref self, fn(str, int) : bool f) { self.tcpipForward = f; }

    priv fn offer(ref self, str m) { if !hasName(self.methods, m) { ref self.methods.push(m); } }
}

// SessionRequest is what a client asks to start on a session channel,
// for ServerConfig.onRequest: the fields of Session without the channel.
struct SessionRequest {
    str user;
    str mode;                // "exec", "shell" or "subsystem"
    str command;             // the command for exec, the name for a subsystem
    bool pty;
    str term;
    int cols;
    int rows;
    int pxWidth;
    int pxHeight;
    List<str> envNames;
    List<str> envValues;

    // env is the value the client sent for an environment variable.
    fn env(view self, str name) : str? {
        for i in 0..self.envNames.len() {
            if self.envNames[i] == name { return self.envValues[i]; }
        }
        null
    }
}

// Session is a session channel a client started: the channel, who asked
// and what for.
struct Session {
    Channel channel;
    str user;
    str mode;                // "exec", "shell" or "subsystem"
    str command;             // the command for exec, the name for a subsystem
    bool pty;                // a terminal was asked for: term, cols, rows, modes
    str term;
    int cols;
    int rows;
    List<u8> modes;
    int pxWidth = 0;          // the terminal's size in pixels, 0 if not given
    int pxHeight = 0;
    List<str> envNames;      // environment variables the client sent
    List<str> envValues;

    // env is the value the client sent for an environment variable.
    fn env(view self, str name) : str? {
        for i in 0..self.envNames.len() {
            if self.envNames[i] == name { return self.envValues[i]; }
        }
        null
    }
}

// serve accepts connections on l and serves each on a task of its own
// until cancelled or the listener closes.
async fn serve(net.Listener l, ServerConfig cfg) : void ! SshError {
    var conns = List<Task<void ! SshError>>();
    loop {
        var i = 0;
        while i < conns.len() {
            if conns[i].done() { ref conns.swapRemove(i); } else { i += 1; }
        }
        match await l.accept() {
            Ok(s) => ref conns.push(spawn serveConn(s, cfg)),
            Err(e) => match e {
                Cancelled => { return; },
                Closed => { return; },
                _ => { if !sleep(10.ms) { return; } },
            },
        }
    }
}

// serveConn serves one connection until it ends. The client's leaving is
// not an error; a protocol failure is.
async fn serveConn(net.Stream s, ServerConfig cfg) : void ! SshError unsafe {
    if cfg.hostKeys.len() == 0 { return SshError.Key("a server needs a host key"); }
    let c = coreNew(s, true)?;
    c[0].scfg = cfg;
    c[0].algs = cfg.algorithms;
    c[0].localVersion = cfg.version;
    c[0].keepaliveNs = cfg.keepalive.nanos;
    c[0].keepaliveMax = cfg.keepaliveMax;
    let authDeadline = deadlineOf(cfg.authTimeout);
    var watchdog = List<Task<void>>();
    match handshake(c, authDeadline) {
        Ok(v) => {
            if authDeadline != 0 { ref watchdog.push(spawn authWatchdog(c, authDeadline)); }
            readLoop(c);
        },
        Err(e) => fail(c, e),
    }
    shutdown(c, DISCONNECT_BY_APPLICATION, "bye");
    for w in watchdog { w.cancel(); }
    ref watchdog.clear();
    joinTasks(c);
    let e = c[0].failure;
    coreRelease(c);
    match e {
        Closed => {},
        Disconnected(r, m) => {},
        NetError(n) => {},
        _ => { return e; },
    }
}

// authWatchdog ends a connection that has not authenticated in time:
// it waits on the connection, which authOutcome wakes.
async fn authWatchdog(*Core c, int deadline) unsafe {
    core.syncLock(c[0].sync);
    while !c[0].authed {
        match waitConn(c, deadline) {
            Ok(v) => {},
            Err(e) => {
                core.syncUnlock(c[0].sync);
                match e {
                    Timeout => fail(c, SshError.Auth("authentication timed out")),
                    _ => {},
                }
                return;
            },
        }
    }
    core.syncUnlock(c[0].sync);
}

// addTask keeps a task the connection started, dropping finished ones.
fn addTask(*Core c, Task<void> t) unsafe {
    core.syncLock(c[0].sync);
    var i = 0;
    while i < c[0].tasks.len() {
        if c[0].tasks[i].done() { ref c[0].tasks.swapRemove(i); } else { i += 1; }
    }
    ref c[0].tasks.push(t);
    core.syncUnlock(c[0].sync);
}

// serverAuthMessage handles SERVICE_REQUEST and the userauth messages.
fn serverAuthMessage(*Core c, int t, ref Reader r, *u8 p, int n) : void ! SshError unsafe {
    if t == MSG_SERVICE_REQUEST {
        let name = ref r.text()?;
        if name != "ssh-userauth" { return SshError.Protocol("service {name} is not available"); }
        var w = Writer.msg(MSG_SERVICE_ACCEPT);
        ref w.text(name);
        return sendFromReader(c, w);
    }
    if authedNow(c) { return; }
    if t == MSG_USERAUTH_INFO_RESPONSE {
        if c[0].kbdUser.isEmpty() { return SshError.Protocol("keyboard-interactive response nobody asked for"); }
        let count = ref r.uint32()?;
        if count > 64 { return SshError.Protocol("too many keyboard-interactive answers"); }
        var answers = List<str>();
        for i in 0..count { ref answers.push(ref r.text()?); }
        let user = c[0].kbdUser;
        c[0].kbdUser = "";
        let ok = answers.len() == c[0].scfg.kbdPrompts.len() && c[0].scfg.kbdAuth(user, answers);
        return authOutcome(c, user, ok);
    }
    if t != MSG_USERAUTH_REQUEST { return; }
    let user = ref r.text()?;
    let service = ref r.text()?;
    let method = ref r.text()?;
    if c[0].authAttempts == 0 && !c[0].scfg.banner.isEmpty() {
        var b = Writer.msg(MSG_USERAUTH_BANNER);
        ref b.text(c[0].scfg.banner);
        ref b.text("");
        sendFromReader(c, b)?;
    }
    c[0].authAttempts += 1;
    if c[0].authAttempts > c[0].scfg.maxAuthTries + 1 { return SshError.Auth("too many authentication failures for {user}"); }
    c[0].kbdUser = "";
    let methods = c[0].scfg.methods;
    if service != "ssh-connection" || !hasName(methods, method) { return authOutcome(c, user, false); }
    if method == "none" { return authOutcome(c, user, c[0].scfg.noneAuth(user)); }
    if method == "password" {
        let change = ref r.boolean()?;
        let pass = ref r.text()?;
        return authOutcome(c, user, !change && c[0].scfg.passwordAuth(user, pass));
    }
    if method == "publickey" {
        let signed = ref r.boolean()?;
        let alg = ref r.text()?;
        let blob = ref r.string()?;
        let key = match PublicKey.decode(blob) {
            Ok(k) => k,
            Err(e) => { return authOutcome(c, user, false); },
        };
        if hostKeyType(alg) != key.algorithm() || key.algorithm() == "" { return authOutcome(c, user, false); }
        match key {
            Other(a, b) => { return authOutcome(c, user, false); },
            _ => {},
        }
        if !signed {
            if !c[0].scfg.publicKeyAuth(user, key) { return authOutcome(c, user, false); }
            var w = Writer.msg(MSG_USERAUTH_PK_OK);
            ref w.text(alg);
            ref w.string(blob);
            return sendFromReader(c, w);
        }
        let sig = ref r.string()?;
        var sr = Reader.over(sig);
        let st = ref sr.text();
        let sigAlg = st.or("");
        let data = signedData(c[0].sessionId, user, alg, blob);
        let ok = sigAlg == alg && key.verify(data, sig) && c[0].scfg.publicKeyAuth(user, key);
        return authOutcome(c, user, ok);
    }
    // keyboard-interactive
    c[0].kbdUser = user;
    var w = Writer.msg(MSG_USERAUTH_PK_OK);
    ref w.text(c[0].scfg.kbdName);
    ref w.text(c[0].scfg.kbdInstruction);
    ref w.text("");
    ref w.uint32(c[0].scfg.kbdPrompts.len());
    for pr in c[0].scfg.kbdPrompts {
        ref w.text(pr.text);
        ref w.boolean(pr.echo);
    }
    sendFromReader(c, w)
}

// authOutcome answers an authentication attempt.
fn authOutcome(*Core c, view str user, bool ok) : void ! SshError unsafe {
    if ok {
        core.syncLock(c[0].sync);
        c[0].authed = true;
        c[0].user = user;
        notifyConn(c);
        core.syncUnlock(c[0].sync);
        return sendFromReader(c, Writer.msg(MSG_USERAUTH_SUCCESS));
    }
    var w = Writer.msg(MSG_USERAUTH_FAILURE);
    var offered = List<str>();
    for m in c[0].scfg.methods { if m != "none" { ref offered.push(m); } }
    ref w.nameList(offered);
    ref w.boolean(false);
    sendFromReader(c, w)
}

// serverChannelOpen takes session channels, and direct-tcpip ones when
// allowed; it returns 0 or why it refused.
fn serverChannelOpen(*Core c, view str kind, int sender, int win, int maxp, ref Reader r) : int ! SshError unsafe {
    if kind == "session" {
        let id = acceptChannel(c, kind, sender, win, maxp, true)?;
        // no handle until a handler takes it
        core.syncLock(c[0].sync);
        c[0].chans[id].handles = 0;
        core.syncUnlock(c[0].sync);
        return 0;
    }
    if kind == "direct-tcpip" {
        let host = ref r.text()?;
        let port = ref r.uint32()?;
        if !c[0].scfg.directTcpip(host, port) { return OPEN_ADMINISTRATIVELY_PROHIBITED; }
        let id = acceptChannel(c, kind, sender, win, maxp, false)?;
        addTask(c, spawn serveDirect(c, id, host, port));
        return 0;
    }
    OPEN_UNKNOWN_CHANNEL_TYPE
}

// serveDirect connects a direct-tcpip channel's target and copies.
async fn serveDirect(*Core c, int id, str host, int port) unsafe {
    match await net.tcpConnect(joinHostPort(host, port), 10.s) {
        Ok(s) => {
            match confirmChannel(c, id, false) {
                Ok(v) => {},
                Err(e) => {
                    s.close();
                    return;
                },
            }
            coreRetain(c);
            await pump(Channel { c: c, id: id }, s);
        },
        Err(e) => { let ignored = refuseChannel(c, id, OPEN_CONNECT_FAILED, "cannot connect to {host}:{port}"); },
    }
}

// serverChannelRequest handles a client's request on a session channel
// and answers it when asked to.
fn serverChannelRequest(*Core c, int id, view str kind, bool want, int remote, ref Reader r) : void ! SshError unsafe {
    let ok = sessionRequest(c, id, kind, ref r)?;
    if ok && (kind == "exec" || kind == "shell" || kind == "subsystem") {
        // the answer goes out before the handler can send anything
        if want { replyChannelRequest(c, remote, true)?; }
        coreRetain(c);
        addTask(c, spawn runSession(Channel { c: c, id: id }));
        return;
    }
    if want { replyChannelRequest(c, remote, ok)?; }
}

// sessionRequest records what a client asks of a session channel and
// says whether it is granted.
fn sessionRequest(*Core c, int id, view str kind, ref Reader r) : bool ! SshError unsafe {
    if kind == "pty-req" {
        let term = ref r.text()?;
        let cols = ref r.uint32()?;
        let rows = ref r.uint32()?;
        let pw = ref r.uint32()?;
        let ph = ref r.uint32()?;
        let modes = ref r.string()?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(id);
        let ok = !ch[0].started && ch[0].kind == "session";
        if ok {
            ch[0].pty = true;
            ch[0].term = term;
            ch[0].cols = cols;
            ch[0].rows = rows;
            ch[0].pxWidth = pw;
            ch[0].pxHeight = ph;
            ch[0].modes = modes;
        }
        core.syncUnlock(c[0].sync);
        return ok;
    }
    if kind == "env" {
        let name = ref r.text()?;
        let value = ref r.text()?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(id);
        let ok = !ch[0].started && ch[0].envNames.len() < 256;
        if ok {
            ref ch[0].envNames.push(name);
            ref ch[0].envValues.push(value);
        }
        core.syncUnlock(c[0].sync);
        return ok;
    }
    if kind == "window-change" {
        let cols = ref r.uint32()?;
        let rows = ref r.uint32()?;
        let pw = ref r.uint32()?;
        let ph = ref r.uint32()?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(id);
        ch[0].cols = cols;
        ch[0].rows = rows;
        ch[0].pxWidth = pw;
        ch[0].pxHeight = ph;
        ch[0].resizes += 1;
        pushEv(ref ch[0], ChanEv { kind: EV_RESIZE, a: cols, b: rows, c: pw, d: ph });
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return true;
    }
    if kind == "signal" {
        let name = ref r.text()?;
        core.syncLock(c[0].sync);
        ref c[0].chans[id].signals.push(name);
        pushEv(ref c[0].chans[id], ChanEv { kind: EV_SIGNAL, s: name });
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return true;
    }
    if kind == "exec" || kind == "shell" || kind == "subsystem" {
        let command = kind == "shell" ? "" : ref r.text()?;
        core.syncLock(c[0].sync);
        let ch0 = c[0].chans.slot(id);
        if ch0[0].started || ch0[0].kind != "session" {
            core.syncUnlock(c[0].sync);
            return false;
        }
        // the server's own decision, outside the lock
        let req = SessionRequest {
            user: c[0].user, mode: kind, command: command, pty: ch0[0].pty, term: ch0[0].term, cols: ch0[0].cols, rows: ch0[0].rows,
            pxWidth: ch0[0].pxWidth, pxHeight: ch0[0].pxHeight, envNames: ch0[0].envNames, envValues: ch0[0].envValues,
        };
        core.syncUnlock(c[0].sync);
        if !c[0].scfg.request(req) { return false; }
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(id);
        let ok = !ch[0].started && ch[0].kind == "session";
        if ok {
            ch[0].started = true;
            ch[0].startCols = ch[0].cols;
            ch[0].startRows = ch[0].rows;
            ch[0].startPxWidth = ch[0].pxWidth;
            ch[0].startPxHeight = ch[0].pxHeight;
            ch[0].mode = kind;
            ch[0].command = command;
            ch[0].handles += 1;
        }
        core.syncUnlock(c[0].sync);
        return ok;
    }
    if kind == "eow@openssh.com" { return true; }
    false
}

// runSession runs the handler for a session channel, then ends the
// session if the handler did not.
async fn runSession(Channel ch) unsafe {
    let c = ch.c;
    // copy what the client asked for; the Session (and its Channel copy)
    // is made outside the lock, as copying a Channel takes it
    core.syncLock(c[0].sync);
    let st = c[0].chans[ch.id];
    let user = c[0].user;
    core.syncUnlock(c[0].sync);
    let s = Session {
        channel: ch, user: user, mode: st.mode, command: st.command, pty: st.pty, term: st.term,
        cols: st.startCols, rows: st.startRows, modes: st.modes, pxWidth: st.startPxWidth, pxHeight: st.startPxHeight, envNames: st.envNames,
        envValues: st.envValues,
    };
    c[0].scfg.session(s);
    // a handler cancelled at a wait unwound: this body gets no unwind
    // checks, and exit or close would return at once, half done; the
    // connection is ending, so leave the channel to it (#661)
    if core.taskUnwinding() { return; }
    core.syncLock(c[0].sync);
    let exited = c[0].chans[ch.id].hasExit;
    core.syncUnlock(c[0].sync);
    if !exited {
        let ignored = await ch.exit(0);
    } else {
        let ignored2 = await ch.close();
    }
}

// serverGlobalRequest answers tcpip-forward and cancel-tcpip-forward;
// everything else fails.
fn serverGlobalRequest(*Core c, view str name, ref Reader r) : Writer ! SshError unsafe {
    if name == "tcpip-forward" {
        let addr = ref r.text()?;
        let port = ref r.uint32()?;
        if !c[0].scfg.tcpipForward(addr, port) { return Writer.msg(MSG_REQUEST_FAILURE); }
        let bind = addr == "" || addr == "*" || addr == "0.0.0.0" || addr == "::" ? ":{port}" : joinHostPort(addr == "localhost" ? "127.0.0.1" : addr, port);
        let l = match net.tcpListen(bind) {
            Ok(x) => x,
            Err(e) => { return Writer.msg(MSG_REQUEST_FAILURE); },
        };
        let bound = l.port();
        let t = spawn serveForward(c, l, addr, bound);
        core.syncLock(c[0].sync);
        ref c[0].forwards.push(ForwardSpec { addr: addr, port: bound, task: t });
        core.syncUnlock(c[0].sync);
        addTask(c, t);
        var w = Writer.msg(MSG_REQUEST_SUCCESS);
        if port == 0 { ref w.uint32(bound); }
        return w;
    }
    if name == "cancel-tcpip-forward" {
        let addr = ref r.text()?;
        let port = ref r.uint32()?;
        core.syncLock(c[0].sync);
        var found = false;
        var i = 0;
        while i < c[0].forwards.len() {
            let f = c[0].forwards[i];
            if f.port == port && f.addr == addr {
                f.task?.cancel();
                ref c[0].forwards.remove(i);
                found = true;
            } else {
                i += 1;
            }
        }
        core.syncUnlock(c[0].sync);
        return Writer.msg(found ? MSG_REQUEST_SUCCESS : MSG_REQUEST_FAILURE);
    }
    Writer.msg(MSG_REQUEST_FAILURE)
}

// serveForward accepts connections on a forward's listener and opens a
// forwarded-tcpip channel back to the client for each, until the task is
// cancelled (cancel-tcpip-forward, or the connection's end). It alone
// closes the listener, so no accept can run on a descriptor number
// reused after.
async fn serveForward(*Core c, net.Listener l, str addr, int port) unsafe {
    var pumps = List<Task<void>>();
    loop {
        var i = 0;
        while i < pumps.len() {
            if pumps[i].done() { ref pumps.swapRemove(i); } else { i += 1; }
        }
        let s = match await l.accept() {
            Ok(x) => x,
            Err(e) => { break; },
        };
        var oh = "";
        var op = 0;
        match s.peerAddr() {
            Ok(a) => {
                oh = a.ip();
                op = a.port();
            },
            Err(e) => {},
        }
        var w = Writer.new();
        ref w.text(addr);
        ref w.uint32(port);
        ref w.text(oh);
        ref w.uint32(op);
        match openChannel(c, "forwarded-tcpip", w.bytes(), deadlineOf(30.s)) {
            Ok(id) => {
                coreRetain(c);
                ref pumps.push(spawn pump(Channel { c: c, id: id }, s));
            },
            Err(e) => s.close(),
        }
    }
    l.close();
}
