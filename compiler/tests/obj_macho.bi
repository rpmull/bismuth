// obj_macho: compiler/macho/bundle_test.go. macOS .app bundles: the
// Info.plist, CodeResources and the executable's ad-hoc bundle signature.

import tests.t;
import tests.be_help as h;
import tests.obj_xml as xml;
import util;
import melf.elf;
import mmacho.macho;
import mmacho.bundle;
import mmacho.codesign;
import std.crypto;
import std.encoding.base64;

fn tinyImage() : List<u8> {
    var p = elf.newProgram();
    p.text = [u8(49), u8(192), u8(195)]; // xor eax, eax; ret
    ref p.addSymbol("main", elf.TEXT, 0, 3, true, false);
    p.entry = "main";
    macho.link(ref p, util.StrMap.new(), List<str>(), List<str>(), "Demo")
}

fn strOf(view List<u8> b) : str {
    var sb = StrBuf.new();
    for c in b { ref sb.writeByte(c); }
    sb.str()
}

// Plist is a property list's top-level dict as key -> text of the value
// element (for <true/>, "true"; for <data>, the base64).
struct Plist {
    bool ok;
    List<str> keys;
    List<str> vals;
}

fn get(view Plist p, view str k) : int {
    var i = 0;
    while i < p.keys.len() {
        if p.keys[i] == k { return i; }
        i += 1;
    }
    -1
}

// plistValues reads a property list; it fails the test on XML that isn't
// well formed.
fn plistValues(ref t.T tt, view List<u8> data) : Plist {
    var out = Plist { ok: false, keys: List<str>(), vals: List<str>() };
    var err = "";
    let toks = xml.tokens(strOf(data), ref err);
    if err != "" {
        ref tt.errorf("not XML: {err}");
        return out;
    }
    var key = "";
    var text = "";
    var depth = 0;
    for tk in toks {
        if tk.kind == xml.TOK_START {
            depth += 1;
            text = "";
            if depth == 3 && tk.local != "key" && key != "" {
                if tk.local == "true" || tk.local == "false" { set(ref out, key, tk.local); }
            }
        } else if tk.kind == xml.TOK_CHARS {
            text = "{text}{tk.text}";
        } else {
            if depth == 3 {
                if tk.local == "key" {
                    key = text;
                } else if get(out, key) < 0 {
                    set(ref out, key, text.trim());
                }
            }
            depth -= 1;
        }
    }
    out.ok = true;
    out
}

fn set(ref Plist p, view str k, view str v) {
    let i = get(p, k);
    if i >= 0 {
        p.vals[i] = v;
        return;
    }
    ref p.keys.push(k);
    ref p.vals.push(v);
}

