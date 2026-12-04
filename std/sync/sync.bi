// std.sync: more ways for tasks to coordinate, beside the prelude's
// Mutex, Chan and Atomic (Tokio's sync module): Oneshot, Notify,
// Semaphore, RwLock, Watch, Broadcast, CancelToken, WaitGroup and Barrier.
//
// Each is a handle: copies (clone) share the same object. Every wait parks
// a task (or blocks a thread outside one). A cancelled task unwinds at a
// wait it would block in (running its defers and drops), except the locks
// (RwLock) and Barrier, which wait on; a wait with a timeout returns false
// or null when it times out.

// wait parks the caller on q until woken, deadline (0: none) or, when
// cancellable, cancellation, which starts unwinding the task. lock is held
// on entry and released, and not held on return. Returns the core.WAKE_
// reason.
fn wait(*int lock, *WaitQ q, int deadline, bool cancellable) : int unsafe {
    var Parker p;
    var Waiter w;
    w.p = mem.addr(p);
    parkerInit(mem.addr(p));
    waitqPush(q, mem.addr(w));
    let r = parkerWait(mem.addr(p), lock, deadline, cancellable);
    if core.atomicLoad(mem.addr(w.linked)) != 0 {
        spinLock(lock);
        waitqRemove(q, mem.addr(w));
        spinUnlock(lock);
    }
    parkerDone(mem.addr(p));
    if r == core.WAKE_CANCEL && cancellable { core.taskUnwind(); }
    r
}

fn emptyQ() : WaitQ unsafe { WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() } }

fn deadlineOf(Duration d) : int { core.nowNanos() + (d.nanos > 0 ? d.nanos : 1) }

fn stopped(int r) : bool { r == core.WAKE_TIMEOUT || r == core.WAKE_CANCEL }

// ---------------------------------------------------------------- Oneshot

struct OneshotBox<T> {
    int rc;
    int lock;
    int state;   // 0 empty, 1 holds a value, 2 taken, 3 closed
    *T slot;
    WaitQ q;
}

// Oneshot<T>: a channel for exactly one value: one side sends it once,
// the other awaits it.
struct Oneshot<T> {
    priv *OneshotBox<T> p;
}

impl<T> Oneshot<T> {
    fn new() : Oneshot<T> unsafe {
        let p = mem.alloc<OneshotBox<T>>(1);
        mem.write(p, 0, OneshotBox<T> { rc: 1, lock: 0, state: 0, slot: mem.alloc<T>(1), q: emptyQ() });
        Oneshot<T> { p: p }
    }

    // send delivers v; false if a value was sent already or it is closed.
    fn send(view self, T v) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if b[0].state != 0 {
            spinUnlock(mem.addr(b[0].lock));
            return false;
        }
        mem.write(b[0].slot, 0, mem.take(v));
        b[0].state = 1;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
        true
    }

    fn take(view self, int deadline, bool block) : T? unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        loop {
            if b[0].state == 1 {
                b[0].state = 2;
                let v = mem.read(b[0].slot, 0);
                spinUnlock(mem.addr(b[0].lock));
                return v;
            }
            if b[0].state != 0 || !block {
                spinUnlock(mem.addr(b[0].lock));
                return null;
            }
            if stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true)) { return null; }
            spinLock(mem.addr(b[0].lock));
        }
    }

    // recv waits for the value; null if closed without one (or taken).
    fn recv(view self) : T? { self.take(0, true) }
    fn recvTimeout(view self, Duration d) : T? { self.take(deadlineOf(d), true) }
    fn tryRecv(view self) : T? { self.take(0, false) }

    // close gives up: a waiting recv returns null, and send fails.
    fn close(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if b[0].state == 0 { b[0].state = 3; }
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn clone(view self) : Oneshot<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Oneshot<T> { p: self.p }
    }

    fn drop(ref self) unsafe {
        let b = self.p;
        if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
            if b[0].state == 1 { mem.drop(b[0].slot, 0); }
            mem.free(b[0].slot);
            mem.free(b);
        }
    }
}

// ---------------------------------------------------------------- Notify

struct NotifyBox {
    int rc;
    int lock;
    int permit;  // a notifyOne that found nobody waiting
    int epoch;   // bumped by notifyAll
    WaitQ q;
}

// Notify wakes waiting tasks without passing data. notifyOne wakes one
// waiter, or lets the next wait return at once when none waits;
// notifyAll wakes every task waiting now.
struct Notify {
    priv *NotifyBox p;
}

