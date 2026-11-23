// zip: zip archives (PKWARE's APPNOTE), read from bytes and written.
//
//   let z = zip.Reader.open(fs.read("ext.vsix")?)?;
//   for i, e in z.entries {
//       if e.isDir() { continue; }
//       let bytes = z.read(i, 32.mb)?;            // ZipError.TooLarge past the cap
//       let rel = archive.cleanPath(e.name)?;     // refuse "../x", "/x", "C:x"
//   }
//
//   var w = zip.Writer.new();
//   ref w.add("hello.txt", text.bytes());         // deflated, or stored when that is smaller
//   ref w.addDir("empty");
//   let packed = ref w.finish();
//
// Entries are stored or deflated (std.io.compression.deflate), with their
// CRC-32 checked on reading; zip64 sizes, offsets and counts are read and
// written. A Reader holds the archive's bytes and its central directory,
// and decodes an entry only when asked, never past the size the directory
// gives it, so a zip bomb costs at most the sizes listed in `entries`.

import std.time;
import std.io.archive;
import std.io.compression.deflate;

// Method is how an entry's data is stored.
enum Method {
    Stored,
    Deflate,
    Other(int code),   // read as listed but not decoded: bzip2 (12), LZMA (14), zstd (93), AES (99), ...
}

// Kind is what an entry is, from its name and attributes.
enum Kind {
    File,
    Dir,       // a name ending in "/", or a directory's attributes
    Symlink,   // Unix symlink attributes; the data is the target
}

enum ZipError {
    NotZip,                  // no end of central directory record
    Truncated,               // the data ends inside a record or an entry
    Malformed(str what),     // a record or field that doesn't hold together
    Unsupported(str what),   // several disks, encryption, a method other than stored or deflate
    BadData(str name),       // an entry's data doesn't decode to the size the directory gives
    BadCrc(str name),        // an entry's data decodes but its CRC-32 differs
    TooLarge(str name),      // an entry larger than the cap given to read
    NotFound(str name),
}

// Entry is one central directory record.
struct Entry {
    str name;                // as stored: "/" between parts ("\" from some Windows tools), a directory's ends in "/"
    Kind kind;
    Method method;
    int size;                // uncompressed bytes
    int compressedSize;
    u32 crc;
    int mode;                // Unix permission bits (0o7777) when the archive was made on Unix, else 0
    int mtime;               // modification time, Unix seconds (DOS times, which have no zone, read as UTC)
    bool encrypted = false;
    str comment = "";
    priv int offset = 0;     // the local header, from the start of the data

    fn isDir(view self) : bool { self.kind == Kind.Dir }
    fn isFile(view self) : bool { self.kind == Kind.File }
    fn isSymlink(view self) : bool { self.kind == Kind.Symlink }
}

// isZip reports whether data starts like a zip archive: a local file
// header, or the end record of an empty archive.
fn isZip(view List<u8> data) : bool {
    data.len >= 4 && data[0] == 0x50 && data[1] == 0x4b && ((data[2] == 3 && data[3] == 4) || (data[2] == 5 && data[3] == 6))
}

const SIG_LOCAL = 0x04034b50;
const SIG_CENTRAL = 0x02014b50;
const SIG_END = 0x06054b50;
const SIG_END64 = 0x06064b50;
const SIG_LOCATOR64 = 0x07064b50;

// Reader is an archive opened from its bytes.
struct Reader {
    List<Entry> entries;     // in central directory order
    str comment = "";
    priv List<u8> data;
}

impl Reader {
    // open reads the central directory of an archive held in data (taken
    // over, not copied, when the caller passes its last use). Bytes before
    // the archive (a self-extractor's stub) are allowed.
    fn open(List<u8> data) : Reader ! ZipError {
        var (entries, comment) = readDirectory(data)?;
        var r = Reader { entries: List<Entry>(), comment: comment, data: List<u8>() };
        swap(ref r.entries, ref entries);
        swap(ref r.data, ref data);
        r
    }

    fn len(view self) : int { self.entries.len() }

    // find is the index of the entry named name, exactly as stored.
    fn find(view self, view str name) : int? {
        for i, e in self.entries {
            if e.name == name { return i; }
        }
        null
    }

    // read decodes entry i (which must be in range): ZipError.TooLarge when
    // its size is over maxBytes, BadData or BadCrc when its data is not what
    // the directory says. Directories read as no bytes.
    fn read(view self, int i, int maxBytes = int.max) : List<u8> ! ZipError {
        let e = self.entries[i];
        if e.size > maxBytes { return ZipError.TooLarge(e.name); }
        if e.encrypted { return ZipError.Unsupported("{e.name}: encrypted"); }
        let n = self.data.len();
        if e.offset > n - 30 { return ZipError.Truncated; }
        if u32At(self.data, e.offset) != SIG_LOCAL { return ZipError.Malformed("{e.name}: no local header"); }
        let start = e.offset + 30 + u16At(self.data, e.offset + 26) + u16At(self.data, e.offset + 28);
        if start > n || e.compressedSize > n - start { return ZipError.Truncated; }
        let src = self.data.asSlice().sub(start, start + e.compressedSize);
        match e.method {
            Stored => {
                if e.compressedSize != e.size { return ZipError.BadData(e.name); }
                checked(e, src.toList())
            },
            Deflate => match deflate.decompressMax(src, e.size, deflate.Format.Raw, e.size) {
                Ok(o) => {
                    if o == null { return ZipError.BadData(e.name); }
                    checked(e, o)
                },
                Err(x) => ZipError.BadData(e.name),
            },
            Other(code) => ZipError.Unsupported("{e.name}: compression method {code}"),
        }
    }

