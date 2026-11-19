// fs numbers for macOS.

// The 64-bit-inode versions, as the SDK headers name them on x86-64.
@cname("opendir$INODE64") extern c fn c_opendir(*u8 path) : *u8;
@cname("readdir$INODE64") extern c fn c_readdir(*u8 dir) : *u8;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 512;
const O_TRUNC = 1024;

fn dirOpen(str path) : *u8 -> unsafe { c_opendir(path.cstr()) };

// dirNext returns the next entry's name, or null at the end. struct dirent:
// d_ino u64, d_seekoff u64, d_reclen u16, d_namlen u16, d_type u8, d_name.
fn dirNext(*u8 d) : *u8 -> unsafe {
    let e = c_readdir(d);
    if mem.isNull(e) { return e; }
    mem.offset(e, 21)
}
