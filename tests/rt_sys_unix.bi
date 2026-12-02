// rt_sys: what the test runner needs from the OS beyond std (Linux and
// macOS; rt_sys_windows.bi is the Windows half).

import std.io.fs;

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

@cname("open") extern c fn cOpen(*u8 path, i32 flags, ...) : i32;
@cname("close") extern c fn cClose(i32 fd) : i32;
@cname("flock") extern c fn cFlock(i32 fd, i32 op) : i32;

const GPU_LOCK = "/tmp/bismuth-gpu-tests.lock";

// gpuLock takes the host's GPU test lock, waiting while another runner (a
// concurrent release or ci run on the same host) holds it, so two runs
// never share the GPU (#690); it returns the lock to give to gpuUnlock, or
// -1 when there is no lock to take (the runner goes on without it).
fn gpuLock() : i32 unsafe {
    if !fs.exists(GPU_LOCK) {
        fs.write(GPU_LOCK, "").or({});
        fs.chmod(GPU_LOCK, 438).or({});   // 0666: runners of other users share it
    }
    let fd = cOpen(GPU_LOCK.cstr(), i32(0));   // O_RDONLY: flock needs no write access
    if fd < 0 { return i32(-1); }
    if cFlock(fd, i32(6)) != 0 {   // LOCK_EX | LOCK_NB
        eprint("runner: waiting for another run's GPU tests ({GPU_LOCK})");
        if cFlock(fd, i32(2)) != 0 {   // LOCK_EX
            cClose(fd);
            return i32(-1);
        }
    }
    fd
}

// gpuUnlock lets the next runner's GPU tests start.
fn gpuUnlock(i32 lock) unsafe { if lock >= 0 { cClose(lock); } }
