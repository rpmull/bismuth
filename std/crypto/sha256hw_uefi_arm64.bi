// SHA-256's CPU check on arm64 UEFI and OSMX (sha256hw.bi):
// ID_AA64ISAR0_EL1's SHA2 field (bits 15:12) is 1 or more where the CPU has
// SHA256H, SHA256H2, SHA256SU0 and SHA256SU1. Under the firmware a program
// runs at EL1 or EL2, where the register reads directly; under OSMX it
// runs at EL0, where the read traps and the kernel answers it, as Linux's
// does (an operating system that doesn't would fault the program).

@cname("__bi_a64_read_isar0") extern c fn a64Isar0() : u64;

fn sha256HwDetect() : bool { (a64Isar0() >> 12) & 15 >= 1 }
