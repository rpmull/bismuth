// Endpoints: a UDP socket, the task that receives its datagrams and runs
// the connections' timers, the routing of datagrams to connections by
// connection ID, and what a server does for datagrams of no connection:
// new connections (with Retry when asked), version negotiation and
// stateless resets. Each connection's handshake runs on a task of its
// own through std.net.tls's QUIC hooks.
//
// Locks: each connection has a lock and a condition (its "monitor"),
// the endpoint another for its tables and accept queue. A task holding a
// connection's lock may take the endpoint's, never the reverse.

const WAIT_SLICE = 20000000;          // the longest a wait sleeps between checks (for cancellation)
const SCAN_SLICE = 250000000;         // the longest the endpoint's task goes without running timers
const MAX_BATCH = 64;                 // datagrams built or received per round
const FIRST_BATCH = 4;                // a connection's first send batch, grown to MAX_BATCH by a busy one
const SLOT = 2048;                    // bytes a batch's datagram holds: more than any this side builds or accepts (1472)

// SocketOptions size an endpoint's UDP socket's kernel buffers, in
// bytes: SO_RCVBUF and SO_SNDBUF, set before the endpoint starts (0
// leaves the system's). A connection keeps many datagrams in flight, so
// both default to 4 MiB. The system may grant less (Linux caps them at
// net.core.rmem_max and wmem_max) and that is not an error:
// Endpoint.recvBufferSize and sendBufferSize tell what it granted.
struct SocketOptions {
    int recvBuffer = 4194304;
    int sendBuffer = 4194304;
}

// ServerConfig is what a server endpoint needs.
struct ServerConfig {
    tls.ServerConfig tls;              // certificates; its ServerOptions.alpn must name the protocols
    Options transport = {};
    bool retry = false;                // make every client prove its address with a Retry first
    int maxConnections = 10000;
    SocketOptions socket = {};         // the endpoint's UDP socket buffers
}

// ClientConfig is what a client connection needs.
struct ClientConfig {
    tls.Options tls = {};              // verification and alpn (required), as for TLS over TCP
    Options transport = {};
    SocketOptions socket = {};         // quic.connect's own endpoint's socket (not Endpoint.connect's)
}

// ConnBox is a connection shared between the endpoint's task, its
// handshake task and the application's handles.
struct ConnBox {
    int rc;                            // the endpoint's table, handles, the handshake task
    int users;                         // Connection and Stream handles: none left closes it
    TaskSync sync;
    Core core;
    *EpBox ep;
    bool registered;
    bool queuedAccept;
    bool hsFinished;                   // the handshake task is done with it
    str host;                          // client: the name to verify
    ClientConfig? client;
    // sending: one task at a time builds and sends (transmitFrom)
    int txBusy;                        // atomic: a task is sending for the connection
    int txMore;                        // atomic: there may be more to send than it has looked at
    tls.Buf scratch;
    net.Datagrams out;                 // a round's datagrams, sent with one sendmmsg (UDP GSO on Linux)
    List<Unsealed> unsealed;           // the round's 1-RTT packets, sealed once the lock is let go
}

// Unsealed is a 1-RTT packet in a round's datagram (at p) that transmitFrom
// seals outside the connection's lock.
struct Unsealed {
    *u8 p;
    int hdrLen;
    int pnLen;
    int pn;
    int n;
}

// EpBox is an endpoint's shared state.
struct EpBox {
    int rc;                            // Endpoint, Connection and Stream handles
    TaskSync sync;
    net.UdpSocket sock;
    i32 family;
    bool closed;
    ServerConfig? server;
    Map<u64, *ConnBox> byCid;
    Map<str, *ConnBox> byOdcid;        // server: clients' first IDs (and addresses)
    List<*ConnBox> conns;
    List<*ConnBox> acceptQ;
    List<u8> resetKey;
    List<u8> tokenKey;
    List<Task<void>> tasks;            // handshakes in progress
    List<Task<void>> driver;
    int nextScan;                      // when the endpoint's task runs timers next
    net.Addr wakeAddr;                 // the socket's own address, to wake its task
}

// ---------------------------------------------------------------- waiting

// waitSlice waits on a monitor whose lock is held, at most until
// deadline (0: no limit) and at most one slice: 0 when woken or the slice
// ended (check the condition again), 1 at the deadline, 2 when the task
// was cancelled. Every wait of std.net.quic and std.net.http3 comes here;
// the monitors are TaskSyncs, so a waiting task parks and its thread runs
// other tasks.
fn waitSlice(view TaskSync s, int deadline) : int unsafe {
    if core.taskCancelled() { return 2; }
    var ns = WAIT_SLICE;
    if deadline != 0 {
        let left = deadline - core.nowNanos();
        if left <= 0 { return 1; }
        if left < ns { ns = left; }
    }
    core.taskSyncWaitFor(s, ns);
    0
}

fn deadlineOf(Duration d) : int { d.nanos > 0 ? core.nowNanos() + d.nanos : 0 }

fn waitError(int w) : QuicError { w == 1 ? QuicError.Timeout : QuicError.Cancelled }

// ---------------------------------------------------------------- connections

fn connRetain(*ConnBox c) unsafe { core.atomicAdd(mem.addr(c[0].rc), 1); }

