// AES's CPU check on arm64 macOS (aeshw.bi): every Apple Silicon CPU has
// the AES and PMULL instructions.

fn aesHwDetect() : bool { true }
