// obj_pe: compiler/pe/rsrc_test.go. The resource section of Windows
// executables: the default manifest, icons and version information, read
// back from the linked image.

import tests.t;
import tests.be_help as h;
import tests.obj_xml as xml;
import util;
import melf.elf;
import mpe.pe;
import mpe.rsrc;
import std.io.fs;

// ICO is an install/assets files (paths relative to selfhost/,
// where the unit tests run).
const ICO = "../install/assets/bismuth.ico";

// tinyProgram is main returning 0.
fn tinyProgram() : elf.Program {
    var p = elf.newProgram();
    p.text = [u8(49), u8(192), u8(195)]; // xor eax, eax; ret
    ref p.addSymbol("main", elf.TEXT, 0, 3, true, false);
    p.entry = "main";
    p
}

fn linkWith(bool gui, view rsrc.Resources res) : List<u8> {
    var p = tinyProgram();
    var cfg = pe.newConfig();
    cfg.gui = gui;
    cfg.resources = res;
    let l = pe.linkDebug(ref p, util.StrMap.new(), List<str>(), cfg);
    l.img
}

fn le16(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) }
fn le32(view List<u8> b, int o) : int { le16(b, o) | (le16(b, o + 2) << 16) }

fn slice(view List<u8> b, int from, int to) : List<u8> {
    var out = List<u8>.withCapacity(to - from);
    var i = from;
    while i < to {
        ref out.push(b[i]);
        i += 1;
    }
    out
}

// Rsrc is the .rsrc section's bytes and RVA.
struct Rsrc {
    bool ok;
    List<u8> sec;
    int rva;
}

// rsrcOf returns the .rsrc section, checking that the resource data
// directory points at it (Go's debug/pe reading).
fn rsrcOf(ref t.T tt, view List<u8> img) : Rsrc {
    var r = Rsrc { ok: false, sec: List<u8>(), rva: 0 };
    if img.len() < 64 || img[0] != u8(77) || img[1] != u8(90) {
        ref tt.errorf("not an MZ image");
        return r;
    }
    let peOff = le32(img, 60);
    if le32(img, peOff) != 17744 {
        ref tt.errorf("no PE signature");
        return r;
    }
    let coff = peOff + 4;
    let nsec = le16(img, coff + 2);
    let optSize = le16(img, coff + 16);
    let opt = coff + 20;
    if le16(img, opt) != 523 {
        ref tt.errorf("not PE32+");
        return r;
    }
    // data directories start at 112 in the PE32+ optional header
    let dd = opt + 112 + 8 * rsrc.DIR_RESOURCE;
    let ddRVA = le32(img, dd);
    let ddSize = le32(img, dd + 4);
    var i = 0;
    while i < nsec {
        let sh = opt + optSize + 40 * i;
        let name = cstr(img, sh, 8);
        if name == ".rsrc" {
            let vsize = le32(img, sh + 8);
            let vaddr = le32(img, sh + 12);
            let rawSize = le32(img, sh + 16);
            let rawOff = le32(img, sh + 20);
            let chars = le32(img, sh + 36);
            if chars != (pe.SCN_INIT_DATA | pe.SCN_READ) { ref tt.errorf(".rsrc characteristics 0x{h.hex(chars)}"); }
            if ddRVA != vaddr || ddSize != vsize { ref tt.errorf("resource directory 0x{h.hex(ddRVA)}+{ddSize}, section 0x{h.hex(vaddr)}+{vsize}"); }
            var n = vsize;
            if rawSize < n { n = rawSize; }
            r.sec = slice(img, rawOff, rawOff + n);
            r.rva = vaddr;
            r.ok = true;
            return r;
        }
        i += 1;
    }
    ref tt.errorf("no .rsrc section");
    r
}

fn cstr(view List<u8> b, int off, int max) : str {
    var sb = StrBuf.new();
    var k = 0;
    while k < max && b[off + k] != u8(0) {
        ref sb.writeByte(b[off + k]);
        k += 1;
    }
    sb.str()
}

// Res is one resource: its type, id and data.
struct Res {
    int typ;
    int id;
    List<u8> data;
}

