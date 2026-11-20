// fs on Linux and macOS: POSIX file calls. Flags and the dirent layout are
// in fs_linux.bi and fs_darwin.bi.

@cname("open") extern c fn c_open(*u8 path, i32 flags, i32 mode) : i32;
@cname("close") extern c fn c_close(i32 fd) : i32;
@cname("unlink") extern c fn c_unlink(*u8 path) : i32;
@cname("mkdir") extern c fn c_mkdir(*u8 path, i32 mode) : i32;
@cname("access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("chmod") extern c fn c_chmod(*u8 path, i32 mode) : i32;
@cname("closedir") extern c fn c_closedir(*u8 dir) : i32;
@cname("lseek") extern c fn c_lseek(i32 fd, int off, i32 whence) : int;

const O_BINARY = 0;

fn dirClose(*u8 d) unsafe { c_closedir(d); }
