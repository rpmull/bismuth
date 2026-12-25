// Unix domain sockets: there are none on the ESP32 chips.

const AF_UNIX = 1;
const UNIX_PATH_MAX = 108;
const UNIX_LEN_BYTE = false;
const UNIX_ABSTRACT = false;

fn unlinkPath(str path) {}

fn errBacklogFull(int e) : bool { false }
