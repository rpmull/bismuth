// Channels (RFC 4254 sections 5 and 6): opening and closing, data with
// window flow control, extended data (stderr), channel requests and their
// replies, and the global requests beside them.
//
// Each side advertises a window: how many data bytes the other may still
// send. A channel here offers 4 MiB and tops it up once the application
// has read 1 MiB of it, so a reader that stops reading stops the sender
// rather than filling memory.

import std.net;

const CH_FREE = 0;
const CH_OPENING = 1;
const CH_OPEN = 2;
const CH_FAILED = 3;

const LOCAL_WINDOW = 4194304;
const LOCAL_MAX_PACKET = 32768;
const WINDOW_ADJUST_AT = 1048576;
const MAX_DATA = 32768;          // the largest data packet this side sends
const MAX_CHANNELS = 1024;       // open at once on one connection

// ChanState is one channel's state, under the connection's sync.
struct ChanState {
    int state = CH_FREE;
    int remote = 0;
    str kind = "";
    int handles = 0;
    int failReason = 0;
    str failMessage = "";
    int rwin = 0;            // bytes we may still send
    int rmax = 0;            // the peer's largest packet
    int lwin = 0;            // bytes the peer may still send
    int consumed = 0;        // read since the last window adjust
    ByteQueue out = ByteQueue.new();
    ByteQueue err = ByteQueue.new();
    bool eofIn = false;
    bool closeIn = false;
    bool eofOut = false;
    bool closeOut = false;
    bool hasExit = false;
    int exitStatus = -1;
    str exitSignal = "";
    str exitMessage = "";
    int reqIssued = 0;
    List<bool> replies = [];
    int readTimeoutNs = 0;
    // what the client asked of a server's session channel
    bool pty = false;
    str term = "";
    int cols = 0;
    int rows = 0;
    int pxWidth = 0;
    int pxHeight = 0;
    List<u8> modes = [];
    List<str> envNames = [];
    List<str> envValues = [];
    List<str> signals = [];
    int resizes = 0;
    str mode = "";
    str command = "";
    bool started = false;
    // the terminal's size when the session's request was accepted: what
    // its handler's Session says, whatever window changes came before the
    // handler ran (those are Resize events)
    int startCols = 0;
    int startRows = 0;
    int startPxWidth = 0;
    int startPxHeight = 0;
    // what Channel.next hands out, in arrival order: recorded from the
    // start (evOn) until a channel nobody calls next on has EV_MAX of
    // them, after which its first next rebuilds them from the state
    List<ChanEv> evs = [];
    bool evOn = true;
    bool evUsed = false;
}

// ChanEv is a recorded channel event (EV_*): n bytes of DATA or STDERR
// (consecutive ones merged), EOF, EXIT, RESIZE (a, b, c, d: cols, rows,
// pixel width and height), SIGNAL (s) or CLOSED.
struct ChanEv {
    int kind;
    int n = 0;
    int a = 0;
    int b = 0;
    int c = 0;
    int d = 0;
    str s = "";
}

const EV_DATA = 1;
const EV_STDERR = 2;
const EV_EOF = 3;
const EV_EXIT = 4;
const EV_RESIZE = 5;
const EV_SIGNAL = 6;
const EV_CLOSED = 7;
const EV_MAX = 256;

// pushEv records an event for Channel.next (sync held).
fn pushEv(ref ChanState ch, ChanEv e) {
    if !ch.evOn { return; }
    if (e.kind == EV_DATA || e.kind == EV_STDERR) && ch.evs.len() > 0 && ch.evs[ch.evs.len() - 1].kind == e.kind {
        ch.evs[ch.evs.len() - 1].n += e.n;
        return;
    }
    ref ch.evs.push(e);
    if !ch.evUsed && ch.evs.len() > EV_MAX {
        // a channel read with read and friends: stop recording
        ch.evOn = false;
        ref ch.evs.clear();
    }
}

// rebuildEvs makes the events of a channel that stopped recording them
// from its state (sync held): its buffered output, then stderr, EOF, the
// exit status, the signals not taken and the close.
fn rebuildEvs(ref ChanState ch) {
    ref ch.evs.clear();
    ch.evOn = true;
    if ch.out.len() > 0 { ref ch.evs.push(ChanEv { kind: EV_DATA, n: ch.out.len() }); }
    if ch.err.len() > 0 { ref ch.evs.push(ChanEv { kind: EV_STDERR, n: ch.err.len() }); }
    if ch.eofIn && !ch.closeIn { ref ch.evs.push(ChanEv { kind: EV_EOF }); }
    if ch.hasExit { ref ch.evs.push(ChanEv { kind: EV_EXIT }); }
    for s in ch.signals { ref ch.evs.push(ChanEv { kind: EV_SIGNAL, s: s }); }
    if ch.closeIn { ref ch.evs.push(ChanEv { kind: EV_CLOSED }); }
}

// ChannelEvent is what happened on a channel next, as Channel.next hands
// it out in the order it happened: n bytes of output (Data) or error
// output (Stderr) appended to the caller's buffer, the peer's EOF (it
// sends no more data; the channel stays open), the exit status or signal
// a server's command ended with, a client's window change (cols, rows
// and pixel size) or signal on a server's session, and the peer's close
// (nothing more comes; next keeps returning Closed).
enum ChannelEvent {
    Data(int n),
    Stderr(int n),
    Eof,
    Exit(ExitStatus status),
    Resize(int cols, int rows, int pxWidth, int pxHeight),
    Signal(str name),
    Closed,
}

