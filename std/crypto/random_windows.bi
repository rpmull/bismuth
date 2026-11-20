// Secure random bytes on Windows: ProcessPrng from bcryptprimitives.dll
// (Windows 10), what BCryptGenRandom itself calls. It cannot fail.

@link("bcryptprimitives") extern c fn ProcessPrng(*u8 data, u64 n) : i32;

fn osRandom(*u8 p, int n) : bool unsafe { ProcessPrng(p, u64(n)) != 0 }
