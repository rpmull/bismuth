// stdio on Linux and macOS: the language server's reads, writes and
// waits on its standard input and output (read, write, poll).

@cname("read") extern c fn c_read(i32 fd, *u8 buf, int n) : int;
@cname("write") extern c fn c_write(i32 fd, *u8 buf, int n) : int;
@cname("poll") extern c fn c_poll(*u8 fds, u64 n, i32 timeout) : i32;

// readFd reads at most n bytes into buf; 0 at the end of input, -1 for an error.
fn readFd(int fd, *u8 buf, int n) : int unsafe { c_read(i32.wrap(fd), buf, n) }

// writeFd writes at most n bytes from p and returns how many it wrote.
fn writeFd(int fd, *u8 p, int n) : int unsafe { c_write(i32.wrap(fd), p, n) }

// waitReadable waits up to ms milliseconds (-1: forever) for input on fd.
fn waitReadable(int fd, int ms) : bool unsafe {
    var [8]u8 pfd;
    let p = mem.cast<u8>(mem.addr(pfd));
    mem.cast<i32>(p)[0] = i32.wrap(fd);
    mem.cast<i16>(mem.offset(p, 4))[0] = i16.wrap(1);
    mem.cast<i16>(mem.offset(p, 6))[0] = i16.wrap(0);
    var t = ms;
    if t > 2000000000 { t = 2000000000; }
    c_poll(p, u64.wrap(1), i32.wrap(t)) > 0
}
