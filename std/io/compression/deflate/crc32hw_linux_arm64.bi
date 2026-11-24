// CRC-32's CPU check on arm64 Linux (crc32hw.bi): the kernel's hardware
// capabilities, AT_HWCAP (16), bit 4 (HWCAP_PMULL).

extern c fn getauxval(u64 kind) : u64;

fn crc32FoldDetect() : bool { (getauxval(16) >> 4) & 1 == 1 }