    // readName reads the entry named name (see find and read).
    fn readName(view self, view str name, int maxBytes = int.max) : List<u8> ! ZipError {
        let i = self.find(name);
        if i == null { return ZipError.NotFound(name); }
        self.read(i, maxBytes)
    }
}

// checked holds an entry's decoded data to its listed size and CRC-32.
fn checked(view Entry e, List<u8> out) : List<u8> ! ZipError {
    if out.len() != e.size { return ZipError.BadData(e.name); }
    if deflate.crc32(out) != e.crc { return ZipError.BadCrc(e.name); }
    out
}

// readDirectory reads the end record and the central directory: the
// entries and the archive's comment.
fn readDirectory(view List<u8> d) : (List<Entry>, str) ! ZipError {
    let n = d.len();
    if n < 22 { return n >= 4 && u32At(d, 0) == SIG_LOCAL ? ZipError.Truncated : ZipError.NotZip; }
    // the end record, searched back over a comment of up to 65535 bytes
    var end = -1;
    var p = n - 22;
    let lowest = n - 22 - 65535 > 0 ? n - 22 - 65535 : 0;
    while p >= lowest {
        if d[p] == 0x50 && u32At(d, p) == SIG_END && p + 22 + u16At(d, p + 20) <= n {
            end = p;
            break;
        }
        p -= 1;
    }
    if end < 0 { return ZipError.NotZip; }
    let clen = u16At(d, end + 20);
    let comment = archive.decodeName(d.asSlice().sub(end + 22, end + 22 + clen), true);
    var disk = u16At(d, end + 4);
    var cdDisk = u16At(d, end + 6);
    var count = u16At(d, end + 10);
    var cdSize = u32At(d, end + 12);
    var cdOffset = u32At(d, end + 16);
    // where the directory really ends: the zip64 end record or this one
    var cdEnd = end;
    if end >= 20 && u32At(d, end - 20) == SIG_LOCATOR64 {
        let at = u64At(d, end - 12)?;
        // like the directory, the zip64 record may sit after prefixed bytes
        var e64 = -1;
        if at <= n - 56 && u32At(d, at) == SIG_END64 {
            e64 = at;
        } else if end - 20 - 56 >= 0 && u32At(d, end - 20 - 56) == SIG_END64 {
            e64 = end - 20 - 56;
        }
        if e64 < 0 { return ZipError.Malformed("no zip64 end record"); }
        disk = u32At(d, e64 + 16);
        cdDisk = u32At(d, e64 + 20);
        count = u64At(d, e64 + 32)?;
        cdSize = u64At(d, e64 + 40)?;
        cdOffset = u64At(d, e64 + 48)?;
        cdEnd = e64;
    }
    if disk != 0 || cdDisk != 0 { return ZipError.Unsupported("an archive split over several disks"); }
    if cdSize > cdEnd || cdOffset > cdEnd - cdSize { return ZipError.Malformed("central directory out of range"); }
    // bytes before the archive shift every offset by base
    let base = cdEnd - cdSize - cdOffset;
    if count > cdSize / 46 { return ZipError.Malformed("more entries than the central directory holds"); }
    var List<Entry> list = List<Entry>.withCapacity(count);
    var q = base + cdOffset;
    for k in 0..count {
        if q + 46 > cdEnd { return ZipError.Malformed("central directory out of range"); }
        if u32At(d, q) != SIG_CENTRAL { return ZipError.Malformed("bad central directory record"); }
        let madeBy = u16At(d, q + 4);
        let flags = u16At(d, q + 8);
        let method = u16At(d, q + 10);
        let dosTime = u16At(d, q + 12);
        let dosDate = u16At(d, q + 14);
        let crc = u32.wrap(u32At(d, q + 16));
        var csize = u32At(d, q + 20);
        var usize = u32At(d, q + 24);
        let nlen = u16At(d, q + 28);
        let xlen = u16At(d, q + 30);
        let mlen = u16At(d, q + 32);
        let attrs = u32At(d, q + 38);
        var offset = u32At(d, q + 42);
        let next = q + 46 + nlen + xlen + mlen;
        if next > cdEnd { return ZipError.Malformed("central directory out of range"); }
        let rawName = d.asSlice().sub(q + 46, q + 46 + nlen);
        var name = "";
        if (flags & 0x800) != 0 {
            if !archive.validUtf8(rawName.data(), nlen) { return ZipError.Malformed("a name flagged UTF-8 is not"); }
            name = archive.decodeName(rawName);
        } else {
            name = archive.decodeName(rawName, true);
        }
        var mtime = dosToUnix(dosDate, dosTime);
        // extra fields: zip64 sizes, times, a Unicode name
        var x = q + 46 + nlen;
        let xend = x + xlen;
        while x + 4 <= xend {
            let tag = u16At(d, x);
            let size = u16At(d, x + 2);
            let body = x + 4;
            if body + size > xend { return ZipError.Malformed("bad extra field"); }
            if tag == 0x0001 {
                var f = body;
                for which in 0..3 {
                    let full = which == 0 ? usize == 0xFFFFFFFF : which == 1 ? csize == 0xFFFFFFFF : offset == 0xFFFFFFFF;
                    if !full { continue; }
                    if f + 8 > body + size { return ZipError.Malformed("short zip64 field"); }
                    let v = u64At(d, f)?;
                    if which == 0 { usize = v; } else if which == 1 { csize = v; } else { offset = v; }
                    f += 8;
                }
            } else if tag == 0x5455 && size >= 5 && (d[body] & 1) != 0 {
                mtime = int(i32.wrap(u32At(d, body + 1)));
            } else if tag == 0x000a && size >= 32 && u16At(d, body + 4) == 1 && u16At(d, body + 6) >= 24 {
                let ft = u64At(d, body + 8)?;
                mtime = ft / 10000000 - 11644473600;
            } else if tag == 0x7075 && size >= 5 && d[body] == 1 {
                // Info-ZIP's Unicode path: used while it matches the name it stands for
                let u = d.asSlice().sub(body + 5, body + size);
                if u32.wrap(u32At(d, body + 1)) == deflate.crc32(rawName.toList()) && archive.validUtf8(u.data(), u.len()) {
                    name = archive.decodeName(u);
                }
            }
            x = body + size;
        }
        if offset > n - 30 - base { return ZipError.Malformed("local header out of range"); }
        var kind = Kind.File;
        var mode = 0;
        let host = madeBy >> 8;
        if (host == 3 || host == 19) && (attrs >> 16) != 0 {
            let unix = attrs >> 16;
            mode = unix & 0xFFF;
            let fmt = unix & 0xF000;
            if fmt == 0x4000 { kind = Kind.Dir; }
            if fmt == 0xA000 { kind = Kind.Symlink; }
        }
        if (attrs & 0x10) != 0 && host != 3 && host != 19 { kind = Kind.Dir; }
        if name.endsWith("/") || name.endsWith("\\") { kind = Kind.Dir; }
        let m = method == 0 ? Method.Stored : method == 8 ? Method.Deflate : Method.Other(method);
        ref list.push(Entry {
            name: name, kind: kind, method: m, size: usize, compressedSize: csize, crc: crc, mode: mode,
            mtime: mtime, encrypted: (flags & 0x41) != 0,
            comment: archive.decodeName(d.asSlice().sub(q + 46 + nlen + xlen, next), (flags & 0x800) == 0),
            offset: base + offset,
        });
        q = next;
    }
    (list, comment)
}

