// Secure random bytes on macOS: getentropy (macOS 10.12), at most 256
// bytes per call.

extern c fn getentropy(*u8 buf, u64 n) : i32;

fn osRandom(*u8 p, int n) : bool unsafe {
    var at = 0;
    while at < n {
        let k = min(256, n - at);
        if getentropy(mem.offset(p, at), u64(k)) != 0 { return false; }
        at += k;
    }
    true
}
