// Secure random bytes from the operating system: getrandom on Linux,
// getentropy on macOS, ProcessPrng on Windows. For games and simulations,
// std.rand is faster and can be seeded.

// randomBytes returns n bytes from the OS's secure random generator.
fn randomBytes(int n) : List<u8> ! CryptoError unsafe {
    if n < 0 { return CryptoError.Invalid("randomBytes: negative length {n}"); }
    if n == 0 { return List<u8>(); }
    let p = mem.alloc<u8>(n);
    if !osRandom(p, n) {
        mem.free(p);
        return CryptoError.Random("the OS random generator failed");
    }
    List<u8>.fromRaw(p, n, n)
}

// randomFill overwrites every byte of buf with secure random bytes.
fn randomFill(ref List<u8> buf) : void ! CryptoError unsafe {
    if buf.len > 0 && !osRandom(buf.asSlice().data(), buf.len) { return CryptoError.Random("the OS random generator failed"); }
}

// randomU64 returns a secure random u64.
fn randomU64() : u64 ! CryptoError unsafe {
    var u64 x = 0;
    if !osRandom(mem.cast<u8>(mem.addr(x)), 8) { return CryptoError.Random("the OS random generator failed"); }
    x
}

// randomRange returns a secure random integer in [lo, hi], without modulo
// bias.
fn randomRange(int lo, int hi) : int ! CryptoError {
    if hi < lo { return CryptoError.Invalid("randomRange: {lo} > {hi}"); }
    let span = u64.wrap(hi - lo) + 1;
    if span == 0 { return int(i64.wrap(randomU64()?)); }
    // reject the top partial copy of [0, span)
    let limit = u64.wrap(0) - (u64.wrap(0) - span) % span;
    loop {
        let x = randomU64()?;
        if limit == 0 || x < limit { return lo + int(i64.wrap(x % span)); }
    }
}