fn connRelease(*ConnBox c) unsafe {
    if core.atomicAdd(mem.addr(c[0].rc), -1) == 1 {
        for id, st in c[0].core.streams {
            mem.drop(st, 0);
            mem.free(st);
        }
        core.taskSyncFree(c[0].sync);
        mem.drop(c, 0);
        mem.free(c);
    }
}

fn newConnBox(*EpBox ep, Core cr) : *ConnBox unsafe {
    let c = mem.alloc<ConnBox>(1);
    mem.write(c, 0, ConnBox {
        rc: 1, users: 0, sync: core.taskSyncNew(), core: cr, ep: ep, registered: false, queuedAccept: false, hsFinished: false, host: "",
        client: null, txBusy: 0, txMore: 0, scratch: tls.Buf.withCapacity(2048), out: net.Datagrams.new(FIRST_BATCH, SLOT),
        unsealed: List<Unsealed>(),
    });
    c
}

fn lock(*ConnBox c) unsafe { core.taskSyncLock(c[0].sync); }
fn unlock(*ConnBox c) unsafe { core.taskSyncUnlock(c[0].sync); }
fn wake(*ConnBox c) unsafe { core.taskSyncNotify(c[0].sync); }

// transmit sends whatever the connection has to send now. The caller
// does not hold the lock.
fn transmit(*ConnBox c) unsafe { transmitFrom(c, false); }

// transmitFrom is transmit, from the endpoint's task (driver) or another.
// One task sends at a time: a task that finds another sending leaves it
// a note (txMore) and goes on, and the sender looks again before it
// stops, so neither waits for the other. Each round frames its
// datagrams under the connection's lock and seals their 1-RTT packets
// and sends them after letting it go, so a stream writer, the endpoint's
// task taking ACKs and a reader are not held up by the AEAD and the
// system call. A round's datagrams go to the socket together
// (sendBatch's sendmmsg, as UDP GSO messages on Linux); a connection that
// fills its batch gets a bigger one, up to MAX_BATCH. Another task may
// have armed a timer earlier than the endpoint's task will next look:
// that task is woken.
fn transmitFrom(*ConnBox c, bool driver) unsafe {
    core.atomicStore(mem.addr(c[0].txMore), 1);
    loop {
        if !core.atomicCas(mem.addr(c[0].txBusy), 0, 1) { return; }
        var t = 0;
        loop {
            core.atomicStore(mem.addr(c[0].txMore), 0);
            let full = transmitRound(c, ref t);
            if !full && core.atomicLoad(mem.addr(c[0].txMore)) == 0 { break; }
        }
        core.atomicStore(mem.addr(c[0].txBusy), 0);
        noteTimer(c[0].ep, t, !driver);
        // a note left after the last look and before txBusy was let go
        if core.atomicLoad(mem.addr(c[0].txMore)) == 0 { return; }
    }
}

// transmitAll is transmit that returns only once a round of its own has
// run, for a caller that changes the connection right after (shutting
// down): another task's sending is waited for.
fn transmitAll(*ConnBox c) unsafe {
    while !core.atomicCas(mem.addr(c[0].txBusy), 0, 1) { yieldNow(); }
    core.atomicStore(mem.addr(c[0].txBusy), 0);
    transmit(c);
}

// transmitRound builds, seals and sends one batch of the connection's
// datagrams, setting t to its next timer; true when it filled the batch
// (there may be more). Only the task holding txBusy calls it.
fn transmitRound(*ConnBox c, ref int t) : bool unsafe {
    lock(c);
    let now = core.nowNanos();
    ref c[0].out.clear();
    ref c[0].unsealed.clear();
    let room = c[0].out.capacity();
    // 1-RTT packets are framed now and sealed below with the keys of now
    let appTx = c[0].core.spaces.slot(LEVEL_APP);
    let later = appTx[0].tx.ready();
    let keys = later ? appTx[0].tx : Keys.none();
    c[0].core.deferGen = later ? c[0].core.txGen : -1;
    while c[0].out.len() < room {
        ref c[0].core.deferred.clear();
        if !ref c[0].core.pollDatagram(now, ref c[0].scratch) { break; }
        let n = c[0].scratch.len();
        if n > SLOT {
            // never: this side builds at most 1452 bytes
            for d in c[0].core.deferred { keys.seal(mem.offset(c[0].scratch.data(), d.off), d.hdrLen, d.pnLen, d.pn, d.n); }
            sendTo(c[0].ep, c[0].scratch.data(), n, c[0].core.peerAddr);
            continue;
        }
        let p = ref c[0].out.slot();
        core.memcpy(p, c[0].scratch.data(), n);
        for d in c[0].core.deferred { ref c[0].unsealed.push(Unsealed { p: mem.offset(p, d.off), hdrLen: d.hdrLen, pnLen: d.pnLen, pn: d.pn, n: d.n }); }
        ref c[0].out.commit(n, c[0].core.peerAddr);
    }
    ref c[0].core.deferred.clear();
    c[0].core.deferGen = -1;
    syncCids(c);
    t = c[0].core.nextTimeout();
    unlock(c);
    for u in c[0].unsealed { keys.seal(u.p, u.hdrLen, u.pnLen, u.pn, u.n); }
    let count = c[0].out.len();
    sendBatch(c[0].ep, c[0].out);
    let full = count == room;
    if full && room < MAX_BATCH { c[0].out = net.Datagrams.new(min(room * 4, MAX_BATCH), SLOT); }
    full
}

