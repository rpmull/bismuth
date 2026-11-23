// chacha on arm64 (chacha.bi): ChaCha20 runs four blocks at a time, one
// NEON register per state word. Eight (a u32x8 is a pair of registers)
// need all 32 registers for the state and run slower: on a Cortex-A76,
// 478 MB/s against four blocks' 506.
priv const CHACHA_EIGHT = false;
