// Static files on the ESP32 chips: std.io.fs's.

import std.io.fs;

fn fileOpen(str path) : i32 unsafe { fs.sysOpen(path, i32.wrap(fs.O_RDONLY), 0) }
fn fileClose(i32 fd) unsafe { fs.c_close(fd); }

fn fileSize(i32 fd) : int unsafe {
    let end = fs.c_lseek(fd, 0, 2);
    fs.c_lseek(fd, 0, 0);
    end
}

fn fileSeek(i32 fd, int off) : bool unsafe { fs.c_lseek(fd, off, 0) >= 0 }

fn isDir(str path) : bool {
    match fs.stat(path) {
        Ok(fi) => fi.isDir(),
        Err(_) => false,
    }
}