// walk reads the resource tree: type -> id -> data, checking each level's
// layout (ids only, ascending, one en-US language per resource); ok false
// (and the test failed) on a bad tree.
fn walk(ref t.T tt, view List<u8> img, ref bool ok) : List<Res> {
    ok = false;
    var tree = List<Res>();
    let rs = rsrcOf(ref tt, img);
    if !rs.ok { return tree; }
    let sec = rs.sec;
    var types = List<int>();
    var tdirs = List<int>();
    if !entries(ref tt, sec, 0, ref types, ref tdirs) { return tree; }
    var i = 0;
    while i < types.len() {
        if (tdirs[i] & 2147483648) == 0 {
            ref tt.errorf("type {types[i]}: not a directory");
            return tree;
        }
        var ids = List<int>();
        var idirs = List<int>();
        if !entries(ref tt, sec, tdirs[i] & 2147483647, ref ids, ref idirs) { return tree; }
        var k = 0;
        while k < ids.len() {
            var langs = List<int>();
            var ldirs = List<int>();
            if !entries(ref tt, sec, idirs[k] & 2147483647, ref langs, ref ldirs) { return tree; }
            if langs.len() != 1 || langs[0] != rsrc.LANG_EN_US || (ldirs[0] & 2147483648) != 0 {
                ref tt.errorf("type {types[i]} id {ids[k]}: languages {langs}");
                return tree;
            }
            let de = ldirs[0];
            let drva = le32(sec, de);
            let size = le32(sec, de + 4);
            if drva % 8 != 0 || drva < rs.rva || drva - rs.rva + size > sec.len() {
                ref tt.errorf("type {types[i]} id {ids[k]}: data at 0x{h.hex(drva)}+{size}");
                return tree;
            }
            ref tree.push(Res { typ: types[i], id: ids[k], data: slice(sec, drva - rs.rva, drva - rs.rva + size) });
            k += 1;
        }
        i += 1;
    }
    ok = true;
    tree
}

fn entries(ref t.T tt, view List<u8> sec, int off, ref List<int> ids, ref List<int> targets) : bool {
    if le16(sec, off + 12) != 0 {
        ref tt.errorf("named entries at 0x{h.hex(off)}");
        return false;
    }
    let n = le16(sec, off + 14);
    var i = 0;
    while i < n {
        let e = off + 16 + 8 * i;
        ref ids.push(le32(sec, e));
        ref targets.push(le32(sec, e + 4));
        if i > 0 && ids[i] <= ids[i - 1] {
            ref tt.errorf("entries at 0x{h.hex(off)} out of order");
            return false;
        }
        i += 1;
    }
    true
}

// find returns the index in tree of resource typ/id (-1 for none).
fn find(view List<Res> tree, int typ, int id) : int {
    var i = 0;
    while i < tree.len() {
        if tree[i].typ == typ && tree[i].id == id { return i; }
        i += 1;
    }
    -1
}

fn countType(view List<Res> tree, int typ) : int {
    var n = 0;
    for r in tree {
        if r.typ == typ { n += 1; }
    }
    n
}

fn distinctTypes(view List<Res> tree) : int {
    var seen = List<int>();
    for r in tree {
        if !h.hasInt(seen, r.typ) { ref seen.push(r.typ); }
    }
    seen.len()
}

fn strOf(view List<u8> b) : str {
    var sb = StrBuf.new();
    for c in b { ref sb.writeByte(c); }
    sb.str()
}

fn TestDefaultManifest(ref t.T tt) {
    for gui in [false, true] {
        let img = linkWith(gui, rsrc.newResources());
        var ok = false;
        let tree = walk(ref tt, img, ref ok);
        if !ok { return; }
        if distinctTypes(tree) != 1 || countType(tree, rsrc.RT_MANIFEST) != 1 {
            ref tt.errorf("gui={gui}: {tree.len()} resources, want only the manifest");
            return;
        }
        let k = find(tree, rsrc.RT_MANIFEST, 1);
        if k < 0 {
            ref tt.errorf("gui={gui}: no manifest 1");
            return;
        }
        let m = strOf(tree[k].data);
        if m != rsrc.manifest(gui) { ref tt.errorf("gui={gui}: manifest differs from manifest()"); }
        checkManifest(ref tt, m, gui);
    }
}

