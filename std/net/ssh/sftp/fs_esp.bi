// The SFTP server's own file system on an ESP32: none, so every operation
// fails (OP_UNSUPPORTED). The client works.

fn osErrno() : int { 88 }
fn osOpen(view str path, int pflags, int mode) : int { -1 }
fn osClose(int fd) {}
fn osPread(int fd, *u8 p, int n, int off) : int { -1 }
fn osPwrite(int fd, *u8 p, int n, int off) : int { -1 }
fn osAppend(int fd, *u8 p, int n) : int { -1 }
fn osRemove(view str path) : bool { false }
fn osMkdir(view str path, int mode) : bool { false }
fn osRmdir(view str path) : bool { false }
fn osRename(view str from, view str to, bool overwrite) : bool { false }
fn osReadlink(view str path) : str? { null }
fn osSymlink(view str target, view str link) : bool { false }
fn osFsync(int fd) : bool { false }
fn osSetstat(view str path, int fd, view Attrs a) : bool { false }
fn osStat(view str path, bool follow, ref Attrs a) : bool { false }
fn osFstat(int fd, ref Attrs a) : bool { false }
fn osOpenDir(view str path) : *u8 unsafe { mem.null<u8>() }
fn osReadDir(*u8 d) : str? { null }
fn osCloseDir(*u8 d) {}
fn osErrnoStatus(int e) : int { OP_UNSUPPORTED }