// ExitStatus is how a remote command ended: its exit status, or the
// signal that ended it (status -1 then).
struct ExitStatus {
    int status = -1;
    str signal = "";
    str message = "";

    fn success(view self) : bool { self.status == 0 && self.signal.isEmpty() }
}

// allocChannel takes a free slot (sync held).
fn allocChannel(*Core c, view str kind, int state) : int unsafe {
    var id = -1;
    for i in 0..c[0].chans.len() {
        if c[0].chans[i].state == CH_FREE {
            id = i;
            break;
        }
    }
    let st = ChanState { state: state, kind: kind, handles: 1, lwin: LOCAL_WINDOW };
    if id < 0 {
        ref c[0].chans.push(st);
        let q = mem.alloc<WaitQ>(1);
        mem.write(q, 0, WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() });
        ref c[0].chanQ.push(q);
        return c[0].chans.len() - 1;
    }
    c[0].chans[id] = st;
    id
}

// maybeFree releases a slot once both sides closed and no handle is
// left (sync held).
fn maybeFree(*Core c, int id) unsafe {
    let ch = c[0].chans.slot(id);
    if ch[0].handles <= 0 && ((ch[0].closeIn && ch[0].closeOut) || ch[0].state == CH_FAILED) {
        c[0].chans[id] = ChanState {};
    }
}

// chanOf checks a channel number the peer sent (sync held).
fn validChan(*Core c, int id) : bool unsafe { id >= 0 && id < c[0].chans.len() && c[0].chans[id].state != CH_FREE }

// openChannel opens a channel of a kind with type-specific data and
// waits for the peer's answer; the id comes with one handle.
fn openChannel(*Core c, view str kind, view List<u8> extra, int deadline) : int ! SshError unsafe {
    core.syncLock(c[0].sync);
    if c[0].dead {
        let e = c[0].failure;
        core.syncUnlock(c[0].sync);
        return e;
    }
    let id = allocChannel(c, kind, CH_OPENING);
    core.syncUnlock(c[0].sync);
    var w = Writer.msg(MSG_CHANNEL_OPEN);
    ref w.text(kind);
    ref w.uint32(id);
    ref w.uint32(LOCAL_WINDOW);
    ref w.uint32(LOCAL_MAX_PACKET);
    ref w.raw(extra);
    match send(c, w) {
        Ok(v) => {},
        Err(e) => {
            core.syncLock(c[0].sync);
            c[0].chans[id] = ChanState {};
            core.syncUnlock(c[0].sync);
            return e;
        },
    }
    core.syncLock(c[0].sync);
    while c[0].chans[id].state == CH_OPENING {
        match waitChan(c, id, deadline) {
            Ok(v) => {},
            Err(e) => {
                // abandoned: a late confirmation closes the channel, a
                // late failure frees it
                c[0].chans[id].handles = 0;
                core.syncUnlock(c[0].sync);
                return e;
            },
        }
    }
    if c[0].chans[id].state == CH_FAILED {
        let e = SshError.OpenFailed(c[0].chans[id].failReason, c[0].chans[id].failMessage);
        c[0].chans[id] = ChanState {};
        core.syncUnlock(c[0].sync);
        return e;
    }
    core.syncUnlock(c[0].sync);
    id
}

// Channel is a handle to an open channel. Copies share it; the channel
// closes when the last copy goes away (or on close()).
struct Channel {
    priv *Core c;
    priv int id;

    fn clone(view self) : Channel unsafe {
        coreRetain(self.c);
        core.syncLock(self.c[0].sync);
        self.c[0].chans[self.id].handles += 1;
        core.syncUnlock(self.c[0].sync);
        Channel { c: self.c, id: self.id }
    }

    fn drop(ref self) unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        ch[0].handles -= 1;
        let last = ch[0].handles <= 0;
        let mustClose = last && !ch[0].closeOut && ch[0].state == CH_OPEN && !self.c[0].dead;
        if mustClose { ch[0].closeOut = true; }
        let remote = ch[0].remote;
        maybeFree(self.c, self.id);
        core.syncUnlock(self.c[0].sync);
        if mustClose {
            var w = Writer.msg(MSG_CHANNEL_CLOSE);
            ref w.uint32(remote);
            let ignored = send(self.c, w);
        }
        coreRelease(self.c);
    }
}

fn channelOf(*Core c, int id) : Channel unsafe {
    coreRetain(c);
    Channel { c: c, id: id }
}

impl Channel {
    // number is this side's channel number.
    fn number(view self) : int { self.id }

    // kind is the channel type ("session", "direct-tcpip", ...).
    fn kind(view self) : str unsafe {
        core.syncLock(self.c[0].sync);
        let k = self.c[0].chans[self.id].kind;
        core.syncUnlock(self.c[0].sync);
        k
    }

