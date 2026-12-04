// The connection's shared state (Core), the binary packet protocol
// (RFC 4253 section 6), version exchange and the key exchange state
// machine, client and server alike.
//
// One reader per connection reads every packet and acts on it: a task
// started by connect on clients, the serveConn call itself on servers.
// Writers are any task: a packet goes out whole under wsync, a task lock
// (wlock, wunlock): a task that finds it held parks instead of blocking
// its thread, and the holder may wait on the socket while it writes.
// Between our KEXINIT and our NEWKEYS only key exchange packets may go
// out, so other writers wait on kexQ; the reader never waits there, it
// queues what it has to send (deferred) and the queue goes out right
// after NEWKEYS. Lock order: wsync before sync, never the other way (sync
// is a thread lock, so nothing parks while holding it).
// A packet is sealed under wsync into out, in sequence order, and written
// to the socket after wsync is let go, under fl: a writer writes out what
// is there itself (wdone) before it returns, and what the reader seals is
// written by the connection's sender task (wkick). So wsync is never held
// across a socket write, and the reader never waits on the socket or on a
// writer: it keeps reading while both directions' buffers are full (a
// writer stuck on a peer whose reader waited on its own writers deadlocked
// both ends, #651).
// Every wait parks the task on a wait queue (guarded by sync) and the
// reader wakes it, so a waiting task costs no thread: a wait on one
// channel's state (data, window, EOF, close, a reply) on that channel's
// own queue (waitChan), so a packet wakes only the waiters of the channel
// it is for; a wait on the whole connection (the first key exchange,
// authentication, global requests, forwarded connections) on connQ
// (waitConn); a writer waiting out a key exchange on kexQ (waitKexSent).

import std.crypto;
import std.net;

const MAX_PACKET = 262144;           // largest packet accepted (RFC 4253 asks for 35000)
const VERSION = "SSH-2.0-Bismuth_1.0";
const REKEY_BYTES = 1073741824;      // 1 GiB each way
const REKEY_PACKETS = 268435456;     // 2^28
const REKEY_NANOS = 3600000000000;   // an hour

// Core is one connection, shared by its Client or server connection and
// every Channel on it.
struct Core {
    int refs;
    Sync sync;
    TaskLock wsync;         // the sending side (wlock, wunlock)
    net.Stream stream;
    bool server;
    str localVersion;
    str remoteVersion;
    Algorithms algs;
    str host;
    int port;
    fn(str, int, PublicKey) : bool hostCheck;
    ServerConfig scfg;
    int keepaliveNs;
    int keepaliveMax;
    int rekeyBytes;
    int rekeyNs;

    // sending, under wsync
    PacketCipher tx;
    int txSeq;
    int txBytes;
    int txPackets;
    int writing;            // 1 while out is being written (atomic)
    bool kexSending;        // our KEXINIT is out, our NEWKEYS is not
    bool kexActive;         // a key exchange has started and not finished
    List<u8> ourKexInit;
    List<List<u8>> deferred;
    crypto.ChaCha20 padRng;

    // receiving, the reader's alone
    PacketCipher rx;
    int rxSeq;
    int rxBytes;
    int rxPackets;
    int rxTotal;
    ByteQueue inb;
    PacketCipher rxNext;
    bool rxNextReady;

    // key exchange, the reader's
    List<u8> peerKexInit;
    Negotiated alg;
    Ephemeral eph;
    bool ignoreNext;
    bool strict;
    bool firstKexDone;      // under sync: connect waits for it
    int kexCount;
    int lastKex;
    List<u8> sessionId;
    List<u8> hostKeyBlob;   // the server's host key, once accepted
    bool extInfoWanted;     // server: the client sent ext-info-c

    // authentication, under sync
    List<List<u8>> authInbox;   // client: userauth replies for the waiting call
    bool serviceAccepted;
    bool authed;
    str user;
    str banner;
    List<str> serverSigAlgs;
    bool gotExtInfo;
    int authAttempts;
    str kbdUser;               // server: keyboard-interactive in progress

    // connection protocol, under sync
    List<ChanState> chans;
    List<*WaitQ> chanQ;         // per channel slot: the tasks waiting on it (waitChan)
    WaitQ connQ;                // tasks waiting on the whole connection (waitConn)
    WaitQ kexQ;                 // writers waiting for our NEWKEYS (waitKexSent)
    List<int> globalPending;    // our want-reply global requests: 0 the caller's, 1 a keepalive
    List<GlobalReply> globalReplies;
    List<Incoming> incoming;    // client: forwarded-tcpip channels to accept
    List<ForwardSpec> forwards; // client: remote forwards asked for; server: listeners
    int keepaliveMisses;

    // the socket's sending side: out under sync, written under fl
    List<u8> out;               // sealed packets not yet written, in order
    int sealedEnd;              // bytes sealed into out so far, in all
    int writtenEnd;             // of those, the bytes written to the socket
    TaskLock fl;                // held while out is written to the socket
    WaitQ outQ;                 // the sender task waits here for out

    // status, under sync
    bool dead;
    SshError failure;
    Task<void>? reader;
    List<Task<void>> tasks;
}

// GlobalReply is the answer to one of our global requests.
struct GlobalReply {
    bool ok;
    List<u8> data;
}

// Incoming is a channel the peer opened, waiting to be accepted.
struct Incoming {
    int id;
    str kind;
    str addr;
    int port;
    str originAddr;
    int originPort;
}

