// rsrc: the .rsrc section, Win32 resources (a port of
// compiler/pe/rsrc.go). Every executable bic writes carries an
// application manifest (RT_MANIFEST 1); a program can add an icon (RT_ICON
// images and the RT_GROUP_ICON 1 directory) and version information
// (RT_VERSION 1).
//
// The section is a three-level directory tree (type, name, language) of
// IMAGE_RESOURCE_DIRECTORY tables, then IMAGE_RESOURCE_DATA_ENTRY records,
// then the data. Every resource here is numbered and in one language,
// en-US.

import util;

const RT_ICON = 3;
const RT_GROUP_ICON = 14;
const RT_VERSION = 16;
const RT_MANIFEST = 24;
const LANG_EN_US = 1033;
const DIR_RESOURCE = 2;

// IconImage is one image of an icon as a .ico file stores it.
struct IconImage {
    int width;
    int height;
    int bitCount;
    List<u8> data;
}

// VersionInfo is a VS_VERSIONINFO resource: the fixed file and product
// versions (4 numbers each), and en-US strings written in order.
struct VersionInfo {
    List<int> fileVersion;
    List<int> productVersion;
    List<str> keys;
    List<str> values;
}

fn newVersionInfo(view List<int> v) : VersionInfo {
    VersionInfo { fileVersion: v, productVersion: v, keys: List<str>(), values: List<str>() }
}

// Resources are the contents of the .rsrc section. An empty manifest means
// the default one for the subsystem (Go's nil Resources is the empty one).
struct Resources {
    str manifest;
    List<IconImage> icons;
    bool hasVersion;
    VersionInfo version;
}

fn newResources() : Resources {
    Resources { manifest: "", icons: List<IconImage>(), hasVersion: false, version: newVersionInfo(util.ints(4, 0)) }
}

// manifest returns the default application manifest (see Go's Manifest).
fn manifest(bool gui) : str {
    var b = StrBuf.new();
    ref b.write("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n");
    ref b.write("<assembly xmlns=\"urn:schemas-microsoft-com:asm.v1\" manifestVersion=\"1.0\">\n");
    ref b.write("  <compatibility xmlns=\"urn:schemas-microsoft-com:compatibility.v1\">\n");
    ref b.write("    <application>\n");
    ref b.write("      <supportedOS Id=\"\{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}\"/>\n");
    ref b.write("    </application>\n");
    ref b.write("  </compatibility>\n");
    ref b.write("  <asmv3:application xmlns:asmv3=\"urn:schemas-microsoft-com:asm.v3\">\n");
    ref b.write("    <asmv3:windowsSettings>\n");
    ref b.write("      <activeCodePage xmlns=\"http://schemas.microsoft.com/SMI/2019/WindowsSettings\">UTF-8</activeCodePage>\n");
    ref b.write("      <longPathAware xmlns=\"http://schemas.microsoft.com/SMI/2016/WindowsSettings\">true</longPathAware>\n");
    if gui {
        ref b.write("      <dpiAware xmlns=\"http://schemas.microsoft.com/SMI/2005/WindowsSettings\">true</dpiAware>\n");
        ref b.write("      <dpiAwareness xmlns=\"http://schemas.microsoft.com/SMI/2016/WindowsSettings\">PerMonitorV2</dpiAwareness>\n");
    }
    ref b.write("    </asmv3:windowsSettings>\n");
    ref b.write("  </asmv3:application>\n");
    ref b.write("  <asmv3:trustInfo xmlns:asmv3=\"urn:schemas-microsoft-com:asm.v3\">\n");
    ref b.write("    <asmv3:security>\n");
    ref b.write("      <asmv3:requestedPrivileges>\n");
    ref b.write("        <asmv3:requestedExecutionLevel level=\"asInvoker\" uiAccess=\"false\"/>\n");
    ref b.write("      </asmv3:requestedPrivileges>\n");
    ref b.write("    </asmv3:security>\n");
    ref b.write("  </asmv3:trustInfo>\n");
    if gui {
        ref b.write("  <dependency>\n");
        ref b.write("    <dependentAssembly>\n");
        ref b.write("      <assemblyIdentity type=\"win32\" name=\"Microsoft.Windows.Common-Controls\" version=\"6.0.0.0\" processorArchitecture=\"*\" publicKeyToken=\"6595b64144ccf1df\" language=\"*\"/>\n");
        ref b.write("    </dependentAssembly>\n");
        ref b.write("  </dependency>\n");
    }
    ref b.write("</assembly>\n");
    b.str()
}