// noteTimer makes sure the endpoint's task looks at a connection by time
// t, waking it with a datagram to its own socket when it would sleep
// past that.
fn noteTimer(*EpBox ep, int t, bool wakeTask) unsafe {
    if t == 0 { return; }
    let at = mem.addr(ep[0].nextScan);
    loop {
        let cur = core.atomicLoad(at);
        if t >= cur { return; }
        if core.atomicCas(at, cur, t) { break; }
    }
    if wakeTask && t < core.nowNanos() + SCAN_SLICE {
        var u8 one = 0;
        let fd = ep[0].sock.acquireFd();
        if fd >= 0 {
            net.c_sendto(fd, mem.addr(one), 1, net.MSG_NOSIGNAL, mem.cast<u8>(mem.addr(ep[0].wakeAddr.bytes)), ep[0].wakeAddr.len);
            ep[0].sock.releaseFd();
        }
    }
}

// syncCids brings the endpoint's routing table up to date with the
// connection IDs the connection issued and retired. Its lock is held.
fn syncCids(*ConnBox c) unsafe {
    if c[0].core.cidsAdded.len() == 0 && c[0].core.cidsRemoved.len() == 0 { return; }
    let ep = c[0].ep;
    core.taskSyncLock(ep[0].sync);
    if c[0].registered {
        for k in c[0].core.cidsAdded { ref ep[0].byCid.set(k, c); }
        for k in c[0].core.cidsRemoved { ref ep[0].byCid.remove(k); }
    }
    core.taskSyncUnlock(ep[0].sync);
    ref c[0].core.cidsAdded.clear();
    ref c[0].core.cidsRemoved.clear();
}

// sendTo sends one datagram, waiting briefly when the socket is full and
// dropping it after that (QUIC recovers a lost datagram).
fn sendTo(*EpBox ep, *u8 p, int n, view net.Addr to) unsafe {
    let fd = ep[0].sock.acquireFd();
    if fd < 0 { return; }
    defer ep[0].sock.releaseFd();
    let a = net.forFamily(to, ep[0].family);
    for attempt in 0..3 {
        let w = net.c_sendto(fd, p, n, net.MSG_NOSIGNAL, mem.cast<u8>(mem.addr(a.bytes)), a.len);
        if w >= 0 { return; }
        if !net.errWouldBlock(net.sockErr()) { return; }
        let r = ep[0].sock.waitFd(fd, true, 10000000);
        if r.isErr() { return; }
    }
}

// sendBatch sends a batch's datagrams, waiting briefly when the socket
// is full and dropping what is left after that, and a datagram the
// system refuses (QUIC recovers a lost datagram).
fn sendBatch(*EpBox ep, view net.Datagrams b) unsafe {
    var at = 0;
    var waits = 0;
    while at < b.len() {
        match ep[0].sock.trySendBatch(b, at) {
            Ok(k) => {
                if k > 0 {
                    at += k;
                    waits = 0;
                    continue;
                }
                if waits == 3 { return; }
                waits += 1;
                let fd = ep[0].sock.acquireFd();
                if fd < 0 { return; }
                let r = ep[0].sock.waitFd(fd, true, 10000000);
                ep[0].sock.releaseFd();
                if r.isErr() { return; }
            },
            Err(e) => match e {
                Closed => { return; },
                _ => { at += 1; },
            },
        }
    }
}

// ---------------------------------------------------------------- endpoints

fn epRetain(*EpBox ep) unsafe { core.atomicAdd(mem.addr(ep[0].rc), 1); }

// epRelease drops a handle; the last one shuts the endpoint down. It is
// never called on the endpoint's own tasks.
fn epRelease(*EpBox ep) unsafe {
    if core.atomicAdd(mem.addr(ep[0].rc), -1) == 1 { epShutdown(ep); }
}

fn newEndpoint(str addr, ServerConfig? server, SocketOptions socket) : *EpBox ! QuicError unsafe {
    let sock = match net.udpBind(addr) {
        Ok(s) => s,
        Err(e) => { return fromNet(e); },
    };
    // best effort: the system may grant less, or (some) refuse
    sock.setBufferSizes(socket.recvBuffer, socket.sendBuffer);
    // runs from one peer come coalesced (UDP GRO, Linux), cut back up by
    // recvBatch: the endpoint's task receives only with recvBatch
    sock.setGro(true);
    let la = match sock.localAddr() {
        Ok(a) => a,
        Err(e) => { return fromNet(e); },
    };
    var wakeAddr = la;
    let ip = la.ip();
    if ip == "0.0.0.0" || ip == "::" {
        wakeAddr = net.forFamily(net.resolveAddr(la.isV6() ? "[::1]:{la.port()}" : "127.0.0.1:{la.port()}").or(la), la.family);
    }
    let ep = mem.alloc<EpBox>(1);
    mem.write(ep, 0, EpBox {
        rc: 1, sync: core.taskSyncNew(), sock: sock, family: la.family, closed: false, server: server,
        byCid: Map<u64, *ConnBox>(), byOdcid: Map<str, *ConnBox>(), conns: List<*ConnBox>(), acceptQ: List<*ConnBox>(),
        resetKey: randomBytes(32), tokenKey: randomBytes(32), tasks: List<Task<void>>(), driver: List<Task<void>>(), nextScan: 0, wakeAddr: wakeAddr,
    });
    ref ep[0].driver.push(spawn drive(ep));
    ep
}