// ForwardSpec is a remote forward: asked for (client) or listening
// (server, where cancelling task, which serves the listener, ends it;
// joinTasks takes task out, so the Core never holds the last handle to a
// running serveForward, #688).
struct ForwardSpec {
    str addr;
    int port;
    Task<void>? task = null;
}

fn coreNew(net.Stream s, bool server) : *Core ! SshError unsafe {
    let seed = randomOr(44)?;
    let rng = match crypto.ChaCha20.new(seed.asSlice().sub(0, 32).toList(), seed.asSlice().sub(32, 44).toList()) {
        Ok(r) => r,
        Err(e) => { return SshError.Kex("cannot seed the padding generator"); },
    };
    let c = mem.alloc<Core>(1);
    mem.write(c, 0, Core {
        refs: 1, sync: core.syncNew(), wsync: TaskLock { lock: 0, locked: 0, waiters: emptyWaitQ() }, stream: s, server: server,
        localVersion: VERSION, remoteVersion: "", algs: Algorithms {}, host: "", port: 22,
        hostCheck: (str h, int p, PublicKey k) => false, scfg: ServerConfig.new([]),
        keepaliveNs: 0, keepaliveMax: 3, rekeyBytes: REKEY_BYTES, rekeyNs: REKEY_NANOS,
        tx: noCipher(), txSeq: 0, txBytes: 0, txPackets: 0, writing: 0, kexSending: false, kexActive: false,
        ourKexInit: List<u8>(), deferred: List<List<u8>>(), padRng: rng,
        rx: noCipher(), rxSeq: 0, rxBytes: 0, rxPackets: 0, rxTotal: 0, inb: ByteQueue.new(),
        rxNext: noCipher(), rxNextReady: false,
        peerKexInit: List<u8>(), alg: Negotiated {}, eph: Ephemeral {}, ignoreNext: false, strict: false,
        firstKexDone: false, kexCount: 0, lastKex: core.nowNanos(), sessionId: List<u8>(),
        hostKeyBlob: List<u8>(), extInfoWanted: false,
        authInbox: List<List<u8>>(), serviceAccepted: false, authed: false, user: "", banner: "",
        serverSigAlgs: List<str>(), gotExtInfo: false, authAttempts: 0, kbdUser: "",
        chans: List<ChanState>(), chanQ: List<*WaitQ>(), connQ: emptyWaitQ(), kexQ: emptyWaitQ(), globalPending: List<int>(), globalReplies: List<GlobalReply>(),
        incoming: List<Incoming>(), forwards: List<ForwardSpec>(), keepaliveMisses: 0,
        out: List<u8>(), sealedEnd: 0, writtenEnd: 0, fl: TaskLock { lock: 0, locked: 0, waiters: emptyWaitQ() }, outQ: emptyWaitQ(),
        dead: false, failure: SshError.Closed, reader: null, tasks: List<Task<void>>(),
    });
    c
}

fn emptyWaitQ() : WaitQ unsafe { WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() } }

// wlock takes the sending side's lock, parking the task while another
// holds it; wunlock lets it go.
fn wlock(*Core c) unsafe { core.taskLockAcquire(mem.addr(c[0].wsync)); }
fn wunlock(*Core c) unsafe { core.taskLockRelease(mem.addr(c[0].wsync)); }

// wdone lets wsync go and writes what is sealed to the socket, for a task
// other than the reader: it returns once its packets are written (by it
// or by whoever held the socket first), or with the connection's failure
// when they never will be.
fn wdone(*Core c) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    let mine = c[0].sealedEnd;
    core.syncUnlock(c[0].sync);
    wunlock(c);
    if core.taskCancelled() {
        // a write cut short would leave the stream torn: the sender
        // writes it instead
        core.syncLock(c[0].sync);
        let left = c[0].writtenEnd < mine;
        if left { waitqWakeAllAway(mem.addr(c[0].outQ), WAKE_OK); }
        core.syncUnlock(c[0].sync);
        return;
    }
    let r = flushOut(c);
    core.syncLock(c[0].sync);
    let written = c[0].writtenEnd >= mine;
    let e = c[0].failure;
    core.syncUnlock(c[0].sync);
    if written { return; }
    r?;
    e
}

// wkick lets wsync go and leaves what the reader sealed to the sender
// task, so the reader goes back to reading at once.
fn wkick(*Core c) unsafe {
    wunlock(c);
    core.syncLock(c[0].sync);
    let pending = c[0].out.len() > 0;
    if pending { waitqWakeAllAway(mem.addr(c[0].outQ), WAKE_OK); }
    core.syncUnlock(c[0].sync);
}

// flushOut writes out to the socket under fl, until it is empty. A write
// that fails ends the connection, under fl, so no one finds out empty
// and takes the bytes that went with it for written.
fn flushOut(*Core c) : void ! SshError unsafe {
    core.taskLockAcquire(mem.addr(c[0].fl));
    let r = flushHeld(c);
    core.taskLockRelease(mem.addr(c[0].fl));
    r
}

// flushHeld is flushOut with fl held. out is taken whole each time round,
// under fl, so packets reach the socket in the order they were sealed.
fn flushHeld(*Core c) : void ! SshError unsafe {
    loop {
        var pkt = List<u8>();
        core.syncLock(c[0].sync);
        swap(ref pkt, ref c[0].out);
        core.syncUnlock(c[0].sync);
        if pkt.len() == 0 { return; }
        core.atomicStore(mem.addr(c[0].writing), 1);
        let wr = await c[0].stream.writeAll(pkt);
        core.atomicStore(mem.addr(c[0].writing), 0);
        match wr {
            Ok(v) => {},
            Err(e) => {
                let err = netError(e);
                fail(c, err);
                return err;
            },
        }
        core.syncLock(c[0].sync);
        c[0].writtenEnd += pkt.len();
        core.syncUnlock(c[0].sync);
    }
}

