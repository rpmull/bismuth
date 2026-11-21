// fs on Windows: the Universal C Runtime's POSIX-style calls (binary mode),
// and FindFirstFile for directory listings.

@cname("_open") extern c fn c_open(*u8 path, i32 flags, i32 mode) : i32;
@cname("_close") extern c fn c_close(i32 fd) : i32;
@cname("_unlink") extern c fn c_unlink(*u8 path) : i32;
@cname("_mkdir") extern c fn crtMkdir(*u8 path) : i32;
@cname("_access") extern c fn c_access(*u8 path, i32 mode) : i32;
@cname("_lseeki64") extern c fn c_lseek(i32 fd, int off, i32 whence) : int;

@link("kernel32") extern c fn FindFirstFileA(*u8 pattern, *u8 data) : *u8;
@link("kernel32") extern c fn FindNextFileA(*u8 h, *u8 data) : i32;
@link("kernel32") extern c fn FindClose(*u8 h) : i32;
@link("kernel32") extern c fn GetLastError() : u32;

const O_RDONLY = 0;
const O_WRONLY = 1;
const O_RDWR = 2;
const O_APPEND = 8;
const O_CREAT = 256;
const O_TRUNC = 512;
const O_BINARY = 32768;

fn c_mkdir(*u8 path, i32 mode) : i32 unsafe { crtMkdir(path) }

// Windows decides what runs by extension, so there is no mode to set.
fn c_chmod(*u8 path, i32 mode) : i32 { 0 }

// A listing: [0..8) the find handle, [8] whether data holds an unread
// entry, [16..) WIN32_FIND_DATAA (320 bytes; cFileName at 44).
fn dirOpen(str path) : *u8 unsafe {
    let d = calloc(1, 16 + 320);
    var pattern = path;
    if !pattern.endsWith("\\") && !pattern.endsWith("/") { pattern = pattern.concat("\\"); }
    pattern = pattern.concat("*");
    let h = FindFirstFileA(pattern.cstr(), mem.offset(d, 16));
    if core.bitcast<int>(h) == -1 {
        // as errno, for fs.ioError
        let e = GetLastError();
        errnoPtr()[0] = e == 5 ? 13 : 2;
        free(d);
        return mem.null<u8>();
    }
    mem.cast<*u8>(d)[0] = h;
    d[8] = 1;
    d
}

fn dirNext(*u8 d) : *u8 unsafe {
    if d[8] == 0 {
        if FindNextFileA(mem.cast<*u8>(d)[0], mem.offset(d, 16)) == 0 { return mem.null<u8>(); }
    }
    d[8] = 0;
    mem.offset(d, 16 + 44)
}

fn dirClose(*u8 d) unsafe {
    FindClose(mem.cast<*u8>(d)[0]);
    free(d);
}
