// statx: the part of Linux's struct statx that install reads, decoded
// from the buffer statx(2) fills (one layout on every Linux architecture,
// read little-endian as on x86-64 and arm64): mode (u16) at byte 28, ino
// (u64) 32, size (u64) 40, dev_major (u32) 136 and dev_minor (u32) 140.
// No OS calls, so it builds (and is tested) on every host.

struct Statx {
    int mode;
    u64 ino;   // unsigned: overlay and network filesystems set the top bit
    int dev;   // major << 32 | minor
    int size;
}

fn decode(view [32]u64 buf) : Statx {
    let major = int(buf[17] & 0xFFFFFFFF);
    let minor = int(buf[17] >> 32);
    Statx {
        mode: int((buf[3] >> 32) & 0xFFFF),
        ino: buf[4],
        dev: (major << 32) | minor,
        size: int.wrap(buf[5]),
    }
}