// epShutdown stops the endpoint's tasks, ends its connections at once
// and closes the socket.
//
// The connections it ends are held by references of its own, taken with
// the table: the endpoint's task, until it is stopped, takes a connection
// whose closing period ends out of the table and drops the table's
// reference, which may be the last (a client whose handshake timed out
// has no other), and a connection freed under epShutdown left it waiting
// for ever on a lock in freed memory (#479). The endpoint's task is
// stopped first, so nothing else changes the tables meanwhile.
fn epShutdown(*EpBox ep) unsafe {
    core.taskSyncLock(ep[0].sync);
    ep[0].closed = true;
    let conns = ep[0].conns;
    for c in conns { connRetain(c); }
    core.taskSyncUnlock(ep[0].sync);
    // dropping the task waits for it: it ends at its next look at closed,
    // or at once from a wait when cancelled
    for t in ep[0].driver { t.cancel(); }
    ref ep[0].driver.clear();
    // tell peers, then stop
    for c in conns {
        lock(c);
        if c[0].core.state < ST_CLOSING { ref c[0].core.startClose(NO_ERROR, 0, "", true); }
        unlock(c);
        transmitAll(c);
        lock(c);
        ref c[0].core.terminate(QuicError.Closed);
        unlock(c);
        wake(c);
        connRelease(c);
    }
    for t in ep[0].tasks { t.cancel(); }
    ref ep[0].tasks.clear();
    ep[0].sock.close();
    for c in ep[0].conns { connRelease(c); }
    ref ep[0].conns.clear();
    for c in ep[0].acceptQ { connRelease(c); }
    ref ep[0].acceptQ.clear();
    core.taskSyncFree(ep[0].sync);
    mem.drop(ep, 0);
    mem.free(ep);
}

// register adds a connection to the endpoint's tables.
fn register(*EpBox ep, *ConnBox c, str odcidKey) unsafe {
    core.taskSyncLock(ep[0].sync);
    connRetain(c);
    ref ep[0].conns.push(c);
    c[0].registered = true;
    for k in c[0].core.cidsAdded { ref ep[0].byCid.set(k, c); }
    if odcidKey != "" { ref ep[0].byOdcid.set(odcidKey, c); }
    core.taskSyncUnlock(ep[0].sync);
    ref c[0].core.cidsAdded.clear();
}

fn odcidKeyOf(view List<u8> dcid, view net.Addr from) : str unsafe {
    "{hexOf(dcid)}/{from.str()}"
}

fn hexOf(view List<u8> b) : str {
    var s = StrBuf.withCapacity(2 * b.len());
    for x in b { ref s.write("{x:02x}"); }
    ref s.take()
}

// drive is the endpoint's task: it receives datagrams and runs timers
// until the endpoint shuts down.
async fn drive(*EpBox ep) unsafe {
    // a round's datagrams, received with one recvmmsg, and the
    // connections they went to, which answer once for the lot
    var batch = net.Datagrams.new(MAX_BATCH, SLOT);
    var touched = List<*ConnBox>();
    // its own handle: the socket outlives the endpoint while this ends
    let sock = ep[0].sock.clone();
    loop {
        if core.taskCancelled() || ep[0].closed { return; }
        let now = core.nowNanos();
        if now >= core.atomicLoad(mem.addr(ep[0].nextScan)) { scan(ep, now); }
        let wait = max(0, min(core.atomicLoad(mem.addr(ep[0].nextScan)) - core.nowNanos(), SCAN_SLICE));
        match await sock.recvBatch(ref batch, Duration { nanos: max(wait, 1000) }) {
            Ok(n) => {
                receiveRound(ep, batch, n, ref touched);
                for c in touched { settle(ep, c); }
                ref touched.clear();
            },
            Err(e) => match e {
                Timeout => {},
                Closed => { return; },
                Cancelled => { return; },
                _ => {
                    // an error of the socket's (an ICMP report): read on
                    let slept = sleep(1.ms);
                },
            },
        }
    }
}

// receiveRound hands a round's n datagrams to their connections, adding
// each connection to touched (with a reference settle drops). A run of
// short-header packets to one connection ID, as a bulk transfer sends,
// is routed once and taken under one hold of the connection's lock;
// noteTimer's 1-byte wake-ups among them are dropped by route.
fn receiveRound(*EpBox ep, view net.Datagrams batch, int n, ref List<*ConnBox> touched) unsafe {
    var held = mem.null<ConnBox>();
    var last = mem.null<ConnBox>();
    var u64 lastKey = 0;
    for i in 0..n {
        let p = batch.ptr(i);
        let len = batch.bytes(i).len();
        let short = len >= 1 + CID_LEN && (p[0] & 0x80) == 0;
        var c = mem.null<ConnBox>();
        if short && !mem.isNull(last) && rawCidKey(mem.offset(p, 1)) == lastKey {
            c = last;
        } else {
            // route may take the endpoint's lock and start connections
            if !mem.isNull(held) {
                unlock(held);
                held = mem.null<ConnBox>();
            }
            c = route(ep, p, len, batch.from(i));
            if mem.isNull(c) {
                last = c;
                continue;
            }
            var seen = false;
            for t in touched { if t == c { seen = true; } }
            if seen { connRelease(c); } else { ref touched.push(c); }
            last = short ? c : mem.null<ConnBox>();
            lastKey = short ? rawCidKey(mem.offset(p, 1)) : 0;
        }
        if held != c {
            if !mem.isNull(held) { unlock(held); }
            lock(c);
            held = c;
        }
        ref c[0].core.recvDatagram(p, len, batch.from(i), core.nowNanos());
    }
    if !mem.isNull(held) { unlock(held); }
}