// senderMain writes what the reader seals (wkick), until the connection
// ends or the reader stops it.
async fn senderMain(*Core c) unsafe {
    loop {
        core.syncLock(c[0].sync);
        while c[0].out.len() == 0 {
            match waitOn(c, mem.addr(c[0].outQ), 0) {
                Ok(v) => {},
                Err(e) => {
                    core.syncUnlock(c[0].sync);
                    return;
                },
            }
        }
        core.syncUnlock(c[0].sync);
        if flushOut(c).isErr() { return; }
    }
}

fn coreRetain(*Core c) unsafe { core.atomicAdd(mem.addr(c[0].refs), 1); }

// coreRelease drops a handle; the last one closes the connection, waits
// for its reader and frees the state. Handles are never held by the
// reader itself, so this never waits for the task it runs on. A server's
// tasks (its forwards' among them) were joined by serveConn before it let
// its handle go, so a pump dropping the last handle joins none (#688).
fn coreRelease(*Core c) unsafe {
    if core.atomicAdd(mem.addr(c[0].refs), -1) != 1 { return; }
    shutdown(c, DISCONNECT_BY_APPLICATION, "closed");
    joinTasks(c);
    for q in c[0].chanQ { mem.free(q); }
    core.syncFree(c[0].sync);
    mem.drop(c, 0);
    mem.free(c);
}

// joinTasks cancels and waits for the reader and the tasks the
// connection started. It takes every handle the Core holds to them, the
// forwards' copies too, so dropping them here is what waits: a handle
// left in the Core would be dropped only when the Core is freed, maybe by
// one of that task's own pumps, which would then wait for itself (#688).
fn joinTasks(*Core c) unsafe {
    core.syncLock(c[0].sync);
    let r = c[0].reader;
    c[0].reader = null;
    var ts = List<Task<void>>();
    while c[0].tasks.len() > 0 {
        let t = ref c[0].tasks.pop();
        if t != null { ref ts.push(t); }
    }
    var i = 0;
    while i < c[0].forwards.len() {
        let ft = c[0].forwards[i].task;
        c[0].forwards[i].task = null;
        if ft != null { ref ts.push(ft); }
        i += 1;
    }
    core.syncUnlock(c[0].sync);
    if r != null {
        r.cancel();
        await r;
    }
    for t in ts { t.cancel(); }
    ref ts.clear();
}

// shutdown marks the connection dead, tells the peer why (best effort)
// and closes the socket, which ends the reader.
fn shutdown(*Core c, int reason, str why) unsafe {
    core.syncLock(c[0].sync);
    let was = c[0].dead;
    if !was {
        c[0].dead = true;
        c[0].failure = SshError.Closed;
    }
    notifyAll(c);
    core.syncUnlock(c[0].sync);
    if !was { sendDisconnect(c, reason, why); }
    endStream(c);
}

// endStream stops all I/O on the socket, which wakes the reader. The
// descriptor itself is closed only with the Core, when no task can still
// be using its number: closing it now could hand the number to a new
// connection while a writer is about to send on it.
fn endStream(*Core c) unsafe {
    let ignored = c[0].stream.shutdown(net.Shutdown.Both);
}

// fail ends the connection with an error that callers then see.
fn fail(*Core c, SshError e) unsafe {
    core.syncLock(c[0].sync);
    let was = c[0].dead;
    if !was {
        c[0].dead = true;
        c[0].failure = e;
    }
    notifyAll(c);
    core.syncUnlock(c[0].sync);
    if !was {
        let reason = match e {
            Kex(w) => DISCONNECT_KEY_EXCHANGE_FAILED,
            HostKey(w) => DISCONNECT_HOST_KEY_NOT_VERIFIABLE,
            Auth(w) => DISCONNECT_NO_MORE_AUTH_METHODS,
            _ => DISCONNECT_PROTOCOL_ERROR,
        };
        match e {
            Disconnected(r, m) => {},
            Closed => {},
            NetError(n) => {},
            _ => sendDisconnect(c, reason, e.message()),
        }
    }
    endStream(c);
}

// sendDisconnect sends SSH_MSG_DISCONNECT, skipping the wait for a key
// exchange (it may go out at any time). When a writer is stuck in the
// middle of a packet (the peer is not reading), it is skipped: the
// socket's shutdown then frees that writer.
fn sendDisconnect(*Core c, int reason, str why) unsafe {
    if core.atomicLoad(mem.addr(c[0].writing)) != 0 { return; }
    var w = Writer.msg(MSG_DISCONNECT);
    ref w.uint32(reason);
    ref w.text(why);
    ref w.text("");
    wlock(c);
    let ignored = writePacketLocked(c, w.rawData(), w.len());
    wunlock(c);
    // best effort, and never waiting on a writer that holds the socket
    if core.taskLockTry(mem.addr(c[0].fl)) {
        let ignored2 = flushHeld(c);
        core.taskLockRelease(mem.addr(c[0].fl));
    }
}

// failure is the error a dead connection gives callers.
fn failureOf(*Core c) : SshError unsafe { c[0].failure }

