// The poller of a library in an ESP-IDF project: lwIP's poll over the
// sockets tasks wait for. Its waits find lwip_poll by the address
// pollRegister notes, so that a library without sockets doesn't need lwIP.

// PollOs says what is waited for: bit 0 reading, bit 1 writing, and where
// the descriptor is in the table.
struct PollOs {
    int wants;
    int slot;
}

@cname("lwip_poll") extern c fn idfPoll(*u8 fds, u32 n, i32 timeout) : i32;
@cname("lwip_fcntl") extern c fn idfFcntl(i32 fd, i32 cmd, i32 v) : i32;

type PollFn = extern c fn(*u8, u32, i32) : i32;

const ESP_FDS = 32;
// ESP-IDF's <sys/poll.h>, which its lwIP is built with: POLLIN, POLLOUT,
// and POLLERR, POLLHUP and POLLNVAL
const LW_IN = 1;
const LW_OUT = 8;
const LW_BAD = 0xE0;

fn espFds() : **PollDesc unsafe { mem.cast<*PollDesc>(core.static<[32]int>("rt.espfds")) }

fn espPollFn() : *int unsafe { core.static<int>("rt.esppoll") }

// espReady polls fd for up to ns nanoseconds.
fn espReady(int fd, bool write, int ns) : bool unsafe {
    var int one = 0;
    let p = mem.cast<u8>(mem.addr(one));
    mem.cast<i32>(p)[0] = i32.wrap(fd);
    mem.cast<i16>(p)[2] = write ? i16(LW_OUT) : i16(LW_IN);
    idfPoll(p, 1, i32.wrap((ns + 999999) / 1000000)) > 0
}

fn espNonBlocking(int fd) unsafe { idfFcntl(i32.wrap(fd), 4, idfFcntl(i32.wrap(fd), 3, 0) | 0x4000); }

fn pollNow(int fd, bool write) : bool unsafe { espReady(fd, write, 0) }
fn pollInit() {}

fn pollRegister(*PollDesc pd) : bool unsafe {
    espPollFn()[0] = core.bitcast<int>(core.fnAddr(idfPoll));
    let t = espFds();
    for i in 0..ESP_FDS {
        if mem.isNull(t[i]) {
            t[i] = pd;
            pd[0].os.slot = i;
            pd[0].os.wants = 0;
            return true;
        }
    }
    false
}

fn pollDeregister(*PollDesc pd) unsafe { espFds()[pd[0].os.slot] = mem.null<PollDesc>(); }
fn pollArm(*PollDesc pd, bool write) unsafe { pd[0].os.wants = pd[0].os.wants | (write ? 2 : 1); }

// espWaitSome waits up to left (-1: until woken) for the sockets tasks
// wait for, if there are any. lwIP's wait can't be woken by an interrupt,
// so it lasts a hundredth of a second at a time.
fn espWaitSome(int left) unsafe {
    let t = espFds();
    var [32]int fds;
    let p = mem.cast<u8>(mem.addr(fds[0]));
    var [32]int at;
    var n = 0;
    for i in 0..ESP_FDS {
        if mem.isNull(t[i]) || t[i][0].os.wants == 0 { continue; }
        mem.cast<i32>(p)[2 * n] = i32.wrap(t[i][0].fd);
        let w = t[i][0].os.wants;
        fds[n] = (fds[n] & 0xFFFFFFFF) | (((w & 1 != 0 ? LW_IN : 0) | (w & 2 != 0 ? LW_OUT : 0)) << 32);
        at[n] = i;
        n += 1;
    }
    if n == 0 {
        espDoze(left);
        return;
    }
    let ms = left < 0 || left > 10000000 ? 10 : (left + 999999) / 1000000;
    let poll = core.bitcast<PollFn>(core.bitcast<*u8>(espPollFn()[0]));
    if poll(p, u32.wrap(n), i32.wrap(ms)) <= 0 { return; }
    for k in 0..n {
        let ev = (fds[k] >> 48) & 0xFFFF;
        if ev == 0 { continue; }
        let pd = t[at[k]];
        if mem.isNull(pd) { continue; }
        let bad = ev & LW_BAD != 0;
        let r = bad || ev & LW_IN != 0;
        let w = bad || ev & LW_OUT != 0;
        pd[0].os.wants = pd[0].os.wants & ~((r ? 1 : 0) | (w ? 2 : 0));
        pollNotify(pd, r, w);
        core.atomicStore(mem.addr(espCells()[0]), 1);
    }
}
