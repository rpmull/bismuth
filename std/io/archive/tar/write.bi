// Writer: building a tar archive in memory.

import std.io.compression.gzip;

// Writer writes POSIX ustar headers, with a pax header ahead of an entry
// whose name or link target doesn't fit (over 100 bytes, or 255 split at
// a "/"), or whose size, time or ids are past the octal fields, as GNU tar
// and bsdtar read them. Names are written as given (use "/" between parts).
struct Writer {
    int mtime = 0;         // Unix seconds stamped on entries added next
    int uid = 0;
    int gid = 0;
    str uname = "";
    str gname = "";
    priv List<u8> out;
    priv bool finished = false;
}

impl Writer {
    fn new() : Writer { Writer { out: List<u8>() } }

    // add adds a regular file with permission bits mode.
    fn add(ref self, view str name, view List<u8> data, int mode = 0o644) {
        ref self.header(name, 0x30, mode, data.len(), "");
        ref self.out.append(data);
        ref self.pad();
    }

    // addDir adds a directory, its name ending in "/" (added when missing).
    fn addDir(ref self, view str name, int mode = 0o755) {
        let n = name.endsWith("/") ? name : "{name}/";
        ref self.header(n, 0x35, mode, 0, "");
    }

    // addSymlink adds a symbolic link to target.
    fn addSymlink(ref self, view str name, view str target) { ref self.header(name, 0x32, 0o777, 0, target); }

    // addHardlink adds a hard link to the earlier entry named target.
    fn addHardlink(ref self, view str name, view str target) { ref self.header(name, 0x31, 0o644, 0, target); }

    // finish appends the two zero blocks that end an archive and gives it;
    // the Writer is empty afterwards.
    fn finish(ref self) : List<u8> {
        if self.finished { panic("tar: finish called twice"); }
        self.finished = true;
        for k in 0..1024 { ref self.out.push(0); }
        var r = List<u8>();
        swap(ref r, ref self.out);
        r
    }

    // finishGz is finish, gzipped at level (a .tar.gz).
    fn finishGz(ref self, int level = 6) : List<u8> {
        let t = ref self.finish();
        gzip.compress(t, level)
    }

    priv fn pad(ref self) {
        let r = self.out.len() % 512;
        if r != 0 {
            for k in r..512 { ref self.out.push(0); }
        }
    }

    priv fn header(ref self, view str name, int flag, int mode, int size, view str link) {
        if self.finished { panic("tar: add after finish"); }
        let nb = name.bytes();
        let lb = link.bytes();
        // the name fits as is, or split into prefix "/" name, or goes in pax
        var split = -1;
        if nb.len() > 100 && nb.len() <= 256 {
            var i = nb.len() - 1;
            while i > 0 {
                if nb[i] == 0x2f && i <= 155 && nb.len() - i - 1 <= 100 && nb.len() - i - 1 > 0 {
                    split = i;
                    break;
                }
                i -= 1;
            }
        }
        var pax = StrBuf.new();
        if nb.len() > 100 && split < 0 { paxRecord(ref pax, "path", name); }
        if lb.len() > 100 { paxRecord(ref pax, "linkpath", link); }
        if size > MAX_OCTAL11 { paxRecord(ref pax, "size", "{size}"); }
        if self.mtime < 0 || self.mtime > MAX_OCTAL11 { paxRecord(ref pax, "mtime", "{self.mtime}"); }
        if self.uid < 0 || self.uid > MAX_OCTAL7 { paxRecord(ref pax, "uid", "{self.uid}"); }
        if self.gid < 0 || self.gid > MAX_OCTAL7 { paxRecord(ref pax, "gid", "{self.gid}"); }
        if pax.len() > 0 {
            let records = pax.str().bytes();
            // the pax header's own name: PaxHeaders/ and the base name, shortened
            var base = name;
            let slash = name.rfind("/");
            if slash != null && slash + 1 < name.len() { base = name.sub(slash + 1, name.len()); }
            let pb = base.bytes();
            let short = pb.len() > 80 ? pb.asSlice().sub(0, 80).toList() : pb;
            var pname = "PaxHeaders/".bytes();
            ref pname.append(short);
            let none = pname.asSlice().sub(0, 0);
            ref self.block(pname.asSlice(), none, 0x78, 0o644, records.len(), none, 0, 0, 0);
            ref self.out.append(records);
            ref self.pad();
        }
        let lnk = lb.len() > 100 ? lb.asSlice().sub(0, 100) : lb.asSlice();
        let mt = self.mtime < 0 || self.mtime > MAX_OCTAL11 ? 0 : self.mtime;
        let u = self.uid < 0 || self.uid > MAX_OCTAL7 ? 0 : self.uid;
        let g = self.gid < 0 || self.gid > MAX_OCTAL7 ? 0 : self.gid;
        let sz = size > MAX_OCTAL11 ? 0 : size;
        if split >= 0 {
            ref self.block(nb.asSlice().sub(split + 1, nb.len()), nb.asSlice().sub(0, split), flag, mode, sz, lnk, mt, u, g);
        } else if nb.len() > 100 {
            ref self.block(nb.asSlice().sub(0, 100), nb.asSlice().sub(0, 0), flag, mode, sz, lnk, mt, u, g);
        } else {
            ref self.block(nb.asSlice(), nb.asSlice().sub(0, 0), flag, mode, sz, lnk, mt, u, g);
        }
    }

