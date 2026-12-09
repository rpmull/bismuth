// Static files on Osmium OS via std.io.fs.

import std.io.fs;

fn fileOpen(str path) : i32 unsafe {
    match fs.open(path, .read) {
        Ok(f) => {
            // reuse fs's underlying descriptor through sysOpen via VFS
            -1
        },
        Err(_) => -1,
    }
}

fn fileClose(i32 fd) {}
fn fileSize(i32 fd) : int { -1 }
fn fileSeek(i32 fd, int off) : bool { false }

fn isDir(str path) : bool {
    match fs.stat(path) {
        Ok(fi) => fi.isDir(),
        Err(_) => false,
    }
}
