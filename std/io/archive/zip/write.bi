// Writer: building a zip archive in memory.

import std.io.compression.deflate;

// Writer adds entries one after another and finish() appends the central
// directory. Names are written as given (use "/" between parts), flagged
// UTF-8 when they are not ASCII. Entries made Unix-style: their mode is in
// the external attributes, as Info-ZIP and the zip crate write it, and
// mtime goes in both the DOS fields and an extended timestamp. Sizes and
// offsets past 4 GiB, and more than 65535 entries, get zip64 records.
struct Writer {
    int level = 6;               // deflate level (1 to 9) for Method.Deflate
    int mtime = 315532800;       // Unix seconds stamped on entries added next; 1980-01-01 by default
    priv List<u8> out;
    priv List<u8> central;
    priv int count = 0;
    priv bool finished = false;
}

impl Writer {
    fn new(int level = 6) : Writer { Writer { level: level, out: List<u8>(), central: List<u8>() } }

    // add adds a file. With Method.Deflate the data is stored instead when
    // deflating would not make it smaller, as zip tools do. mode is the
    // Unix permission bits.
    fn add(ref self, view str name, view List<u8> data, Method method = Method.Deflate, int mode = 0o644) {
        let crc = deflate.crc32(data);
        match method {
            Stored => { ref self.entry(name, 0, data, data.len(), crc, 0x8000 | (mode & 0xFFF), 0); },
            Deflate => {
                let packed = deflate.compress(data, self.level);
                if packed.len() < data.len() {
                    ref self.entry(name, 8, packed, data.len(), crc, 0x8000 | (mode & 0xFFF), 0);
                } else {
                    ref self.entry(name, 0, data, data.len(), crc, 0x8000 | (mode & 0xFFF), 0);
                }
            },
            Other(code) => { panic("zip: Writer.add writes stored or deflate entries, not method {code}"); },
        }
    }

    // addDir adds a directory, its name ending in "/" (added when missing).
    fn addDir(ref self, view str name, int mode = 0o755) {
        let n = name.endsWith("/") ? name : "{name}/";
        ref self.entry(n, 0, List<u8>(), 0, 0, 0x4000 | (mode & 0xFFF), 0x10);
    }

    // addSymlink adds a Unix symbolic link to target (its data, as Info-ZIP
    // stores links).
    fn addSymlink(ref self, view str name, view str target) {
        let data = target.bytes();
        ref self.entry(name, 0, data, data.len(), deflate.crc32(data), 0xA000 | 0o777, 0);
    }

    // finish appends the central directory and the end records and gives
    // the archive; the Writer is empty afterwards.
    fn finish(ref self) : List<u8> {
        if self.finished { panic("zip: finish called twice"); }
        self.finished = true;
        let cdOffset = self.out.len();
        let cdSize = self.central.len();
        ref self.out.append(self.central);
        ref self.central.clear();
        let wide = self.count >= 0xFFFF || cdOffset >= 0xFFFFFFFF || cdSize >= 0xFFFFFFFF;
        if wide {
            let at = self.out.len();
            put32(ref self.out, SIG_END64);
            put64(ref self.out, 44);
            put16(ref self.out, 0x0300 | 45);
            put16(ref self.out, 45);
            put32(ref self.out, 0);
            put32(ref self.out, 0);
            put64(ref self.out, self.count);
            put64(ref self.out, self.count);
            put64(ref self.out, cdSize);
            put64(ref self.out, cdOffset);
            put32(ref self.out, SIG_LOCATOR64);
            put32(ref self.out, 0);
            put64(ref self.out, at);
            put32(ref self.out, 1);
        }
        put32(ref self.out, SIG_END);
        put16(ref self.out, 0);
        put16(ref self.out, 0);
        put16(ref self.out, self.count >= 0xFFFF ? 0xFFFF : self.count);
        put16(ref self.out, self.count >= 0xFFFF ? 0xFFFF : self.count);
        put32(ref self.out, cdSize >= 0xFFFFFFFF ? 0xFFFFFFFF : cdSize);
        put32(ref self.out, cdOffset >= 0xFFFFFFFF ? 0xFFFFFFFF : cdOffset);
        put16(ref self.out, 0);
        var r = List<u8>();
        swap(ref r, ref self.out);
        r
    }