    // requestPty asks for a pseudo-terminal (RFC 4254 section 6.2);
    // modes are encoded terminal modes, empty for the defaults.
    async fn requestPty(view self, str term = "xterm-256color", int cols = 80, int rows = 24, int pxWidth = 0, int pxHeight = 0, List<u8> modes = []) : void ! SshError {
        var w = Writer.new();
        ref w.text(term);
        ref w.uint32(cols);
        ref w.uint32(rows);
        ref w.uint32(pxWidth);
        ref w.uint32(pxHeight);
        var m = modes;
        if m.len() == 0 { ref m.push(0); }   // TTY_OP_END
        ref w.string(m);
        self.request("pty-req", w, "pty-req")
    }

    // exec runs a command.
    async fn exec(view self, str command) : void ! SshError {
        var w = Writer.new();
        ref w.text(command);
        self.request("exec", w, "exec {command}")
    }

    // shell starts the user's login shell.
    async fn shell(view self) : void ! SshError { self.request("shell", Writer.new(), "shell") }

    // subsystem starts a subsystem such as "sftp".
    async fn subsystem(view self, str name) : void ! SshError {
        var w = Writer.new();
        ref w.text(name);
        self.request("subsystem", w, "subsystem {name}")
    }

    // setEnv passes an environment variable (servers usually take only
    // those their configuration allows).
    async fn setEnv(view self, str name, str value) : void ! SshError {
        var w = Writer.new();
        ref w.text(name);
        ref w.text(value);
        self.request("env", w, "env {name}")
    }

    // resize tells the terminal's new size (no answer comes).
    async fn resize(view self, int cols, int rows, int pxWidth = 0, int pxHeight = 0) : void ! SshError {
        var w = Writer.new();
        ref w.uint32(cols);
        ref w.uint32(rows);
        ref w.uint32(pxWidth);
        ref w.uint32(pxHeight);
        self.notify("window-change", w)
    }

    // signal sends a signal by name, without "SIG" ("INT", "TERM", ...).
    async fn signal(view self, str name) : void ! SshError {
        var w = Writer.new();
        ref w.text(name);
        self.notify("signal", w)
    }

    // read appends at most max bytes of output (stdout) to buf, waiting
    // until some arrive, and returns how many: 0 at the end.
    async fn read(view self, ref List<u8> buf, int max = 65536) : int ! SshError { self.readFrom(false, ref buf, max) }

    // readStderr is read for the error output (extended data type 1).
    async fn readStderr(view self, ref List<u8> buf, int max = 65536) : int ! SshError { self.readFrom(true, ref buf, max) }

    // readAny waits for output on either stream and appends what came:
    // false at the end of both.
    async fn readAny(view self, ref List<u8> out, ref List<u8> err, int max = 65536) : bool ! SshError unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        let deadline = c[0].chans[self.id].readTimeoutNs > 0 ? core.nowNanos() + c[0].chans[self.id].readTimeoutNs : 0;
        loop {
            let ch = c[0].chans.slot(self.id);
            if ch[0].out.len() > 0 || ch[0].err.len() > 0 { break; }
            if ch[0].eofIn || ch[0].closeIn {
                core.syncUnlock(c[0].sync);
                return false;
            }
            match waitChan(c, self.id, deadline) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        let a = takeBuffered(c, self.id, false, ref out, max);
        let b = takeBuffered(c, self.id, true, ref err, max);
        let adjust = windowAdjustDue(c, self.id, a + b);
        core.syncUnlock(c[0].sync);
        sendAdjust(c, adjust)?;
        true
    }

    // next waits, at most timeout (0.s: no limit), for what happens next on
    // the channel and returns it, in the order it happened (see
    // ChannelEvent): output and error output come as Data(n) and
    // Stderr(n), their bytes (at most max) appended to buf, then the
    // peer's EOF, the exit status, a client's window changes and signals
    // (on a server's session) and the peer's close, after which next
    // returns Closed again. It is the alternative to read, readStderr,
    // readAny, wait, takeSignal and resizes: mixing them takes bytes or
    // signals from under next. Events are recorded from the channel's
    // start; on a channel with many before its first next, that call
    // rebuilds them from the channel's state (output before error output).
    async fn next(view self, ref List<u8> buf, Duration timeout = 0.s, int max = 65536) : ChannelEvent ! SshError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        core.syncLock(c[0].sync);
        if !c[0].chans[self.id].evUsed {
            c[0].chans[self.id].evUsed = true;
            if !c[0].chans[self.id].evOn { rebuildEvs(ref c[0].chans[self.id]); }
        }
        loop {
            let ch = c[0].chans.slot(self.id);
            while ch[0].evs.len() > 0 {
                let e = ch[0].evs[0];
                if e.kind == EV_DATA || e.kind == EV_STDERR {
                    let stderr = e.kind == EV_STDERR;
                    let k = takeBuffered(c, self.id, stderr, ref buf, min(e.n, max));
                    // a read may have taken the bytes already: drop the record
                    if k == 0 || k >= e.n { ref ch[0].evs.remove(0); } else { ch[0].evs[0].n -= k; }
                    if k == 0 { continue; }
                    let adjust = windowAdjustDue(c, self.id, k);
                    core.syncUnlock(c[0].sync);
                    sendAdjust(c, adjust)?;
                    return if stderr { ChannelEvent.Stderr(k) } else { ChannelEvent.Data(k) };
                }
                ref ch[0].evs.remove(0);
                let ev = match e.kind {
                    EV_EOF => ChannelEvent.Eof,
                    EV_EXIT => ChannelEvent.Exit(exitOf(ref ch[0])),
                    EV_RESIZE => ChannelEvent.Resize(e.a, e.b, e.c, e.d),
                    EV_SIGNAL => ChannelEvent.Signal(e.s),
                    _ => ChannelEvent.Closed,
                };
                core.syncUnlock(c[0].sync);
                return ev;
            }
            if ch[0].closeIn {
                core.syncUnlock(c[0].sync);
                return ChannelEvent.Closed;
            }
            match waitChan(c, self.id, deadline) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
    }

