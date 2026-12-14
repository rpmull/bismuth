// opener on OSMX.

import std.io.fs;

fn sysOpen(str target, bool isPath) : void ! OpenError {
    OpenError.Failed("no default opener registered for {target} on OSMX")
}

fn sysReveal(str path) : void ! OpenError {
    let dir = fs.isDirPath(path) ? path : desktop.parentDir(path);
    sysOpen(dir, true)
}