// rawCidKey is cidKey of the CID_LEN bytes at p.
fn rawCidKey(*u8 p) : u64 unsafe {
    var u64 k = 0;
    for i in 0..CID_LEN { k = (k << 8) | u64(p[i]); }
    k
}

// scan runs the timers of every connection and forgets the closed ones.
// It walks a copy of the table without references of its own: only the
// endpoint's task (this one) drops the table's references while it runs.
fn scan(*EpBox ep, int now) unsafe {
    core.taskSyncLock(ep[0].sync);
    let conns = ep[0].conns;
    // finished handshake tasks
    var i = 0;
    while i < ep[0].tasks.len() {
        if ep[0].tasks[i].done() { ref ep[0].tasks.swapRemove(i); } else { i += 1; }
    }
    core.taskSyncUnlock(ep[0].sync);
    // from here on connections lower it to their next timer
    core.atomicStore(mem.addr(ep[0].nextScan), now + SCAN_SLICE);
    var dead = List<*ConnBox>();
    for c in conns {
        lock(c);
        let t = c[0].core.nextTimeout();
        if t != 0 && t <= now { ref c[0].core.onTimeout(now); }
        let closed = c[0].core.state == ST_CLOSED;
        unlock(c);
        if closed {
            ref dead.push(c);
            wake(c);
            continue;
        }
        transmitFrom(c, true);
        wake(c);
    }
    for c in dead { unregister(ep, c); }
}

// unregister takes a closed connection out of the tables.
fn unregister(*EpBox ep, *ConnBox c) unsafe {
    lock(c);
    var keys = List<u64>();
    for x in c[0].core.ourCids { ref keys.push(cidKey(x.id)); }
    let odcidKey = odcidKeyOf(c[0].core.odcid, c[0].core.peerAddr);
    unlock(c);
    core.taskSyncLock(ep[0].sync);
    for k in keys {
        let cur = ep[0].byCid.get(k);
        if cur != null && cur == c { ref ep[0].byCid.remove(k); }
    }
    let o = ep[0].byOdcid.get(odcidKey);
    if o != null && o == c { ref ep[0].byOdcid.remove(odcidKey); }
    var found = false;
    var i = 0;
    while i < ep[0].conns.len() {
        if ep[0].conns[i] == c {
            ref ep[0].conns.swapRemove(i);
            found = true;
        } else {
            i += 1;
        }
    }
    c[0].registered = false;
    core.taskSyncUnlock(ep[0].sync);
    if found { connRelease(c); }
}

// route finds a datagram's connection (starting one for a client's
// first Initial), or answers it: the connection, with a reference settle
// drops, or null. The caller hands it the datagram.
fn route(*EpBox ep, *u8 p, int n, view net.Addr from) : *ConnBox unsafe {
    if n < 1 + CID_LEN { return mem.null<ConnBox>(); }
    let long = (p[0] & 0x80) != 0;
    var dcid = List<u8>();
    var version = QUIC_V1;
    if long {
        if n < 7 { return mem.null<ConnBox>(); }
        version = (int(p[1]) << 24) | (int(p[2]) << 16) | (int(p[3]) << 8) | int(p[4]);
        let dl = int(p[5]);
        if dl > 20 || 6 + dl >= n { return mem.null<ConnBox>(); }
        dcid = listOf(mem.offset(p, 6), dl);
    } else {
        dcid = listOf(mem.offset(p, 1), CID_LEN);
    }
    core.taskSyncLock(ep[0].sync);
    var c = mem.null<ConnBox>();
    if dcid.len() == CID_LEN {
        let found = ep[0].byCid.get(cidKey(dcid));
        if found != null { c = found; }
    }
    if mem.isNull(c) && long {
        let found = ep[0].byOdcid.get(odcidKeyOf(dcid, from));
        if found != null { c = found; }
    }
    if !mem.isNull(c) { connRetain(c); }
    let isServer = ep[0].server != null;
    core.taskSyncUnlock(ep[0].sync);
    if mem.isNull(c) {
        if !isServer { return c; }
        if long && version != QUIC_V1 {
            if version != 0 && n >= MIN_INITIAL_SIZE { sendVersionNegotiation(ep, p, n, from); }
            return c;
        }
        if long && ((p[0] >> 4) & 3) == PT_INITIAL {
            if n < MIN_INITIAL_SIZE { return c; }
            c = acceptInitial(ep, p, n, from, dcid);
            if mem.isNull(c) { return c; }
        } else {
            if !long { sendStatelessReset(ep, n, dcid, from); }
            return c;
        }
    }
    c
}

