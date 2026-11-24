// CRC-32's CPU check on x86-64 (crc32hw.bi): CPUID leaf 1's ecx bit 1
// (PCLMULQDQ).

fn crc32FoldDetect() : bool unsafe { core.simdNative() && core.cpuid(0, 0, 0) >= 1 && (core.cpuid(1, 0, 2) >> 1) & 1 == 1 }