fn TestInfoPlist(ref t.T tt) {
    var b = bundle.newBundle("Demo & Co", "Demo", "com.example.demo", "1.2.3", "© 2026 <me>");
    b.hasIcon = true;
    b.icon = "icns".bytes();
    var v = plistValues(ref tt, bundle.infoPlist(b));
    if !v.ok { return; }
    let List<str> wk = ["CFBundleName", "CFBundleExecutable", "CFBundleIdentifier", "CFBundlePackageType", "CFBundleShortVersionString",
        "CFBundleVersion", "CFBundleIconFile", "NSHighResolutionCapable", "NSHumanReadableCopyright", "NSPrincipalClass", "LSMinimumSystemVersion"];
    let List<str> wv = ["Demo & Co", "Demo", "com.example.demo", "APPL", "1.2.3", "1.2.3", "AppIcon", "true", "© 2026 <me>", "NSApplication", "10.15"];
    var i = 0;
    while i < wk.len() {
        let j = get(v, wk[i]);
        let got = if j >= 0 { v.vals[j] } else { "" };
        if got != wv[i] { ref tt.errorf("{wk[i]} = {h.quote(got)}, want {h.quote(wv[i])}"); }
        i += 1;
    }
    b.hasIcon = false;
    b.icon = List<u8>();
    b.copyright = "";
    v = plistValues(ref tt, bundle.infoPlist(b));
    if !v.ok { return; }
    if get(v, "CFBundleIconFile") >= 0 { ref tt.errorf("CFBundleIconFile without an icon"); }
    // python's plistlib is a second, independent reader
    let py = h.lookPath("python3");
    if py != "" {
        let dir = h.tempDir(tt);
        let ip = "{dir}/Info.plist";
        let crp = "{dir}/CodeResources";
        h.writeFile(ip, strOf(bundle.infoPlist(b)));
        h.writeFile(crp, strOf(bundle.codeResources(["Resources/a b.txt"], ["x".bytes()])));
        let r = h.runArgv([py, "-I", "-c", "import plistlib, sys\nfor f in sys.argv[1:]:\n    d = plistlib.load(open(f, 'rb'))\n    print(sorted(d))", ip, crp]);
        h.cleanup(dir);
        let out = "{r.out}{r.err}";
        if !r.ok || r.code != 0 {
            ref tt.errorf("plistlib: exit {r.code}\n{out}");
            return;
        }
        if !out.contains("'CFBundleIdentifier'") || !out.contains("['files', 'files2', 'rules', 'rules2']") { ref tt.errorf("plistlib read:\n{out}"); }
    }
}

fn be32(view List<u8> b, int o) : int { (int(b[o]) << 24) | (int(b[o + 1]) << 16) | (int(b[o + 2]) << 8) | int(b[o + 3]) }
fn be64(view List<u8> b, int o) : int { (be32(b, o) << 32) | be32(b, o + 4) }
fn le32(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24) }
fn le64(view List<u8> b, int o) : int { le32(b, o) | (le32(b, o + 4) << 32) }

fn slice(view List<u8> b, int from, int to) : List<u8> {
    var out = List<u8>.withCapacity(to - from);
    var i = from;
    while i < to {
        ref out.push(b[i]);
        i += 1;
    }
    out
}

fn eqBytes(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    var i = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    true
}

// Seg is a segment's file and memory extent (Go's macho.Segment).
struct Seg {
    bool found;
    int offset;
    int filesz;
    int memsz;
}

// segment finds a 64-bit segment by name in a Mach-O image.
fn segment(view List<u8> img, view str name) : Seg {
    let ncmds = le32(img, 16);
    var off = 32;
    var i = 0;
    while i < ncmds {
        let cmd = le32(img, off);
        let size = le32(img, off + 4);
        if cmd == macho.LC_SEGMENT64 {
            var sb = StrBuf.new();
            var k = off + 8;
            while k < off + 24 && img[k] != u8(0) {
                ref sb.writeByte(img[k]);
                k += 1;
            }
            if sb.str() == name { return Seg { found: true, offset: le64(img, off + 40), filesz: le64(img, off + 48), memsz: le64(img, off + 32) }; }
        }
        off += size;
        i += 1;
    }
    Seg { found: false, offset: 0, filesz: 0, memsz: 0 }
}

fn fileOf(view bundle.Files fs, view str name) : int {
    var i = 0;
    while i < fs.paths.len() {
        if fs.paths[i] == name { return i; }
        i += 1;
    }
    -1
}