// waitOn parks the task on q, a queue guarded by sync (held by the
// caller, and held again on return), until a notify wakes it, the
// deadline (a nowNanos time, 0: none) passes or the task is cancelled; it
// returns why waiting is over: the connection's end, cancellation or the
// deadline. It parks the task rather than blocking its thread, so a wake
// costs a task switch and not a thread's. The caller loops, and a
// timeout or a cancellation shows on its next call.
fn waitOn(*Core c, *WaitQ q, int deadline) : void ! SshError unsafe {
    if c[0].dead { return c[0].failure; }
    if core.taskCancelled() { return SshError.Cancelled; }
    if deadline != 0 && deadline <= core.nowNanos() { return SshError.Timeout; }
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(q, mem.addr(w));
    core.syncUnlock(c[0].sync);
    parkerWait(mem.addr(p), mem.null<int>(), deadline, true);
    core.syncLock(c[0].sync);
    // a timeout or a cancellation left it queued; the queues never move
    if w.linked != 0 { waitqRemove(q, mem.addr(w)); }
    parkerDone(mem.addr(p));
}

// waitChan waits on one channel's state: only what concerns that channel
// (notifyChan) or the whole connection (notifyAll) wakes it, so a packet
// for one channel does not wake the readers and writers of every other.
fn waitChan(*Core c, int id, int deadline) : void ! SshError unsafe { waitOn(c, c[0].chanQ[id], deadline) }

// waitConn waits on the connection's state (the first key exchange,
// authentication, global replies, forwarded connections), woken by
// notifyConn.
fn waitConn(*Core c, int deadline) : void ! SshError unsafe { waitOn(c, mem.addr(c[0].connQ), deadline) }

// notifyChan wakes the waits on channel id (sync held). The reader goes
// on to the next packet, so the woken tasks go to any worker rather than
// waiting behind it.
fn notifyChan(*Core c, int id) unsafe { waitqWakeAllAway(c[0].chanQ[id], WAKE_OK); }

// notifyConn wakes the waits on the connection's state (sync held).
fn notifyConn(*Core c) unsafe { waitqWakeAllAway(mem.addr(c[0].connQ), WAKE_OK); }

// notifyAll wakes every wait, on the connection, for a key exchange and
// on each channel (sync held): the connection died.
fn notifyAll(*Core c) unsafe {
    waitqWakeAll(mem.addr(c[0].connQ), WAKE_OK);
    waitqWakeAll(mem.addr(c[0].kexQ), WAKE_OK);
    waitqWakeAll(mem.addr(c[0].outQ), WAKE_OK);
    for q in c[0].chanQ { waitqWakeAll(q, WAKE_OK); }
}

// waitKexSent waits, wsync held (and held again on return), until a
// message other than a key exchange's may go out: our NEWKEYS is sent
// (sendNewKeys wakes kexQ), the connection died or the task is cancelled.
// kexSending only changes under wsync, so it holds still while checked
// and the waiter is queued; the queue itself is guarded by sync.
fn waitKexSent(*Core c) : void ! SshError unsafe {
    while c[0].kexSending {
        core.syncLock(c[0].sync);
        if c[0].dead {
            let e = c[0].failure;
            core.syncUnlock(c[0].sync);
            return e;
        }
        if core.taskCancelled() {
            core.syncUnlock(c[0].sync);
            return SshError.Cancelled;
        }
        var Parker p;
        var Waiter w;
        w.p = mem.addr(p);
        parkerInit(mem.addr(p));
        waitqPush(mem.addr(c[0].kexQ), mem.addr(w));
        core.syncUnlock(c[0].sync);
        wunlock(c);
        parkerWait(mem.addr(p), mem.null<int>(), 0, true);
        wlock(c);
        core.syncLock(c[0].sync);
        if w.linked != 0 { waitqRemove(mem.addr(c[0].kexQ), mem.addr(w)); }
        parkerDone(mem.addr(p));
        core.syncUnlock(c[0].sync);
    }
}

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

// ---------------------------------------------------------------- sending

// isKexMessage reports whether a message may go out during a key
// exchange (RFC 4253 section 7.1, and DISCONNECT).
fn isKexMessage(int t) : bool { t == MSG_DISCONNECT || t == MSG_KEXINIT || t == MSG_NEWKEYS || t == MSG_KEX_ECDH_INIT || t == MSG_KEX_ECDH_REPLY }

// send sends a message from a task other than the reader, waiting out a
// key exchange in progress.
fn send(*Core c, view Writer w) : void ! SshError unsafe {
    wlock(c);
    let r = sendLockedWaiting(c, w.rawData(), w.len());
    let f = wdone(c);
    r?;
    f
}

// lockForSend takes wsync and waits until a non-kex message may go out.
fn lockForSend(*Core c) : void ! SshError unsafe {
    wlock(c);
    match waitKexSent(c) {
        Ok(v) => {},
        Err(e) => {
            wunlock(c);
            return e;
        },
    }
    if c[0].dead {
        wunlock(c);
        return deadError(c);
    }
}

fn deadError(*Core c) : SshError unsafe {
    core.syncLock(c[0].sync);
    let e = c[0].failure;
    core.syncUnlock(c[0].sync);
    e
}

// sendLockedWaiting is send with wsync already held.
fn sendLockedWaiting(*Core c, *u8 p, int n) : void ! SshError unsafe {
    waitKexSent(c)?;
    if c[0].dead { return deadError(c); }
    writePacketLocked(c, p, n)?;
    maybeRekeyLocked(c);
}

