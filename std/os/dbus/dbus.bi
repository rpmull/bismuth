// dbus: D-Bus clients, in Bismuth from the socket up (no libdbus).
//
//   let bus = await dbus.session()?;                 // or dbus.system()
//   let names = await bus.callMethod("org.freedesktop.DBus", "/org/freedesktop/DBus",
//       "org.freedesktop.DBus", "ListNames")?;
//   for n in names[0].asStrs() ?? [] { print(n); }
//
//   await bus.addMatch({ iface: "org.example.Feed", member: "Changed" })?;
//   loop {
//       let m = await bus.receive()?;               // signals and calls to us
//       if m.is("org.example.Feed", "Changed") { print("{m}"); }
//   }
//
// A connection is a Unix socket to the bus (or to a peer), authenticated
// with SASL EXTERNAL as this process's uid, with Unix descriptor passing
// negotiated. Messages and values are message.bi and value.bi, the wire
// format wire.bi, the address syntax address.bi, and the socket calls
// transport_linux.bi (Linux only so far; the rest works on every OS).
//
// A Conn is a handle: copies share the connection, which closes on
// close() or when the last copy goes away. Use it from one task at a
// time: a call reads the socket until its reply comes, and keeps the
// other messages it reads (signals, calls to this side, replies to
// sends) for receive, waitSignal and waitReply.

import std.net;

enum DbusError {
    Io(str message),            // the socket failed
    Address(str why),           // a bad, unsupported or missing bus address
    Auth(str why),              // the server refused this side
    Protocol(str why),          // a malformed message, or the server broke the protocol
    Marshal(str why),           // values that don't match a signature, bad names
    Remote(str name, str message), // an error reply: its name and text
    Timeout,
    Closed,                     // the connection is closed
    Cancelled,                  // the waiting task was cancelled
    Unsupported(str what),
}

impl DbusError {
    // name is a Remote error's name ("org.freedesktop.DBus.Error.ServiceUnknown"),
    // else "".
    fn name(view self) : str { match self { Remote(n, m) => n, _ => "" } }
}

// Options for connecting. Every field has a default.
struct Options {
    bool hello        = true;    // say Hello to a bus (off for a peer-to-peer connection)
    bool fds          = true;    // negotiate passing Unix descriptors
    Duration timeout  = 25.s;    // for connecting, authenticating and Hello
}

const BUS_NAME = "org.freedesktop.DBus";
const BUS_PATH = "/org/freedesktop/DBus";
const BUS_IFACE = "org.freedesktop.DBus";
const PROPS_IFACE = "org.freedesktop.DBus.Properties";
const MAX_FDS = 253;          // SCM_MAX_FD: the most descriptors one message passes

// RequestName flags and replies.
const NAME_ALLOW_REPLACEMENT = 1;
const NAME_REPLACE_EXISTING = 2;
const NAME_DO_NOT_QUEUE = 4;
const NAME_PRIMARY_OWNER = 1;
const NAME_IN_QUEUE = 2;
const NAME_EXISTS = 3;
const NAME_ALREADY_OWNER = 4;

// ConnBox is the state behind a Conn.
struct ConnBox {
    int rc;
    int fd;                 // -1 once closed
    int serial;             // the last serial used
    bool fdPassing;
    str unique;
    str guid;
    *u8 rbuf;               // bytes read and not yet parsed: rbuf[rpos..rlen]
    int rpos;
    int rlen;
    int rcap;
    List<i32> fdq;          // descriptors read and not yet given to a message
    List<Message> inbox;    // messages read while waiting for something else
}

// Conn is a connection to a bus or a peer.
struct Conn {
    priv *ConnBox b;
}

// session connects to the session bus (sessionAddress) and says Hello.
async fn session(Options opts = {}) : Conn ! DbusError { await connect(sessionAddress()?, opts) }

// system connects to the system bus (systemAddress) and says Hello.
async fn system(Options opts = {}) : Conn ! DbusError { await connect(systemAddress(), opts) }