impl Notify {
    fn new() : Notify unsafe {
        let p = mem.alloc<NotifyBox>(1);
        mem.write(p, 0, NotifyBox { rc: 1, lock: 0, permit: 0, epoch: 0, q: emptyQ() });
        Notify { p: p }
    }

    fn notifyOne(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if !waitqWakeOne(mem.addr(b[0].q), core.WAKE_OK) { b[0].permit = 1; }
        spinUnlock(mem.addr(b[0].lock));
    }

    fn notifyAll(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].epoch += 1;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn waitUntil(view self, int deadline) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if b[0].permit != 0 {
            b[0].permit = 0;
            spinUnlock(mem.addr(b[0].lock));
            return true;
        }
        !stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true))
    }

    // wait waits to be notified (a cancelled task unwinds).
    fn wait(view self) : bool { self.waitUntil(0) }
    fn waitTimeout(view self, Duration d) : bool { self.waitUntil(deadlineOf(d)) }

    fn clone(view self) : Notify unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Notify { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    }
}

// ---------------------------------------------------------------- Semaphore

struct SemWaiter {
    *Parker p;
    *SemWaiter next;
    *SemWaiter prev;
    int need;
    int linked;
    bool granted;
}

struct SemBox {
    int rc;
    int lock;
    int permits;
    bool closed;
    *SemWaiter head;
    *SemWaiter tail;
}

fn semPush(*SemBox b, *SemWaiter w) unsafe {
    w[0].next = mem.null<SemWaiter>();
    w[0].prev = b[0].tail;
    if mem.isNull(b[0].tail) { b[0].head = w; } else { b[0].tail[0].next = w; }
    b[0].tail = w;
    w[0].linked = 1;
}

fn semUnlink(*SemBox b, *SemWaiter w) unsafe {
    if mem.isNull(w[0].prev) { b[0].head = w[0].next; } else { w[0].prev[0].next = w[0].next; }
    if mem.isNull(w[0].next) { b[0].tail = w[0].prev; } else { w[0].next[0].prev = w[0].prev; }
}

fn semWakeReady(*SemBox b) unsafe {
    while !mem.isNull(b[0].head) && !b[0].closed {
        let w = b[0].head;
        if b[0].permits < w[0].need { break; }
        semUnlink(b, w);
        let woke = parkerWake(w[0].p, core.WAKE_OK);
        if woke {
            b[0].permits -= w[0].need;
            w[0].granted = true;
        }
        core.atomicStore(mem.addr(w[0].linked), 0);
    }
}

fn semWakeAll(*SemBox b) unsafe {
    while !mem.isNull(b[0].head) {
        let w = b[0].head;
        semUnlink(b, w);
        parkerWake(w[0].p, core.WAKE_OK);
        core.atomicStore(mem.addr(w[0].linked), 0);
    }
}

// Semaphore hands out a fixed number of permits; acquire waits until
// enough are free (first come, first served).
struct Semaphore {
    priv *SemBox p;
}

impl Semaphore {
    fn new(int permits) : Semaphore unsafe {
        let p = mem.alloc<SemBox>(1);
        mem.write(p, 0, SemBox {
            rc: 1, lock: 0, permits: permits, closed: false,
            head: mem.null<SemWaiter>(), tail: mem.null<SemWaiter>(),
        });
        Semaphore { p: p }
    }

