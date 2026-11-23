// os on Linux: where environ is, and /proc/self/exe.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "linux";

@cname("dlsym") extern c fn c_dlsym(*u8 handle, *u8 name) : *u8;

// environ is a data symbol: dlsym finds it where an extern declaration
// cannot (bic has no extern variables yet).
fn environ() : **u8 unsafe {
    let p = c_dlsym(mem.null<u8>(), "environ".cstr());
    if mem.isNull(p) { return mem.null<*u8>(); }
    mem.cast<**u8>(p)[0]
}

fn sysExePath() : str ! fs.IoError { fs.readLink("/proc/self/exe") }
