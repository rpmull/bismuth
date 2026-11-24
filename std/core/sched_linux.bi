// The Linux poller: one epoll instance, edge-triggered (each descriptor is
// added once, for reading and writing), and an eventfd that wakes the
// worker waiting in epoll_wait.

extern c fn epoll_create1(i32 flags) : i32;
extern c fn epoll_ctl(i32 epfd, i32 op, i32 fd, *u8 ev) : i32;
@cname("syscall") extern c fn rtSyscall(int nr, int a, int b, int c, int d, int e, int f) : int;
extern c fn eventfd(u32 initval, i32 flags) : i32;
@cname("read") extern c fn rtRead(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn rtWrite(i32 fd, *u8 buf, int n) : int;
@cname("uname") extern c fn rtUname(*u8 buf) : i32;
@cname("fcntl") extern c fn rtFcntl(i32 fd, i32 cmd, ...) : i32;
@cname("getrlimit") extern c fn rtGetrlimit(i32 resource, *u8 rl) : i32;

extern c fn getcontext(*u8 uc) : i32;
extern c fn makecontext(*u8 uc, *u8 f, i32 argc, ...);
extern c fn setcontext(*u8 uc) : i32;

// ucontext_t's uc_link and uc_stack (x86-64 and arm64 alike)
const UC_LINK = 8;
const UC_STACK_SP = 16;
const UC_STACK_SIZE = 32;

// fiberStart runs fiberMain on the RT_STACK bytes at stack, with uc (a
// ucontext buffer) as scratch; it does not return.
fn fiberStart(*u8 uc, *u8 stack) unsafe {
    getcontext(uc);
    mem.write(mem.cast<*u8>(mem.offset(uc, UC_LINK)), 0, mem.null<u8>());
    mem.write(mem.cast<*u8>(mem.offset(uc, UC_STACK_SP)), 0, stack);
    mem.write(mem.cast<int>(mem.offset(uc, UC_STACK_SIZE)), 0, RT_STACK);
    makecontext(uc, core.fnAddr(fiberMain), 0);
    setcontext(uc);
}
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
    // SYS_epoll_pwait and SYS_ppoll for the machine: the poller's waits
    // and pollNow's looks go through syscall(), not libc's epoll_wait and
    // poll, which are thread-cancellation points (two atomic operations
    // around each call; Bismuth never cancels threads)
    int nrEpollPwait;
    int nrPpoll;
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
    let x86 = m[0] == u8(120) && m[1] == u8(56) && m[2] == u8(54); // "x86"
    ps[0].evSize = x86 ? 12 : 16;
    ps[0].nrEpollPwait = x86 ? 281 : 22;
    ps[0].nrPpoll = x86 ? 271 : 73;
    free(u);
    ps[0].evs = calloc(RT_EVENTS, 16);
    var [2]int ev;
    let e = mem.cast<u8>(mem.addr(ev));
    mem.cast<u32>(e)[0] = u32(EPOLLIN);
    // data 0 marks the wake descriptor
    epoll_ctl(ps[0].ep, 1, ps[0].wakeFd, e);
    fdTableReserve(ps[0].wakeFd);
}

// RT_FD_RESERVE is how many descriptors the process's table holds from
// the start (fewer when the soft RLIMIT_NOFILE is lower).
const RT_FD_RESERVE = 1024;

// fdTableReserve grows the descriptor table to RT_FD_RESERVE entries now,
// while the scheduler has started no thread (fd is any open descriptor).
// Linux grows the table on demand, and once threads share it each growth
// waits out an RCU grace period (expand_fdtable's synchronize_rcu): for
// several milliseconds every thread opening a descriptor (socket, accept)
// is stuck, the monitor counts those workers blocked and starts more, and
// a burst of new connections ran on twice the workers and slower (#579).
fn fdTableReserve(i32 fd) unsafe {
    var [2]int lim;
    var n = RT_FD_RESERVE;
    // RLIMIT_NOFILE is 7 on x86-64 and arm64; rlim_cur comes first
    if rtGetrlimit(7, mem.cast<u8>(mem.addr(lim))) == 0 && lim[0] >= 0 && lim[0] < n { n = lim[0]; }
    if n <= 64 || fd < 0 { return; }
    // F_DUPFD (0): the lowest free descriptor from n - 1 up, so an open
    // one there is left alone
    let d = rtFcntl(fd, 0, i32(n - 1));
    if d >= 0 { rtClose(d); }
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
    // epoll_pwait with no signal mask is epoll_wait (arm64 has only the former)
    let n = i32.wrap(rtSyscall(ps[0].nrEpollPwait, int(ps[0].ep), ptrBits(ps[0].evs), RT_EVENTS, ms, 0, 8));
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

// pollNowRaw: one poll of the pollfd at p with no wait, as ppoll with a
// zero timeout (arm64 has no poll)
fn pollNowRaw(*u8 p) : bool unsafe {
    var [2]int ts;
    ts[0] = 0;
    ts[1] = 0;
    rtSyscall(pollState()[0].nrPpoll, ptrBits(p), 1, ptrBits(mem.cast<u8>(mem.addr(ts))), 0, 8, 0) > 0
}