    fn acquireUntil(view self, int n, int deadline, bool block) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if b[0].closed {
            spinUnlock(mem.addr(b[0].lock));
            return false;
        }
        // only the first waiter may take permits, so a large request
        // is not starved by small ones
        if b[0].permits >= n && (mem.isNull(b[0].head) || !block) {
            b[0].permits -= n;
            spinUnlock(mem.addr(b[0].lock));
            return true;
        }
        if !block {
            spinUnlock(mem.addr(b[0].lock));
            return false;
        }
        var Parker pk;
        var SemWaiter w;
        w.p = mem.addr(pk);
        w.need = n;
        w.granted = false;
        parkerInit(mem.addr(pk));
        semPush(b, mem.addr(w));
        let r = parkerWait(mem.addr(pk), mem.addr(b[0].lock), deadline, true);
        spinLock(mem.addr(b[0].lock));
        if core.atomicLoad(mem.addr(w.linked)) != 0 {
            semUnlink(b, mem.addr(w));
            core.atomicStore(mem.addr(w.linked), 0);
        }
        parkerDone(mem.addr(pk));
        if stopped(r) {
            if w.granted { b[0].permits += n; }
            semWakeReady(b);
            spinUnlock(mem.addr(b[0].lock));
            if r == core.WAKE_CANCEL { core.taskUnwind(); }
            return false;
        }
        if w.granted {
            spinUnlock(mem.addr(b[0].lock));
            return true;
        }
        spinUnlock(mem.addr(b[0].lock));
        false
    }

    // acquire takes n permits, waiting for them; false if the semaphore
    // was closed. A cancelled task that would wait unwinds, taking none.
    fn acquire(view self, int n = 1) : bool { self.acquireUntil(n, 0, true) }
    fn acquireTimeout(view self, int n, Duration d) : bool { self.acquireUntil(n, deadlineOf(d), true) }
    fn tryAcquire(view self, int n = 1) : bool { self.acquireUntil(n, 0, false) }

    fn release(view self, int n = 1) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].permits += n;
        semWakeReady(b);
        spinUnlock(mem.addr(b[0].lock));
    }

    // with runs f holding one permit; false (without running f) if none
    // could be had.
    fn with(view self, fn() f) : bool {
        if !self.acquire(1) { return false; }
        defer self.release(1);
        f();
        true
    }

    fn available(view self) : int unsafe { self.p[0].permits }

    // close fails every waiting and later acquire.
    fn close(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].closed = true;
        semWakeAll(b);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn clone(view self) : Semaphore unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Semaphore { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    }
}

// ---------------------------------------------------------------- RwLock

struct RwBox<T> {
    int rc;
    int lock;
    int readers;     // holding it to read
    bool writer;     // one holds it to write
    int writersWaiting;
    WaitQ rq;
    WaitQ wq;
    T value;
}

// RwLock<T>: a value many tasks may read at once, or one may write.
// Waiting writers go before new readers, so writers are not starved.
// A task may hold it across await.
struct RwLock<T> {
    priv *RwBox<T> p;
}

impl<T> RwLock<T> {
    fn new(T v) : RwLock<T> unsafe {
        let p = mem.alloc<RwBox<T>>(1);
        mem.write(p, 0, RwBox<T> { rc: 1, lock: 0, readers: 0, writer: false, writersWaiting: 0, rq: emptyQ(), wq: emptyQ(), value: mem.take(v) });
        RwLock<T> { p: p }
    }

    fn lockRead(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        while b[0].writer || b[0].writersWaiting > 0 {
            wait(mem.addr(b[0].lock), mem.addr(b[0].rq), 0, false);
            spinLock(mem.addr(b[0].lock));
        }
        b[0].readers += 1;
        spinUnlock(mem.addr(b[0].lock));
    }

    fn unlockRead(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].readers -= 1;
        if b[0].readers == 0 { waitqWakeOne(mem.addr(b[0].wq), core.WAKE_OK); }
        spinUnlock(mem.addr(b[0].lock));
    }

    fn lockWrite(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].writersWaiting += 1;
        while b[0].writer || b[0].readers > 0 {
            wait(mem.addr(b[0].lock), mem.addr(b[0].wq), 0, false);
            spinLock(mem.addr(b[0].lock));
        }
        b[0].writersWaiting -= 1;
        b[0].writer = true;
        spinUnlock(mem.addr(b[0].lock));
    }

    fn unlockWrite(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].writer = false;
        if !waitqWakeOne(mem.addr(b[0].wq), core.WAKE_OK) { waitqWakeAll(mem.addr(b[0].rq), core.WAKE_OK); }
        spinUnlock(mem.addr(b[0].lock));
    }

    // read runs f with shared access.
    fn read(view self, fn(view T) f) unsafe {
        self.lockRead();
        f(self.p[0].value);
        self.unlockRead();
    }

    // write runs f with exclusive access.
    fn write(view self, fn(ref T) f) unsafe {
        self.lockWrite();
        f(ref self.p[0].value);
        self.unlockWrite();
    }

    fn get(view self) : T unsafe {
        self.lockRead();
        let v = self.p[0].value;
        self.unlockRead();
        v
    }

    fn set(view self, T v) unsafe {
        self.lockWrite();
        mem.drop(mem.addr(self.p[0].value), 0);
        mem.write(mem.addr(self.p[0].value), 0, mem.take(v));
        self.unlockWrite();
    }

    fn clone(view self) : RwLock<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        RwLock<T> { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 {
            mem.drop(mem.addr(self.p[0].value), 0);
            mem.free(self.p);
        }
    }
}

// ---------------------------------------------------------------- Watch

