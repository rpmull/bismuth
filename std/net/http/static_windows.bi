// static files on Windows: the Universal C Runtime's _open and _lseeki64,
// and GetFileAttributesA.

@cname("_open") extern c fn sfOpen(*u8 path, i32 flags, i32 mode) : i32;
@cname("_close") extern c fn sfClose(i32 fd) : i32;
@cname("_lseeki64") extern c fn sfLseek(i32 fd, int off, i32 whence) : int;
@link("kernel32") extern c fn GetFileAttributesA(*u8 path) : u32;

// fileOpen opens a file for reading (_O_RDONLY | _O_BINARY): its
// descriptor, or -1.
fn fileOpen(str path) : i32 unsafe { sfOpen(path.cstr(), 32768, 0) }

fn fileClose(i32 fd) unsafe { sfClose(fd); }

// fileSize is the file's size (and rewinds it), -1 on failure.
fn fileSize(i32 fd) : int unsafe {
    let n = sfLseek(fd, 0, 2);
    if n < 0 || sfLseek(fd, 0, 0) != 0 { return -1; }
    n
}

fn fileSeek(i32 fd, int off) : bool unsafe { sfLseek(fd, off, 0) == off }

// isDir reports whether path names a directory (FILE_ATTRIBUTE_DIRECTORY).
fn isDir(str path) : bool unsafe {
    let a = GetFileAttributesA(path.cstr());
    a != 0xFFFFFFFF && (a & 16) != 0
}
