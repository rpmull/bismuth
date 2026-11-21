// static files on Linux and macOS: POSIX open, lseek and opendir.

@cname("open") extern c fn sfOpen(*u8 path, i32 flags, i32 mode) : i32;
@cname("close") extern c fn sfClose(i32 fd) : i32;
@cname("lseek") extern c fn sfLseek(i32 fd, int off, i32 whence) : int;
@cname("opendir") extern c fn sfOpendir(*u8 path) : *u8;
@cname("closedir") extern c fn sfClosedir(*u8 dir) : i32;

// fileOpen opens a file for reading (O_RDONLY): its descriptor, or -1.
fn fileOpen(str path) : i32 unsafe { sfOpen(path.cstr(), 0, 0) }

fn fileClose(i32 fd) unsafe { sfClose(fd); }

// fileSize is the file's size (and rewinds it), -1 on failure.
fn fileSize(i32 fd) : int unsafe {
    let n = sfLseek(fd, 0, 2);
    if n < 0 || sfLseek(fd, 0, 0) != 0 { return -1; }
    n
}

fn fileSeek(i32 fd, int off) : bool unsafe { sfLseek(fd, off, 0) == off }

// isDir reports whether path names a directory.
fn isDir(str path) : bool unsafe {
    let d = sfOpendir(path.cstr());
    if mem.isNull(d) { return false; }
    sfClosedir(d);
    true
}
