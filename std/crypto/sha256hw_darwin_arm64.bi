// SHA-256's CPU check on arm64 macOS (sha256hw.bi): every Apple Silicon
// CPU has the SHA2 instructions.

fn sha256HwDetect() : bool { true }