// connect connects to the first address of a ';'-separated list that
// answers, authenticates and, unless opts.hello is off, says Hello.
async fn connect(str address, Options opts = {}) : Conn ! DbusError unsafe {
    let addrs = parseAddresses(address)?;
    var DbusError last = DbusError.Address("no usable address in '{address}'");
    for a in addrs {
        let fd = match openAddress(a) {
            Ok(fd) => fd,
            Err(e) => {
                last = e;
                continue;
            },
        };
        let b = mem.alloc<ConnBox>(1);
        mem.write(b, 0, ConnBox {
            rc: 1, fd: int(fd), serial: 0, fdPassing: false, unique: "", guid: "",
            rbuf: mem.null<u8>(), rpos: 0, rlen: 0, rcap: 0, fdq: List<i32>(), inbox: List<Message>(),
        });
        let c = Conn { b: b };
        let deadline = deadlineOf(opts.timeout);
        authenticate(b, opts.fds, deadline)?;
        if opts.hello {
            var m = methodCall(BUS_NAME, BUS_PATH, BUS_IFACE, "Hello");
            let reply = await c.call(m, opts.timeout)?;
            b[0].unique = reply.body.len > 0 ? reply.body[0].asStr() ?? "" : "";
        }
        return c;
    }
    last
}

fn openAddress(view Address a) : i32 ! DbusError {
    if a.transport != "unix" { return DbusError.Unsupported("the {a.transport} transport"); }
    let path = a.get("path");
    if path != null { return sysConnectUnix(path, false); }
    let abs = a.get("abstract");
    if abs != null { return sysConnectUnix(abs, true); }
    DbusError.Address("a unix address needs path= or abstract= to connect to")
}

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

// waitFor waits for the socket to be readable (or writable) until deadline
// (0: no limit).
fn waitFor(int fd, bool write, int deadline) : void ! DbusError {
    var ns = 0;
    if deadline != 0 {
        ns = deadline - core.nowNanos();
        if ns <= 0 { return DbusError.Timeout; }
    }
    match net.waitFd(i32.wrap(fd), write, ns) {
        Ok(x) => {},
        Err(e) => {
            return match e {
                Timeout => DbusError.Timeout,
                Cancelled => DbusError.Cancelled,
                _ => DbusError.Io("waiting on the bus socket: {e}"),
            };
        },
    }
}

// ---------------------------------------------------------------- the socket

// writeAll sends n bytes at p, with the descriptors in fds alongside the
// first byte.
fn writeAll(*ConnBox b, *u8 p, int n, view List<i32> fds, int deadline) : void ! DbusError unsafe {
    if b[0].fd < 0 { return DbusError.Closed; }
    if fds.len > MAX_FDS { return DbusError.Marshal("more than {MAX_FDS} descriptors in one message"); }
    var off = 0;
    var nf = fds.len;
    while off < n {
        let r = sysSend(i32.wrap(b[0].fd), mem.offset(p, off), n - off, mem.cast<i32>(fds.asSlice().data()), nf);
        if r > 0 {
            off += r;
            nf = 0;
        } else if r == -1 {
            waitFor(b[0].fd, true, deadline)?;
        } else if r == -2 {
            closeBox(b);
            return DbusError.Closed;
        } else {
            return DbusError.Io("sendmsg: {errText(errno())}");
        }
    }
}

// fill reads more from the socket into rbuf, making room for at least
// want unread bytes (and 4 KiB to read into).
fn fill(*ConnBox b, int want, int deadline) : void ! DbusError unsafe {
    if b[0].fd < 0 { return DbusError.Closed; }
    if b[0].rpos == b[0].rlen {
        b[0].rpos = 0;
        b[0].rlen = 0;
    }
    if b[0].rcap - b[0].rlen < 4096 || b[0].rcap - b[0].rpos < want {
        if b[0].rpos > 0 {
            core.memmove(b[0].rbuf, mem.offset(b[0].rbuf, b[0].rpos), b[0].rlen - b[0].rpos);
            b[0].rlen -= b[0].rpos;
            b[0].rpos = 0;
        }
        var need = want > b[0].rlen + 4096 ? want : b[0].rlen + 4096;
        if need < 65536 { need = 65536; }
        if b[0].rcap < need {
            b[0].rbuf = core.realloc(b[0].rbuf, need);
            b[0].rcap = need;
        }
    }
    loop {
        let r = sysRecv(i32.wrap(b[0].fd), mem.offset(b[0].rbuf, b[0].rlen), b[0].rcap - b[0].rlen, ref b[0].fdq);
        if r > 0 {
            b[0].rlen += r;
            return;
        }
        if r == 0 {
            closeBox(b);
            return DbusError.Closed;
        }
        if r == -3 { return DbusError.Protocol("descriptors were dropped (too many sent at once)"); }
        if r != -1 { return DbusError.Io("recvmsg: {errText(errno())}"); }
        waitFor(b[0].fd, false, deadline)?;
    }
}

