// std.io.archive.zip: archives written by std read back (stored and
// deflated entries, directories, an empty file, UTF-8 names, a large
// compressible file, a symlink, zip64 end records past 65534 entries),
// archives made by Info-ZIP's zip read (testdata/archive/normal.zip, and
// zip64.zip made with zip -fz), and broken or lying input refused with an
// error, never a panic. testdata/archive/make.sh made the fixtures.
import std.io.fs;
import std.io.archive.zip;
import std.io.compression.deflate;

fn kindName(zip.Kind k) : str {
    match k {
        File => "file",
        Dir => "dir",
        Symlink => "symlink",
    }
}

fn methodName(zip.Method m) : str {
    match m {
        Stored => "stored",
        Deflate => "deflate",
        Other(c) => "method {c}",
    }
}

fn errName(zip.ZipError e) : str {
    match e {
        NotZip => "NotZip",
        Truncated => "Truncated",
        Malformed(w) => "Malformed: {w}",
        Unsupported(w) => "Unsupported: {w}",
        BadData(n) => "BadData: {n}",
        BadCrc(n) => "BadCrc: {n}",
        TooLarge(n) => "TooLarge: {n}",
        NotFound(n) => "NotFound: {n}",
    }
}

fn show(view zip.Reader z) {
    for i, e in z.entries {
        match z.read(i) {
            Ok(d) => print("  {e.name}: {kindName(e.kind)} {methodName(e.method)} {e.size} bytes, mode {e.mode:o}, mtime {e.mtime}, crc32 {deflate.crc32(d):08x}"),
            Err(x) => print("  {e.name}: {errName(x)}"),
        }
    }
}

fn text(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len()) }

fn u32At(view List<u8> d, int i) : int { int(d[i]) | (int(d[i + 1]) << 8) | (int(d[i + 2]) << 16) | (int(d[i + 3]) << 24) }

// at is the offset of the nth (from 0) occurrence of a record signature.
fn at(view List<u8> d, int sig, int nth) : int {
    var seen = 0;
    for i in 0..d.len() - 3 {
        if u32At(d, i) == sig {
            if seen == nth { return i; }
            seen += 1;
        }
    }
    -1
}

fn put32(ref List<u8> d, int i, int v) {
    for k in 0..4 { d[i + k] = u8.wrap(v >> (8 * k)); }
}

fn sample() : List<u8> {
    var w = zip.Writer.new();
    w.mtime = 1700000000;
    ref w.add("big.txt", "line of text that repeats\n".repeat(40000).bytes());
    ref w.add("stored.txt", "kept as is".bytes(), zip.Method.Stored);
    ref w.add("empty.txt", List<u8>());
    ref w.addDir("dir");
    ref w.add("dir/ünï €.txt", "utf-8 name".bytes(), zip.Method.Deflate, 0o600);
    ref w.addSymlink("link", "big.txt");
    ref w.finish()
}

// tryAll opens data and reads every entry under a 1 MiB cap, reporting
// whether everything read.
fn tryAll(List<u8> data) : bool {
    match zip.Reader.open(data) {
        Ok(z) => {
            for i in 0..z.len() {
                if z.read(i, 1048576).isErr() { return false; }
            }
            true
        },
        Err(e) => false,
    }
}

