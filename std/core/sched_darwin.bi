// The macOS poller: one kqueue with read and write filters per descriptor,
// edge-triggered (EV_CLEAR), and a user event that wakes the worker
// waiting in kevent.

extern c fn kqueue() : i32;
extern c fn kevent(i32 kq, *u8 changes, i32 nchanges, *u8 events, i32 nevents, *u8 timeout) : i32;

// ucontext_t's uc_stack and uc_link
const UC_STACK_SP = 8;
const UC_STACK_SIZE = 16;
const UC_LINK = 32;
// MAP_PRIVATE | MAP_ANON
const MAP_STACK_FLAGS = 4098;

const EVFILT_READ = -1;
const EVFILT_WRITE = -2;
const EVFILT_USER = -10;
const EV_ADD = 1;
const EV_DELETE = 2;
const EV_CLEAR = 32;
const EV_ERROR = 16384;
const EV_EOF = 32768;
const NOTE_TRIGGER = 16777216;
const KEVENT_SIZE = 32; // ident, filter, flags, fflags, data, udata
const RT_EVENTS = 128;

struct PollState {
    i32 kq;
    *u8 evs;
    int woken;
}

fn pollState() : *PollState unsafe { core.static<PollState>("rt.pollstate") }

fn kevPut(*u8 e, int ident, int filter, int flags, int fflags, int udata) unsafe {
    memset(e, 0, KEVENT_SIZE);
    mem.cast<int>(e)[0] = ident;
    mem.cast<i16>(mem.offset(e, 8))[0] = i16.wrap(filter);
    mem.cast<u16>(mem.offset(e, 10))[0] = u16.wrap(flags);
    mem.cast<u32>(mem.offset(e, 12))[0] = u32.wrap(fflags);
    mem.cast<int>(mem.offset(e, 24))[0] = udata;
}

fn pollInit() unsafe {
    let ps = pollState();
    ps[0].kq = kqueue();
    if ps[0].kq < 0 { panic("scheduler: kqueue failed"); }
    ps[0].evs = calloc(RT_EVENTS, KEVENT_SIZE);
    var [4]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    kevPut(e, 0, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0);
    kevent(ps[0].kq, e, 1, mem.null<u8>(), 0, mem.null<u8>());
}

fn pollRegister(*PollDesc pd) : bool unsafe {
    var [8]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    let d = ptrBits(mem.cast<u8>(pd));
    kevPut(e, pd[0].fd, EVFILT_READ, EV_ADD | EV_CLEAR, 0, d);
    kevPut(mem.offset(e, KEVENT_SIZE), pd[0].fd, EVFILT_WRITE, EV_ADD | EV_CLEAR, 0, d);
    kevent(pollState()[0].kq, e, 2, mem.null<u8>(), 0, mem.null<u8>()) == 0
}

fn pollDeregister(*PollDesc pd) unsafe {
    var [8]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    kevPut(e, pd[0].fd, EVFILT_READ, EV_DELETE, 0, 0);
    kevPut(mem.offset(e, KEVENT_SIZE), pd[0].fd, EVFILT_WRITE, EV_DELETE, 0, 0);
    kevent(pollState()[0].kq, e, 2, mem.null<u8>(), 0, mem.null<u8>());
}

fn pollWait(int timeoutNs) unsafe {
    let ps = pollState();
    var [2]int ts;
    var tsp = mem.null<u8>();
    if timeoutNs >= 0 {
        ts[0] = timeoutNs / 1000000000;
        ts[1] = timeoutNs % 1000000000;
        tsp = mem.cast<u8>(mem.addr(ts));
    }
    let n = kevent(ps[0].kq, mem.null<u8>(), 0, ps[0].evs, i32(RT_EVENTS), tsp);
    var i = 0;
    while i < int(n) {
        let e = mem.offset(ps[0].evs, i * KEVENT_SIZE);
        let filter = int(mem.cast<i16>(mem.offset(e, 8))[0]);
        let flags = int(mem.cast<u16>(mem.offset(e, 10))[0]);
        let data = mem.cast<int>(mem.offset(e, 24))[0];
        if filter == EVFILT_USER {
            core.atomicStore(mem.addr(ps[0].woken), 0);
        } else if data != 0 {
            let bad = flags & (EV_ERROR | EV_EOF) != 0;
            let pd = mem.cast<PollDesc>(bitsPtr(data));
            pollNotify(pd, filter == EVFILT_READ || bad, filter == EVFILT_WRITE || bad);
        }
        i += 1;
    }
}

fn pollWake() unsafe {
    let ps = pollState();
    if !core.atomicCas(mem.addr(ps[0].woken), 0, 1) { return; }
    var [4]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    kevPut(e, 0, EVFILT_USER, 0, NOTE_TRIGGER, 0);
    kevent(ps[0].kq, e, 1, mem.null<u8>(), 0, mem.null<u8>());
}

// pollNowRaw: one poll of the pollfd at p with no wait
fn pollNowRaw(*u8 p) : bool unsafe { rtPoll(p, 1, 0) > 0 }
