// CRC-32's CPU check on arm64 macOS (crc32hw.bi): every Apple Silicon CPU
// has PMULL.

fn crc32FoldDetect() : bool { true }
