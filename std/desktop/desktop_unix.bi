// desktop on Linux and macOS: the path separator and finding programs.

import std.io.fs;

@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;

const SEP = "/";

// sysIsFile: an executable that exists (X_OK)
fn sysIsFile(view str path) : bool unsafe { c_access(path.cstr(), 1) == 0 && !fs.isDirPath(path) }
