// stdio on Windows: the language server's reads and writes on its
// standard input and output (the C runtime's _read and _write, in binary
// mode as the runtime sets them), and waiting for input: Windows has no
// poll for pipes, so the pipe is peeked until bytes arrive.

@cname("_read") extern c fn c_read(i32 fd, *u8 buf, u32 n) : i32;
@cname("_write") extern c fn c_write(i32 fd, *u8 buf, u32 n) : i32;
@link("kernel32") extern c fn GetStdHandle(u32 which) : *u8;
@link("kernel32") extern c fn PeekNamedPipe(*u8 h, *u8 buf, u32 n, *u32 got, *u32 avail, *u32 left) : i32;
@link("kernel32") extern c fn GetTickCount64() : u64;
@link("kernel32") @cname("Sleep") extern c fn sleepMs(u32 ms);

// STD_INPUT_HANDLE, (DWORD)-10
const STD_INPUT = 4294967286;

fn readFd(int fd, *u8 buf, int n) : int unsafe { int(c_read(i32.wrap(fd), buf, u32.wrap(n))) }

fn writeFd(int fd, *u8 p, int n) : int unsafe { int(c_write(i32.wrap(fd), p, u32.wrap(n))) }

// waitReadable waits up to ms milliseconds (-1: forever) for input on
// standard input. Input that is not a pipe (a file, a console) counts as
// readable: the read that follows finds out.
fn waitReadable(int fd, int ms) : bool unsafe {
    let h = GetStdHandle(u32.wrap(STD_INPUT));
    let start = int(GetTickCount64());
    loop {
        var u32 avail = 0;
        if PeekNamedPipe(h, mem.null<u8>(), u32(0), mem.null<u32>(), mem.addr(avail), mem.null<u32>()) == 0 { return true; }
        if avail > u32(0) { return true; }
        if ms >= 0 && int(GetTickCount64()) - start >= ms { return false; }
        sleepMs(u32(5));
    }
}
