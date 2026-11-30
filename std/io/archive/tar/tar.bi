// tar: tar archives (POSIX ustar and pax, GNU long names), plain or
// through gzip (.tar.gz), read from bytes and written.
//
//   let t = tar.Reader.openGz(fs.read("pkg.tar.gz")?, 512.mb)?;   // TarError.TooLarge past the cap
//   for i, e in t.entries {
//       if e.kind == tar.Kind.Dir { continue; }
//       if e.kind != tar.Kind.File { return "links are not accepted"; }
//       let rel = archive.cleanPath(e.name)?;
//       fs.writeBytes("{dest}/{rel}", t.read(i))?;
//   }
//
//   var w = tar.Writer.new();
//   ref w.add("bin/tool", exe, 0o755);
//   let gz = ref w.finishGz();
//
// Links, devices and other special entries are reported with their kind
// (and a link's target), never followed or created.

import std.io.archive;
import std.io.compression.deflate;

// Kind is an entry's type flag.
enum Kind {
    File,          // '0', NUL, or '7' (contiguous)
    Dir,           // '5', or an old-style name ending in "/"
    Symlink,       // '2'; linkName is the target
    Hardlink,      // '1'; linkName is the entry it repeats
    CharDevice,    // '3'
    BlockDevice,   // '4'
    Fifo,          // '6'
    Other(int flag),   // anything else (GNU sparse 'S', volume label 'V', ...), its data kept as is
}

enum TarError {
    Truncated,              // the data ends inside a header or an entry
    BadHeader(str what),    // a bad checksum, number or pax record
    TooLarge,               // a .tar.gz decoding to more than the cap given
    Gzip(DecodeError e),    // the gzip layer is broken
    NotFound(str name),
}

struct Entry {
    str name;              // as stored (a pax path or GNU long name when there is one); a directory's may end in "/"
    Kind kind;
    int size;              // data bytes; 0 for directories, links and devices
    int mode;              // permission bits (0o7777)
    int mtime;             // Unix seconds
    str linkName = "";     // a link's target
    int uid = 0;
    int gid = 0;
    str uname = "";
    str gname = "";
    priv int offset = 0;   // the data, from the start of the tar bytes

    fn isDir(view self) : bool { self.kind == Kind.Dir }
    fn isFile(view self) : bool { self.kind == Kind.File }
    fn isLink(view self) : bool { self.kind == Kind.Symlink || self.kind == Kind.Hardlink }
}

// Reader is a tar archive read from its bytes; every header is checked
// when it opens.
struct Reader {
    List<Entry> entries;   // in archive order; pax and GNU long-name records are folded into the entry they describe
    priv List<u8> data;
}

impl Reader {
    // open reads a plain tar held in data (taken over, not copied, when
    // the caller passes its last use). It ends at the two zero blocks, or
    // at the end of the data on a block boundary.
    fn open(List<u8> data) : Reader ! TarError {
        var entries = readHeaders(data)?;
        var r = Reader { entries: List<Entry>(), data: List<u8>() };
        swap(ref r.entries, ref entries);
        swap(ref r.data, ref data);
        r
    }

    // openGz reads a .tar.gz (or a plain tar, when data isn't gzip):
    // TarError.TooLarge, without decoding further, when the tar inside is
    // over maxBytes.
    fn openGz(view List<u8> data, int maxBytes = int.max) : Reader ! TarError {
        if !(data.len() >= 2 && data[0] == 0x1f && data[1] == 0x8b) {
            if data.len() > maxBytes { return TarError.TooLarge; }
            return Reader.open(data);
        }
        match deflate.decompressMax(data.asSlice(), maxBytes, deflate.Format.Gzip) {
            Ok(t) => {
                if t == null { return TarError.TooLarge; }
                Reader.open(t)
            },
            Err(e) => TarError.Gzip(e),
        }
    }

    fn len(view self) : int { self.entries.len() }

    // find is the index of the last entry named name (a later entry
    // replaces an earlier one when tar unpacks them).
    fn find(view self, view str name) : int? {
        var i = self.entries.len() - 1;
        while i >= 0 {
            if self.entries[i].name == name { return i; }
            i -= 1;
        }
        null
    }

    // read gives entry i's data (empty for directories, links and
    // devices).
    fn read(view self, int i) : List<u8> {
        let e = self.entries[i];
        self.data.asSlice().sub(e.offset, e.offset + e.size).toList()
    }

