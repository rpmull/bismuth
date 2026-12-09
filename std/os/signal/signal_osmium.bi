// Signals on Osmium OS: signal constants; Osmium is single-threaded without
// POSIX signal delivery, so handlers are no-ops.

const HUP = 1;
const INT = 2;
const QUIT = 3;
const ALRM = 14;
const TERM = 15;
const USR1 = 10;
const USR2 = 12;
const CHLD = 17;
const WINCH = 28;

fn sigStart() {}
fn sigInstall(int sig) {}
fn sigDefault(int sig) {}
