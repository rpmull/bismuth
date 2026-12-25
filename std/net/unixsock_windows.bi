// Unix domain sockets on Windows (10 1803 and later): sockaddr_un is a
// u16 family and 108 path bytes.

@cname("_unlink") extern c fn c_unlink(*u8 path) : i32;

const AF_UNIX = 1;
const UNIX_PATH_MAX = 108;
const UNIX_LEN_BYTE = false;
const UNIX_ABSTRACT = false;

fn unlinkPath(str path) unsafe { c_unlink(path.cstr()); }

// errBacklogFull: never, a connect that has to wait is in progress
fn errBacklogFull(int e) : bool { false }