// settle answers what a connection received in a round (one transmit
// for all of it), wakes its waiting tasks, forgets it once closed and
// drops dispatch's reference.
fn settle(*EpBox ep, *ConnBox c) unsafe {
    lock(c);
    let closed = c[0].core.state == ST_CLOSED;
    unlock(c);
    transmitFrom(c, true);
    wake(c);
    if closed { unregister(ep, c); }
    connRelease(c);
}

fn listOf(*u8 p, int n) : List<u8> unsafe {
    if n <= 0 { return List<u8>(); }
    let q = mem.alloc<u8>(n);
    core.memcpy(q, p, n);
    List<u8>.fromRaw(q, n, n)
}

// appendRaw appends n bytes at p to out.
fn appendRaw(ref List<u8> out, *u8 p, int n) unsafe {
    if n <= 0 { return; }
    let len = out.len();
    ref out.reserve(n);
    let d = out.asSlice().data();
    core.memcpy(mem.offset(d, len), p, n);
    mem.write(mem.addr(out), 0, List<u8>.fromRaw(d, len + n, out.capacity()));
}

// ---------------------------------------------------------------- servers

// acceptInitial starts a connection for a client's first Initial, or
// answers it with a Retry; null when the datagram is dropped.
fn acceptInitial(*EpBox ep, *u8 p, int n, view net.Addr from, view List<u8> dcid) : *ConnBox unsafe {
    let cfg = ep[0].server ?? panic("quic: not a server");
    var r = tls.Rd.of(p, n);
    ref r.skip(6 + dcid.len());
    let scid = ref r.vec8();
    let tokenLen = getVarint(ref r);
    let token = ref r.bytes(tokenLen);
    if r.bad || dcid.len() < 8 || scid.len() > 20 { return mem.null<ConnBox>(); }
    var odcid = dcid;
    var retryScid = List<u8>();
    var validated = false;
    if cfg.retry {
        if token.len() == 0 {
            sendRetry(ep, from, dcid, scid);
            return mem.null<ConnBox>();
        }
        let od = checkToken(ep, token, from);
        if od == null { return mem.null<ConnBox>(); }
        odcid = od;
        retryScid = dcid;
        validated = true;
    }
    core.taskSyncLock(ep[0].sync);
    let full = ep[0].closed || ep[0].conns.len() >= cfg.maxConnections;
    core.taskSyncUnlock(ep[0].sync);
    if full { return mem.null<ConnBox>(); }
    let ourScid = randomBytes(CID_LEN);
    var cr = newCore(true, cfg.transport, from, ourScid, scid, odcid, ep[0].resetKey, core.nowNanos());
    if retryScid.len() > 0 {
        // Initial keys come from the ID the client uses now, the Retry's
        let (ck, sk) = initialKeys(retryScid);
        let sp = cr.spaces.slot(LEVEL_INITIAL);
        sp[0].rx = ck;
        sp[0].tx = sk;
        cr.local.retryScid = retryScid;
    }
    cr.addrValidated = validated;
    let c = newConnBox(ep, cr);
    register(ep, c, odcidKeyOf(dcid, from));
    // the handshake task holds a reference of its own
    connRetain(c);
    let t = spawn handshake(c);
    core.taskSyncLock(ep[0].sync);
    ref ep[0].tasks.push(t);
    core.taskSyncUnlock(ep[0].sync);
    c
}

// sendVersionNegotiation lists the versions spoken (RFC 9000 6, 17.2.1).
fn sendVersionNegotiation(*EpBox ep, *u8 p, int n, view net.Addr from) unsafe {
    var r = tls.Rd.of(p, n);
    ref r.skip(5);
    let dcid = ref r.vec8();
    let scid = ref r.vec8();
    if r.bad { return; }
    var b = tls.Buf.new();
    ref b.put8(0x80 | (int(randomBytes(1)[0]) & 0x7f));
    ref b.put16(0);
    ref b.put16(0);
    ref b.vec8(scid);
    ref b.vec8(dcid);
    ref b.put16(0);
    ref b.put16(QUIC_V1);
    // a reserved version, so clients do not come to rely on the list's shape
    ref b.put16(0x0a1a);
    ref b.put16(0x2a3a);
    sendTo(ep, b.data(), b.len(), from);
}

// sendStatelessReset answers a short-header packet of no connection
// (RFC 9000 10.3): random bytes ending in the ID's reset token, smaller
// than the packet so two endpoints cannot loop.
fn sendStatelessReset(*EpBox ep, int n, view List<u8> dcid, view net.Addr from) unsafe {
    if n < 43 { return; }
    let size = min(n - 1, 64);
    var b = tls.Buf.new();
    ref b.bytes(randomBytes(size - 16));
    let first = b.data();
    first[0] = (first[0] & 0x3f) | 0x40;
    ref b.bytes(resetToken(ep[0].resetKey, dcid));
    sendTo(ep, b.data(), b.len(), from);
}

// sendRetry answers a client's Initial with a Retry whose token proves
// the address it came from (RFC 9000 8.1.2).
fn sendRetry(*EpBox ep, view net.Addr from, view List<u8> dcid, view List<u8> scid) unsafe {
    let newScid = randomBytes(CID_LEN);
    let token = makeToken(ep, from, dcid);
    var b = tls.Buf.new();
    ref b.put8(0xc0 | (PT_RETRY << 4) | (int(randomBytes(1)[0]) & 0x0f));
    ref b.put16(0);
    ref b.put16(QUIC_V1);
    ref b.vec8(scid);
    ref b.vec8(newScid);
    ref b.bytes(token);
    let tag = retryTag(dcid, b.data(), b.len());
    ref b.bytes(tag);
    sendTo(ep, b.data(), b.len(), from);
}

