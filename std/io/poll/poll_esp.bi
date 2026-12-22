// Readiness on the ESP32 chips: the scheduler's (sched_espidf.bi: lwIP's
// sockets; a program of its own has no descriptors that wait).

const O_NONBLOCK = 0x4000;
const EAGAIN = 11;
const EINTR = 4;

fn pollOnce(int fd, bool write, int ns) : bool unsafe { core.espReady(fd, write, ns) }
fn setNonBlocking(int fd) unsafe { core.espNonBlocking(fd); }

fn wouldBlock() : bool unsafe {
    let e = int(core.errnoPtr()[0]);
    e == EAGAIN || e == EINTR
}

async fn waitHandle(int h, Duration timeout = 0.s) : void ! PollError unsafe { await wait(h, false, timeout) }
