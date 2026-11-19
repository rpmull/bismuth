// os on Windows.

@cname("_getpid") extern c fn crtGetpid() : i32;
@link("kernel32") extern c fn GetComputerNameExA(i32 kind, *u8 buf, *u32 size) : i32;

fn sysPid() : int -> int(crtGetpid());

fn sysHostname() : str -> unsafe {
    var [256]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    var u32 n = 255;
    // ComputerNameDnsHostname, the name gethostname gives elsewhere
    if GetComputerNameExA(1, p, mem.addr(n)) == 0 { return ""; }
    core.strFromBytes(p, int(n))
}
