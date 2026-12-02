// mapfile: memory mappings for hostmem.bi on Linux.

@cname("open") extern c fn cOpen(str path, i32 flags) : i32;
@cname("close") extern c fn cClose(i32 fd) : i32;
@cname("mmap") extern c fn cMmap(*u8 addr, int len, i32 prot, i32 flags, i32 fd, int off) : *u8;
@cname("munmap") extern c fn cMunmap(*u8 addr, int len) : i32;
@cname("pread") extern c fn cPread(i32 fd, *u8 buf, int n, int off) : int;
@cname("posix_fadvise") extern c fn cFadvise(i32 fd, int off, int len, i32 advice) : i32;

const MAP_ANONYMOUS = 32;

// mapRead maps size bytes of a file read-only (MAP_PRIVATE), or null.
fn mapRead(str path, int size) : *u8 unsafe {
    let fd = cOpen(path, 0);
    if fd < 0 { return mem.null<u8>(); }
    let p = cMmap(mem.null<u8>(), size, 1, 2, fd, 0);
    cClose(fd);
    if core.bitcast<int>(p) == -1 { return mem.null<u8>(); }
    p
}

// mapAnon maps size bytes of anonymous memory, readable and writable.
fn mapAnon(int size) : *u8 unsafe {
    let p = cMmap(mem.null<u8>(), size, 3, 2 | MAP_ANONYMOUS, -1, 0);
    if core.bitcast<int>(p) == -1 { return mem.null<u8>(); }
    p
}

fn unmap(*u8 p, int size) unsafe { cMunmap(p, size); }

// readAt reads n bytes of a file from off into p; the bytes read.
fn readAt(str path, *u8 p, int n, int off) : int unsafe {
    let fd = cOpen(path, 0);
    if fd < 0 { return -1; }
    var done = 0;
    while done < n {
        let k = cPread(fd, mem.offset(p, done), min(n - done, 64 << 20), off + done);
        if k <= 0 { break; }
        done += k;
    }
    cClose(fd);
    done
}

// dropCache lets the kernel drop the file's cached pages.
fn dropCache(str path) unsafe {
    let fd = cOpen(path, 0);
    if fd < 0 { return; }
    cFadvise(fd, 0, 0, 4);       // POSIX_FADV_DONTNEED
    cClose(fd);
}