// checkManifest parses the manifest as XML and checks its settings.
fn checkManifest(ref t.T tt, view str m, bool gui) {
    var err = "";
    let toks = xml.tokens(m, ref err);
    if err != "" {
        ref tt.errorf("manifest is not XML: {err}");
        return;
    }
    // element (namespace local) -> text, attributes as "key @attr"
    var fk = List<str>();
    var fv = List<str>();
    var stack = List<str>();
    for tk in toks {
        if tk.kind == xml.TOK_START {
            let key = "{tk.space} {tk.local}";
            ref stack.push(key);
            setKey(ref fk, ref fv, key, "");
            var i = 0;
            while i < tk.attrLocal.len() {
                setKey(ref fk, ref fv, "{key} @{tk.attrLocal[i]}", tk.attrVal[i]);
                i += 1;
            }
        } else if tk.kind == xml.TOK_CHARS {
            if stack.len() > 0 {
                let top = stack[stack.len() - 1];
                let j = indexOf(fk, top);
                fv[j] = "{fv[j]}{tk.text.trim()}";
            }
        } else {
            ref stack.truncate(stack.len() - 1);
        }
    }
    let List<str> wk = [
        "urn:schemas-microsoft-com:asm.v1 assembly @manifestVersion",
        "http://schemas.microsoft.com/SMI/2019/WindowsSettings activeCodePage",
        "http://schemas.microsoft.com/SMI/2016/WindowsSettings longPathAware",
        "urn:schemas-microsoft-com:compatibility.v1 supportedOS @Id",
        "urn:schemas-microsoft-com:asm.v3 requestedExecutionLevel @level",
        "urn:schemas-microsoft-com:asm.v3 windowsSettings",
        "http://schemas.microsoft.com/SMI/2016/WindowsSettings dpiAwareness",
        "urn:schemas-microsoft-com:asm.v1 assemblyIdentity @name",
        "urn:schemas-microsoft-com:asm.v1 assemblyIdentity @version",
        "urn:schemas-microsoft-com:asm.v1 assemblyIdentity @publicKeyToken",
    ];
    let List<str> wv = ["1.0", "UTF-8", "true", "\{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a\}", "asInvoker", "", "PerMonitorV2",
        "Microsoft.Windows.Common-Controls", "6.0.0.0", "6595b64144ccf1df"];
    var i = 0;
    while i < wk.len() {
        let j = indexOf(fk, wk[i]);
        let guiOnly = i >= 6;
        if guiOnly && !gui {
            if j >= 0 { ref tt.errorf("console manifest has {wk[i]}"); }
        } else if j < 0 || fv[j] != wv[i] {
            let got = if j >= 0 { fv[j] } else { "" };
            ref tt.errorf("gui={gui}: {wk[i]} = {h.quote(got)} (present {j >= 0}), want {h.quote(wv[i])}");
        }
        i += 1;
    }
}

fn indexOf(view List<str> xs, view str x) : int {
    var i = 0;
    while i < xs.len() {
        if xs[i] == x { return i; }
        i += 1;
    }
    -1
}

fn setKey(ref List<str> ks, ref List<str> vs, view str k, view str v) {
    let j = indexOf(ks, k);
    if j >= 0 {
        vs[j] = v;
        return;
    }
    ref ks.push(k);
    ref vs.push(v);
}