struct WatchBox<T> {
    int rc;
    int lock;
    int version;
    bool closed;
    WaitQ q;
    T value;
}

// Watch<T> holds the latest value of something that changes (a config,
// a status); watchers wait for it to change and read the newest value,
// skipping values they missed.
struct Watch<T> {
    priv *WatchBox<T> p;
}

impl<T> Watch<T> {
    fn new(T v) : Watch<T> unsafe {
        let p = mem.alloc<WatchBox<T>>(1);
        mem.write(p, 0, WatchBox<T> { rc: 1, lock: 0, version: 0, closed: false, q: emptyQ(), value: mem.take(v) });
        Watch<T> { p: p }
    }

    // send sets the value and wakes every watcher.
    fn send(view self, T v) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        mem.drop(mem.addr(b[0].value), 0);
        mem.write(mem.addr(b[0].value), 0, mem.take(v));
        b[0].version += 1;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    // update changes the value in place with f, then wakes the watchers.
    fn update(view self, fn(ref T) f) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        f(ref b[0].value);
        b[0].version += 1;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn get(view self) : T unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        let v = b[0].value;
        spinUnlock(mem.addr(b[0].lock));
        v
    }

    // watch makes a Watcher that has seen the current value.
    fn watch(view self) : Watcher<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Watcher<T> { p: self.p, seen: self.p[0].version }
    }

    // close ends the watch: watchers' changed() returns false.
    fn close(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].closed = true;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn clone(view self) : Watch<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Watch<T> { p: self.p }
    }

    fn drop(ref self) unsafe { watchRelease(self.p); }
}

fn watchRelease<T>(*WatchBox<T> b) unsafe {
    if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
        mem.drop(mem.addr(b[0].value), 0);
        mem.free(b);
    }
}

// Watcher<T> follows a Watch<T>.
struct Watcher<T> {
    priv *WatchBox<T> p;
    priv int seen;
}

impl<T> Watcher<T> {
    fn changedUntil(ref self, int deadline) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        loop {
            if b[0].version != self.seen {
                self.seen = b[0].version;
                spinUnlock(mem.addr(b[0].lock));
                return true;
            }
            if b[0].closed {
                spinUnlock(mem.addr(b[0].lock));
                return false;
            }
            if stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true)) { return false; }
            spinLock(mem.addr(b[0].lock));
        }
    }

    // changed waits until the value differs from the one last seen (or
    // returns at once if it already does) and marks it seen; false when
    // the watch closed (a cancelled task unwinds).
    fn changed(ref self) : bool { ref self.changedUntil(0) }
    fn changedTimeout(ref self, Duration d) : bool { ref self.changedUntil(deadlineOf(d)) }

    // get reads the current value.
    fn get(view self) : T unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        let v = b[0].value;
        spinUnlock(mem.addr(b[0].lock));
        v
    }

    fn hasChanged(view self) : bool unsafe { core.atomicLoad(mem.addr(self.p[0].version)) != self.seen }

    fn clone(view self) : Watcher<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Watcher<T> { p: self.p, seen: self.seen }
    }

    fn drop(ref self) unsafe { watchRelease(self.p); }
}

// ---------------------------------------------------------------- Broadcast

struct BcastBox<T> {
    int rc;
    int lock;
    List<T> ring;    // cap slots once full
    int cap;
    int next;        // sequence number of the next value sent
    int subs;
    bool closed;
    WaitQ q;
}

// Broadcast<T> sends every value to every subscriber. It keeps the last
// capacity values; a subscriber that falls further behind skips to the
// oldest kept one and counts what it missed (lagged).
struct Broadcast<T> {
    priv *BcastBox<T> p;
}

impl<T> Broadcast<T> {
    fn new(int capacity = 64) : Broadcast<T> unsafe {
        let p = mem.alloc<BcastBox<T>>(1);
        mem.write(p, 0, BcastBox<T> { rc: 1, lock: 0, ring: List<T>(), cap: capacity < 1 ? 1 : capacity, next: 0, subs: 0, closed: false, q: emptyQ() });
        Broadcast<T> { p: p }
    }

