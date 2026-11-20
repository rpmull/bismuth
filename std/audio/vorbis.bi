// Ogg Vorbis: recognised by decode and load, not decoded yet. The decoder
// (Ogg pages, floor 1, residues, coupling, IMDCT) is a follow-up.

fn decodeVorbis(view List<u8> b) : Sound ! AudioError {
    AudioError.Unsupported("Ogg Vorbis decoding is not in std.audio yet; convert to WAV")
}
