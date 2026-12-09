// stdio on Osmium OS: uses core.read / core.write directly.

fn readFd(int fd, *u8 buf, int n) : int unsafe { core.read(i32.wrap(fd), buf, n) }

fn writeFd(int fd, *u8 p, int n) : int unsafe { core.write(i32.wrap(fd), p, n) }

fn waitReadable(int fd, int ms) : bool { true }