    // readAll reads the output (stdout) to its end.
    async fn readAll(view self) : List<u8> ! SshError {
        var out = List<u8>();
        loop {
            let n = await self.read(ref out, 1048576)?;
            if n == 0 { return out; }
        }
    }

    // setReadTimeout limits each later read's wait (0.s: no limit).
    fn setReadTimeout(view self, Duration d) unsafe {
        core.syncLock(self.c[0].sync);
        self.c[0].chans[self.id].readTimeoutNs = d.nanos > 0 ? d.nanos : 0;
        core.syncUnlock(self.c[0].sync);
    }

    // write sends all of data, waiting while the peer's window is full.
    async fn write(view self, view List<u8> data) : void ! SshError unsafe { writeData(self.c, self.id, dataOf(data), data.len(), 0) }

    async fn writeText(view self, str s) : void ! SshError unsafe { writeData(self.c, self.id, s.cstr(), s.len(), 0) }

    // writeStderr sends data as extended data type 1 (a server's stderr).
    async fn writeStderr(view self, view List<u8> data) : void ! SshError unsafe { writeData(self.c, self.id, dataOf(data), data.len(), 1) }

    async fn writeStderrText(view self, str s) : void ! SshError unsafe { writeData(self.c, self.id, s.cstr(), s.len(), 1) }

    // eof tells the peer this side sends no more data.
    // The check and the send happen under wsync, so the reader's answer to
    // the peer's CLOSE (sent under wsync too) can never go out before it:
    // an EOF after our CLOSE is a message for a channel the peer freed.
    async fn eof(view self) : void ! SshError unsafe {
        let c = self.c;
        lockForSend(c)?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(self.id);
        let skip = ch[0].eofOut || ch[0].closeOut;
        ch[0].eofOut = true;
        let remote = ch[0].remote;
        // a write waiting for window on this channel gives up now
        notifyChan(c, self.id);
        core.syncUnlock(c[0].sync);
        if skip {
            wunlock(c);
            return;
        }
        var w = Writer.msg(MSG_CHANNEL_EOF);
        ref w.uint32(remote);
        let r = sendLockedWaiting(c, w.rawData(), w.len());
        let f = wdone(c);
        r?;
        f
    }

    // close closes the channel; the peer answers with its own close.
    async fn close(view self) : void ! SshError unsafe {
        let c = self.c;
        lockForSend(c)?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(self.id);
        let skip = ch[0].closeOut || ch[0].state != CH_OPEN;
        ch[0].closeOut = true;
        let remote = ch[0].remote;
        notifyChan(c, self.id);
        core.syncUnlock(c[0].sync);
        if skip {
            wunlock(c);
            return;
        }
        var w = Writer.msg(MSG_CHANNEL_CLOSE);
        ref w.uint32(remote);
        let r = sendLockedWaiting(c, w.rawData(), w.len());
        let f = wdone(c);
        r?;
        f
    }

    // exit ends a server's session: exit-status, then EOF and close.
    async fn exit(view self, int status) : void ! SshError {
        var w = Writer.new();
        ref w.uint32(status);
        self.notify("exit-status", w)?;
        self.markExit();
        await self.eof()?;
        await self.close()
    }

    // exitSignal ends a server's session as killed by a signal.
    async fn exitSignal(view self, str name, bool coreDumped = false, str message = "") : void ! SshError {
        var w = Writer.new();
        ref w.text(name);
        ref w.boolean(coreDumped);
        ref w.text(message);
        ref w.text("");
        self.notify("exit-signal", w)?;
        self.markExit();
        await self.eof()?;
        await self.close()
    }

    // wait waits until the peer closes the channel and returns the exit
    // status it sent. Output not read by then stays readable; a command
    // that writes more than the window holds waits for it to be read.
    async fn wait(view self, Duration timeout = 0.s) : ExitStatus ! SshError unsafe {
        let c = self.c;
        let deadline = deadlineOf(timeout);
        core.syncLock(c[0].sync);
        while !c[0].chans[self.id].closeIn {
            match waitChan(c, self.id, deadline) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        let st = exitOf(ref c[0].chans[self.id]);
        core.syncUnlock(c[0].sync);
        st
    }

    // exitStatus is the exit status, once the peer has sent it.
    fn exitStatus(view self) : ExitStatus? unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        let has = ch[0].hasExit;
        let st = exitOf(ref ch[0]);
        core.syncUnlock(self.c[0].sync);
        if !has { return null; }
        st
    }

