// SHA-256 with the CPU's SHA instructions: x86-64's SHA extensions
// (sha256hw_amd64.bi) and arm64's SHA2 (sha256hw_arm64.bi), each where
// the CPU running the program has them (sha256HwDetect, asked once per
// process), else the generated scalar code (sha2.bi). Both compute the
// same compression function on the same state words.

// sha256Run runs SHA-256's compression function over count 64-byte blocks
// at data, updating the eight state words at st, with the SHA
// instructions where the CPU has them.
fn sha256Run(*u32 st, *u8 data, int count) unsafe {
    if sha256HwOn() {
        sha256BlocksHw(st, data, count);
    } else {
        sha256Blocks(st, data, count);
    }
}

// sha256HwOn reports whether SHA-256 uses the SHA instructions: asked of
// the CPU once, kept in a static word (0 not asked yet, 1 no, 2 yes).
fn sha256HwOn() : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("crypto.sha256.hw"));
    var w = core.atomicLoad(cell);
    if w == 0 {
        // racing callers store the same answer
        w = if sha256HwDetect() { 2 } else { 1 };
        core.atomicStore(cell, w);
    }
    w == 2
}

// useShaInstructions turns SHA-256's use of the CPU's SHA instructions on,
// where the CPU has them, or off (the scalar code): for tests and
// benchmarks of both. It returns whether they are on.
fn useShaInstructions(bool on) : bool unsafe {
    let cell = mem.cast<int>(core.static<[1]int>("crypto.sha256.hw"));
    core.atomicStore(cell, if on && sha256HwDetect() { 2 } else { 1 });
    core.atomicLoad(cell) == 2
}
