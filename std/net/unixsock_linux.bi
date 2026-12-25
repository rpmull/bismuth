// Unix domain sockets on Linux: sockaddr_un is a u16 family and 108 path bytes.

@cname("unlink") extern c fn c_unlink(*u8 path) : i32;

const AF_UNIX = 1;
const UNIX_PATH_MAX = 108;
const UNIX_LEN_BYTE = false;
const UNIX_ABSTRACT = true;

fn unlinkPath(str path) unsafe { c_unlink(path.cstr()); }

// errBacklogFull: a non-blocking connect found the listener's backlog full
fn errBacklogFull(int e) : bool { e == EAGAIN }