    // readName reads the last entry named name.
    fn readName(view self, view str name) : List<u8> ! TarError {
        let i = self.find(name);
        if i == null { return TarError.NotFound(name); }
        self.read(i)
    }
}

// readHeaders walks the archive, checking each header.
fn readHeaders(view List<u8> d) : List<Entry> ! TarError {
    let n = d.len();
    var list = List<Entry>();
    var pos = 0;
    var pax = Map<str, str>();
    var global = Map<str, str>();
    var str? longName = null;
    var str? longLink = null;
    loop {
        if pos == n { break; }
        if n - pos < 512 { return TarError.Truncated; }
        if allZero(d, pos) { break; }
        let h = pos;
        // the checksum: the header's bytes summed with its own field as spaces,
        // unsigned (or signed, as some old tars wrote it)
        let want = number(d, h + 148, 8)?;
        var sum = 0;
        var ssum = 0;
        for k in 0..512 {
            let c = k >= 148 && k < 156 ? 32 : int(d[h + k]);
            sum += c;
            ssum += c >= 128 ? c - 256 : c;
        }
        if want != sum && want != ssum { return TarError.BadHeader("checksum"); }
        let flag = int(d[h + 156]);
        let ustar = same(d, h + 257, "ustar\0");
        let gnu = same(d, h + 257, "ustar  \0");
        var size = number(d, h + 124, 12)?;
        // a pax size replaces the header's
        let ps = pax.get("size") ?? global.get("size");
        if ps != null && flag != 0x78 && flag != 0x67 {
            size = decimal(ps)?;
            if size < 0 { return TarError.BadHeader("negative size"); }
        }
        let start = h + 512;
        // these types have no data, whatever the size field says
        let headerOnly = flag == 0x31 || flag == 0x32 || flag == 0x33 || flag == 0x34 || flag == 0x35 || flag == 0x36;
        let dataSize = headerOnly ? 0 : size;
        if dataSize > n - start { return TarError.Truncated; }
        let padded = dataSize + (512 - dataSize % 512) % 512;
        pos = start + padded > n ? n : start + padded;
        if flag == 0x78 || flag == 0x67 {
            // 'x' describes the next entry, 'g' every one after it
            if flag == 0x78 {
                readPax(d, start, dataSize, ref pax)?;
            } else {
                readPax(d, start, dataSize, ref global)?;
            }
            continue;
        }
        if flag == 0x4c || flag == 0x4b {
            // GNU long name ('L') or long link target ('K') for the next entry
            var end = start;
            while end < start + dataSize && d[end] != 0 { end += 1; }
            let s = archive.decodeName(d.asSlice().sub(start, end));
            if flag == 0x4c { longName = s; } else { longLink = s; }
            continue;
        }
        var name = field(d, h, 100);
        if ustar {
            let prefix = field(d, h + 345, 155);
            if prefix != "" { name = "{prefix}/{name}"; }
        }
        if longName != null { name = longName; }
        let pp = pax.get("path") ?? global.get("path");
        if pp != null { name = pp; }
        var link = field(d, h + 157, 100);
        if longLink != null { link = longLink; }
        let pl = pax.get("linkpath") ?? global.get("linkpath");
        if pl != null { link = pl; }
        var kind = Kind.Other(flag);
        if flag == 0x30 || flag == 0 || flag == 0x37 {
            kind = name.endsWith("/") ? Kind.Dir : Kind.File;
        } else if flag == 0x31 {
            kind = Kind.Hardlink;
        } else if flag == 0x32 {
            kind = Kind.Symlink;
        } else if flag == 0x33 {
            kind = Kind.CharDevice;
        } else if flag == 0x34 {
            kind = Kind.BlockDevice;
        } else if flag == 0x35 {
            kind = Kind.Dir;
        } else if flag == 0x36 {
            kind = Kind.Fifo;
        }
        var e = Entry {
            name: name, kind: kind, size: kind == Kind.Dir ? 0 : dataSize, mode: number(d, h + 100, 8)? & 0o7777,
            mtime: number(d, h + 136, 12)?, linkName: link, uid: number(d, h + 108, 8)?, gid: number(d, h + 116, 8)?,
            offset: start,
        };
        if ustar || gnu {
            e.uname = field(d, h + 265, 32);
            e.gname = field(d, h + 297, 32);
        }
        for key in ["mtime", "uid", "gid"] {
            let v = pax.get(key) ?? global.get(key);
            if v == null { continue; }
            // pax times may have a fraction: whole seconds are kept
            let whole = v.find(".") != null ? v.sub(0, v.find(".") ?? 0) : v;
            let x = decimal(whole)?;
            if key == "mtime" { e.mtime = x; } else if key == "uid" { e.uid = x; } else { e.gid = x; }
        }
        let un = pax.get("uname") ?? global.get("uname");
        if un != null { e.uname = un; }
        let gn = pax.get("gname") ?? global.get("gname");
        if gn != null { e.gname = gn; }
        ref list.push(e);
        ref pax.clear();
        longName = null;
        longLink = null;
    }
    list
}

