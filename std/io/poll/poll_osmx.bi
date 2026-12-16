// Descriptor readiness on OSMX.

@cname("__bi_cpu_syscall") unsafe extern c fn osmPollSyscall(*u64 regs);

const O_NONBLOCK = 2048;
const EAGAIN = 11;
const EINTR = 4;

// pollOnce: init's descriptors (everything a program has but netd's
// sockets, numbered from 10000) wait in init's VFS_POLL; a netd socket is
// taken as ready, for its caller to try
fn pollOnce(int fd, bool write, int ns) : bool unsafe {
    if fd >= 0 && fd < 10000 { return core.osmInitReady(fd, write, ns); }
    true
}

fn setNonBlocking(int fd) unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64(2);
    r[1] = u64(5);
    r[2] = u64((16 << 16) | 3);
    r[3] = u64.wrap(fd);
    r[4] = u64(5);
    r[5] = u64(1);
    osmPollSyscall(mem.addr(r[0]));
}

fn wouldBlock() : bool unsafe {
    let e = int(core.errnoPtr()[0]);
    e == EAGAIN || e == EINTR
}

async fn waitHandle(int h, Duration timeout = 0.s) : void ! PollError unsafe { await wait(h, false, timeout) }
