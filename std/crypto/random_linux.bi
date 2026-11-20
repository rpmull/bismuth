// Secure random bytes on Linux: the getrandom system call (Linux 3.17,
// through glibc's wrapper), which blocks only until the kernel's pool is
// first seeded at boot.

extern c fn getrandom(*u8 buf, u64 n, u32 flags) : int;

const EINTR = 4;

fn osRandom(*u8 p, int n) : bool unsafe {
    var at = 0;
    while at < n {
        let got = getrandom(mem.offset(p, at), u64(n - at), 0);
        if got < 0 {
            if core.errnoPtr()[0] == EINTR { continue; }
            return false;
        }
        at += got;
    }
    true
}