// parseVersion reads a version such as "1.2" or "1.2.3.4" (at most four
// numbers, each up to 65535; missing ones are 0). err is set on failure.
fn parseVersion(view str s, ref str err) : List<int> {
    var v = util.ints(4, 0);
    var parts = List<str>();
    var st = 0;
    var i = 0;
    while i <= s.len() {
        if i == s.len() || s.byteAt(i) == 46 {
            ref parts.push(s.sub(st, i));
            st = i + 1;
        }
        i += 1;
    }
    if s == "" || parts.len() > 4 {
        err = "version \"{s}\": want up to four numbers separated by dots, such as 1.2.3";
        return v;
    }
    i = 0;
    while i < parts.len() {
        let p = parts[i];
        var n = 0;
        var ok = p.len() > 0;
        var k = 0;
        while k < p.len() {
            let c = int(p.byteAt(k));
            if c < 48 || c > 57 { ok = false; } else { n = n * 10 + c - 48; }
            if n > 65535 { ok = false; }
            k += 1;
        }
        if !ok {
            err = "version \"{s}\": \"{p}\" is not a number from 0 to 65535";
            return v;
        }
        v[i] = n;
        i += 1;
    }
    v
}

fn le16(view List<u8> d, int o) : int { int(d[o]) | (int(d[o + 1]) << 8) }
fn le32(view List<u8> d, int o) : int { le16(d, o) | (le16(d, o + 2) << 16) }

// parseICO splits a .ico file into its images; err is set on failure.
fn parseICO(view List<u8> data, ref str err) : List<IconImage> {
    var out = List<IconImage>();
    if data.len() < 6 || le16(data, 0) != 0 || le16(data, 2) != 1 {
        err = "not a .ico file";
        return out;
    }
    let n = le16(data, 4);
    if n == 0 || data.len() < 6 + 16 * n {
        err = "truncated .ico file";
        return out;
    }
    var i = 0;
    while i < n {
        let e = 6 + 16 * i;
        let size = le32(data, e + 8);
        let off = le32(data, e + 12);
        if off + size > data.len() || size == 0 {
            err = ".ico image {i} lies outside the file";
            return out;
        }
        var w = int(data[e]);
        var h = int(data[e + 1]);
        if w == 0 { w = 256; }
        if h == 0 { h = 256; }
        var bits = le16(data, e + 6);
        var img = List<u8>.withCapacity(size);
        var k = 0;
        while k < size {
            ref img.push(data[off + k]);
            k += 1;
        }
        if bits == 0 {
            bits = 32;
            if size >= 16 && le32(img, 0) == 40 { bits = le16(img, 14); }
        }
        ref out.push(IconImage { width: w, height: h, bitCount: bits, data: img });
        i += 1;
    }
    out
}

fn put16(ref List<u8> b, int o, int v) {
    b[o] = u8(v & 255);
    b[o + 1] = u8((v >> 8) & 255);
}

fn put32(ref List<u8> b, int o, int v) {
    put16(ref b, o, v);
    put16(ref b, o + 2, v >> 16);
}

fn push16(ref List<u8> b, int v) {
    ref b.push(u8(v & 255));
    ref b.push(u8((v >> 8) & 255));
}

fn push32(ref List<u8> b, int v) {
    push16(ref b, v);
    push16(ref b, v >> 16);
}