// readMessage reads the next message from the socket.
fn readMessage(*ConnBox b, int deadline) : Message ! DbusError unsafe {
    loop {
        let avail = b[0].rlen - b[0].rpos;
        let p = mem.offset(b[0].rbuf, b[0].rpos);
        let size = avail >= 16 ? messageSize(p, avail)? : -1;
        if size > 0 && size <= avail {
            b[0].rpos += size;
            let code = p[1];
            // messages of types this side doesn't know are skipped, as the spec says
            if code < 1 || code > 4 { continue; }
            return decodeAt(p, size, ref b[0].fdq);
        }
        fill(b, size > 0 ? size : 16, deadline)?;
    }
}

// readLine reads one line of the authentication exchange, without \r\n.
fn readLine(*ConnBox b, int deadline) : str ! DbusError unsafe {
    loop {
        let p = mem.offset(b[0].rbuf, b[0].rpos);
        let avail = b[0].rlen - b[0].rpos;
        var i = 0;
        while i + 1 < avail {
            if p[i] == 13 && p[i + 1] == 10 {
                let line = core.strFromBytes(p, i);
                b[0].rpos += i + 2;
                return line;
            }
            i += 1;
        }
        if avail > 16384 { return DbusError.Auth("authentication line too long"); }
        fill(b, avail + 256, deadline)?;
    }
}

fn writeText(*ConnBox b, view str s, int deadline) : void ! DbusError unsafe { writeAll(b, s.cstr(), s.len, List<i32>(), deadline) }

// authenticate runs SASL EXTERNAL as this process's uid and, when wanted,
// negotiates descriptor passing.
fn authenticate(*ConnBox b, bool fds, int deadline) : void ! DbusError unsafe {
    let uid = "{sysUid()}";
    var hex = StrBuf.new();
    for i in 0..uid.len {
        let c = int(uid.byteAt(i));
        ref hex.writeByte(hexDigit(c >> 4));
        ref hex.writeByte(hexDigit(c & 15));
    }
    // the protocol starts with one NUL byte (which carries credentials on
    // some systems)
    writeText(b, "\0AUTH EXTERNAL {hex.str()}\r\n", deadline)?;
    let ok = readLine(b, deadline)?;
    if !ok.startsWith("OK ") {
        if ok.startsWith("REJECTED") { return DbusError.Auth("EXTERNAL authentication rejected (server offers: {ok.sub(8, ok.len).trim()})"); }
        return DbusError.Auth("unexpected answer '{ok}'");
    }
    b[0].guid = ok.sub(3, ok.len).trim();
    if fds && sysCanPassFds() {
        writeText(b, "NEGOTIATE_UNIX_FD\r\n", deadline)?;
        let r = readLine(b, deadline)?;
        b[0].fdPassing = r == "AGREE_UNIX_FD";
    }
    writeText(b, "BEGIN\r\n", deadline)?;
}

fn closeBox(*ConnBox b) unsafe {
    let fd = core.atomicXchg(mem.addr(b[0].fd), -1);
    if fd >= 0 { sysCloseFd(i32.wrap(fd)); }
}

fn takeInbox(*ConnBox b, int i) : Message unsafe { ref b[0].inbox.remove(i) }

// ---------------------------------------------------------------- Conn

impl Conn {
    // uniqueName is the name the bus gave this connection (":1.42"), or
    // "" without Hello.
    fn uniqueName(view self) : str unsafe { self.b[0].unique }

    // guid is the server's GUID from the authentication.
    fn guid(view self) : str unsafe { self.b[0].guid }

    // canPassFds says whether descriptors can travel on this connection.
    fn canPassFds(view self) : bool unsafe { self.b[0].fdPassing }

    fn isClosed(view self) : bool unsafe { core.atomicLoad(mem.addr(self.b[0].fd)) < 0 }

    fn rawFd(view self) : i32 unsafe { i32.wrap(core.atomicLoad(mem.addr(self.b[0].fd))) }

    // pending is the number of messages read and kept for receive.
    fn pending(view self) : int unsafe { self.b[0].inbox.len }

    // send sends a message without waiting for anything and returns the
    // serial it was given (for waitReply).
    async fn send(view self, Message m) : u32 ! DbusError unsafe { self.sendBy(m, 0) }

    priv fn sendBy(view self, view Message m, int deadline) : u32 ! DbusError unsafe {
        let b = self.b;
        if b[0].fd < 0 { return DbusError.Closed; }
        let serial = u32.wrap(core.atomicAdd(mem.addr(b[0].serial), 1) + 1);
        var e = Encoder.new();
        ref m.encodeInto(serial, ref e)?;
        if e.fds.len > 0 && !b[0].fdPassing { return DbusError.Unsupported("passing descriptors on this connection"); }
        writeAll(b, e.buf.rawData(), e.buf.len(), e.fds, deadline)?;
        serial
    }