// sendFromReader sends a message from the reader: during a key exchange
// a non-kex message waits in the deferred queue instead.
fn sendFromReader(*Core c, view Writer w) : void ! SshError unsafe {
    wlock(c);
    if c[0].kexSending && !isKexMessage(int(w.rawData()[0])) {
        ref c[0].deferred.push(w.bytes());
        wunlock(c);
        return;
    }
    let r = writePacketLocked(c, w.rawData(), w.len());
    wkick(c);
    r
}

// writePacketLocked frames and protects one packet and adds it to out
// (wsync held); wdone or wkick has it written.
fn writePacketLocked(*Core c, *u8 payload, int n) : void ! SshError unsafe {
    if c[0].stream.isClosed() { return SshError.Closed; }
    let bs = c[0].tx.block;
    let aad = c[0].tx.lenClear ? 4 : 0;
    var pad = bs - ((5 + n - aad) % bs);
    if pad < 4 { pad += bs; }
    let len = 1 + n + pad;
    let total = 4 + len + c[0].tx.tagLen;
    let buf = mem.alloc<u8>(total);
    putBe32(buf, len);
    buf[4] = u8.wrap(pad);
    core.memcpy(mem.offset(buf, 5), payload, n);
    let pp = mem.offset(buf, 5 + n);
    core.memset(pp, 0, pad);
    ref c[0].padRng.xorRaw(pp, pp, pad);
    ref c[0].tx.seal(c[0].txSeq, buf, 4 + len);
    var pkt = List<u8>.fromRaw(buf, total, total);
    core.syncLock(c[0].sync);
    c[0].sealedEnd += total;
    if c[0].out.len() == 0 {
        swap(ref c[0].out, ref pkt);
    } else {
        ref c[0].out.append(pkt);
    }
    core.syncUnlock(c[0].sync);
    c[0].txSeq = (c[0].txSeq + 1) & 0xffffffff;
    c[0].txBytes += total;
    c[0].txPackets += 1;
}

// maybeRekeyLocked starts a key exchange when this direction has carried
// enough (wsync held).
fn maybeRekeyLocked(*Core c) unsafe {
    if c[0].kexActive || !c[0].firstKexDone { return; }
    if c[0].txBytes >= c[0].rekeyBytes || c[0].txPackets >= REKEY_PACKETS || core.nowNanos() - c[0].lastKex >= c[0].rekeyNs {
        let ignored = startKexLocked(c);
    }
}

// startKexLocked sends our KEXINIT (wsync held), unless one is out.
fn startKexLocked(*Core c) : void ! SshError unsafe {
    if c[0].kexSending { return; }
    var kex = orDefault(c[0].algs.kex, defaultKex());
    var hk = List<str>();
    if c[0].server {
        hk = serverHostKeyAlgorithms(c);
    } else {
        hk = orDefault(c[0].algs.hostKeys, defaultHostKeyAlgorithms());
    }
    if c[0].kexCount == 0 {
        if c[0].server {
            ref kex.push(EXT_INFO_S);
            ref kex.push(KEX_STRICT_S);
        } else {
            ref kex.push(EXT_INFO_C);
            ref kex.push(KEX_STRICT_C);
        }
    }
    let init = buildKexInit(kex, hk, orDefault(c[0].algs.ciphers, defaultCiphers()), orDefault(c[0].algs.macs, defaultMacs()))?;
    c[0].ourKexInit = init;
    c[0].kexSending = true;
    c[0].kexActive = true;
    writePacketLocked(c, dataOf(init), init.len())
}

// serverHostKeyAlgorithms lists what the server's keys can sign, in the
// order of the configured (or default) preference.
fn serverHostKeyAlgorithms(*Core c) : List<str> unsafe {
    var out = List<str>();
    for a in orDefault(c[0].algs.hostKeys, defaultHostKeyAlgorithms()) {
        if hostKeyFor(c, a) != null { ref out.push(a); }
    }
    out
}

// hostKeyFor is the server's key that signs with algorithm alg.
fn hostKeyFor(*Core c, view str alg) : PrivateKey? unsafe {
    for k in c[0].scfg.hostKeys {
        if hasName(k.algorithms(), alg) { return k; }
    }
    null
}

// ---------------------------------------------------------------- receiving

// need reads until n bytes are buffered.
fn need(*Core c, int n) : void ! SshError unsafe {
    while c[0].inb.len() < n {
        var tmp = List<u8>();
        let got = match await c[0].stream.read(ref tmp, max(n - c[0].inb.len(), 262144)) {
            Ok(k) => k,
            Err(e) => { return netError(e); },
        };
        if got == 0 { return SshError.Closed; }
        ref c[0].inb.pushList(tmp);
    }
}

// readPacket reads and opens the next packet and returns its payload,
// which stays valid until the next read.
fn readPacket(*Core c) : (*u8, int) ! SshError unsafe {
    let first = c[0].rx.firstLen();
    need(c, first)?;
    var p = c[0].inb.data();
    let len = ref c[0].rx.packetLength(c[0].rxSeq, p);
    let aad = c[0].rx.lenClear ? 4 : 0;
    if len < 5 || len > MAX_PACKET || (len + 4 - aad) % c[0].rx.block != 0 {
        return SshError.Protocol("bad packet length {len}");
    }
    let total = 4 + len + c[0].rx.tagLen;
    need(c, total)?;
    p = c[0].inb.data();
    if !ref c[0].rx.open(c[0].rxSeq, p, total) { return SshError.Protocol("message authentication failed"); }
    let pad = int(p[4]);
    let n = len - pad - 1;
    if pad < 4 || n < 1 { return SshError.Protocol("bad padding"); }
    ref c[0].inb.consume(total);
    c[0].rxSeq = (c[0].rxSeq + 1) & 0xffffffff;
    c[0].rxBytes += total;
    c[0].rxPackets += 1;
    c[0].rxTotal += 1;
    (mem.offset(p, 5), n)
}

