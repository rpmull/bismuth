// rt_sys: what the test runner needs from the OS beyond std (Windows;
// rt_sys_unix.bi is the Linux and macOS half).

@cname("_getcwd") extern c fn cGetcwd(*u8 buf, i32 n) : *u8;
@cname("_rmdir") extern c fn cRmdir(*u8 path) : i32;

// cwd is the absolute path of the working directory, with / separators.
fn cwd() : str unsafe {
    let buf = mem.alloc<u8>(4096);
    defer mem.free(buf);
    if mem.isNull(cGetcwd(buf, 4096)) { return "."; }
    core.strFromBytes(buf, core.strlen(buf)).replace("\\", "/")
}

fn removeDir(str path) : bool unsafe { cRmdir(path.cstr()) == 0 }

fn isAbs(str path) : bool {
    path.startsWith("/") || path.startsWith("\\") || (path.len() > 2 && path.byteAt(1) == u8(58))
}

fn pathListSep() : str { ";" }

// gpuLock is the GPU test lock of rt_sys_unix.bi, which only the Linux
// hosts that run release and ci jobs side by side need: none on Windows.
fn gpuLock() : i32 { i32(-1) }

fn gpuUnlock(i32 lock) {}