    // isEof reports whether the peer has sent EOF (or closed).
    fn isEof(view self) : bool unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        let r = ch[0].eofIn || ch[0].closeIn;
        core.syncUnlock(self.c[0].sync);
        r
    }

    // isClosed reports whether either side has closed the channel.
    fn isClosed(view self) : bool unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        let r = ch[0].closeIn || ch[0].closeOut;
        core.syncUnlock(self.c[0].sync);
        r
    }

    // ptySize is the terminal size a server's client asked for, as
    // (cols, rows), updated by each window-change.
    fn ptySize(view self) : (int, int) unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        let r = (ch[0].cols, ch[0].rows);
        core.syncUnlock(self.c[0].sync);
        r
    }

    // resizes counts the window-change requests a server has received.
    fn resizes(view self) : int unsafe {
        core.syncLock(self.c[0].sync);
        let r = self.c[0].chans[self.id].resizes;
        core.syncUnlock(self.c[0].sync);
        r
    }

    // takeSignal returns the oldest signal a server's client sent, if any.
    fn takeSignal(view self) : str? unsafe {
        core.syncLock(self.c[0].sync);
        let ch = self.c[0].chans.slot(self.id);
        var s = "";
        let has = ch[0].signals.len() > 0;
        if has { s = ref ch[0].signals.remove(0); }
        core.syncUnlock(self.c[0].sync);
        if !has { return null; }
        s
    }

    priv fn markExit(view self) unsafe {
        core.syncLock(self.c[0].sync);
        self.c[0].chans[self.id].hasExit = true;
        core.syncUnlock(self.c[0].sync);
    }

    priv fn readFrom(view self, bool stderr, ref List<u8> buf, int max) : int ! SshError unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        let deadline = c[0].chans[self.id].readTimeoutNs > 0 ? core.nowNanos() + c[0].chans[self.id].readTimeoutNs : 0;
        loop {
            let ch = c[0].chans.slot(self.id);
            if stderr ? ch[0].err.len() > 0 : ch[0].out.len() > 0 { break; }
            if ch[0].eofIn || ch[0].closeIn {
                core.syncUnlock(c[0].sync);
                return 0;
            }
            match waitChan(c, self.id, deadline) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        let k = takeBuffered(c, self.id, stderr, ref buf, max);
        let adjust = windowAdjustDue(c, self.id, k);
        core.syncUnlock(c[0].sync);
        sendAdjust(c, adjust)?;
        k
    }

    // request sends a channel request with want-reply and waits for the
    // answer; a failure is SshError.Refused(what).
    priv fn request(view self, str kind, view Writer body, str what) : void ! SshError unsafe {
        let c = self.c;
        lockForSend(c)?;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(self.id);
        if ch[0].closeOut || ch[0].closeIn || ch[0].state != CH_OPEN {
            core.syncUnlock(c[0].sync);
            wunlock(c);
            return SshError.Closed;
        }
        let ticket = ch[0].reqIssued;
        ch[0].reqIssued += 1;
        let remote = ch[0].remote;
        core.syncUnlock(c[0].sync);
        var w = Writer.msg(MSG_CHANNEL_REQUEST);
        ref w.uint32(remote);
        ref w.text(kind);
        ref w.boolean(true);
        ref w.rawPtr(body.rawData(), body.len());
        let r = writePacketLocked(c, w.rawData(), w.len());
        let f = wdone(c);
        r?;
        f?;
        core.syncLock(c[0].sync);
        loop {
            let ch2 = c[0].chans.slot(self.id);
            if ch2[0].replies.len() > ticket { break; }
            if ch2[0].closeIn {
                core.syncUnlock(c[0].sync);
                return SshError.Closed;
            }
            match waitChan(c, self.id, 0) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        let ok = c[0].chans[self.id].replies[ticket];
        core.syncUnlock(c[0].sync);
        if !ok { return SshError.Refused(what); }
    }

    // notify sends a channel request without want-reply.
    priv fn notify(view self, str kind, view Writer body) : void ! SshError unsafe {
        let c = self.c;
        core.syncLock(c[0].sync);
        let ch = c[0].chans.slot(self.id);
        let closed = ch[0].closeOut || ch[0].state != CH_OPEN;
        let remote = ch[0].remote;
        core.syncUnlock(c[0].sync);
        if closed { return SshError.Closed; }
        var w = Writer.msg(MSG_CHANNEL_REQUEST);
        ref w.uint32(remote);
        ref w.text(kind);
        ref w.boolean(false);
        ref w.rawPtr(body.rawData(), body.len());
        send(c, w)
    }
}

fn exitOf(ref ChanState ch) : ExitStatus { ExitStatus { status: ch.exitStatus, signal: ch.exitSignal, message: ch.exitMessage } }

// takeBuffered moves up to max buffered bytes of a stream to dst (sync
// held) and returns how many.
fn takeBuffered(*Core c, int id, bool stderr, ref List<u8> dst, int max) : int unsafe {
    let ch = c[0].chans.slot(id);
    if stderr { return ref ch[0].err.takeInto(ref dst, max); }
    ref ch[0].out.takeInto(ref dst, max)
}

