// Unix domain sockets on macOS: sockaddr_un is a length byte, a family
// byte and 104 path bytes.

@cname("unlink") extern c fn c_unlink(*u8 path) : i32;

const AF_UNIX = 1;
const UNIX_PATH_MAX = 104;
const UNIX_LEN_BYTE = true;
const UNIX_ABSTRACT = false;

fn unlinkPath(str path) unsafe { c_unlink(path.cstr()); }

// errBacklogFull: never, macOS refuses a connect past the backlog
fn errBacklogFull(int e) : bool { false }
