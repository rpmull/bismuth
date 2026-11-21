// Signals on Linux and macOS: the handler writes the signal number to a
// non-blocking pipe (the only thing it may safely do); a thread reads the
// pipe and delivers.

@cname("signal") extern c fn cSignal(i32 sig, *u8 handler) : *u8;
@cname("pipe") extern c fn cPipe(*i32 fds) : i32;
@cname("read") extern c fn cRead(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn cWrite(i32 fd, *u8 buf, int n) : int;
@cname("fcntl") extern c fn cFcntl(i32 fd, i32 cmd, i32 arg) : i32;

const HUP = 1;
const INT = 2;
const QUIT = 3;
const ALRM = 14;
const TERM = 15;

fn pipeFds() : *i32 unsafe { mem.cast<i32>(core.static<[2]int>("signal.pipe")) }

// onSignal is the C signal handler.
fn onSignal(i32 sig) unsafe {
    var u8 b = u8.wrap(int(sig));
    cWrite(pipeFds()[1], mem.addr(b), 1);
}

fn sigStart() unsafe {
    let fds = pipeFds();
    cPipe(fds);
    // the write end must never block the handler: F_SETFL O_NONBLOCK
    cFcntl(fds[1], 4, i32(O_NONBLOCK));
    cFcntl(fds[0], 2, 1); // F_SETFD FD_CLOEXEC
    cFcntl(fds[1], 2, 1);
    startThread(() => {
        var u8 b = 0;
        loop {
            let n = cRead(pipeFds()[0], mem.addr(b), 1);
            if n == 1 { deliver(int(b)); }
        }
    });
}

fn sigInstall(int sig) unsafe { cSignal(i32.wrap(sig), core.fnAddr(onSignal)); }

fn sigDefault(int sig) unsafe { cSignal(i32.wrap(sig), mem.null<u8>()); }