    // call sends a method call and waits for its reply. An error reply is
    // DbusError.Remote; the timeout covers sending and waiting (0.s: none).
    async fn call(view self, Message m, Duration timeout = 25.s) : Message ! DbusError {
        if (m.flags & NO_REPLY_EXPECTED) != 0 { return DbusError.Marshal("call of a message flagged NO_REPLY_EXPECTED"); }
        if m.kind != .MethodCall { return DbusError.Marshal("call of a {kindName(m.kind)}"); }
        let deadline = deadlineOf(timeout);
        let serial = self.sendBy(m, deadline)?;
        self.replyTo(serial, deadline)
    }

    // callMethod calls iface.member on dest's object at path and returns
    // the reply's body.
    async fn callMethod(view self, str dest, str path, str iface, str member, List<Value> args = [], Duration timeout = 25.s) : List<Value> ! DbusError {
        let r = await self.call(methodCall(dest, path, iface, member, args), timeout)?;
        r.body
    }

    // waitReply waits for the reply to the call sent with serial.
    async fn waitReply(view self, u32 serial, Duration timeout = 25.s) : Message ! DbusError { self.replyTo(serial, deadlineOf(timeout)) }

    priv fn replyTo(view self, u32 serial, int deadline) : Message ! DbusError unsafe {
        let b = self.b;
        var i = 0;
        while i < b[0].inbox.len {
            let q = b[0].inbox[i].kind;
            if b[0].inbox[i].replySerial == serial && (q == .MethodReturn || q == .Error) { return replyResult(takeInbox(b, i)); }
            i += 1;
        }
        loop {
            let m = readMessage(b, deadline)?;
            if m.replySerial == serial && (m.kind == .MethodReturn || m.kind == .Error) { return replyResult(m); }
            ref b[0].inbox.push(m);
        }
    }

    // receive returns the next message no call has taken: signals, method
    // calls to this side, replies to send. It waits at most timeout (0.s:
    // no limit).
    async fn receive(view self, Duration timeout = 0.s) : Message ! DbusError unsafe {
        let b = self.b;
        if b[0].inbox.len > 0 { return takeInbox(b, 0); }
        readMessage(b, deadlineOf(timeout))
    }

    // waitSignal returns the next message that rule matches (Match.matches),
    // keeping the others for receive.
    async fn waitSignal(view self, view Match rule, Duration timeout = 0.s) : Message ! DbusError unsafe {
        let b = self.b;
        var i = 0;
        while i < b[0].inbox.len {
            if rule.matches(b[0].inbox[i]) { return takeInbox(b, i); }
            i += 1;
        }
        let deadline = deadlineOf(timeout);
        loop {
            let m = readMessage(b, deadline)?;
            if rule.matches(m) { return m; }
            ref b[0].inbox.push(m);
        }
    }

    // subscribe adds rule on the bus and returns the messages it matches
    // as they arrive, for a receive loop:
    //
    //   for m in await bus.subscribe({ iface: "org.example.Feed", member: "Changed" })? { ... }
    //
    // Other messages are kept for receive. The loop ends when the
    // connection closes or fails; the iterator's err() says why.
    async fn subscribe(view self, Match rule) : Signals ! DbusError {
        await self.addMatch(rule)?;
        self.signals(rule)
    }

    // signals is subscribe without adding the rule on the bus (for
    // messages addressed here, or a rule added before).
    fn signals(view self, Match rule) : Signals { Signals { conn: self, rule: rule, failed: null } }