const TOKEN_LIFETIME = 30000000000;   // a Retry token is good for 30 s

// makeToken is a Retry token: when it was made, the client's first
// destination ID, and an HMAC over them and the client's address.
fn makeToken(*EpBox ep, view net.Addr from, view List<u8> odcid) : List<u8> unsafe {
    var b = tls.Buf.new();
    let t = core.nowNanos();
    for i in 0..8 { ref b.put8(t >> (56 - 8 * i)); }
    ref b.vec8(odcid);
    var mac = crypto.Hmac.new(crypto.Hash.Sha256, ep[0].tokenKey);
    ref mac.update(b.toList());
    ref mac.updateStr(from.str());
    ref b.bytes(mac.finish());
    b.toList()
}

// checkToken returns the first destination ID a valid token carries.
fn checkToken(*EpBox ep, view List<u8> token, view net.Addr from) : List<u8>? unsafe {
    var r = tls.Rd.over(token);
    var t = 0;
    for i in 0..8 { t = (t << 8) | (ref r.get8()); }
    let odcid = ref r.vec8();
    let body = r.pos;
    let mac = ref r.bytes(32);
    if !r.done() { return null; }
    var h = crypto.Hmac.new(crypto.Hash.Sha256, ep[0].tokenKey);
    ref h.update(token.asSlice().sub(0, body).toList());
    ref h.updateStr(from.str());
    if !crypto.constantTimeEqual(h.finish(), mac) { return null; }
    let age = core.nowNanos() - t;
    if age < 0 || age > TOKEN_LIFETIME { return null; }
    odcid
}

// ---------------------------------------------------------------- the handshake

// handshake runs TLS for a connection on its own task.
async fn handshake(*ConnBox c) unsafe {
    let hooks = tls.QuicHooks {
        ctx: mem.cast<u8>(c), recv: hookRecv, send: hookSend, flush: hookFlush, secret: hookSecret, alert: hookAlert,
    };
    lock(c);
    let server = c[0].core.server;
    let params = c[0].core.local.encode();
    let timeout = c[0].core.opts.handshakeTimeout;
    let cc = c[0].client;
    let host = c[0].host;
    unlock(c);
    var t = tls.quicConn(server, hooks, params, timeout);
    let r = ref runTls(c, ref t, server, cc, host);
    lock(c);
    let now = core.nowNanos();
    var ok = false;
    match r {
        Ok(v) => {
            if c[0].core.state < ST_CLOSING {
                match ref c[0].core.handshakeDone(t.quicPeerParams, tls.quicInfo(t), now) {
                    Ok(v2) => { ok = true; },
                    Err(e) => ref c[0].core.fail(e),
                }
            }
        },
        Err(e) => {
            // a client whose server never answered times out without a
            // word, as the connection's own handshake deadline does: which
            // of the two fires first must not decide whether a
            // CONNECTION_CLOSE goes out (RFC 9000 10.1)
            let silent = !server && !c[0].core.gotPeerScid && !c[0].core.retried && isTimeout(e);
            if silent && c[0].core.state < ST_CLOSING {
                ref c[0].core.terminate(QuicError.Timeout);
            } else if c[0].core.state < ST_CLOSING {
                ref c[0].core.startClose(CRYPTO_ERROR + tls.ALERT_HANDSHAKE_FAILURE, 0, "", false);
            }
            let msg = match e {
                Tls(m) => m,
                _ => fromNet(e).message(),
            };
            // the peer's CONNECTION_CLOSE says it best; else TLS's own words
            if !c[0].core.peerClosed() {
                c[0].core.err = match e {
                    Timeout => QuicError.Timeout,
                    Cancelled => QuicError.Cancelled,
                    _ => QuicError.Tls(msg),
                };
            }
        },
    }
    c[0].hsFinished = true;
    unlock(c);
    transmit(c);
    wake(c);
    if ok && server {
        let ep = c[0].ep;
        core.taskSyncLock(ep[0].sync);
        if !ep[0].closed {
            connRetain(c);
            ref ep[0].acceptQ.push(c);
            c[0].queuedAccept = true;
        }
        core.taskSyncNotify(ep[0].sync);
        core.taskSyncUnlock(ep[0].sync);
    }
    connRelease(c);
}

fn isTimeout(view net.NetError e) : bool {
    match e {
        Timeout => true,
        _ => false,
    }
}

fn runTls(*ConnBox c, ref tls.Conn t, bool server, ClientConfig? cc, str host) : void ! net.NetError unsafe {
    if server {
        let cfg = c[0].ep[0].server ?? panic("quic: not a server");
        return ref tls.quicServerHandshake(ref t, cfg.tls);
    }
    let cfg = cc ?? panic("quic: no client config");
    ref tls.quicClientHandshake(ref t, cfg.tls, host)
}

