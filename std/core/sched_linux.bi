// The Linux poller: one epoll instance, edge-triggered (each descriptor is
// added once, for reading and writing), and an eventfd that wakes the
// worker waiting in epoll_wait.

extern c fn epoll_create1(i32 flags) : i32;
extern c fn epoll_ctl(i32 epfd, i32 op, i32 fd, *u8 ev) : i32;
extern c fn epoll_wait(i32 epfd, *u8 evs, i32 n, i32 timeout) : i32;
extern c fn eventfd(u32 initval, i32 flags) : i32;
@cname("read") extern c fn rtRead(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn rtWrite(i32 fd, *u8 buf, int n) : int;
@cname("uname") extern c fn rtUname(*u8 buf) : i32;

// ucontext_t's uc_link and uc_stack (x86-64 and arm64 alike)
const UC_LINK = 8;
const UC_STACK_SP = 16;
const UC_STACK_SIZE = 32;
// MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE | MAP_STACK
const MAP_STACK_FLAGS = 147490;

const EPOLLIN = 1;
const EPOLLOUT = 4;
const EPOLLERR = 8;
const EPOLLHUP = 16;
const EPOLLRDHUP = 8192;
const EPOLLET = 2147483648;
const RT_EVENTS = 128;

struct PollState {
    i32 ep;
    i32 wakeFd;
    int evSize;     // sizeof(struct epoll_event): 12 on x86-64 (packed), 16 on arm64
    *u8 evs;
    int woken;      // atomic: a wake is pending in wakeFd
}

fn pollState() : *PollState unsafe { core.static<PollState>("rt.pollstate") }

fn pollInit() unsafe {
    let ps = pollState();
    ps[0].ep = epoll_create1(524288); // EPOLL_CLOEXEC
    if ps[0].ep < 0 { panic("scheduler: epoll_create1 failed"); }
    ps[0].wakeFd = eventfd(0, 526336); // EFD_CLOEXEC | EFD_NONBLOCK
    // struct utsname: six 65-byte fields, machine the fifth
    let u = calloc(1, 512);
    rtUname(u);
    let m = mem.offset(u, 260);
    ps[0].evSize = m[0] == u8(120) && m[1] == u8(56) && m[2] == u8(54) ? 12 : 16; // "x86"
    free(u);
    ps[0].evs = calloc(RT_EVENTS, 16);
    var [2]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    mem.cast<u32>(e)[0] = u32(EPOLLIN);
    // data 0 marks the wake descriptor
    epoll_ctl(ps[0].ep, 1, ps[0].wakeFd, e);
}

fn evPut(*u8 e, int size, u32 events, int data) unsafe {
    mem.cast<u32>(e)[0] = events;
    let d = mem.offset(e, size == 12 ? 4 : 8);
    var x = data;
    memcpy(d, mem.cast<u8>(mem.addr(x)), 8);
}

fn pollRegister(*PollDesc pd) : bool unsafe {
    let ps = pollState();
    var [2]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    evPut(e, ps[0].evSize, u32.wrap(EPOLLIN | EPOLLOUT | EPOLLRDHUP | EPOLLET), ptrBits(mem.cast<u8>(pd)));
    epoll_ctl(ps[0].ep, 1, i32.wrap(pd[0].fd), e) == 0
}

fn pollDeregister(*PollDesc pd) unsafe {
    var [2]int ev;
    epoll_ctl(pollState()[0].ep, 2, i32.wrap(pd[0].fd), mem.cast<u8>(mem.addr(ev)));
}

// pollWait waits up to timeoutNs (-1: no limit) for sockets, and wakes the
// tasks waiting on those that became ready.
fn pollWait(int timeoutNs) unsafe {
    let ps = pollState();
    var ms = -1;
    if timeoutNs >= 0 { ms = (timeoutNs + 999999) / 1000000; }
    if ms > 2147483647 { ms = 2147483647; }
    let n = epoll_wait(ps[0].ep, ps[0].evs, i32(RT_EVENTS), i32.wrap(ms));
    var i = 0;
    while i < int(n) {
        let e = mem.offset(ps[0].evs, i * ps[0].evSize);
        let ev = int(mem.cast<u32>(e)[0]);
        var int data = 0;
        memcpy(mem.cast<u8>(mem.addr(data)), mem.offset(e, ps[0].evSize == 12 ? 4 : 8), 8);
        if data == 0 {
            var int buf = 0;
            rtRead(ps[0].wakeFd, mem.cast<u8>(mem.addr(buf)), 8);
            core.atomicStore(mem.addr(ps[0].woken), 0);
        } else {
            let bad = ev & (EPOLLERR | EPOLLHUP) != 0;
            pollNotify(mem.cast<PollDesc>(bitsPtr(data)), bad || ev & (EPOLLIN | EPOLLRDHUP) != 0, bad || ev & EPOLLOUT != 0);
        }
        i += 1;
    }
}

fn pollWake() unsafe {
    let ps = pollState();
    if !core.atomicCas(mem.addr(ps[0].woken), 0, 1) { return; }
    var int one = 1;
    rtWrite(ps[0].wakeFd, mem.cast<u8>(mem.addr(one)), 8);
}
