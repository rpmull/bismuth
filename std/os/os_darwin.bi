// os on macOS: where environ is, and _NSGetExecutablePath.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "macos";

@cname("_NSGetEnviron") extern c fn c_nsGetEnviron() : ***u8;

fn environ() : **u8 unsafe { c_nsGetEnviron()[0] }

@cname("_NSGetExecutablePath") extern c fn c_nsGetExecutablePath(*u8 buf, *u32 size) : i32;

// sysExePath asks dyld for the path the program was started by (which
// may hold symbolic links and ".."), growing the buffer to the size it
// reports, then resolves it with realpath (keeping dyld's path when that
// fails).
fn sysExePath() : str ! fs.IoError unsafe {
    var u32 n = 1024;
    loop {
        let cap = n;
        let buf = core.malloc(int(cap));
        if c_nsGetExecutablePath(buf, mem.addr(n)) == 0 {
            let p = core.strFromBytes(buf, core.strlen(buf));
            core.free(buf);
            return fs.realPath(p).or(p);
        }
        core.free(buf);
        if n <= cap { n = cap * 2; }
    }
}