fn zeros(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

// buildRsrc lays out the .rsrc section for the RVA it will load at. The
// resource types present are, in increasing type order: icons, the group
// icon, version and manifest; err is set on failure.
fn buildRsrc(view Resources r, int rva, ref str err) : List<u8> {
    // per type (ascending): type id, then its resources' ids and data
    var tIds = List<int>();
    var rIds = List<List<int>>();
    var rData = List<List<List<u8>>>();
    if r.icons.len() > 0 {
        if r.icons.len() > 65520 {
            err = "pe: too many icon images";
            return List<u8>();
        }
        var g = List<u8>();
        push16(ref g, 0);
        push16(ref g, 1);
        push16(ref g, r.icons.len());
        var ids = List<int>();
        var datas = List<List<u8>>();
        var i = 0;
        while i < r.icons.len() {
            let im = r.icons[i];
            if im.width < 1 || im.width > 256 || im.height < 1 || im.height > 256 {
                err = "pe: icon image of {im.width}x{im.height} (1 to 256 pixels a side)";
                return List<u8>();
            }
            let id = i + 1;
            ref ids.push(id);
            ref datas.push(im.data);
            ref g.push(u8(im.width & 255));
            ref g.push(u8(im.height & 255));
            ref g.push(u8(0));
            ref g.push(u8(0));
            push16(ref g, 1);
            push16(ref g, im.bitCount);
            push32(ref g, im.data.len());
            push16(ref g, id);
            i += 1;
        }
        ref tIds.push(RT_ICON);
        ref rIds.push(ids);
        ref rData.push(datas);
        var gd = List<List<u8>>();
        ref gd.push(g);
        ref tIds.push(RT_GROUP_ICON);
        ref rIds.push(one(1));
        ref rData.push(gd);
    }
    if r.hasVersion {
        var vd = List<List<u8>>();
        ref vd.push(versionInfo(r.version));
        ref tIds.push(RT_VERSION);
        ref rIds.push(one(1));
        ref rData.push(vd);
    }
    if r.manifest != "" {
        var md = List<List<u8>>();
        var mb = List<u8>();
        var i = 0;
        while i < r.manifest.len() {
            ref mb.push(r.manifest.byteAt(i));
            i += 1;
        }
        ref md.push(mb);
        ref tIds.push(RT_MANIFEST);
        ref rIds.push(one(1));
        ref rData.push(md);
    }
    if tIds.len() == 0 { return List<u8>(); }

    // Offsets: the root, one table per type, one per resource (its
    // languages), then the data entries, then the data.
    var off = 16 + 8 * tIds.len();
    var typeDir = List<int>();
    var t = 0;
    while t < tIds.len() {
        ref typeDir.push(off);
        off += 16 + 8 * rIds[t].len();
        t += 1;
    }
    var langDir = List<List<int>>();
    t = 0;
    while t < tIds.len() {
        var l = List<int>();
        for x in rIds[t] {
            ref l.push(off);
            off += 24;
        }
        ref langDir.push(l);
        t += 1;
    }
    var dataEntry = List<List<int>>();
    t = 0;
    while t < tIds.len() {
        var l = List<int>();
        for x in rIds[t] {
            ref l.push(off);
            off += 16;
        }
        ref dataEntry.push(l);
        t += 1;
    }
    var dataOff = List<List<int>>();
    t = 0;
    while t < tIds.len() {
        var l = List<int>();
        for d in rData[t] {
            off = (off + 7) & -8;
            ref l.push(off);
            off += d.len();
        }
        ref dataOff.push(l);
        t += 1;
    }

    var out = zeros(off);
    dir(ref out, 0, tIds, typeDir, true);
    t = 0;
    while t < tIds.len() {
        var k = 0;
        while k < rIds[t].len() {
            dir(ref out, langDir[t][k], one(LANG_EN_US), one(dataEntry[t][k]), false);
            let e = dataEntry[t][k];
            put32(ref out, e, rva + dataOff[t][k]);
            put32(ref out, e + 4, rData[t][k].len());
            var j = 0;
            while j < rData[t][k].len() {
                out[dataOff[t][k] + j] = rData[t][k][j];
                j += 1;
            }
            k += 1;
        }
        dir(ref out, typeDir[t], rIds[t], langDir[t], true);
        t += 1;
    }
    out
}

fn one(int x) : List<int> {
    var l = List<int>();
    ref l.push(x);
    l
}

fn dir(ref List<u8> out, int at, view List<int> ids, view List<int> targets, bool subdir) {
    // characteristics, time stamp, major and minor version: 0
    put16(ref out, at + 14, ids.len());
    var i = 0;
    while i < ids.len() {
        let e = at + 16 + 8 * i;
        put32(ref out, e, ids[i]);
        var tg = targets[i];
        if subdir { tg = tg | 2147483648; }
        put32(ref out, e + 4, tg);
        i += 1;
    }
}

// VBlock is a node of the VS_VERSIONINFO tree (Go's vblock).
struct VBlock {
    str key;
    List<u8> value;
    int valueLen;
    bool text;
    List<VBlock> children;
}

fn vblock(str key, List<u8> value, int valueLen, bool text) : VBlock {
    VBlock { key: key, value: value, valueLen: valueLen, text: text, children: List<VBlock>() }
}

// versionInfo encodes a VS_VERSIONINFO block.
fn versionInfo(view VersionInfo v) : List<u8> {
    var fixed = List<u8>();
    for x in [4277077181, 65536] { push32(ref fixed, x); }
    push32(ref fixed, (v.fileVersion[0] << 16) | v.fileVersion[1]);
    push32(ref fixed, (v.fileVersion[2] << 16) | v.fileVersion[3]);
    push32(ref fixed, (v.productVersion[0] << 16) | v.productVersion[1]);
    push32(ref fixed, (v.productVersion[2] << 16) | v.productVersion[3]);
    for x in [63, 0, 262148, 1, 0, 0, 0] { push32(ref fixed, x); }
    var table = vblock("040904B0", List<u8>(), 0, true);
    var i = 0;
    while i < v.keys.len() {
        let val = utf16le("{v.values[i]}\x00");
        ref table.children.push(vblock(v.keys[i], val, val.len() / 2, true));
        i += 1;
    }
    var sfi = vblock("StringFileInfo", List<u8>(), 0, true);
    ref sfi.children.push(table);
    var tr = List<u8>();
    for x in [9, 4, 176, 4] { ref tr.push(u8(x)); }
    var vfi = vblock("VarFileInfo", List<u8>(), 0, true);
    ref vfi.children.push(vblock("Translation", tr, 4, false));
    let flen = fixed.len();
    var root = vblock("VS_VERSION_INFO", fixed, flen, false);
    ref root.children.push(sfi);
    ref root.children.push(vfi);
    var b = List<u8>();
    writeVBlock(ref b, root);
    b
}

fn writeVBlock(ref List<u8> b, view VBlock v) {
    while b.len() % 4 != 0 { ref b.push(u8(0)); }
    let start = b.len();
    var i = 0;
    while i < 6 {
        ref b.push(u8(0));
        i += 1;
    }
    for x in utf16le("{v.key}\x00") { ref b.push(x); }
    while b.len() % 4 != 0 { ref b.push(u8(0)); }
    for x in v.value { ref b.push(x); }
    for c in v.children { writeVBlock(ref b, c); }
    put16(ref b, start, b.len() - start);
    put16(ref b, start + 2, v.valueLen);
    if v.text { put16(ref b, start + 4, 1); }
}

// utf16le encodes a string's runes (invalid UTF-8 as U+FFFD) as UTF-16LE.
fn utf16le(view str s) : List<u8> {
    var out = List<u8>();
    var i = 0;
    let n = s.len();
    while i < n {
        let c = int(s.byteAt(i));
        var r = 65533;
        var w = 1;
        if c < 128 {
            r = c;
        } else if c >= 194 && c <= 223 && i + 1 < n && cont(s, i + 1) {
            r = ((c & 31) << 6) | (int(s.byteAt(i + 1)) & 63);
            w = 2;
        } else if c >= 224 && c <= 239 && i + 2 < n && cont(s, i + 1) && cont(s, i + 2) {
            r = ((c & 15) << 12) | ((int(s.byteAt(i + 1)) & 63) << 6) | (int(s.byteAt(i + 2)) & 63);
            if r < 2048 || (r >= 55296 && r <= 57343) { r = 65533; w = 1; } else { w = 3; }
        } else if c >= 240 && c <= 244 && i + 3 < n && cont(s, i + 1) && cont(s, i + 2) && cont(s, i + 3) {
            r = ((c & 7) << 18) | ((int(s.byteAt(i + 1)) & 63) << 12) | ((int(s.byteAt(i + 2)) & 63) << 6) | (int(s.byteAt(i + 3)) & 63);
            if r < 65536 || r > 1114111 { r = 65533; w = 1; } else { w = 4; }
        }
        i += w;
        if r >= 65536 {
            let x = r - 65536;
            push16(ref out, 55296 + (x >> 10));
            push16(ref out, 56320 + (x & 1023));
        } else {
            push16(ref out, r);
        }
    }
    out
}

fn cont(view str s, int i) : bool { (int(s.byteAt(i)) & 192) == 128 }