    // send delivers v to the subscribers and returns how many there are.
    fn send(view self, T v) : int unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        if b[0].ring.len() < b[0].cap {
            ref b[0].ring.push(v);
        } else {
            b[0].ring[b[0].next % b[0].cap] = v;
        }
        b[0].next += 1;
        let n = b[0].subs;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
        n
    }

    // subscribe receives the values sent from now on.
    fn subscribe(view self) : Subscriber<T> unsafe {
        let b = self.p;
        core.atomicAdd(mem.addr(b[0].rc), 1);
        spinLock(mem.addr(b[0].lock));
        b[0].subs += 1;
        let at = b[0].next;
        spinUnlock(mem.addr(b[0].lock));
        Subscriber<T> { p: b, at: at, lagged: 0 }
    }

    fn subscribers(view self) : int unsafe { self.p[0].subs }

    // close ends the stream: subscribers get null after the values left.
    fn close(view self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].closed = true;
        waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        spinUnlock(mem.addr(b[0].lock));
    }

    fn clone(view self) : Broadcast<T> unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Broadcast<T> { p: self.p }
    }

    fn drop(ref self) unsafe { bcastRelease(self.p); }
}

fn bcastRelease<T>(*BcastBox<T> b) unsafe {
    if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
        mem.drop(mem.addr(b[0].ring), 0);
        mem.free(b);
    }
}

// Subscriber<T> receives a Broadcast<T>'s values in order.
struct Subscriber<T> {
    priv *BcastBox<T> p;
    priv int at;
    priv int lagged;
}

impl<T> Subscriber<T> {
    fn recvUntil(ref self, int deadline, bool block) : T? unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        loop {
            let oldest = b[0].next - b[0].ring.len();
            if self.at < oldest {
                self.lagged += oldest - self.at;
                self.at = oldest;
            }
            if self.at < b[0].next {
                let v = b[0].ring[self.at % b[0].cap];
                self.at += 1;
                spinUnlock(mem.addr(b[0].lock));
                return v;
            }
            if b[0].closed || !block {
                spinUnlock(mem.addr(b[0].lock));
                return null;
            }
            if stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true)) { return null; }
            spinLock(mem.addr(b[0].lock));
        }
    }

    // recv waits for the next value; null once closed and caught up (a
    // cancelled task unwinds).
    fn recv(ref self) : T? { ref self.recvUntil(0, true) }
    fn recvTimeout(ref self, Duration d) : T? { ref self.recvUntil(deadlineOf(d), true) }
    fn tryRecv(ref self) : T? { ref self.recvUntil(0, false) }
    fn next(ref self) : T? { ref self.recv() }

    // lagged is how many values this subscriber missed by falling behind.
    fn lagged(view self) : int { self.lagged }

    // clone is another subscriber at the same place in the stream.
    fn clone(view self) : Subscriber<T> unsafe {
        let b = self.p;
        core.atomicAdd(mem.addr(b[0].rc), 1);
        spinLock(mem.addr(b[0].lock));
        b[0].subs += 1;
        spinUnlock(mem.addr(b[0].lock));
        Subscriber<T> { p: b, at: self.at, lagged: self.lagged }
    }

    fn drop(ref self) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].subs -= 1;
        spinUnlock(mem.addr(b[0].lock));
        bcastRelease(b);
    }
}

// ---------------------------------------------------------------- CancelToken

struct CancelBox {
    int rc;
    int lock;
    bool cancelled;
    WaitQ q;
    List<int> children;  // CancelBox pointers, each holding a reference
}

// CancelToken signals cancellation to whoever holds a copy: a server's
// shutdown, a request's end. child() makes a token that is cancelled with
// this one but can also be cancelled on its own.
struct CancelToken {
    priv *CancelBox p;
}

fn cancelBoxNew() : *CancelBox unsafe {
    let p = mem.alloc<CancelBox>(1);
    mem.write(p, 0, CancelBox { rc: 1, lock: 0, cancelled: false, q: emptyQ(), children: List<int>() });
    p
}

fn cancelBoxRelease(*CancelBox b) unsafe {
    if core.atomicAdd(mem.addr(b[0].rc), -1) == 1 {
        for c in b[0].children { cancelBoxRelease(mem.cast<CancelBox>(core.bitsPtr(c))); }
        mem.drop(mem.addr(b[0].children), 0);
        mem.free(b);
    }
}

fn cancelBoxCancel(*CancelBox b) unsafe {
    spinLock(mem.addr(b[0].lock));
    if b[0].cancelled {
        spinUnlock(mem.addr(b[0].lock));
        return;
    }
    b[0].cancelled = true;
    waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
    let kids = b[0].children;
    spinUnlock(mem.addr(b[0].lock));
    for c in kids { cancelBoxCancel(mem.cast<CancelBox>(core.bitsPtr(c))); }
}

impl CancelToken {
    fn new() : CancelToken unsafe { CancelToken { p: cancelBoxNew() } }