fn TestIconAndVersionResources(ref t.T tt) {
    // two images: a PNG-looking blob at 256 and a DIB at 16
    var png = List<u8>();
    for b in [137, 80, 78, 71, 13, 10, 26, 10] { ref png.push(u8(b)); }
    var k = 0;
    while k < 50 {
        ref png.push(u8(0));
        k += 1;
    }
    var dib16 = List<u8>();
    k = 0;
    while k < 40 + 16 * 16 * 4 + 16 * 4 {
        ref dib16.push(u8(0));
        k += 1;
    }
    dib16[0] = u8(40);
    var err = "";
    let v = rsrc.parseVersion("1.2.3", ref err);
    if err != "" || v[0] != 1 || v[1] != 2 || v[2] != 3 || v[3] != 0 {
        ref tt.errorf("parseVersion: {v} {err}");
        return;
    }
    var res = rsrc.newResources();
    res.manifest = "<custom/>";
    ref res.icons.push(rsrc.IconImage { width: 16, height: 16, bitCount: 32, data: dib16 });
    ref res.icons.push(rsrc.IconImage { width: 256, height: 256, bitCount: 32, data: png });
    res.hasVersion = true;
    res.version = rsrc.newVersionInfo(v);
    res.version.productVersion = [4, 5, 6, 7];
    let List<str> skeys = ["CompanyName", "ProductName", "Empty"];
    let List<str> svals = ["Bismuth", "Ünïcode ✓", ""];
    res.version.keys = skeys;
    res.version.values = svals;
    let img = linkWith(true, res);
    var ok = false;
    let tree = walk(ref tt, img, ref ok);
    if !ok { return; }
    let mi = find(tree, rsrc.RT_MANIFEST, 1);
    if mi < 0 || strOf(tree[mi].data) != "<custom/>" { ref tt.errorf("manifest"); }
    let i1 = find(tree, rsrc.RT_ICON, 1);
    let i2 = find(tree, rsrc.RT_ICON, 2);
    if i1 < 0 || i2 < 0 || !eqBytes(tree[i1].data, dib16) || !eqBytes(tree[i2].data, png) { ref tt.errorf("icon images differ"); }
    let gi = find(tree, rsrc.RT_GROUP_ICON, 1);
    if gi < 0 {
        ref tt.errorf("no group icon");
        return;
    }
    let g = tree[gi].data;
    if g.len() != 6 + 14 * 2 || le16(g, 2) != 1 || le16(g, 4) != 2 {
        ref tt.errorf("group icon header {g}");
        return;
    }
    let List<int> ws = [16, 0];
    let List<int> sizes = [dib16.len(), png.len()];
    var i = 0;
    while i < 2 {
        let e = 6 + 14 * i;
        if int(g[e]) != ws[i] || int(g[e + 1]) != ws[i] || le16(g, e + 4) != 1 || le16(g, e + 6) != 32 ||
            le32(g, e + 8) != sizes[i] || le16(g, e + 12) != i + 1 {
            ref tt.errorf("group entry {i}: {slice(g, e, e + 14)}");
        }
        i += 1;
    }

    // VS_VERSIONINFO, read back block by block
    let vi0 = find(tree, rsrc.RT_VERSION, 1);
    if vi0 < 0 {
        ref tt.errorf("no version resource");
        return;
    }
    let vi = tree[vi0].data;
    var blocks = List<VB>();
    let root = readBlock(ref tt, vi, 0, vi.len(), ref blocks);
    if root < 0 { return; }
    let rb = blocks[root];
    if rb.key != "VS_VERSION_INFO" || rb.value.len() != 52 || rb.length != vi.len() {
        ref tt.errorf("root block {h.quote(rb.key)}, value {rb.value.len()} bytes, length {rb.length} of {vi.len()}");
        return;
    }
    let f = rb.value;
    if le32(f, 0) != 4277077181 || le32(f, 8) != ((1 << 16) | 2) || le32(f, 12) != (3 << 16) ||
        le32(f, 16) != ((4 << 16) | 5) || le32(f, 20) != ((6 << 16) | 7) || le32(f, 32) != 262148 || le32(f, 36) != 1 {
        ref tt.errorf("fixed file info {f}");
    }
    if rb.children.len() != 2 || blocks[rb.children[0]].key != "StringFileInfo" || blocks[rb.children[1]].key != "VarFileInfo" {
        ref tt.errorf("children {rb.children.len()}");
        return;
    }
    let sfi = blocks[rb.children[0]];
    let table = blocks[sfi.children[0]];
    if table.key != "040904B0" || table.children.len() != 3 {
        ref tt.errorf("string table {h.quote(table.key)} with {table.children.len()} strings");
        return;
    }
    i = 0;
    while i < skeys.len() {
        let s = blocks[table.children[i]];
        if s.key != skeys[i] || s.text != svals[i] || s.valueLen != utf16Len(svals[i]) + 1 || s.typ != 1 {
            ref tt.errorf("string {i}: {h.quote(s.key)} = {h.quote(s.text)} ({s.valueLen} units, type {s.typ})");
        }
        i += 1;
    }
    let vfi = blocks[rb.children[1]];
    let tr = blocks[vfi.children[0]];
    if tr.key != "Translation" || !eqBytes(tr.value, [u8(9), u8(4), u8(176), u8(4)]) { ref tt.errorf("translation {h.quote(tr.key)} {tr.value}"); }

    // llvm-readobj reads the same tree, when it is installed
    if h.lookPath("llvm-readobj") != "" {
        let dir = h.tempDir(tt);
        let exe = "{dir}/r.exe";
        fs.writeBytes(exe, img).expect("cannot write {exe}");
        let r = h.runArgv(["llvm-readobj", "--coff-resources", exe]);
        h.cleanup(dir);
        let out = "{r.out}{r.err}";
        if !r.ok || r.code != 0 {
            ref tt.errorf("llvm-readobj: exit {r.code}\n{out}");
            return;
        }
        for want in ["Total Number of Resources: 5", "Type: ICON (ID 3)", "Type: GROUP_ICON (ID 14)", "Type: VERSIONINFO (ID 16)", "Type: MANIFEST (ID 24)", "Language: (ID 1033)"] {
            if !out.contains(want) { ref tt.errorf("llvm-readobj: no {h.quote(want)} in\n{out}"); }
        }
    }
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

// VB is a version-information block read back (Go's vblockRead); children
// are indexes into the list readBlock fills.
struct VB {
    int length;
    int valueLen;
    int typ;
    str key;
    List<u8> value;
    str text;
    List<int> children;
}

// readBlock decodes one version-information block at b[at:end] and returns
// its index in blocks (-1 when the test failed).
fn readBlock(ref t.T tt, view List<u8> b0, int at, int end, ref List<VB> blocks) : int {
    if end - at < 6 {
        ref tt.errorf("block of {end - at} bytes");
        return -1;
    }
    var v = VB { length: le16(b0, at), valueLen: le16(b0, at + 2), typ: le16(b0, at + 4), key: "", value: List<u8>(), text: "", children: List<int>() };
    if v.length > end - at || v.length < 6 {
        ref tt.errorf("block length {v.length} of {end - at}");
        return -1;
    }
    let b = slice(b0, at, at + v.length);
    var p = 6;
    var key = List<int>();
    while le16(b, p) != 0 {
        ref key.push(le16(b, p));
        p += 2;
    }
    p += 2;
    v.key = utf16Decode(key);
    p = (p + 3) & -4;
    var n = v.valueLen;
    if v.typ == 1 { n *= 2; }
    if p + n > b.len() {
        ref tt.errorf("{v.key}: value of {n} bytes overruns the block");
        return -1;
    }
    v.value = slice(b, p, p + n);
    if v.typ == 1 && n > 0 {
        var u = List<int>();
        var i = 0;
        while i + 2 < n { // without the terminating NUL
            ref u.push(le16(v.value, i));
            i += 2;
        }
        v.text = utf16Decode(u);
        if le16(v.value, n - 2) != 0 { ref tt.errorf("{v.key}: value not NUL-terminated"); }
    }
    p += n;
    loop {
        p = (p + 3) & -4;
        if p >= b.len() { break; }
        let c = readBlock(ref tt, b, p, b.len(), ref blocks);
        if c < 0 { return -1; }
        ref v.children.push(c);
        p += blocks[c].length;
    }
    ref blocks.push(v);
    blocks.len() - 1
}

// utf16Decode decodes UTF-16 code units to UTF-8.
fn utf16Decode(view List<int> u) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < u.len() {
        var r = u[i];
        if r >= 55296 && r < 56320 && i + 1 < u.len() && u[i + 1] >= 56320 && u[i + 1] < 57344 {
            r = 65536 + ((r - 55296) << 10) + (u[i + 1] - 56320);
            i += 1;
        }
        xml.writeRune(ref b, r);
        i += 1;
    }
    b.str()
}

