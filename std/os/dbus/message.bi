// Messages: the header (type, flags, serial and the header fields) and a
// body of values. A message on the wire is a 12-byte fixed header (byte
// order, type, flags, protocol version 1, body length, serial), the
// header fields as an array of (code, variant) structs, padding to 8, and
// the body:
//
//   let m = dbus.methodCall("org.freedesktop.DBus", "/org/freedesktop/DBus",
//       "org.freedesktop.DBus", "GetNameOwner", [dbus.Value.Str("org.example.App")]);
//   let bytes = m.encode(1)?;              // what goes on the wire, serial 1
//   let back = dbus.decodeMessage(bytes)?;

enum MessageType { MethodCall, MethodReturn, Error, Signal }

// Message flags.
const NO_REPLY_EXPECTED = 1;
const NO_AUTO_START = 2;
const ALLOW_INTERACTIVE_AUTHORIZATION = 4;

// Header field codes.
const H_PATH = 1;
const H_INTERFACE = 2;
const H_MEMBER = 3;
const H_ERROR_NAME = 4;
const H_REPLY_SERIAL = 5;
const H_DESTINATION = 6;
const H_SENDER = 7;
const H_SIGNATURE = 8;
const H_UNIX_FDS = 9;

// Message is one D-Bus message. Empty strings are header fields that are
// absent. signature is the body's, as received (sending works it out
// from body); fds are the descriptors that came with a received message,
// which the Fd values in body name, and which are the receiver's to close.
struct Message {
    MessageType kind   = .MethodCall;
    u8 flags           = 0;
    u32 serial         = 0;     // given when the message is sent
    u32 replySerial    = 0;     // the call a return or error answers
    str path           = "";
    str iface          = "";
    str member         = "";
    str errorName      = "";
    str destination    = "";
    str sender         = "";
    str signature      = "";
    List<Value> body   = [];
    List<i32> fds      = [];

    // isSignal, isCall, isReturn and isError test kind.
    fn isSignal(view self) : bool { self.kind == .Signal }
    fn isCall(view self) : bool { self.kind == .MethodCall }
    fn isReturn(view self) : bool { self.kind == .MethodReturn }
    fn isError(view self) : bool { self.kind == .Error }

    // errorText is an error's message: its first argument when that is a
    // string, else "".
    fn errorText(view self) : str {
        if self.body.len > 0 { return self.body[0].asStr() ?? ""; }
        ""
    }

    // is says whether the message is iface.member.
    fn is(view self, view str iface, view str member) : bool { self.iface == iface && self.member == member }

    // closeFds closes the descriptors that came with the message.
    fn closeFds(ref self) {
        for fd in self.fds { sysCloseFd(fd); }
        ref self.fds.clear();
    }

    // encode is the message as it goes on the wire with the given serial
    // (the fds that go beside it are dropped: see encodeWithFds).
    fn encode(view self, u32 serial) : List<u8> ! DbusError unsafe {
        var e = Encoder.new();
        ref self.encodeInto(serial, ref e)?;
        bytesFrom(e.buf.rawData(), e.buf.len())
    }

    // encodeWithFds is encode with the descriptors the Fd values name, in
    // the order of their indexes.
    fn encodeWithFds(view self, u32 serial) : (List<u8>, List<i32>) ! DbusError unsafe {
        var e = Encoder.new();
        ref self.encodeInto(serial, ref e)?;
        (bytesFrom(e.buf.rawData(), e.buf.len()), e.fds)
    }

