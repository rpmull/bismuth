// chacha on x86-64 (chacha.bi): ChaCha20 runs eight blocks at a time in
// AVX2's ymm registers where CPUID says the CPU has them.
priv const CHACHA_EIGHT = true;
