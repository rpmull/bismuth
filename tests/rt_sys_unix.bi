// rt_sys: what the test runner needs from the OS beyond std (Linux and
// macOS; rt_sys_windows.bi is the Windows half).

@cname("getcwd") extern c fn cGetcwd(*u8 buf, int n) : *u8;
@cname("rmdir") extern c fn cRmdir(*u8 path) : i32;

// cwd is the absolute path of the working directory.
fn cwd() : str unsafe {
    let buf = mem.alloc<u8>(4096);
    defer mem.free(buf);
    if mem.isNull(cGetcwd(buf, 4096)) { return "."; }
    core.strFromBytes(buf, core.strlen(buf))
}

fn removeDir(str path) : bool unsafe { cRmdir(path.cstr()) == 0 }

fn isAbs(str path) : bool { path.startsWith("/") }

fn pathListSep() : str { ":" }