    // block writes one 512-byte ustar header.
    priv fn block(ref self, Slice<u8> name, Slice<u8> prefix, int flag, int mode, int size, Slice<u8> link, int mtime, int uid, int gid) {
        let h = self.out.len();
        for k in 0..512 { ref self.out.push(0); }
        put(ref self.out, h, name);
        octal(ref self.out, h + 100, 8, mode & 0o7777);
        octal(ref self.out, h + 108, 8, uid);
        octal(ref self.out, h + 116, 8, gid);
        octal(ref self.out, h + 124, 12, size);
        octal(ref self.out, h + 136, 12, mtime);
        for k in 0..8 { self.out[h + 148 + k] = 0x20; }
        self.out[h + 156] = u8(flag);
        put(ref self.out, h + 157, link);
        for k, c in "ustar".bytes() { self.out[h + 257 + k] = c; }
        self.out[h + 263] = 0x30;
        self.out[h + 264] = 0x30;
        let un = self.uname.bytes();
        let gn = self.gname.bytes();
        put(ref self.out, h + 265, un.asSlice().sub(0, min(un.len(), 31)));
        put(ref self.out, h + 297, gn.asSlice().sub(0, min(gn.len(), 31)));
        octal(ref self.out, h + 329, 8, 0);
        octal(ref self.out, h + 337, 8, 0);
        put(ref self.out, h + 345, prefix);
        var sum = 0;
        for k in 0..512 { sum += int(self.out[h + k]); }
        octal(ref self.out, h + 148, 7, sum);
    }
}

const MAX_OCTAL11 = 8589934591;    // 11 octal digits
const MAX_OCTAL7 = 2097151;        // 7 octal digits

// paxRecord appends "LEN key=value\n", LEN counting its own digits.
fn paxRecord(ref StrBuf b, view str key, view str value) {
    let rest = key.len() + value.len() + 3;
    var len = rest + 1;
    while "{len}".len() + rest != len { len = "{len}".len() + rest; }
    ref b.write("{len} {key}={value}\n");
}

fn put(ref List<u8> out, int at, Slice<u8> s) {
    for k in 0..s.len() { out[at + k] = s[k]; }
}

// octal writes v as width - 1 zero-padded octal digits and a NUL.
fn octal(ref List<u8> out, int at, int width, int v) {
    var x = v;
    var k = width - 2;
    while k >= 0 {
        out[at + k] = u8(0x30 + (x & 7));
        x = x >> 3;
        k -= 1;
    }
    out[at + width - 1] = 0;
}