    // addMatch asks the bus to route the messages rule matches here.
    async fn addMatch(view self, view Match rule) : void ! DbusError {
        await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "AddMatch", [Value.Str(rule.rule())])?;
    }

    async fn removeMatch(view self, view Match rule) : void ! DbusError {
        await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "RemoveMatch", [Value.Str(rule.rule())])?;
    }

    // emit sends a signal.
    async fn emit(view self, str path, str iface, str member, List<Value> args = []) : void ! DbusError {
        await self.send(signal(path, iface, member, args))?;
    }

    // reply answers a method call that receive returned.
    async fn reply(view self, view Message call, List<Value> args = []) : void ! DbusError {
        if (call.flags & NO_REPLY_EXPECTED) != 0 { return; }
        await self.send(methodReturn(call, args))?;
    }

    // replyError answers a method call with an error.
    async fn replyError(view self, view Message call, str name, str text) : void ! DbusError {
        if (call.flags & NO_REPLY_EXPECTED) != 0 { return; }
        await self.send(errorReply(call, name, text))?;
    }

    // requestName asks the bus for a well-known name and returns its
    // answer (NAME_PRIMARY_OWNER, NAME_IN_QUEUE, NAME_EXISTS,
    // NAME_ALREADY_OWNER); flags are NAME_ALLOW_REPLACEMENT and the rest.
    async fn requestName(view self, str name, u32 flags = 0) : u32 ! DbusError {
        let r = await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "RequestName", [Value.Str(name), Value.Uint32(flags)])?;
        firstU32(r)
    }

    // releaseName gives a name back: 1 released, 2 no such name, 3 not
    // the owner.
    async fn releaseName(view self, str name) : u32 ! DbusError {
        let r = await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "ReleaseName", [Value.Str(name)])?;
        firstU32(r)
    }

    // nameOwner is the unique name that owns name.
    async fn nameOwner(view self, str name) : str ! DbusError {
        let r = await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "GetNameOwner", [Value.Str(name)])?;
        if r.len == 0 { return DbusError.Protocol("GetNameOwner returned nothing"); }
        r[0].asStr() ?? ""
    }

    // listNames lists the names on the bus.
    async fn listNames(view self) : List<str> ! DbusError {
        let r = await self.callMethod(BUS_NAME, BUS_PATH, BUS_IFACE, "ListNames")?;
        if r.len == 0 { return DbusError.Protocol("ListNames returned nothing"); }
        r[0].asStrs() ?? List<str>()
    }

    // getProperty reads property name of iface on dest's object at path
    // (org.freedesktop.DBus.Properties.Get), without its variant.
    async fn getProperty(view self, str dest, str path, str iface, str name) : Value ! DbusError {
        let r = await self.callMethod(dest, path, PROPS_IFACE, "Get", [Value.Str(iface), Value.Str(name)])?;
        if r.len == 0 { return DbusError.Protocol("Get returned nothing"); }
        r[0].inner()
    }

    // setProperty sets a property (Properties.Set); value goes in a variant.
    async fn setProperty(view self, str dest, str path, str iface, str name, Value value) : void ! DbusError {
        await self.callMethod(dest, path, PROPS_IFACE, "Set", [Value.Str(iface), Value.Str(name), variant(value)])?;
    }

    // getAllProperties reads every property of iface (Properties.GetAll),
    // by name, without their variants.
    async fn getAllProperties(view self, str dest, str path, str iface) : Map<str, Value> ! DbusError {
        let r = await self.callMethod(dest, path, PROPS_IFACE, "GetAll", [Value.Str(iface)])?;
        var out = Map<str, Value>();
        if r.len == 0 { return out; }
        for e in r[0].entries() { ref out.set(e.key.asStr() ?? "", e.value.inner()); }
        out
    }

    // close closes the connection; descriptors that came with messages
    // nobody took are closed too.
    fn close(view self) unsafe {
        let b = self.b;
        closeBox(b);
        for m in b[0].inbox { for fd in m.fds { sysCloseFd(fd); } }
        ref b[0].inbox.clear();
        for fd in b[0].fdq { sysCloseFd(fd); }
        ref b[0].fdq.clear();
    }

    fn clone(view self) : Conn unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Conn { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) == 1 {
            self.close();
            if !mem.isNull(self.b[0].rbuf) { core.free(self.b[0].rbuf); }
            mem.drop(self.b, 0);
            mem.free(self.b);
        }
    }

    fn format(view self, ref StrBuf b, str spec) unsafe {
        ref b.write("dbus.Conn({self.b[0].unique})");
    }
}

// Signals yields the messages a match rule matches; see Conn.subscribe.
struct Signals {
    Conn conn;
    Match rule;
    DbusError? failed;

    fn next(ref self) : Message? {
        if self.failed != null { return null; }
        match await self.conn.waitSignal(self.rule) {
            Ok(m) => m,
            Err(e) => {
                self.failed = e;
                null
            },
        }
    }

    // err is why the loop ended (DbusError.Closed when the connection
    // closed), or null while it runs.
    fn err(view self) : DbusError? { self.failed }
}

fn replyResult(Message m) : Message ! DbusError {
    if m.kind == .Error { return DbusError.Remote(m.errorName, m.errorText()); }
    m
}

fn firstU32(view List<Value> r) : u32 ! DbusError {
    if r.len == 0 { return DbusError.Protocol("an empty reply"); }
    let v = r[0].asU32();
    if v == null { return DbusError.Protocol("a {r[0].sig()} reply where uint32 was expected"); }
    v
}
