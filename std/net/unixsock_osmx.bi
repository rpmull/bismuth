// Unix domain socket constants on OSMX.

import std.io.fs;

const AF_UNIX = 1;
const UNIX_PATH_MAX = 108;
const UNIX_LEN_BYTE = false;
const UNIX_ABSTRACT = false;

fn unlinkPath(str path) { let ignored = fs.remove(path); }

// errBacklogFull: never, c_connect waits for room itself (osmInitConnect)
fn errBacklogFull(int e) : bool { false }
