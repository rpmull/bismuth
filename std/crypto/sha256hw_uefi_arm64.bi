// SHA-256's CPU check on arm64 UEFI and Osmium (sha256hw.bi): the scalar
// code. A program there runs at EL0 under an operating system or at EL1
// under the firmware, and has no portable way to ask for FEAT_SHA256
// (ID_AA64ISAR0_EL1 traps at EL0 where nothing emulates it).

fn sha256HwDetect() : bool { false }
