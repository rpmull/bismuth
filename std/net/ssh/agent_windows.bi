// ssh-agent on Windows: OpenSSH's agent listens on a named pipe, opened
// and used as a file.

@link("kernel32") @cname("CreateFileA") extern c fn agentCreateFile(*u8 name, u32 access, u32 share, *u8 sec, u32 disposition, u32 flags, *u8 template) : *u8;
@link("kernel32") @cname("ReadFile") extern c fn agentReadFile(*u8 h, *u8 buf, u32 n, *u32 got, *u8 overlapped) : i32;
@link("kernel32") @cname("WriteFile") extern c fn agentWriteFile(*u8 h, *u8 buf, u32 n, *u32 put, *u8 overlapped) : i32;
@link("kernel32") @cname("CloseHandle") extern c fn agentCloseHandle(*u8 h) : i32;

fn defaultAgentPath() : str { os.env("SSH_AUTH_SOCK") ?? r"\\.\pipe\openssh-ssh-agent" }

// agentOpen opens the pipe; -1 on failure.
fn agentOpen(view str path) : int unsafe {
    // GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING
    let h = agentCreateFile(path.cstr(), 0xc0000000, 0, mem.null<u8>(), 3, 0, mem.null<u8>());
    let v = core.bitcast<int>(h);
    if v == -1 || v == 0 { return -1; }
    v
}

fn agentWrite(int h, *u8 p, int n) : bool unsafe {
    var off = 0;
    while off < n {
        var u32 put = 0;
        if agentWriteFile(core.bitcast<*u8>(h), mem.offset(p, off), u32.wrap(n - off), mem.addr(put), mem.null<u8>()) == 0 || put == 0 { return false; }
        off += int(put);
    }
    true
}

fn agentRead(int h, *u8 p, int n) : bool unsafe {
    var off = 0;
    while off < n {
        var u32 got = 0;
        if agentReadFile(core.bitcast<*u8>(h), mem.offset(p, off), u32.wrap(n - off), mem.addr(got), mem.null<u8>()) == 0 || got == 0 { return false; }
        off += int(got);
    }
    true
}

fn agentClose(int h) unsafe { agentCloseHandle(core.bitcast<*u8>(h)); }
