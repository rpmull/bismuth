// ostat on Osmium OS.

import std.io.fs;
import std.os;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_CREAT = 64;
const O_EXCL = 128;
const O_TRUNC = 512;
const O_APPEND = 1024;
const O_CLOEXEC = 0;

fn hostOS() : str { "osmium" }

fn statRaw(view str p, bool follow, ref int mode, ref u64 ino, ref int dev, ref int size) : bool {
    match fs.stat("{p}") {
        Ok(fi) => {
            var m = fi.mode & 4095;
            if fi.isDir() { m = m | 16384; } else if fi.isFile() { m = m | 32768; }
            mode = m;
            ino = u64.wrap(fi.inode);
            dev = fi.device;
            size = fi.size;
            true
        },
        Err(_) => false,
    }
}

fn executable(ref str err) : str {
    match os.exePath() {
        Ok(p) => p,
        Err(e) => {
            err = "{e}";
            ""
        },
    }
}

fn machine() : str { "x86_64" }

fn errText() : str unsafe {
    let e = int(core.errnoPtr()[0]);
    match e {
        2 => "no such file or directory",
        13 => "permission denied",
        17 => "file exists",
        20 => "not a directory",
        21 => "is a directory",
        _ => "error {e}",
    }
}