// windowAdjust is the WINDOW_ADJUST message due after reading k more bytes
// (sync held), or null.
fn windowAdjustDue(*Core c, int id, int k) : Writer? unsafe {
    let ch = c[0].chans.slot(id);
    ch[0].consumed += k;
    if ch[0].consumed < WINDOW_ADJUST_AT || ch[0].closeIn || ch[0].closeOut { return null; }
    let add = ch[0].consumed;
    ch[0].consumed = 0;
    ch[0].lwin += add;
    var w = Writer.msg(MSG_CHANNEL_WINDOW_ADJUST);
    ref w.uint32(ch[0].remote);
    ref w.uint32(add);
    w
}

fn sendAdjust(*Core c, view Writer? w) : void ! SshError unsafe {
    if w == null { return; }
    send(c, w)
}

// writeData sends n bytes at p as data (ext 0) or extended data type ext,
// in packets the peer's window and packet size allow.
fn writeData(*Core c, int id, *u8 p, int n, int ext) : void ! SshError unsafe {
    var off = 0;
    while off < n {
        core.syncLock(c[0].sync);
        var k = 0;
        var remote = 0;
        loop {
            let ch = c[0].chans.slot(id);
            if ch[0].closeOut || ch[0].closeIn || ch[0].eofOut || ch[0].state != CH_OPEN {
                core.syncUnlock(c[0].sync);
                return SshError.Closed;
            }
            if ch[0].rwin > 0 {
                k = n - off;
                if k > ch[0].rwin { k = ch[0].rwin; }
                if k > ch[0].rmax { k = ch[0].rmax; }
                if k > MAX_DATA { k = MAX_DATA; }
                ch[0].rwin -= k;
                remote = ch[0].remote;
                break;
            }
            match waitChan(c, id, 0) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            }
        }
        core.syncUnlock(c[0].sync);
        var w = Writer.withCapacity(k + 16);
        if ext == 0 {
            ref w.byte(MSG_CHANNEL_DATA);
            ref w.uint32(remote);
        } else {
            ref w.byte(MSG_CHANNEL_EXTENDED_DATA);
            ref w.uint32(remote);
            ref w.uint32(ext);
        }
        ref w.stringPtr(mem.offset(p, off), k);
        // re-check under wsync: a CLOSE that went out (ours, or the
        // reader's answer to the peer's) while this packet was built must
        // not be followed by data for the channel the peer freed.
        lockForSend(c)?;
        core.syncLock(c[0].sync);
        let gone = c[0].chans[id].closeOut || c[0].chans[id].eofOut;
        core.syncUnlock(c[0].sync);
        if gone {
            wunlock(c);
            return SshError.Closed;
        }
        let r = sendLockedWaiting(c, w.rawData(), w.len());
        let f = wdone(c);
        r?;
        f?;
        off += k;
    }
}

// ---------------------------------------------------------------- the reader's side

// onChannelMessage handles messages 91 to 100 (sync not held).
fn onChannelMessage(*Core c, int t, ref Reader r) : void ! SshError unsafe {
    let id = ref r.uint32()?;
    core.syncLock(c[0].sync);
    if !validChan(c, id) {
        core.syncUnlock(c[0].sync);
        // a window adjust the peer sent while our close was on its way
        // (its reader adjusts after a read, outside its lock): the channel
        // is gone, so it changes nothing. OpenSSH ignores these too.
        if t == MSG_CHANNEL_WINDOW_ADJUST { return; }
        return SshError.Protocol("message {t} for unknown channel {id}");
    }
    let ch = c[0].chans.slot(id);
    if t == MSG_CHANNEL_OPEN_CONFIRMATION {
        let sender = ref r.uint32();
        let win = ref r.uint32();
        let maxp = ref r.uint32();
        if sender.isErr() || win.isErr() || maxp.isErr() || ch[0].state != CH_OPENING {
            core.syncUnlock(c[0].sync);
            return SshError.Protocol("bad channel open confirmation");
        }
        ch[0].remote = sender.unwrap();
        ch[0].rwin = win.unwrap();
        ch[0].rmax = max(maxp.unwrap(), 1);
        ch[0].state = CH_OPEN;
        let abandoned = ch[0].handles <= 0;
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        if abandoned {
            // the opener gave up waiting: close what it no longer wants
            core.syncLock(c[0].sync);
            c[0].chans[id].closeOut = true;
            let rem = c[0].chans[id].remote;
            core.syncUnlock(c[0].sync);
            var w = Writer.msg(MSG_CHANNEL_CLOSE);
            ref w.uint32(rem);
            return sendFromReader(c, w);
        }
        return;
    }
    if t == MSG_CHANNEL_OPEN_FAILURE {
        let reason = ref r.uint32();
        let msg = ref r.text();
        if ch[0].state != CH_OPENING {
            core.syncUnlock(c[0].sync);
            return SshError.Protocol("unexpected channel open failure");
        }
        ch[0].failReason = reason.or(0);
        ch[0].failMessage = msg.or("");
        ch[0].state = CH_FAILED;
        maybeFree(c, id);
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return;
    }
    if ch[0].state != CH_OPEN {
        core.syncUnlock(c[0].sync);
        return SshError.Protocol("message {t} for channel {id}, which is not open");
    }
    if t == MSG_CHANNEL_WINDOW_ADJUST {
        let add = ref r.uint32();
        if add.isOk() {
            ch[0].rwin += add.unwrap();
            if ch[0].rwin > 0xffffffff { ch[0].rwin = 0xffffffff; }
        }
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return;
    }
    if t == MSG_CHANNEL_DATA || t == MSG_CHANNEL_EXTENDED_DATA {
        var code = 0;
        if t == MSG_CHANNEL_EXTENDED_DATA {
            code = match ref r.uint32() {
                Ok(v) => v,
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return e;
                },
            };
        }
        let sp = match ref r.stringPtr() {
            Ok(v) => v,
            Err(e) => {
                core.syncUnlock(c[0].sync);
                return e;
            },
        };
        let (p, n) = sp;
        if n > ch[0].lwin {
            core.syncUnlock(c[0].sync);
            return SshError.Protocol("channel {id}: {n} bytes of data with {ch[0].lwin} left in its window");
        }
        ch[0].lwin -= n;
        if !ch[0].closeOut {
            if t == MSG_CHANNEL_DATA {
                ref ch[0].out.push(p, n);
                if n > 0 { pushEv(ref ch[0], ChanEv { kind: EV_DATA, n: n }); }
            } else if code == 1 {
                ref ch[0].err.push(p, n);
                if n > 0 { pushEv(ref ch[0], ChanEv { kind: EV_STDERR, n: n }); }
            } else {
                ch[0].consumed += n;
            }
        }
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return;
    }
    if t == MSG_CHANNEL_EOF {
        if !ch[0].eofIn { pushEv(ref ch[0], ChanEv { kind: EV_EOF }); }
        ch[0].eofIn = true;
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return;
    }
    if t == MSG_CHANNEL_CLOSE {
        if !ch[0].closeIn { pushEv(ref ch[0], ChanEv { kind: EV_CLOSED }); }
        ch[0].eofIn = true;
        ch[0].closeIn = true;
        let answer = !ch[0].closeOut;
        ch[0].closeOut = true;
        let remote = ch[0].remote;
        maybeFree(c, id);
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        if answer {
            var w = Writer.msg(MSG_CHANNEL_CLOSE);
            ref w.uint32(remote);
            return sendFromReader(c, w);
        }
        return;
    }
    if t == MSG_CHANNEL_SUCCESS || t == MSG_CHANNEL_FAILURE {
        ref ch[0].replies.push(t == MSG_CHANNEL_SUCCESS);
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return;
    }
    // MSG_CHANNEL_REQUEST
    let remote = ch[0].remote;
    core.syncUnlock(c[0].sync);
    let kind = ref r.text()?;
    let want = ref r.boolean()?;
    if c[0].server { return serverChannelRequest(c, id, kind, want, remote, ref r); }
    let ok = clientChannelRequest(c, id, kind, ref r)?;
    if want { replyChannelRequest(c, remote, ok)?; }
}

