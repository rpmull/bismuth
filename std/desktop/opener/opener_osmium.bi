// opener on Osmium OS.

import std.io.fs;

fn sysOpen(str target, bool isPath) : void ! OpenError {
    OpenError.Failed("no default opener registered for {target} on Osmium")
}

fn sysReveal(str path) : void ! OpenError {
    let dir = fs.isDirPath(path) ? path : desktop.parentDir(path);
    sysOpen(dir, true)
}
