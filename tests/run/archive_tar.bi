// std.io.archive.tar: archives written by std read back, plain and as
// .tar.gz (files, an empty file, directories, UTF-8 names, a name split
// into the ustar prefix, names and link targets long enough for pax
// records, symlinks and hard links, ids and a time past the octal fields,
// a large compressible file), archives made by GNU tar read
// (testdata/archive: pax.tar.gz, gnu.tar with GNU long names, ustar.tar
// with a prefix), and broken input refused with an error, never a panic.
// testdata/archive/make.sh made the fixtures.
import std.io.fs;
import std.io.archive.tar;
import std.io.compression.deflate;
import std.io.compression.gzip;

fn kindName(tar.Kind k) : str {
    match k {
        File => "file",
        Dir => "dir",
        Symlink => "symlink",
        Hardlink => "hardlink",
        CharDevice => "char device",
        BlockDevice => "block device",
        Fifo => "fifo",
        Other(f) => "type {f}",
    }
}

fn errName(tar.TarError e) : str {
    match e {
        Truncated => "Truncated",
        BadHeader(w) => "BadHeader: {w}",
        TooLarge => "TooLarge",
        Gzip(x) => "Gzip",
        NotFound(n) => "NotFound: {n}",
    }
}

fn show(view tar.Reader t) {
    for i, e in t.entries {
        let link = e.linkName == "" ? "" : " -> {e.linkName}";
        print("  {e.name}{link}: {kindName(e.kind)} {e.size} bytes, mode {e.mode:o}, mtime {e.mtime}, {e.uid}/{e.gid}, crc32 {deflate.crc32(t.read(i)):08x}");
    }
}

fn text(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len()) }

// fixSum rewrites the checksum of the header at h after a test changed it.
fn fixSum(ref List<u8> d, int h) {
    for k in 0..8 { d[h + 148 + k] = 0x20; }
    var sum = 0;
    for k in 0..512 { sum += int(d[h + k]); }
    for k in 0..6 { d[h + 148 + k] = u8(0x30 + ((sum >> (3 * (5 - k))) & 7)); }
    d[h + 154] = 0;
}

fn sample() : tar.Writer {
    var w = tar.Writer.new();
    w.mtime = 1700000000;
    w.uname = "user";
    w.gname = "staff";
    ref w.add("hello.txt", "hello, tar\n".bytes());
    ref w.add("empty", List<u8>());
    ref w.addDir("dir");
    ref w.add("dir/ünï €.txt", "utf-8 name\n".bytes(), 0o600);
    ref w.add("{"p".repeat(60)}/{"q".repeat(50)}", "split\n".bytes());
    ref w.add("long/{"x".repeat(120)}.txt", "pax path\n".bytes());
    ref w.add("big.txt", "a line that repeats\n".repeat(50000).bytes(), 0o755);
    ref w.addSymlink("link", "hello.txt");
    ref w.addSymlink("longlink", "target/{"y".repeat(110)}");
    ref w.addHardlink("hard", "hello.txt");
    w.mtime = -86400;
    w.uid = 3000000;
    w.gid = 70;
    ref w.add("old.txt", "before 1970\n".bytes());
    w
}

fn tryOpen(List<u8> data) : bool {
    match tar.Reader.open(data) {
        Ok(t) => {
            for i in 0..t.len() { t.read(i); }
            true
        },
        Err(e) => false,
    }
}

fn main() : void ! fs.IoError {
    // round trips: plain and gzipped
    var w = sample();
    let plain = ref w.finish();
    print("plain: {plain.len() % 512 == 0}, ends in two zero blocks {plain.asSlice().sub(plain.len() - 1024, plain.len()).all(b => b == 0)}");
    let t = tar.Reader.open(plain.clone()).expect("open");
    print("{t.len()} entries");
    show(t);
    print("uname {t.entries[0].uname}, gname {t.entries[0].gname}");
    var wg = sample();
    let gz = ref wg.finishGz(9);
    print("tar.gz: {gzip.isGzip(gz)}, smaller {gz.len() < plain.len() / 50}");
    let tg = tar.Reader.openGz(gz, 4.mb).expect("openGz");
    var same = tg.len() == t.len();
    for i in 0..t.len() {
        if tg.entries[i].name != t.entries[i].name || tg.read(i) != t.read(i) { same = false; }
    }
    print("tar.gz reads the same: {same}");
    print("tar.gz capped: {errName(tar.Reader.openGz(gz, 100000).err()!)}");
    print("plain through openGz: {tar.Reader.openGz(plain, 4.mb).expect("plain").len()}");
    print("hello.txt: {text(t.readName("hello.txt").expect("read"))}");
    print("find dir/: {t.find("dir/") ?? -1}, nope: {errName(t.readName("nope").err()!)}");
    var e = tar.Writer.new();
    print("empty archive: {tar.Reader.open(ref e.finish()).expect("open").len()} entries");

    // made by GNU tar
    let pax = tar.Reader.openGz(fs.read("testdata/archive/pax.tar.gz")?, 1.mb).expect("pax.tar.gz");
    print("pax.tar.gz: {pax.len()} entries");
    show(pax);
    for name in ["gnu.tar", "ustar.tar"] {
        let r = tar.Reader.open(fs.read("testdata/archive/{name}")?).expect(name);
        print("{name}: {r.len()} entries");
        show(r);
    }

    // broken input
    print("a short header: {errName(tar.Reader.open("not a tar".bytes()).err()!)}");
    print("cut inside data: {errName(tar.Reader.open(plain.asSlice().sub(0, 10000).toList()).err()!)}");
    var bad = plain.clone();
    bad[3] = 0x21;
    print("changed name: {errName(tar.Reader.open(bad).err()!)}");
    bad = plain.clone();
    bad[124 + 3] = 0x39;
    fixSum(ref bad, 0);
    print("bad size digit: {errName(tar.Reader.open(bad).err()!)}");
    bad = plain.clone();
    for k in 0..11 { bad[124 + k] = 0x37; }
    fixSum(ref bad, 0);
    print("size past the end: {errName(tar.Reader.open(bad).err()!)}");
    // the pax header ahead of long/xxx...: its record's length made too long
    bad = plain.clone();
    var ph = 0;
    while !(bad[ph + 156] == 0x78 && bad[ph] == 0x50) { ph += 512; }
    bad[ph + 512] = 0x39;
    print("bad pax record: {errName(tar.Reader.open(bad).err()!)}");
    print("broken gzip: {errName(tar.Reader.openGz(gz.asSlice().sub(0, 40).toList()).err()!)}");

    // every prefix, and every byte changed, of a small archive: errors, never a panic
    var small = tar.Writer.new();
    ref small.add("a.txt", "some text".bytes());
    ref small.add("l/{"z".repeat(110)}", "long".bytes());
    ref small.addSymlink("s", "a.txt");
    let s = ref small.finish();
    // a cut on a block boundary after an entry reads as the archive so far
    for n in 0..s.len() { tryOpen(s.asSlice().sub(0, n).toList()); }
    print("prefixes: 0 {tryOpen(List<u8>())}, 1000 {tryOpen(s.asSlice().sub(0, 1000).toList())}, 1100 {tryOpen(s.asSlice().sub(0, 1100).toList())}");
    for i in 0..s.len() {
        if s[i] == 0 && i % 7 != 0 { continue; }
        for v in [0x00, 0xff, 0x80, 0x31] {
            var f = s.clone();
            f[i] = u8(v);
            tryOpen(f);
        }
    }
    print("changed bytes: no panic");
}
