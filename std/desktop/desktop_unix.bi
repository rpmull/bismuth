// desktop on Linux and macOS: the working folder.

import std.io.fs;

@cname("getcwd") extern c fn c_getcwd(*u8 buf, u64 size) : *u8;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;

const SEP = "/";

fn sysCurrentDir() : str unsafe {
    let buf = mem.alloc<u8>(4096);
    defer mem.free(buf);
    if mem.isNull(c_getcwd(buf, 4096)) { return ""; }
    core.strFromBytes(buf, core.strlen(buf))
}

// sysIsFile: an executable that exists (X_OK)
fn sysIsFile(view str path) : bool unsafe { c_access(path.cstr(), 1) == 0 && !fs.isDirPath(path) }
