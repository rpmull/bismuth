// AES's CPU check on arm64 Linux (aeshw.bi): the kernel's hardware
// capabilities (getauxval: sha256hw_linux_arm64.bi), AT_HWCAP (16), bits 3
// (HWCAP_AES) and 4 (HWCAP_PMULL).

fn aesHwDetect() : bool { (getauxval(16) >> 3) & 3 == 3 }
