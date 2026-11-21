// std.io.poll: waiting on a plain descriptor (a pipe) from tasks.
import std.io.poll;

extern c fn pipe(*i32 fds) : i32;
extern c fn write(i32 fd, *u8 buf, int n) : int;
extern c fn read(i32 fd, *u8 buf, int n) : int;
extern c fn close(i32 fd) : i32;

async fn reader(int fd) : str unsafe {
    var [64]u8 buf;
    loop {
        let n = read(i32.wrap(fd), mem.cast<u8>(mem.addr(buf)), 64);
        if n > 0 {
            var b = StrBuf.new();
            var i = 0;
            while i < n {
                ref b.writeByte(buf[i]);
                i += 1;
            }
            return b.str();
        }
        if n < 0 && poll.wouldBlock() {
            match await poll.readable(fd, 5.s) {
                Ok(v) => { continue; },
                Err(e) => { return "error {e}"; },
            }
        }
        return "eof";
    }
}

async fn stuck(int fd) : str {
    match await poll.readable(fd) {
        Ok(v) => "readable",
        Err(e) => "{e}",
    }
}

fn main() unsafe {
    var [2]i32 fds;
    pipe(mem.addr(fds[0]));
    poll.setNonBlocking(int(fds[0]));
    let t = spawn reader(int(fds[0]));
    sleep(10.ms);
    let msg = "from the pipe";
    write(fds[1], msg.cstr(), msg.len());
    print(await t);
    print("timeout: {(await poll.readable(int(fds[0]), 5.ms)).isErr()}");
    let s = spawn stuck(int(fds[0]));
    sleep(10.ms);
    poll.forget(int(fds[0]));
    print("forgotten: {await s}");
    close(fds[0]);
    close(fds[1]);
}