// replyChannelRequest answers a want-reply channel request.
fn replyChannelRequest(*Core c, int remote, bool ok) : void ! SshError unsafe {
    var w = Writer.msg(ok ? MSG_CHANNEL_SUCCESS : MSG_CHANNEL_FAILURE);
    ref w.uint32(remote);
    sendFromReader(c, w)
}

// clientChannelRequest handles what a server asks on a client's channel.
fn clientChannelRequest(*Core c, int id, view str kind, ref Reader r) : bool ! SshError unsafe {
    if kind == "exit-status" {
        let st = ref r.uint32()?;
        core.syncLock(c[0].sync);
        c[0].chans[id].hasExit = true;
        c[0].chans[id].exitStatus = st;
        pushEv(ref c[0].chans[id], ChanEv { kind: EV_EXIT });
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return true;
    }
    if kind == "exit-signal" {
        let name = ref r.text()?;
        ref r.boolean()?;
        let mt = ref r.text();
        let msg = mt.or("");
        core.syncLock(c[0].sync);
        c[0].chans[id].hasExit = true;
        c[0].chans[id].exitStatus = -1;
        c[0].chans[id].exitSignal = name;
        c[0].chans[id].exitMessage = msg;
        pushEv(ref c[0].chans[id], ChanEv { kind: EV_EXIT });
        notifyChan(c, id);
        core.syncUnlock(c[0].sync);
        return true;
    }
    // keepalive@openssh.com and anything else
    false
}

// onGlobalReply matches a reply with the oldest global request waiting.
fn onGlobalReply(*Core c, bool ok, ref Reader r) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    if c[0].globalPending.len() == 0 {
        core.syncUnlock(c[0].sync);
        return SshError.Protocol("a global request reply nobody asked for");
    }
    let kind = ref c[0].globalPending.remove(0);
    if kind == 0 { ref c[0].globalReplies.push(GlobalReply { ok: ok, data: ref r.rest() }); }
    c[0].keepaliveMisses = 0;
    notifyConn(c);
    core.syncUnlock(c[0].sync);
}

// globalRequest sends a global request with want-reply and waits for its
// answer.
fn globalRequest(*Core c, view Writer body, int deadline) : GlobalReply ! SshError unsafe {
    lockForSend(c)?;
    core.syncLock(c[0].sync);
    var ticket = 0;
    for k in c[0].globalPending { if k == 0 { ticket += 1; } }
    let base = c[0].globalReplies.len();
    ref c[0].globalPending.push(0);
    core.syncUnlock(c[0].sync);
    let r = writePacketLocked(c, body.rawData(), body.len());
    let f = wdone(c);
    r?;
    f?;
    core.syncLock(c[0].sync);
    while c[0].globalReplies.len() <= base + ticket {
        match waitConn(c, deadline) {
            Ok(v) => {},
            Err(e) => {
                core.syncUnlock(c[0].sync);
                return e;
            },
        }
    }
    let rep = c[0].globalReplies[base + ticket];
    core.syncUnlock(c[0].sync);
    rep
}