fn hookRecv(*u8 ctx, int level, int deadline, ref tls.Buf into) : void ! net.NetError unsafe {
    let c = mem.cast<ConnBox>(ctx);
    lock(c);
    loop {
        if c[0].core.state >= ST_CLOSING {
            let e = c[0].core.endError();
            unlock(c);
            return net.NetError.Tls("the connection closed during the handshake: {e.message()}");
        }
        let sp = c[0].core.spaces.slot(level);
        let k = sp[0].cryptoIn.len();
        if k > 0 {
            ref into.raw(sp[0].cryptoIn.at(0), k);
            ref sp[0].cryptoIn.consume(k);
            unlock(c);
            return;
        }
        let w = waitSlice(c[0].sync, deadline);
        if w != 0 {
            unlock(c);
            return w == 1 ? net.NetError.Timeout : net.NetError.Cancelled;
        }
    }
}

fn hookSend(*u8 ctx, int level, *u8 p, int n) unsafe {
    let c = mem.cast<ConnBox>(ctx);
    lock(c);
    ref c[0].core.spaces.slot(level)[0].cryptoOut.raw(p, n);
    unlock(c);
}

fn hookFlush(*u8 ctx) : void ! net.NetError unsafe {
    transmit(mem.cast<ConnBox>(ctx));
}

fn hookSecret(*u8 ctx, int level, bool write, int suite, view List<u8> secret) unsafe {
    let c = mem.cast<ConnBox>(ctx);
    lock(c);
    ref c[0].core.installSecret(level, write, suite, secret, core.nowNanos());
    unlock(c);
    if !write { transmit(c); }
}

fn hookAlert(*u8 ctx, int desc) unsafe {
    let c = mem.cast<ConnBox>(ctx);
    lock(c);
    ref c[0].core.startClose(CRYPTO_ERROR + desc, 0, "", false);
    unlock(c);
    transmit(c);
}

// ---------------------------------------------------------------- clients

// connectOn starts a client connection on an endpoint and waits for its
// handshake. A name with several addresses (localhost as ::1 and
// 127.0.0.1, say) is tried address by address: one that does not answer
// within a second gives way to the next, and the last gets the whole
// handshake timeout.
async fn connectOn(*EpBox ep, str addr, ClientConfig cfg) : Connection ! QuicError unsafe {
    let (host, port) = match net.splitHostPort(addr) {
        Ok(v) => v,
        Err(e) => { return QuicError.BadAddress(addr); },
    };
    let all = match net.resolveAll(addr, true, false) {
        Ok(a) => a,
        Err(e) => { return fromNet(e); },
    };
    var addrs = List<net.Addr>();
    for a in all {
        var seen = false;
        for b in addrs { if sameAddr(a, b) { seen = true; } }
        if !seen { ref addrs.push(a); }
    }
    if addrs.len() == 0 { return QuicError.BadAddress(addr); }
    let name = host.startsWith("[") ? host.sub(1, host.len - 1) : host;
    let hs = cfg.transport.handshakeTimeout.nanos > 0 ? cfg.transport.handshakeTimeout.nanos : 10000000000;
    var i = 0;
    loop {
        let last = i == addrs.len() - 1;
        let r = await attempt(ep, addrs[i], name, cfg, last ? 0 : min(1000000000, hs / 2));
        match r {
            Ok(conn) => { return conn; },
            Err(e) => {
                // only silence moves on to the next address
                if last || !isNoAnswer(e) { return e; }
            },
        }
        i += 1;
    }
}

fn isNoAnswer(view QuicError e) : bool {
    match e {
        Refused(r) => r == NO_ANSWER,
        _ => false,
    }
}

const NO_ANSWER = "no answer from this address";

// attempt makes one connection to one address. With answerNs > 0, a
// server silent that long ends it with Refused(NO_ANSWER).
async fn attempt(*EpBox ep, net.Addr to, str host, ClientConfig cfg, int answerNs) : Connection ! QuicError unsafe {
    let scid = randomBytes(CID_LEN);
    let dcid = randomBytes(CID_LEN);
    let cr = newCore(false, cfg.transport, to, scid, dcid, dcid, ep[0].resetKey, core.nowNanos());
    let c = newConnBox(ep, cr);
    c[0].host = host;
    c[0].client = cfg;
    register(ep, c, "");
    connRetain(c);
    let t = spawn handshake(c);
    core.taskSyncLock(ep[0].sync);
    ref ep[0].tasks.push(t);
    core.taskSyncUnlock(ep[0].sync);
    // the handle is made first so an error path releases what it holds
    let conn = connectionOf(c);
    connRelease(c);
    let answerBy = answerNs > 0 ? core.nowNanos() + answerNs : 0;
    lock(c);
    loop {
        if c[0].core.hsComplete && c[0].core.state == ST_ESTABLISHED { break; }
        if c[0].core.state >= ST_CLOSING && c[0].hsFinished {
            let e = c[0].core.endError();
            unlock(c);
            return e;
        }
        if answerBy != 0 && !c[0].core.gotPeerScid && !c[0].core.retried && core.nowNanos() >= answerBy {
            // nothing came back: give up on this address without a word
            ref c[0].core.terminate(QuicError.Refused(NO_ANSWER));
            unlock(c);
            wake(c);
            return QuicError.Refused(NO_ANSWER);
        }
        let w = waitSlice(c[0].sync, answerBy != 0 && !c[0].core.gotPeerScid ? answerBy : 0);
        if w == 2 {
            unlock(c);
            return QuicError.Cancelled;
        }
    }
    unlock(c);
    conn
}