fn main() : void ! fs.IoError {
    // round trip
    let packed = sample();
    print("written: {packed.len() < 20000}");
    let z = zip.Reader.open(packed.clone()).expect("open");
    print("{z.len()} entries");
    show(z);
    print("find dir/: {z.find("dir/") ?? -1}, find nope: {z.find("nope") ?? -1}");
    print("stored.txt: {text(z.readName("stored.txt").expect("read"))}");
    print("link: {text(z.readName("link").expect("read"))}");
    print("dir/ünï €.txt: {text(z.readName("dir/ünï €.txt").expect("read"))}");
    print("nope: {errName(z.readName("nope").err()!)}");
    print("big.txt capped: {errName(z.read(0, 1000).err()!)}");
    print("isZip: {zip.isZip(packed)} {zip.isZip("PK".bytes())} {zip.isZip(List<u8>())}");
    let (dd, dt) = zip.unixToDos(1700000000);
    print("DOS time: {zip.dosToUnix(dd, dt)} {zip.dosToUnix(0x21, 0)} {zip.dosToUnix(zip.unixToDos(0).0, 0)}");

    // an empty archive
    var e = zip.Writer.new();
    let empty = ref e.finish();
    print("empty archive: {empty.len()} bytes, {zip.Reader.open(empty).expect("open").len()} entries");

    // 65535 entries need the zip64 end records
    var many = zip.Writer.new();
    for i in 0..65536 { ref many.add("f{i}", List<u8>(), zip.Method.Stored); }
    let wide = ref many.finish();
    let zw = zip.Reader.open(wide.clone()).expect("open");
    print("65536 entries: {zw.len()}, last {zw.entries[65535].name}, zip64 end record {at(wide, 0x06064b50, 0) > 0}");

    // made by Info-ZIP
    for name in ["normal.zip", "zip64.zip"] {
        let r = zip.Reader.open(fs.read("testdata/archive/{name}")?).expect(name);
        print("{name}: {r.len()} entries");
        show(r);
    }
    let nz = zip.Reader.open(fs.read("testdata/archive/normal.zip")?).expect("open");
    print("normal.zip link: {text(nz.readName("link").expect("read"))}");

    // broken input
    print("no bytes: {errName(zip.Reader.open(List<u8>()).err()!)}");
    print("a local header alone: {errName(zip.Reader.open("PK\u{3}\u{4}abc".bytes()).err()!)}");
    print("text: {errName(zip.Reader.open("not a zip archive at all, just some text".bytes()).err()!)}");
    // a stored entry's data changed: its CRC-32 no longer matches
    var bad = packed.clone();
    let st = at(bad, 0x04034b50, 1);
    bad[st + 30 + 10 + 9 + 2] = 0x21;
    print("changed stored data: {errName(zip.Reader.open(bad).expect("open").read(1).err()!)}");
    // a deflated entry's data overwritten
    bad = packed.clone();
    let bg = at(bad, 0x04034b50, 0);
    for k in 0..64 { bad[bg + 30 + 7 + 9 + k] = 0xff; }
    print("broken deflate data: {errName(zip.Reader.open(bad).expect("open").read(0).err()!)}");
    // the directory says big.txt is 10 bytes: decoding stops there
    bad = packed.clone();
    put32(ref bad, at(bad, 0x02014b50, 0) + 24, 10);
    let lied = zip.Reader.open(bad).expect("open");
    print("size understated: {lied.entries[0].size} bytes listed, {errName(lied.read(0).err()!)}");
    // more entries than the directory can hold, and a directory out of range
    bad = packed.clone();
    let end = at(bad, 0x06054b50, 0);
    bad[end + 10] = 0xff;
    bad[end + 11] = 0x7f;
    print("entry count too large: {errName(zip.Reader.open(bad).err()!)}");
    bad = packed.clone();
    put32(ref bad, end + 16, 0x7fffffff);
    print("directory offset out of range: {errName(zip.Reader.open(bad).err()!)}");
    // a local header offset out of range
    bad = packed.clone();
    put32(ref bad, at(bad, 0x02014b50, 2) + 42, 0x7ffffff0);
    print("local header out of range: {errName(zip.Reader.open(bad).err()!)}");
    // a method std doesn't decode
    bad = packed.clone();
    bad[at(bad, 0x02014b50, 1) + 10] = 12;
    let bz = zip.Reader.open(bad).expect("open");
    print("bzip2 entry: {methodName(bz.entries[1].method)}, {errName(bz.read(1).err()!)}");
    // bytes before the archive (a self-extractor's stub) shift every offset
    var stub = "#!/bin/sh\nexit 0\n".bytes();
    ref stub.append(packed);
    let sz = zip.Reader.open(stub).expect("open");
    print("with a stub: {text(sz.readName("stored.txt").expect("read"))}");

    // every prefix, and every byte changed, of a small archive: errors, never a panic
    var small = zip.Writer.new();
    ref small.add("a.txt", "some text, some text, some text".bytes());
    ref small.add("b.txt", "kept".bytes(), zip.Method.Stored);
    ref small.addDir("d");
    let s = ref small.finish();
    var whole = 0;
    for n in 0..s.len() {
        if tryAll(s.asSlice().sub(0, n).toList()) { whole += 1; }
    }
    print("prefixes read whole: {whole}");
    for i in 0..s.len() {
        for v in [0x00, 0xff, 0x80] {
            var f = s.clone();
            f[i] = u8(v);
            tryAll(f);
        }
    }
    print("changed bytes: no panic");
}