// utf16Len is the number of UTF-16 code units of s.
fn utf16Len(view str s) : int {
    var n = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 128 { i += 1; n += 1; }
        else if c < 224 { i += 2; n += 1; }
        else if c < 240 { i += 3; n += 1; }
        else { i += 4; n += 2; }
    }
    n
}

fn TestParseICO(ref t.T tt) {
    let data = match fs.read(ICO) {
        Ok(d) => d,
        Err(_) => {
            ref tt.errorf("cannot read {ICO}");
            return;
        },
    };
    var err = "";
    let imgs = rsrc.parseICO(data, ref err);
    if err != "" {
        ref tt.errorf(err);
        return;
    }
    var sizes = List<int>();
    for im in imgs {
        ref sizes.push(im.width);
        if im.bitCount != 32 || im.width != im.height { ref tt.errorf("image {im.width}x{im.height} {im.bitCount} bits"); }
    }
    if sizes.len() != 5 || sizes[0] != 16 || sizes[4] != 256 { ref tt.errorf("sizes {sizes}"); }
    err = "";
    rsrc.parseICO("not an icon".bytes(), ref err);
    if err == "" { ref tt.errorf("parseICO accepted garbage"); }
    for bad in ["", "1.2.3.4.5", "1.x", "70000"] {
        err = "";
        rsrc.parseVersion(bad, ref err);
        if err == "" { ref tt.errorf("parseVersion({h.quote(bad)}) succeeded"); }
    }
}
