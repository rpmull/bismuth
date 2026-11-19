// os on Linux and macOS.

extern c fn getpid() : i32;
extern c fn gethostname(*u8 buf, int n) : i32;

fn sysPid() : int -> int(getpid());

fn sysHostname() : str -> unsafe {
    var [256]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    gethostname(p, 255);
    core.strFromBytes(p, core.strlen(p))
}