// dosToUnix reads a DOS date and time (2-second steps, no zone) as UTC.
fn dosToUnix(int date, int t) : int {
    let year = 1980 + (date >> 9);
    let month = clamp((date >> 5) & 15, 1, 12);
    let day = clamp(date & 31, 1, 31);
    time.daysFromCivil(year, month, day) * 86400 + (t >> 11) * 3600 + ((t >> 5) & 63) * 60 + (t & 31) * 2
}

// unixToDos is the DOS (date, time) of Unix seconds as UTC, held to the
// years DOS times cover (1980 to 2107).
fn unixToDos(int secs) : (int, int) {
    if secs < 315532800 { return (0x21, 0); }
    let days = secs / 86400;
    let rest = secs % 86400;
    let date = time.civilFromDays(days);
    if date.year > 2107 { return ((127 << 9) | (12 << 5) | 31, (23 << 11) | (59 << 5) | 29); }
    (((date.year - 1980) << 9) | (date.month << 5) | date.day, ((rest / 3600) << 11) | (((rest / 60) % 60) << 5) | ((rest % 60) / 2))
}

fn u16At(view List<u8> d, int i) : int { int(d[i]) | (int(d[i + 1]) << 8) }

fn u32At(view List<u8> d, int i) : int { u16At(d, i) | (u16At(d, i + 2) << 16) }

// u64At refuses values past int.max, which no real archive holds.
fn u64At(view List<u8> d, int i) : int ! ZipError {
    let hi = u32At(d, i + 4);
    if hi >= 0x80000000 { return ZipError.Malformed("a size or offset out of range"); }
    u32At(d, i) | (hi << 32)
}
