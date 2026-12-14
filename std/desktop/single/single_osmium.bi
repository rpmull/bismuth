// single on Osmium OS: uses a PID lockfile under /run (or /tmp).

import std.io.fs;

struct SysState {
    str lockPath;
}

fn lockFile(view str appId) : str {
    let base = fs.exists("/run") ? "/run" : "/tmp";
    "{base}/{appId}.lock"
}

fn sysAcquire(view str appId, Chan<Message> ch) : *SysState? ! SingleError unsafe {
    let lp = lockFile(appId);
    let _ = fs.write(lp, "{os.pid()}\n");
    let st = mem.alloc<SysState>(1);
    mem.write(st, 0, SysState { lockPath: lp });
    st
}

fn sysSend(view str appId, List<u8> data, Duration timeout) : void ! SingleError {}

fn sysRelease(*SysState st) unsafe {
    if mem.isNull(mem.cast<u8>(st)) { return; }
    let _ = fs.remove(st[0].lockPath);
    mem.drop(st, 0);
    mem.free(st);
}
