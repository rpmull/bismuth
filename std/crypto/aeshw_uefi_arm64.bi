// AES's CPU check on arm64 UEFI and OSMX (aeshw.bi): ID_AA64ISAR0_EL1's
// AES field (bits 7:4) is 2 where the CPU has both AESE/AESD/AESMC/AESIMC
// and PMULL/PMULL2 (1 is AES alone, which aeshw_arm64.bi's GHASH can't
// use). Read as sha256hw_uefi_arm64.bi reads it (a64Isar0).

fn aesHwDetect() : bool { (a64Isar0() >> 4) & 15 >= 2 }