// ---------------------------------------------------------------- versions

// exchangeVersions sends our identification line and reads the peer's
// (a server may send other lines first).
fn exchangeVersions(*Core c, int deadline) : void ! SshError unsafe {
    let s = c[0].stream;
    if deadline != 0 { s.setReadTimeout(Duration { nanos: max(deadline - core.nowNanos(), 1) }); }
    match await s.writeText("{c[0].localVersion}\r\n") {
        Ok(v) => {},
        Err(e) => { return netError(e); },
    }
    var lines = 0;
    loop {
        let line = match await s.readLine(1024) {
            Ok(l) => l,
            Err(e) => { return netError(e); },
        };
        if line.startsWith("SSH-") {
            if !line.startsWith("SSH-2.0-") && !line.startsWith("SSH-1.99-") { return SshError.Protocol("the peer speaks {line}, not SSH-2.0"); }
            if line.len() > 255 { return SshError.Protocol("identification line too long"); }
            c[0].remoteVersion = line;
            break;
        }
        lines += 1;
        if c[0].server || lines > 64 { return SshError.Protocol("no SSH identification line"); }
    }
    s.setReadTimeout(0.s);
}

// ---------------------------------------------------------------- the reader

// readerMain is a client's reader task.
fn readerMain(*Core c) unsafe { readLoop(c); }

// readLoop reads and handles packets until the connection ends.
fn readLoop(*Core c) unsafe {
    // dropped when the reader returns: cancelled and waited for, without
    // the wait making a cancelled reader unwind
    let sender = spawn senderMain(c);
    loop {
        // packets that keep coming find the socket readable every time
        core.yieldIfLong();
        if c[0].keepaliveNs > 0 && c[0].inb.len() == 0 {
            let ready = match await c[0].stream.waitReadable(Duration { nanos: c[0].keepaliveNs }) {
                Ok(r) => r,
                Err(e) => {
                    fail(c, netError(e));
                    return;
                },
            };
            if !ready {
                match keepalive(c) {
                    Ok(v) => {},
                    Err(e) => {
                        fail(c, e);
                        return;
                    },
                }
                continue;
            }
        }
        let (p, n) = match readPacket(c) {
            Ok(x) => x,
            Err(e) => {
                fail(c, e);
                return;
            },
        };
        match dispatch(c, p, n) {
            Ok(v) => {},
            Err(e) => {
                fail(c, e);
                return;
            },
        }
        // a server's callback (an auth check, a channel or request
        // handler) that waited when the task was cancelled unwound: this
        // body gets no unwind checks, and the calls below would each
        // return at once with zeroed results, so stop here and let the
        // caller go on unwinding (#661)
        if core.taskUnwinding() { return; }
        if c[0].rxBytes >= c[0].rekeyBytes || c[0].rxPackets >= REKEY_PACKETS {
            wlock(c);
            if !c[0].kexActive && c[0].firstKexDone { let ignored = startKexLocked(c); }
            wkick(c);
        }
        core.syncLock(c[0].sync);
        let dead = c[0].dead;
        core.syncUnlock(c[0].sync);
        if dead { return; }
    }
}

// keepalive sends keepalive@openssh.com after a quiet interval and gives
// up after keepaliveMax unanswered ones.
fn keepalive(*Core c) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    c[0].keepaliveMisses += 1;
    let misses = c[0].keepaliveMisses;
    let ready = c[0].firstKexDone && (c[0].authed || c[0].server);
    core.syncUnlock(c[0].sync);
    if misses > c[0].keepaliveMax { return SshError.Timeout; }
    if !ready { return; }
    var w = Writer.msg(MSG_GLOBAL_REQUEST);
    ref w.text("keepalive@openssh.com");
    ref w.boolean(true);
    wlock(c);
    if c[0].kexSending {
        wunlock(c);
        return;
    }
    core.syncLock(c[0].sync);
    ref c[0].globalPending.push(1);
    core.syncUnlock(c[0].sync);
    let r = writePacketLocked(c, w.rawData(), w.len());
    wkick(c);
    r
}