// readPax reads "LEN key=value\n" records into m (an empty value deletes the key).
fn readPax(view List<u8> d, int start, int size, ref Map<str, str> m) : void ! TarError {
    var p = start;
    let end = start + size;
    while p < end {
        // a block's zero padding may follow the last record
        if d[p] == 0 { break; }
        var len = 0;
        var q = p;
        while q < end && d[q] >= 0x30 && d[q] <= 0x39 && len < 100000000 {
            len = len * 10 + int(d[q]) - 0x30;
            q += 1;
        }
        if q == p || q >= end || d[q] != 0x20 || len <= q - p + 1 || len > end - p { return TarError.BadHeader("pax record"); }
        let rec = p + len;
        if d[rec - 1] != 0x0a { return TarError.BadHeader("pax record"); }
        var eq = q + 1;
        while eq < rec - 1 && d[eq] != 0x3d { eq += 1; }
        if eq >= rec - 1 { return TarError.BadHeader("pax record"); }
        let key = archive.decodeName(d.asSlice().sub(q + 1, eq));
        let value = archive.decodeName(d.asSlice().sub(eq + 1, rec - 1));
        if value == "" {
            ref m.remove(key);
        } else {
            ref m.set(key, value);
        }
        p = rec;
    }
}

// number reads a numeric field: octal digits (with leading spaces and a
// NUL or space after them), or GNU's base-256 when the high bit is set.
fn number(view List<u8> d, int at, int width) : int ! TarError {
    let c0 = d[at];
    if (c0 & 0x80) != 0 {
        if c0 == 0xff { return TarError.BadHeader("negative number"); }
        var v = int(c0 & 0x7f);
        for k in 1..width {
            if v > (int.max >> 8) { return TarError.BadHeader("number out of range"); }
            v = (v << 8) | int(d[at + k]);
        }
        return v;
    }
    var k = 0;
    while k < width && (d[at + k] == 0x20 || d[at + k] == 0) { k += 1; }
    var v = 0;
    var digits = 0;
    while k < width && d[at + k] >= 0x30 && d[at + k] <= 0x37 {
        v = v * 8 + int(d[at + k]) - 0x30;
        digits += 1;
        if digits > 20 { return TarError.BadHeader("number out of range"); }
        k += 1;
    }
    while k < width {
        if d[at + k] != 0x20 && d[at + k] != 0 { return TarError.BadHeader("bad number"); }
        k += 1;
    }
    v
}

fn decimal(view str s) : int ! TarError {
    let neg = s.startsWith("-");
    let from = neg ? 1 : 0;
    if s.len() == from || s.len() - from > 18 { return TarError.BadHeader("bad pax number"); }
    var v = 0;
    for i in from..s.len() {
        let c = s.byteAt(i);
        if c < 0x30 || c > 0x39 { return TarError.BadHeader("bad pax number"); }
        v = v * 10 + int(c) - 0x30;
    }
    neg ? -v : v
}

// field is a NUL-terminated (or full) text field.
fn field(view List<u8> d, int at, int width) : str {
    var end = at;
    while end < at + width && d[end] != 0 { end += 1; }
    archive.decodeName(d.asSlice().sub(at, end))
}

fn same(view List<u8> d, int at, view str s) : bool {
    for i in 0..s.len() {
        if d[at + i] != s.byteAt(i) { return false; }
    }
    true
}

fn allZero(view List<u8> d, int at) : bool {
    for k in 0..512 {
        if d[at + k] != 0 { return false; }
    }
    true
}
