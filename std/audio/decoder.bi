// Decoder: a sound file decoded a block at a time, for music and other
// long sounds that should not be decoded into memory whole.
//
//     var music = audio.openDecoder("theme.flac")?;
//     let s = dev.playStream(music, { looping: true });
//
// Every format has one: decode (and load) is a decoder read to the end.
// A decoder holds the file's bytes (the compressed file, not its samples)
// and gives interleaved 32-bit float samples, one or two channels (more
// are folded to their first two, as decode does).

struct Decoder {
    priv int ch = 0;
    priv int hz = 0;
    priv int total = -1;
    priv List<f32> pend = List<f32>();   // decoded, not yet read
    priv int at = 0;                     // floats of pend already read
    priv bool ended = false;

    // next decodes the file's next block and appends its interleaved
    // samples to out; it returns false at the end of the file.
    virtual fn next(ref self, ref List<f32> out) : bool ! AudioError;
    // restart goes back to the first block.
    virtual fn restart(ref self) : void ! AudioError;
    // kind names the format: "wav", "flac", ...
    virtual fn kind(view self) : str;

    // channels is the channel count read gives (1 or 2).
    fn channels(view self) : int { self.ch }
    fn rate(view self) : int { self.hz }
    // frames is the length in frames, or -1 when the file does not say.
    fn frames(view self) : int { self.total }

    // read appends up to frames frames to out and returns how many; fewer
    // means the end was reached, and 0 that it had been.
    fn read(ref self, ref List<f32> out, int frames) : int ! AudioError {
        let want = frames * self.ch;
        while self.pend.len() - self.at < want && !self.ended {
            if self.at > 0 {
                // drop what was read before decoding more
                let keep = self.pend.len() - self.at;
                for i in 0..keep { self.pend[i] = self.pend[self.at + i]; }
                ref self.pend.truncate(keep);
                self.at = 0;
            }
            var p = List<f32>();
            swap(ref p, ref self.pend);
            let more = ref self.next(ref p);
            swap(ref p, ref self.pend);
            if !(more?) { self.ended = true; }
        }
        var n = self.pend.len() - self.at;
        if n > want { n = want; }
        n = n / self.ch * self.ch;
        ref out.reserve(n);
        for i in 0..n { ref out.push(self.pend[self.at + i]); }
        self.at += n;
        n / self.ch
    }

    // rewind goes back to the start.
    fn rewind(ref self) : void ! AudioError {
        ref self.restart()?;
        ref self.pend.clear();
        self.at = 0;
        self.ended = false;
    }

    // readAll reads the rest of the file into a Sound.
    fn readAll(ref self) : Sound ! AudioError {
        var out = List<f32>();
        if self.total > 0 { ref out.reserve(self.total * self.ch); }
        while ref self.read(ref out, 65536)? > 0 { }
        Sound.fromSamples(out, self.ch, self.hz)
    }
}

// decoder opens a decoder on a sound file's bytes, picking the format by
// its signature as decode does.
fn decoder(view List<u8> bytes) : Shared<Decoder> ! AudioError {
    if hasMagic(bytes, 0, "RIFF") || hasMagic(bytes, 0, "RIFX") {
        let w = wavOpen(bytes)?;
        let Shared<Decoder> d = new WavDecoder { ch: w.channels > 2 ? 2 : w.channels, hz: w.rate, total: w.frames, b: bytes, w: w };
        return d;
    }
    let skip = id3Size(bytes);
    if hasMagic(bytes, skip, "fLaC") {
        let Shared<Decoder> d = flacOpen(bytes, skip)?;
        return d;
    }
    if hasMagic(bytes, 0, "OggS") {
        let s = decodeVorbis(bytes)?;
        let Shared<Decoder> d = new SoundDecoder { ch: s.channels(), hz: s.rate(), total: s.frames(), s: s };
        return d;
    }
    if mp3Detect(bytes, skip) {
        let Shared<Decoder> d = mp3Open(bytes, skip)?;
        return d;
    }
    AudioError.Unsupported("not a WAV, FLAC, MP3 or Ogg Vorbis file")
}

// openDecoder reads a sound file and opens a decoder on it (see decoder).
fn openDecoder(str path) : Shared<Decoder> ! AudioError {
    match fs.read(path) {
        Ok(b) => decoder(b),
        Err(e) => AudioError.Io("{path}: {e}"),
    }
}

// id3Size is the size of an ID3v2 tag at the start of b (MP3 and some
// FLAC files have one), or 0.
fn id3Size(view List<u8> b) : int {
    if !hasMagic(b, 0, "ID3") || b.len() < 10 { return 0; }
    let size = (int(b[6] & 127) << 21) | (int(b[7] & 127) << 14) | (int(b[8] & 127) << 7) | int(b[9] & 127);
    let footer = (b[5] & 16) != 0 ? 10 : 0;
    10 + size + footer
}

// SoundDecoder serves a sound decoded whole.
struct SoundDecoder : Decoder {
    Sound s;
    int pos = 0;

    fn next(ref self, ref List<f32> out) : bool ! AudioError {
        let all = self.s.samples();
        if self.pos >= all.len() { return false; }
        let end = min(self.pos + 4096 * self.ch, all.len());
        for i in self.pos..end { ref out.push(all[i]); }
        self.pos = end;
        true
    }

    fn restart(ref self) : void ! AudioError { self.pos = 0; }
    fn kind(view self) : str { "pcm" }
}