    // entry writes a local header and its data, and keeps the central
    // record for finish. unix is the st_mode for the external attributes.
    priv fn entry(ref self, view str name, int method, view List<u8> data, int size, u32 crc, int unix, int dosAttrs) {
        if self.finished { panic("zip: add after finish"); }
        let nb = name.bytes();
        if nb.len() > 0xFFFF { panic("zip: a name of more than 65535 bytes"); }
        var ascii = true;
        for c in nb {
            if c >= 0x80 { ascii = false; }
        }
        let flags = ascii ? 0 : 0x800;
        let (dosDate, dosTime) = unixToDos(self.mtime);
        let csize = data.len();
        let offset = self.out.len();
        let big = size >= 0xFFFFFFFF || csize >= 0xFFFFFFFF;
        let farOff = offset >= 0xFFFFFFFF;
        let needed = big || farOff ? 45 : unix >= 0x4000 && unix < 0x8000 ? 20 : method == 8 ? 20 : 10;
        let stamp = self.mtime >= int(i32.min) && self.mtime <= int(i32.max);

        put32(ref self.out, SIG_LOCAL);
        put16(ref self.out, needed);
        put16(ref self.out, flags);
        put16(ref self.out, method);
        put16(ref self.out, dosTime);
        put16(ref self.out, dosDate);
        put32(ref self.out, int(crc));
        put32(ref self.out, big ? 0xFFFFFFFF : csize);
        put32(ref self.out, big ? 0xFFFFFFFF : size);
        put16(ref self.out, nb.len());
        put16(ref self.out, (big ? 20 : 0) + (stamp ? 9 : 0));
        ref self.out.append(nb);
        if big {
            put16(ref self.out, 0x0001);
            put16(ref self.out, 16);
            put64(ref self.out, size);
            put64(ref self.out, csize);
        }
        if stamp {
            put16(ref self.out, 0x5455);
            put16(ref self.out, 5);
            ref self.out.push(1);
            put32(ref self.out, self.mtime & 0xFFFFFFFF);
        }
        ref self.out.append(data);

        // the central record: zip64 fields only for what overflows
        let z64 = (big ? 16 : 0) + (farOff ? 8 : 0);
        put32(ref self.central, SIG_CENTRAL);
        put16(ref self.central, 0x0300 | 45);
        put16(ref self.central, needed);
        put16(ref self.central, flags);
        put16(ref self.central, method);
        put16(ref self.central, dosTime);
        put16(ref self.central, dosDate);
        put32(ref self.central, int(crc));
        put32(ref self.central, big ? 0xFFFFFFFF : csize);
        put32(ref self.central, big ? 0xFFFFFFFF : size);
        put16(ref self.central, nb.len());
        put16(ref self.central, (z64 > 0 ? 4 + z64 : 0) + (stamp ? 9 : 0));
        put16(ref self.central, 0);
        put16(ref self.central, 0);
        put16(ref self.central, 0);
        put32(ref self.central, (unix << 16) | dosAttrs);
        put32(ref self.central, farOff ? 0xFFFFFFFF : offset);
        ref self.central.append(nb);
        if z64 > 0 {
            put16(ref self.central, 0x0001);
            put16(ref self.central, z64);
            if big {
                put64(ref self.central, size);
                put64(ref self.central, csize);
            }
            if farOff { put64(ref self.central, offset); }
        }
        if stamp {
            put16(ref self.central, 0x5455);
            put16(ref self.central, 5);
            ref self.central.push(1);
            put32(ref self.central, self.mtime & 0xFFFFFFFF);
        }
        self.count += 1;
    }
}

fn put16(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v));
    ref b.push(u8.wrap(v >> 8));
}

fn put32(ref List<u8> b, int v) {
    put16(ref b, v);
    put16(ref b, v >> 16);
}

fn put64(ref List<u8> b, int v) {
    put32(ref b, v);
    put32(ref b, v >> 32);
}
