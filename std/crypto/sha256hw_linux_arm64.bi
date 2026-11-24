// SHA-256's CPU check on arm64 Linux (sha256hw.bi): the kernel's hardware
// capabilities, AT_HWCAP (16), bit 6 (HWCAP_SHA2).

extern c fn getauxval(u64 kind) : u64;

fn sha256HwDetect() : bool { (getauxval(16) >> 6) & 1 == 1 }