// dispatch acts on one packet.
fn dispatch(*Core c, *u8 p, int n) : void ! SshError unsafe {
    let t = int(p[0]);
    // during a strict first exchange only its own messages may arrive
    if c[0].strict && !c[0].firstKexDone && !isKexMessage(t) {
        return SshError.Protocol("message {t} during the strict key exchange");
    }
    if t == MSG_KEXINIT { return onKexInit(c, p, n); }
    if t == MSG_KEX_ECDH_INIT || t == MSG_KEX_ECDH_REPLY { return onKexEcdh(c, t, p, n); }
    if t == MSG_NEWKEYS { return onNewKeys(c); }
    if !c[0].firstKexDone && t != MSG_DISCONNECT && t != MSG_IGNORE && t != MSG_DEBUG {
        return SshError.Protocol("message {t} before the key exchange");
    }
    var r = Reader.new(p, n);
    ref r.byte()?;
    if t == MSG_DISCONNECT {
        let reason = ref r.uint32()?;
        let msg = ref r.text()?;
        return SshError.Disconnected(reason, msg);
    }
    if t == MSG_IGNORE || t == MSG_DEBUG || t == MSG_UNIMPLEMENTED { return; }
    if t == MSG_EXT_INFO { return onExtInfo(c, ref r); }
    // any traffic answers a keepalive's question
    core.syncLock(c[0].sync);
    c[0].keepaliveMisses = 0;
    core.syncUnlock(c[0].sync);
    if t == MSG_SERVICE_REQUEST || t == MSG_SERVICE_ACCEPT || (t >= 50 && t < 80) {
        if c[0].server { return serverAuthMessage(c, t, ref r, p, n); }
        return clientAuthMessage(c, t, p, n);
    }
    if !authedNow(c) {
        if c[0].server { return SshError.Protocol("message {t} before authentication"); }
        return;
    }
    if t == MSG_GLOBAL_REQUEST { return onGlobalRequest(c, ref r); }
    if t == MSG_REQUEST_SUCCESS || t == MSG_REQUEST_FAILURE { return onGlobalReply(c, t == MSG_REQUEST_SUCCESS, ref r); }
    if t == MSG_CHANNEL_OPEN { return onChannelOpen(c, ref r); }
    if t >= MSG_CHANNEL_OPEN_CONFIRMATION && t <= MSG_CHANNEL_FAILURE { return onChannelMessage(c, t, ref r); }
    var w = Writer.msg(MSG_UNIMPLEMENTED);
    ref w.uint32((c[0].rxSeq - 1) & 0xffffffff);
    sendFromReader(c, w)
}

fn authedNow(*Core c) : bool unsafe {
    core.syncLock(c[0].sync);
    let a = c[0].authed;
    core.syncUnlock(c[0].sync);
    a
}

// onExtInfo reads RFC 8308's SSH_MSG_EXT_INFO: server-sig-algs is the one
// extension a client uses.
fn onExtInfo(*Core c, ref Reader r) : void ! SshError unsafe {
    let count = ref r.uint32()?;
    for i in 0..count {
        let name = ref r.text()?;
        let value = ref r.text()?;
        if name == "server-sig-algs" && !c[0].server {
            core.syncLock(c[0].sync);
            c[0].serverSigAlgs = value.isEmpty() ? List<str>() : value.split(",");
            c[0].gotExtInfo = true;
            core.syncUnlock(c[0].sync);
        }
    }
}

// ---------------------------------------------------------------- key exchange

fn onKexInit(*Core c, *u8 p, int n) : void ! SshError unsafe {
    if c[0].peerKexInit.len() > 0 { return SshError.Protocol("KEXINIT during a key exchange"); }
    let payload = copyBytes(p, n);
    let peer = parseKexInit(payload)?;
    if c[0].kexCount == 0 {
        // we always offer strict key exchange, so it is on when the peer
        // offers it too
        let theirStrict = c[0].server ? KEX_STRICT_C : KEX_STRICT_S;
        c[0].strict = hasName(peer.kex, theirStrict);
        if c[0].strict && c[0].rxTotal != 1 { return SshError.Protocol("strict key exchange: KEXINIT was not the first message"); }
        if c[0].server && hasName(peer.kex, EXT_INFO_C) { c[0].extInfoWanted = true; }
    }
    c[0].peerKexInit = payload;
    wlock(c);
    let started = startKexLocked(c);
    let ours = c[0].ourKexInit;
    wkick(c);
    started?;
    let me = parseKexInit(ours)?;
    let alg = c[0].server ? negotiate(peer, me)? : negotiate(me, peer)?;
    c[0].alg = alg;
    c[0].ignoreNext = false;
    if peer.firstFollows && (peer.kex.len() == 0 || peer.kex[0] != alg.kex || peer.hostKeys.len() == 0 || peer.hostKeys[0] != alg.hostKey) {
        c[0].ignoreNext = true;
    }
    if !c[0].server {
        c[0].eph = newEphemeral(alg.kex)?;
        var w = Writer.msg(MSG_KEX_ECDH_INIT);
        ref w.string(c[0].eph.pub);
        sendFromReader(c, w)?;
    }
}