    fn encodeInto(view self, u32 serial, ref Encoder e) : void ! DbusError {
        if serial == 0 { return DbusError.Marshal("serial 0"); }
        ref self.checkFields()?;
        let sig = bodySignature(self.body);
        if !validSignature(sig) { return DbusError.Marshal("body signature '{sig}' is too long or too deep"); }
        let nfds = countFds(self.body);
        ref e.u8(108); // 'l'
        ref e.u8(u8.wrap(kindCode(self.kind)));
        ref e.u8(self.flags);
        ref e.u8(1);
        ref e.u32(0);
        ref e.u32(serial);
        ref e.u32(0);
        if self.path != "" { field(ref e, H_PATH, "o", self.path); }
        if self.iface != "" { field(ref e, H_INTERFACE, "s", self.iface); }
        if self.member != "" { field(ref e, H_MEMBER, "s", self.member); }
        if self.errorName != "" { field(ref e, H_ERROR_NAME, "s", self.errorName); }
        if self.replySerial != 0 { fieldU32(ref e, H_REPLY_SERIAL, self.replySerial); }
        if self.destination != "" { field(ref e, H_DESTINATION, "s", self.destination); }
        if self.sender != "" { field(ref e, H_SENDER, "s", self.sender); }
        if sig != "" {
            ref e.pad(8);
            ref e.u8(H_SIGNATURE);
            ref e.signature("g");
            ref e.signature(sig);
        }
        if nfds > 0 { fieldU32(ref e, H_UNIX_FDS, u32.wrap(nfds)); }
        ref e.patch32(12, u32.wrap(e.buf.len() - 16));
        ref e.pad(8);
        let start = e.buf.len();
        var i = 0;
        for v in self.body { i = ref e.value(v, sig, i)?; }
        let n = e.buf.len() - start;
        if e.buf.len() > MAX_MESSAGE { return DbusError.Marshal("message longer than 128 MiB"); }
        ref e.patch32(4, u32.wrap(n));
    }

    // checkFields checks that the fields a message of its kind needs are
    // there and that names and paths are well-formed.
    fn checkFields(view self) : void ! DbusError {
        let what = kindName(self.kind);
        match self.kind {
            MethodCall => {
                if self.path == "" || self.member == "" { return DbusError.Marshal("a method call needs a path and a member"); }
            },
            Signal => {
                if self.path == "" || self.iface == "" || self.member == "" { return DbusError.Marshal("a signal needs a path, an interface and a member"); }
            },
            Error => {
                if self.errorName == "" || self.replySerial == 0 { return DbusError.Marshal("an error needs an error name and a reply serial"); }
            },
            MethodReturn => {
                if self.replySerial == 0 { return DbusError.Marshal("a method return needs a reply serial"); }
            },
        }
        if self.path != "" && !validObjectPath(self.path) { return DbusError.Marshal("bad object path '{self.path}'"); }
        if self.iface != "" && !validInterface(self.iface) { return DbusError.Marshal("bad interface name '{self.iface}'"); }
        if self.member != "" && !validMember(self.member) { return DbusError.Marshal("bad member name '{self.member}'"); }
        if self.errorName != "" && !validErrorName(self.errorName) { return DbusError.Marshal("bad error name '{self.errorName}'"); }
        if self.destination != "" && !validBusName(self.destination) { return DbusError.Marshal("bad bus name '{self.destination}'"); }
        if self.sender != "" && !validBusName(self.sender) { return DbusError.Marshal("bad bus name '{self.sender}'"); }
        if self.kind == .Signal && self.iface == "org.freedesktop.DBus.Local" { return DbusError.Marshal("{what} on the reserved interface org.freedesktop.DBus.Local"); }
    }

    // format writes the message as dbus-monitor does: a header line, then
    // one line per argument.
    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("{kindName(self.kind)} serial={self.serial}");
        if self.replySerial != 0 { ref b.write(" reply_serial={self.replySerial}"); }
        if self.sender != "" { ref b.write(" sender={self.sender}"); }
        if self.destination != "" { ref b.write(" -> destination={self.destination}"); }
        if self.path != "" { ref b.write(" path={self.path}"); }
        if self.iface != "" { ref b.write("; interface={self.iface}"); }
        if self.member != "" { ref b.write("; member={self.member}"); }
        if self.errorName != "" { ref b.write(" error_name={self.errorName}"); }
        for v in self.body {
            ref b.write("\n   ");
            v.format(ref b, spec);
        }
    }
}

fn kindCode(MessageType k) : int {
    match k {
        MethodCall => 1,
        MethodReturn => 2,
        Error => 3,
        Signal => 4,
    }
}

fn kindName(MessageType k) : str {
    match k {
        MethodCall => "method call",
        MethodReturn => "method return",
        Error => "error",
        Signal => "signal",
    }
}

fn field(ref Encoder e, int code, str sig, view str v) {
    ref e.pad(8);
    ref e.u8(u8.wrap(code));
    ref e.signature(sig);
    ref e.string(v);
}

fn fieldU32(ref Encoder e, int code, u32 v) {
    ref e.pad(8);
    ref e.u8(u8.wrap(code));
    ref e.signature("u");
    ref e.u32(v);
}