    fn cancel(view self) unsafe { cancelBoxCancel(self.p); }

    fn isCancelled(view self) : bool unsafe {
        spinLock(mem.addr(self.p[0].lock));
        let c = self.p[0].cancelled;
        spinUnlock(mem.addr(self.p[0].lock));
        c
    }

    fn waitUntil(view self, int deadline) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        loop {
            if b[0].cancelled {
                spinUnlock(mem.addr(b[0].lock));
                return true;
            }
            if stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true)) { return false; }
            spinLock(mem.addr(b[0].lock));
        }
    }

    // cancelled waits until the token is cancelled (true; a waiting task
    // that is cancelled first unwinds).
    async fn cancelled(view self) : bool { self.waitUntil(0) }

    // cancelledTimeout is cancelled giving up after d (false then).
    fn cancelledTimeout(view self, Duration d) : bool { self.waitUntil(deadlineOf(d)) }

    // child makes a token cancelled along with this one.
    fn child(view self) : CancelToken unsafe {
        let c = cancelBoxNew();
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        let already = b[0].cancelled;
        if !already {
            c[0].rc += 1;
            ref b[0].children.push(core.ptrBits(mem.cast<u8>(c)));
        }
        spinUnlock(mem.addr(b[0].lock));
        if already { c[0].cancelled = true; }
        CancelToken { p: c }
    }

    fn clone(view self) : CancelToken unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        CancelToken { p: self.p }
    }

    fn drop(ref self) unsafe { cancelBoxRelease(self.p); }
}

// ---------------------------------------------------------------- WaitGroup, Barrier

struct CountBox {
    int rc;
    int lock;
    int count;
    int size;
    int gen;
    WaitQ q;
}

fn countBoxNew(int n) : *CountBox unsafe {
    let p = mem.alloc<CountBox>(1);
    mem.write(p, 0, CountBox { rc: 1, lock: 0, count: n, size: n, gen: 0, q: emptyQ() });
    p
}

// WaitGroup waits for a number of things to finish: add(n) before
// starting them, done() as each finishes, wait() until all have.
struct WaitGroup {
    priv *CountBox p;
}

impl WaitGroup {
    fn new() : WaitGroup unsafe { WaitGroup { p: countBoxNew(0) } }

    fn add(view self, int n = 1) unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        b[0].count += n;
        if b[0].count <= 0 {
            b[0].count = 0;
            waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
        }
        spinUnlock(mem.addr(b[0].lock));
    }

    fn done(view self) { self.add(-1); }

    fn waitUntil(view self, int deadline) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        loop {
            if b[0].count == 0 {
                spinUnlock(mem.addr(b[0].lock));
                return true;
            }
            if stopped(wait(mem.addr(b[0].lock), mem.addr(b[0].q), deadline, true)) { return false; }
            spinLock(mem.addr(b[0].lock));
        }
    }

    // wait waits until the count is back to zero (a cancelled task
    // unwinds).
    fn wait(view self) : bool { self.waitUntil(0) }
    fn waitTimeout(view self, Duration d) : bool { self.waitUntil(deadlineOf(d)) }

    fn clone(view self) : WaitGroup unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        WaitGroup { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    }
}

// Barrier makes n tasks wait for each other: each wait() returns once
// all n have called it, and then the barrier can be used again.
struct Barrier {
    priv *CountBox p;
}

impl Barrier {
    fn new(int n) : Barrier unsafe { Barrier { p: countBoxNew(n < 1 ? 1 : n) } }

    // wait returns true for exactly one of the tasks of each round (the
    // last to arrive), false for the others.
    fn wait(view self) : bool unsafe {
        let b = self.p;
        spinLock(mem.addr(b[0].lock));
        let gen = b[0].gen;
        b[0].count -= 1;
        if b[0].count == 0 {
            b[0].count = b[0].size;
            b[0].gen += 1;
            waitqWakeAll(mem.addr(b[0].q), core.WAKE_OK);
            spinUnlock(mem.addr(b[0].lock));
            return true;
        }
        while b[0].gen == gen {
            wait(mem.addr(b[0].lock), mem.addr(b[0].q), 0, false);
            spinLock(mem.addr(b[0].lock));
        }
        spinUnlock(mem.addr(b[0].lock));
        false
    }

    fn clone(view self) : Barrier unsafe {
        core.atomicAdd(mem.addr(self.p[0].rc), 1);
        Barrier { p: self.p }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.p[0].rc), -1) == 1 { mem.free(self.p); }
    }
}