fn onKexEcdh(*Core c, int t, *u8 p, int n) : void ! SshError unsafe {
    if c[0].peerKexInit.len() == 0 { return SshError.Protocol("key exchange message {t} outside a key exchange"); }
    if c[0].ignoreNext {
        c[0].ignoreNext = false;
        return;
    }
    var r = Reader.new(p, n);
    ref r.byte()?;
    if c[0].server {
        if t != MSG_KEX_ECDH_INIT { return SshError.Protocol("unexpected KEX_ECDH_REPLY"); }
        let qc = ref r.string()?;
        let eph = newEphemeral(c[0].alg.kex)?;
        let k = sharedSecret(eph, qc)?;
        let key = hostKeyFor(c, c[0].alg.hostKey);
        if key == null { return SshError.Kex("no host key for {c[0].alg.hostKey}"); }
        let ks = key.publicKey().encode();
        let h = exchangeHash(c[0].remoteVersion, c[0].localVersion, c[0].peerKexInit, c[0].ourKexInit, ks, qc, eph.pub, k);
        if c[0].kexCount == 0 { c[0].sessionId = h; }
        let sig = key.sign(c[0].alg.hostKey, h)?;
        var w = Writer.msg(MSG_KEX_ECDH_REPLY);
        ref w.string(ks);
        ref w.string(eph.pub);
        ref w.string(sig);
        sendFromReader(c, w)?;
        let (c2s, s2c) = makeCiphers(c[0].alg, k, h, c[0].sessionId)?;
        c[0].rxNext = c2s;
        c[0].rxNextReady = true;
        return sendNewKeys(c, s2c);
    }
    if t != MSG_KEX_ECDH_REPLY { return SshError.Protocol("unexpected KEX_ECDH_INIT"); }
    let ks = ref r.string()?;
    let qs = ref r.string()?;
    let sig = ref r.string()?;
    let hostKey = PublicKey.decode(ks)?;
    if hostKey.algorithm() != hostKeyType(c[0].alg.hostKey) {
        return SshError.HostKey("the server sent a {hostKey.algorithm()} key for {c[0].alg.hostKey}");
    }
    let k = sharedSecret(c[0].eph, qs)?;
    let h = exchangeHash(c[0].localVersion, c[0].remoteVersion, c[0].ourKexInit, c[0].peerKexInit, ks, c[0].eph.pub, qs, k);
    var sr = Reader.over(sig);
    let sigAlg = ref sr.text()?;
    if sigAlg != c[0].alg.hostKey { return SshError.HostKey("signature algorithm {sigAlg} is not the negotiated {c[0].alg.hostKey}"); }
    if !hostKey.verify(h, sig) { return SshError.HostKey("the server's signature of the exchange does not verify"); }
    if c[0].kexCount == 0 {
        if !c[0].hostCheck(c[0].host, c[0].port, hostKey) {
            return SshError.HostKey("{hostKey.algorithm()} key {hostKey.fingerprint()} of {c[0].host} was not accepted");
        }
        c[0].hostKeyBlob = ks;
        c[0].sessionId = h;
    } else if !sameBytes(ks, c[0].hostKeyBlob) {
        return SshError.HostKey("the server's host key changed during a rekey");
    }
    let (c2s, s2c) = makeCiphers(c[0].alg, k, h, c[0].sessionId)?;
    c[0].rxNext = s2c;
    c[0].rxNextReady = true;
    sendNewKeys(c, c2s)
}

// sendNewKeys sends NEWKEYS, switches the sending direction to the new
// keys, lets waiting writers go and sends what the reader deferred.
fn sendNewKeys(*Core c, PacketCipher next) : void ! SshError unsafe {
    var w = Writer.msg(MSG_NEWKEYS);
    wlock(c);
    let r = writePacketLocked(c, w.rawData(), w.len());
    if r.isOk() {
        c[0].tx = next;
        if c[0].strict { c[0].txSeq = 0; }
        c[0].txBytes = 0;
        c[0].txPackets = 0;
        c[0].kexSending = false;
    }
    var out = r;
    if r.isOk() && c[0].kexCount == 0 && c[0].server && c[0].extInfoWanted {
        out = writePacketLocked(c, extInfoMessage(c).rawData(), extInfoMessage(c).len());
    }
    while out.isOk() && c[0].deferred.len() > 0 {
        let d = ref c[0].deferred.remove(0);
        out = writePacketLocked(c, dataOf(d), d.len());
    }
    core.syncLock(c[0].sync);
    waitqWakeAllAway(mem.addr(c[0].kexQ), WAKE_OK);
    core.syncUnlock(c[0].sync);
    wkick(c);
    out
}

// extInfoMessage is the server's EXT_INFO: the signature algorithms it
// takes for public key authentication.
fn extInfoMessage(*Core c) : Writer {
    var w = Writer.msg(MSG_EXT_INFO);
    ref w.uint32(1);
    ref w.text("server-sig-algs");
    ref w.text("ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256,ssh-rsa");
    w
}

fn onNewKeys(*Core c) : void ! SshError unsafe {
    if !c[0].rxNextReady { return SshError.Protocol("NEWKEYS out of place"); }
    c[0].rx = c[0].rxNext;
    c[0].rxNextReady = false;
    if c[0].strict { c[0].rxSeq = 0; }
    c[0].rxBytes = 0;
    c[0].rxPackets = 0;
    c[0].peerKexInit = List<u8>();
    c[0].eph = Ephemeral {};
    wlock(c);
    c[0].kexActive = false;
    c[0].ourKexInit = List<u8>();
    c[0].lastKex = core.nowNanos();
    wunlock(c);
    core.syncLock(c[0].sync);
    c[0].kexCount += 1;
    c[0].firstKexDone = true;
    notifyConn(c);
    core.syncUnlock(c[0].sync);
}

// handshake runs the version exchange and starts the first key exchange;
// the reader finishes it.
fn handshake(*Core c, int deadline) : void ! SshError unsafe {
    exchangeVersions(c, deadline)?;
    wlock(c);
    let r = startKexLocked(c);
    let f = wdone(c);
    r?;
    f
}

// waitFirstKex waits until the first key exchange is done.
fn waitFirstKex(*Core c, int deadline) : void ! SshError unsafe {
    core.syncLock(c[0].sync);
    while !c[0].firstKexDone {
        match waitConn(c, deadline) {
            Ok(v) => {},
            Err(e) => {
                core.syncUnlock(c[0].sync);
                return e;
            },
        }
    }
    core.syncUnlock(c[0].sync);
}

// rekey starts a key exchange now (a no-op while one is running).
fn rekeyNow(*Core c) : void ! SshError unsafe {
    wlock(c);
    if c[0].kexActive {
        wunlock(c);
        return;
    }
    let r = startKexLocked(c);
    let f = wdone(c);
    r?;
    f
}