// countFds counts the Fd values in values, at any depth.
fn countFds(view List<Value> values) : int {
    var n = 0;
    for v in values { n += fdsIn(v); }
    n
}

fn fdsIn(view Value v) : int {
    match v {
        Fd(f) => 1,
        Array(e, xs) => countFds(xs),
        Struct(fs) => countFds(fs),
        Dict(k, t, es) => {
            var n = 0;
            for e in es { n += fdsIn(e.key) + fdsIn(e.value); }
            n
        },
        Variant(b) => fdsIn(b.value),
        _ => 0,
    }
}

// methodCall makes a call of iface.member on the object at path of the
// connection named dest (dest "" for a peer-to-peer connection).
fn methodCall(str dest, str path, str iface, str member, List<Value> args = []) : Message {
    Message { kind: .MethodCall, destination: dest, path: path, iface: iface, member: member, body: args }
}

// signal makes a signal iface.member from the object at path.
fn signal(str path, str iface, str member, List<Value> args = []) : Message {
    Message { kind: .Signal, path: path, iface: iface, member: member, body: args }
}

// methodReturn makes the reply to a method call.
fn methodReturn(view Message call, List<Value> args = []) : Message {
    Message { kind: .MethodReturn, replySerial: call.serial, destination: call.sender, body: args }
}

// errorReply makes an error reply to a method call, with text as its
// message.
fn errorReply(view Message call, str name, str text) : Message {
    Message { kind: .Error, replySerial: call.serial, destination: call.sender, errorName: name, body: [Value.Str(text)] }
}

// ---------------------------------------------------------------- reading

// messageSize is the length of the message whose first bytes are at p
// (avail of them), or -1 when fewer than its 16 leading bytes are there.
fn messageSize(*u8 p, int avail) : int ! DbusError unsafe {
    if avail < 16 { return -1; }
    let big = p[0] == 66;
    if !big && p[0] != 108 { return DbusError.Protocol("bad byte order mark {p[0]}"); }
    if p[3] != 1 { return DbusError.Protocol("protocol version {p[3]}"); }
    var body = mem.cast<u32>(mem.offset(p, 4))[0];
    var fields = mem.cast<u32>(mem.offset(p, 12))[0];
    if big {
        body = swap32(body);
        fields = swap32(fields);
    }
    if int(fields) > MAX_ARRAY || int(body) > MAX_MESSAGE { return DbusError.Protocol("message too long"); }
    let total = ((16 + int(fields) + 7) & -8) + int(body);
    if total > MAX_MESSAGE { return DbusError.Protocol("message too long"); }
    total
}

// decodeMessage reads one whole message from bytes, with the descriptors
// that came with it.
fn decodeMessage(view List<u8> bytes, List<i32> fds = []) : Message ! DbusError unsafe {
    var q = fds;
    let p = mem.cast<u8>(bytes.asSlice().data());
    let n = messageSize(p, bytes.len)?;
    if n < 0 || n > bytes.len { return truncated(); }
    if n < bytes.len { return DbusError.Protocol("{bytes.len - n} bytes after the message"); }
    decodeAt(p, n, ref q)
}

// decodeAt reads the message of n bytes at p (n from messageSize). The
// descriptors it carries are taken from the front of fdq.
fn decodeAt(*u8 p, int n, ref List<i32> fdq) : Message ! DbusError unsafe {
    var d = Decoder.at(p, n, p[0] == 66);
    let code = int(p[1]);
    if code < 1 || code > 4 { return DbusError.Protocol("unknown message type {code}"); }
    var m = Message {};
    m.kind = match code {
        1 => MessageType.MethodCall,
        2 => MessageType.MethodReturn,
        3 => MessageType.Error,
        _ => MessageType.Signal,
    };
    m.flags = p[2];
    d.pos = 8;
    m.serial = ref d.u32()?;
    if m.serial == 0 { return DbusError.Protocol("serial 0"); }
    let flen = int(ref d.u32()?);
    let fend = d.pos + flen;
    if fend > n { return truncated(); }
    var nfds = 0;
    while d.pos < fend {
        ref d.align(8)?;
        let fc = int(ref d.u8()?);
        let fsig = ref d.signature()?;
        if !isSingleType(fsig) { return DbusError.Protocol("header field signature '{fsig}'"); }
        var j = 0;
        let v = ref d.value(fsig, ref j)?;
        let want = fieldSig(fc);
        if want != "" && fsig != want { return DbusError.Protocol("header field {fc} has type '{fsig}', not '{want}'"); }
        match fc {
            1 => { m.path = v.asStr() ?? ""; },
            2 => { m.iface = v.asStr() ?? ""; },
            3 => { m.member = v.asStr() ?? ""; },
            4 => { m.errorName = v.asStr() ?? ""; },
            5 => { m.replySerial = v.asU32() ?? 0; },
            6 => { m.destination = v.asStr() ?? ""; },
            7 => { m.sender = v.asStr() ?? ""; },
            8 => { m.signature = v.asStr() ?? ""; },
            9 => { nfds = int(v.asU32() ?? 0); },
            _ => {},
        }
    }
    if d.pos != fend { return DbusError.Protocol("header fields overrun their array"); }
    ref d.align(8)?;
    if nfds > fdq.len { return DbusError.Protocol("the message carries {nfds} fds but {fdq.len} came"); }
    var k = 0;
    while k < nfds {
        ref m.fds.push(ref fdq.remove(0));
        k += 1;
    }
    ref m.checkFields()?;
    d.fds = m.fds;
    var i = 0;
    while i < m.signature.len { ref m.body.push(ref d.value(m.signature, ref i)?); }
    if d.pos != n { return DbusError.Protocol("body length doesn't match its signature"); }
    m
}

