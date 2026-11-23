// desktop on macOS: ~/Library/Application Support and
// _NSGetExecutablePath.

import std.io.fs;

@cname("_NSGetExecutablePath") extern c fn c_nsGetExecutablePath(*u8 buf, *u32 size) : i32;

fn sysConfigBase() : str { "{os.env("HOME") ?? "/tmp"}/Library/Application Support" }

fn sysExePath() : str unsafe {
    var u32 n = 4096;
    let buf = mem.alloc<u8>(4096);
    defer mem.free(buf);
    if c_nsGetExecutablePath(buf, mem.addr(n)) != 0 { return ""; }
    let p = core.strFromBytes(buf, core.strlen(buf));
    fs.realPath(p).or(p)
}