// onGlobalRequest handles the peer's global requests.
fn onGlobalRequest(*Core c, ref Reader r) : void ! SshError unsafe {
    let name = ref r.text()?;
    let want = ref r.boolean()?;
    var reply = Writer.msg(MSG_REQUEST_FAILURE);
    if c[0].server {
        reply = serverGlobalRequest(c, name, ref r)?;
    }
    if want { sendFromReader(c, reply)?; }
}

// onChannelOpen handles a channel the peer opens.
fn onChannelOpen(*Core c, ref Reader r) : void ! SshError unsafe {
    let kind = ref r.text()?;
    let sender = ref r.uint32()?;
    let win = ref r.uint32()?;
    let maxp = ref r.uint32()?;
    let refused = channelsFull(c) ? OPEN_RESOURCE_SHORTAGE : c[0].server ? serverChannelOpen(c, kind, sender, win, maxp, ref r)? : clientChannelOpen(c, kind, sender, win, maxp, ref r)?;
    if refused != 0 {
        var w = Writer.msg(MSG_CHANNEL_OPEN_FAILURE);
        ref w.uint32(sender);
        ref w.uint32(refused);
        ref w.text(refused == OPEN_UNKNOWN_CHANNEL_TYPE ? "unknown channel type {kind}" : "refused");
        ref w.text("");
        sendFromReader(c, w)?;
    }
}

// channelsFull reports whether the peer has as many channels open as it
// may (sync not held).
fn channelsFull(*Core c) : bool unsafe {
    core.syncLock(c[0].sync);
    var n = 0;
    for i in 0..c[0].chans.len() { if c[0].chans[i].state != CH_FREE { n += 1; } }
    core.syncUnlock(c[0].sync);
    n >= MAX_CHANNELS
}

// acceptChannel makes a channel the peer opened (sync not held) and
// confirms it; the id comes with one handle.
fn acceptChannel(*Core c, view str kind, int sender, int win, int maxp, bool confirm) : int ! SshError unsafe {
    core.syncLock(c[0].sync);
    let id = allocChannel(c, kind, CH_OPEN);
    let ch = c[0].chans.slot(id);
    ch[0].remote = sender;
    ch[0].rwin = win;
    ch[0].rmax = max(maxp, 1);
    core.syncUnlock(c[0].sync);
    if confirm { confirmChannel(c, id, true)?; }
    id
}

// confirmChannel sends OPEN_CONFIRMATION for a channel the peer opened.
fn confirmChannel(*Core c, int id, bool fromReader) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    let remote = c[0].chans[id].remote;
    core.syncUnlock(c[0].sync);
    var w = Writer.msg(MSG_CHANNEL_OPEN_CONFIRMATION);
    ref w.uint32(remote);
    ref w.uint32(id);
    ref w.uint32(LOCAL_WINDOW);
    ref w.uint32(LOCAL_MAX_PACKET);
    if fromReader { return sendFromReader(c, w); }
    send(c, w)
}

// refuseChannel answers OPEN_FAILURE for a channel accepted but not
// confirmed, and frees it.
fn refuseChannel(*Core c, int id, int reason, str why) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    let remote = c[0].chans[id].remote;
    c[0].chans[id] = ChanState {};
    core.syncUnlock(c[0].sync);
    var w = Writer.msg(MSG_CHANNEL_OPEN_FAILURE);
    ref w.uint32(remote);
    ref w.uint32(reason);
    ref w.text(why);
    ref w.text("");
    send(c, w)
}

// pump copies a channel and a TCP stream into each other until both ends
// finish, then closes both.
async fn pump(Channel ch, net.Stream s) {
    let back = spawn pumpToChannel(ch, s);
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = match await ch.read(ref buf, 65536) {
            Ok(k) => k,
            Err(e) => 0,
        };
        if n == 0 { break; }
        match await s.writeAll(buf) {
            Ok(v) => {},
            Err(e) => { break; },
        }
    }
    let ignored = s.shutdown(net.Shutdown.Write);
    // the peer's data has ended; the other direction goes on until the
    // local end finishes or the peer closes the channel
    if !back.done() && !ch.isClosed() {
        let closed = spawn waitClosed(ch);
        let ignored = await race(back, closed);
        closed.cancel();
        await closed;
    }
    back.cancel();
    await back;
    let ignored2 = await ch.close();
    s.close();
}

// waitClosed waits until the peer closes the channel or the connection
// ends.
async fn waitClosed(Channel ch) { let ignored = await ch.wait(); }

async fn pumpToChannel(Channel ch, net.Stream s) {
    var buf = List<u8>();
    loop {
        ref buf.clear();
        let n = match await s.read(ref buf, 65536) {
            Ok(k) => k,
            Err(e) => 0,
        };
        if n == 0 { break; }
        match await ch.write(buf) {
            Ok(v) => {},
            Err(e) => { return; },
        }
    }
    let ignored = await ch.eof();
}