fn fieldSig(int code) : str {
    match code {
        1 => "o",
        2 => "s",
        3 => "s",
        4 => "s",
        5 => "u",
        6 => "s",
        7 => "s",
        8 => "g",
        9 => "u",
        _ => "",
    }
}

// ---------------------------------------------------------------- match rules

// Match is a match rule: which messages the bus routes to this
// connection beyond those addressed to it (Conn.addMatch), and the test
// Conn.waitSignal applies. Empty fields match anything; args are string
// arguments that must be equal, from arg0.
struct Match {
    str kind          = "signal";    // type=: signal, method_call, method_return, error
    str sender        = "";
    str iface         = "";
    str member        = "";
    str path          = "";
    str pathNamespace = "";
    str destination   = "";
    List<str> args    = [];

    // rule is the match rule's text, as AddMatch takes it:
    // type='signal',interface='org.example.Foo',member='Changed'.
    fn rule(view self) : str {
        var b = StrBuf.new();
        ruleKey(ref b, "type", self.kind);
        ruleKey(ref b, "sender", self.sender);
        ruleKey(ref b, "interface", self.iface);
        ruleKey(ref b, "member", self.member);
        ruleKey(ref b, "path", self.path);
        ruleKey(ref b, "path_namespace", self.pathNamespace);
        ruleKey(ref b, "destination", self.destination);
        var i = 0;
        for a in self.args {
            ruleKey(ref b, "arg{i}", a);
            i += 1;
        }
        ref b.take()
    }

    // matches applies the rule to a message here. A well-known sender
    // name is not compared, since messages carry the sender's unique name.
    fn matches(view self, view Message m) : bool {
        if self.kind != "" && self.kind != kindRuleName(m.kind) { return false; }
        if self.sender != "" && self.sender.startsWith(":") && self.sender != m.sender { return false; }
        if self.iface != "" && self.iface != m.iface { return false; }
        if self.member != "" && self.member != m.member { return false; }
        if self.path != "" && self.path != m.path { return false; }
        if self.pathNamespace != "" {
            let ns = self.pathNamespace;
            let under = m.path == ns || ns == "/" || (m.path.startsWith(ns) && m.path.len > ns.len && m.path.byteAt(ns.len) == 47);
            if !under { return false; }
        }
        if self.destination != "" && self.destination != m.destination { return false; }
        var i = 0;
        for a in self.args {
            if i >= m.body.len { return false; }
            let s = m.body[i].asStr();
            if s == null || s != a { return false; }
            i += 1;
        }
        true
    }
}

fn kindRuleName(MessageType k) : str {
    match k {
        MethodCall => "method_call",
        MethodReturn => "method_return",
        Error => "error",
        Signal => "signal",
    }
}

// ruleKey writes key='value', quoting a ' in value as '\''.
fn ruleKey(ref StrBuf b, str key, view str value) {
    if value == "" { return; }
    if b.len() > 0 { ref b.writeByte(44); }
    ref b.write(key);
    ref b.write("='");
    ref b.write(value.replace("'", r"'\''"));
    ref b.writeByte(39);
}
