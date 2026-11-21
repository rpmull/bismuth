// std.os.unix on Linux: process groups and sessions, signals, users,
// uname, resource limits, file system space, load, ioctl and its request
// codes, and interface ioctls on the loopback device. Values that differ
// between machines are checked, not printed.

import std.os;
import std.os.unix;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

@cname("pipe") extern c fn c_pipe(*i32 fds) : i32;
@cname("write") extern c fn c_write(i32 fd, *u8 p, int n) : int;
@cname("close") extern c fn c_close(i32 fd) : i32;

fn main() {
    // ---- processes
    check("pid", unix.pid() == os.pid() && unix.ppid() > 0 && unix.ppid() != unix.pid());
    check("getpgid", unix.getpgid().or(-1) == unix.getpgid(unix.pid()).or(-2));
    check("getsid", unix.getsid().or(-1) > 0);
    // become a process group leader: then setsid must fail with EPERM
    unix.setpgid(0, 0).expect("setpgid");
    check("setpgid", unix.getpgid().or(-1) == unix.pid());
    match unix.setsid() {
        Ok(s) => check("setsid refused for a group leader", false),
        Err(e) => check("setsid refused for a group leader", e.code == unix.EPERM && e.isPermission()),
    }
    check("killpg 0", unix.killpg(unix.pid(), 0).isOk());
    check("kill 0", unix.kill(unix.pid(), 0).isOk());
    check("processExists", unix.processExists(unix.pid()) && !unix.processExists(0) && !unix.processExists(2147483647));
    match unix.kill(2147483647, 0) {
        Ok(_) => check("kill ESRCH", false),
        Err(e) => {
            check("kill ESRCH", e.code == unix.ESRCH);
            print("{e}");
        },
    }
    check("signal numbers", unix.SIGTERM == 15 && unix.SIGUSR1 == 10 && unix.SIGCHLD == 17);

    // ---- users
    let u = unix.userById(unix.uid());
    if u == null {
        check("userById", false);
    } else {
        check("userById", u.uid == unix.uid() && u.name.len() > 0 && u.home.startsWith("/"));
        let again = unix.userByName(u.name);
        check("userByName", again != null && again.uid == u.uid && again.gid == u.gid);
        check("userName", (unix.userName(unix.uid()) ?? "") == u.name);
    }
    check("no such user", unix.userByName("no-such-user-bismuth-test") == null);
    check("ids", unix.euid() >= 0 && unix.gid() >= 0 && unix.egid() >= 0);

    // ---- uname
    let n = unix.uname().expect("uname");
    check("uname", n.sysname == "Linux" && (n.machine == "x86_64" || n.machine == "aarch64") && n.release.len() > 0);
    check("uname nodename", n.nodename == os.hostname());

    // ---- resource limits
    let l = unix.getrlimit(.Nofile).expect("getrlimit");
    let soft = l.soft ?? -1;
    check("getrlimit", soft > 0);
    let raised = unix.raiseNofileLimit().expect("raiseNofileLimit");
    let after = unix.getrlimit(.Nofile).expect("getrlimit");
    check("raiseNofileLimit", raised >= soft && (after.soft ?? -1) == raised && after.hard == l.hard);
    unix.setrlimit(.Nofile, unix.Limit { soft: 256, hard: after.hard }).expect("setrlimit");
    check("setrlimit", (unix.getrlimit(.Nofile).expect("getrlimit").soft ?? -1) == 256);
    unix.setrlimit(.Nofile, after).expect("setrlimit");
    let core = unix.getrlimit(.Core).expect("getrlimit core");
    check("getrlimit core", core.hard == null || core.hard >= (core.soft ?? 0));

    // ---- file systems
    let fsx = unix.statvfs("/").expect("statvfs");
    check("statvfs", fsx.total > 0 && fsx.free <= fsx.total && fsx.available <= fsx.free && fsx.blockSize > 0);
    match unix.statvfs("/no/such/dir") {
        Ok(_) => check("statvfs missing", false),
        Err(e) => {
            check("statvfs missing", e.isNotFound());
            print("{e}");
        },
    }

    // ---- load
    let si = unix.sysinfo().expect("sysinfo");
    check("sysinfo", si.uptime > 0 && si.totalRam > 0 && si.freeRam <= si.totalRam && si.procs > 0 && si.freeSwap <= si.totalSwap);
    let (l1, l5, l15) = unix.loadavg().expect("loadavg");
    check("loadavg", l1 >= 0.0 && l5 >= 0.0 && l15 >= 0.0 && si.load1 >= 0.0);
    let up = unix.uptime().expect("uptime");
    check("uptime", up >= si.uptime && up - si.uptime < 60);

    // ---- ioctl request codes (linux/if_tun.h, asm-generic/ioctl.h)
    print("TUNSETIFF {unix.iow(int('T'), 202, 4):hex}");
    print("TUNGETIFF {unix.ior(int('T'), 210, 4):hex}");
    print("io {unix.io(int('T'), 1):hex} iowr {unix.iowr(int('V'), 0, 104):hex} ioc {unix.ioc(unix.IOC_READ, 1, 2, 16383):hex}");
    let req = unix.iowr(int('V'), 5, 88);
    check("iocDir/iocSize", unix.iocDir(req) == unix.IOC_READ | unix.IOC_WRITE && unix.iocSize(req) == 88);

    // ---- ioctl: FIONREAD on a pipe
    unsafe {
        var [2]i32 fds;
        c_pipe(mem.cast<i32>(mem.addr(fds)));
        c_write(fds[1], "hello".cstr(), 5);
        var i32 avail = 0;
        unix.ioctl(fds[0], 21531, mem.cast<u8>(mem.addr(avail))).expect("FIONREAD");   // 0x541b
        check("ioctl FIONREAD", avail == 5);
        // FIONREAD encodes no size: the checked form refuses it
        match unix.ioctlWith(fds[0], 21531, ref avail) {
            Ok(_) => check("ioctlWith refuses an unsized request", false),
            Err(e) => check("ioctlWith refuses an unsized request", e.code == unix.EINVAL),
        }
        // a sized request whose size is not the argument's
        var u64 wide = 0;
        match unix.ioctlWith(fds[0], unix.ior(int('T'), 210, 4), ref wide) {
            Ok(_) => check("ioctlWith refuses a size mismatch", false),
            Err(e) => check("ioctlWith refuses a size mismatch", e.code == unix.EINVAL),
        }
        // TUNGETIFF on a pipe: the right size, but the wrong device
        var u32 flags = 0;
        match unix.ioctlWith(fds[0], unix.ior(int('T'), 210, 4), ref flags) {
            Ok(_) => check("ioctlWith passes the call on", false),
            Err(e) => check("ioctlWith passes the call on", e.code == 25 || e.code == unix.EINVAL || e.code == unix.EBADF),   // ENOTTY
        }

        // ---- descriptors
        check("waitReadable ready", unix.waitReadable(fds[0], 0).expect("poll"));
        unix.setNonBlocking(fds[1], true).expect("O_NONBLOCK");
        unix.setCloseOnExec(fds[1]).expect("FD_CLOEXEC");
        c_close(fds[0]);
        c_close(fds[1]);
        var [2]i32 empty;
        c_pipe(mem.cast<i32>(mem.addr(empty)));
        check("waitReadable timeout", !unix.waitReadable(empty[0], 20).expect("poll"));
        c_close(empty[0]);
        c_close(empty[1]);
    }

    // ---- interfaces: the loopback device needs no privileges to read
    let fl = unix.interfaceFlags("lo").expect("SIOCGIFFLAGS lo");
    check("lo flags", (fl & unix.IFF_UP) != 0 && (fl & unix.IFF_LOOPBACK) != 0);
    check("lo mtu", unix.interfaceMtu("lo").expect("SIOCGIFMTU lo") >= 1280);
    match unix.interfaceMtu("nosuchif0") {
        Ok(_) => check("missing interface", false),
        Err(e) => {
            check("missing interface", e.isNotFound());
            print("{e}");
        },
    }
    check("bad interface name", unix.interfaceMtu("a-name-longer-than-15").isErr());

    // ---- IPv4 text
    print("{unix.parseIpv4("10.7.0.1").or(0):hex} {unix.parseIpv4("255.255.255.255").or(0):hex} {unix.parseIpv4("0.0.0.0").or(1)}");
    for bad in ["1.2.3", "1.2.3.4.5", "256.1.1.1", "01.2.3.4", "1..2.3", "a.b.c.d", "", "1.2.3.4 "] {
        check("reject \"{bad}\"", unix.parseIpv4(bad).isErr());
    }
    print("{unix.prefixMask(24):hex} {unix.prefixMask(0)} {unix.prefixMask(32):hex} {unix.prefixMask(17):hex}");
}