fn TestBundleSignature(ref t.T tt) {
    let img = tinyImage();
    let icns = [u8(105), u8(99), u8(110), u8(115), u8(0), u8(0), u8(0), u8(8)];
    var b = bundle.newBundle("Demo", "Demo", "com.example.demo", "1.0", "");
    b.hasIcon = true;
    for c in icns { ref b.icon.push(c); }
    let files = bundle.files(b, img);
    for n in ["Contents/Info.plist", "Contents/MacOS/Demo", "Contents/Resources/AppIcon.icns", "Contents/_CodeSignature/CodeResources"] {
        if fileOf(files, n) < 0 { ref tt.errorf("no {n} in {files.paths}"); }
    }
    if files.paths.len() != 4 { ref tt.errorf("files {files.paths}"); }
    if tt.failed() { return; }
    let exe = files.data[fileOf(files, "Contents/MacOS/Demo")];
    let info = files.data[fileOf(files, "Contents/Info.plist")];
    let cr = files.data[fileOf(files, "Contents/_CodeSignature/CodeResources")];

    // the code before the signature is the linker's, but for the sizes
    if exe.len() < 32 || le32(exe, 0) != macho.MH_MAGIC64 {
        ref tt.errorf("not a 64-bit Mach-O file");
        return;
    }
    var sigOff = 0;
    var sigSize = 0;
    let ncmds = le32(exe, 16);
    var off = 32;
    var i = 0;
    while i < ncmds {
        if le32(exe, off) == macho.LC_CODE_SIG {
            sigOff = le32(exe, off + 8);
            sigSize = le32(exe, off + 12);
        }
        off += le32(exe, off + 4);
        i += 1;
    }
    if sigOff == 0 || sigOff + sigSize != exe.len() {
        ref tt.errorf("signature at {sigOff}+{sigSize} in {exe.len()} bytes");
        return;
    }
    let link = segment(exe, "__LINKEDIT");
    if !link.found || link.offset + link.filesz != exe.len() || link.memsz < link.filesz || link.memsz % macho.PAGE_SIZE != 0 {
        ref tt.errorf("__LINKEDIT {link.offset}+{link.filesz} (vm {link.memsz}) in {exe.len()} bytes");
    }
    if img.len() < sigOff {
        ref tt.errorf("the bundle's executable is longer before its signature");
        return;
    }

    let sb = slice(exe, sigOff, exe.len());
    if be32(sb, 0) != codesign.CS_MAGIC_EMBEDDED || be32(sb, 4) != sigSize || be32(sb, 8) != 3 {
        ref tt.errorf("superblob {slice(sb, 0, 12)}");
        return;
    }
    var btyp = List<int>();
    var blobs = List<List<u8>>();
    i = 0;
    while i < 3 {
        let typ = be32(sb, 12 + 8 * i);
        let boff = be32(sb, 16 + 8 * i);
        ref btyp.push(typ);
        ref blobs.push(slice(sb, boff, boff + be32(sb, boff + 4)));
        i += 1;
    }
    let reqB = blobs[blobIdx(btyp, bundle.CS_SLOT_REQUIREMENTS)];
    if !eqBytes(reqB, bundle.emptyRequirements()) { ref tt.errorf("requirements {reqB}"); }
    let w = blobs[blobIdx(btyp, bundle.CS_SLOT_SIGNATURE)];
    if be32(w, 0) != bundle.CS_MAGIC_BLOB_WRAPPER || w.len() != 8 { ref tt.errorf("signature blob {w}"); }
    let cd = blobs[blobIdx(btyp, codesign.CS_SLOT_CODEDIR)];
    let hashOff = be32(cd, 16);
    let identOff = be32(cd, 20);
    let nSpecial = be32(cd, 24);
    let nCode = be32(cd, 28);
    let limit = be32(cd, 32);
    if be32(cd, 0) != codesign.CS_MAGIC_CODEDIR || be32(cd, 8) != codesign.CS_VERSION || be32(cd, 12) != codesign.CS_ADHOC {
        ref tt.errorf("code directory magic/version/flags {slice(cd, 0, 16)}");
    }
    let id = strOf(slice(cd, identOff, identOff + b.id.len()));
    if id != b.id || cd[identOff + b.id.len()] != u8(0) { ref tt.errorf("identifier {h.quote(id)}"); }
    if nSpecial != 3 || limit != sigOff || cd[36] != u8(32) || int(cd[37]) != codesign.CS_HASH_SHA256 || int(cd[39]) != codesign.CS_PAGE_BITS {
        ref tt.errorf("special {nSpecial}, limit {limit}, hash {cd[36]}/{cd[37]}, page bits {cd[39]}");
    }
    let textSeg = segment(exe, "__TEXT");
    if be64(cd, 64) != 0 || be64(cd, 72) != textSeg.filesz || be64(cd, 80) != codesign.CS_EXECSEG_MAIN_BIN {
        ref tt.errorf("exec segment {slice(cd, 64, 88)}");
    }
    // special slots: 1 Info.plist, 2 the requirements, 3 CodeResources
    let List<int> slotN = [1, 2, 3];
    var sdata = List<List<u8>>();
    ref sdata.push(info);
    ref sdata.push(bundle.emptyRequirements());
    ref sdata.push(cr);
    i = 0;
    while i < 3 {
        let n = slotN[i];
        if !eqBytes(slice(cd, hashOff - 32 * n, hashOff - 32 * (n - 1)), crypto.sha256(sdata[i])) { ref tt.errorf("special slot {n} hash"); }
        i += 1;
    }
    i = 0;
    while i < nCode {
        var end = (i + 1) * codesign.CS_PAGE_SIZE;
        if end > limit { end = limit; }
        if !eqBytes(slice(cd, hashOff + 32 * i, hashOff + 32 * i + 32), crypto.sha256(slice(exe, i * codesign.CS_PAGE_SIZE, end))) {
            ref tt.errorf("page {i} hash");
            return;
        }
        i += 1;
    }
    if nCode != (limit + codesign.CS_PAGE_SIZE - 1) / codesign.CS_PAGE_SIZE { ref tt.errorf("{nCode} code hashes for {limit} bytes"); }

    // CodeResources seals the icon: SHA-1 in files, SHA-1 and SHA-256 in files2
    var icnsL = List<u8>();
    for c in icns { ref icnsL.push(c); }
    let h1 = crypto.sha1(icnsL);
    let h2 = crypto.sha256(icnsL);
    let s = strOf(cr);
    plistValues(ref tt, cr);
    for want in [
        "<key>Resources/AppIcon.icns</key>\n\t\t<data>\n\t\t{base64.encode(h1)}",
        "<key>hash2</key>\n\t\t\t<data>\n\t\t\t{base64.encode(h2)}",
        "<key>rules2</key>",
    ] {
        if !s.contains(want) { ref tt.errorf("CodeResources lacks {h.quote(want)}"); }
    }
    if s.contains("<key>Info.plist</key>") || s.contains("<key>MacOS/") { ref tt.errorf("CodeResources seals Info.plist or the executable"); }

    // llvm-objdump reads the result, when it is installed
    if h.lookPath("llvm-objdump") != "" {
        let p = h.writeExe(tt, exe, "Demo");
        let r = h.runArgv(["llvm-objdump", "--macho", "--private-headers", p]);
        h.cleanup(h.dirOf(p));
        let out = "{r.out}{r.err}";
        if !r.ok || r.code != 0 || !out.contains("LC_CODE_SIGNATURE") { ref tt.errorf("llvm-objdump: exit {r.code}\n{out}"); }
    }
}

fn blobIdx(view List<int> typs, int t) : int {
    var i = 0;
    while i < typs.len() {
        if typs[i] == t { return i; }
        i += 1;
    }
    0
}

fn TestSignBundleRejects(ref t.T tt) {
    var err = "";
    bundle.signBundleErr("not mach-o at all, really not".bytes(), "x", List<u8>(), List<u8>(), ref err);
    if err == "" { ref tt.errorf("signed garbage"); }
    let img = tinyImage();
    err = "";
    bundle.signBundleErr(slice(img, 0, img.len() - 1), "x", List<u8>(), List<u8>(), ref err);
    if err == "" { ref tt.errorf("signed an image whose signature is cut short"); }
}
