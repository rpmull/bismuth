// icon_icon: compiler/icon/icon_test.go. Images are built premultiplied
// (micon's png.Image) and encoded with micon's PNG encoder, where Go builds
// image.NRGBA values for image/png; the test images are opaque or fully
// transparent, where the two agree.

import tests.t;
import tests.be_help as h;
import micon.icon;
import micon.png;
import std.io.fs;

// APP_ICON and ICO are install/assets files (paths relative to selfhost/,
// where the unit tests run).
const APP_ICON = "../install/assets/bismuth-app.png";
const ICO = "../install/assets/bismuth.ico";

fn pngOf(view png.Image img) : List<u8> { png.encode(img, 6) }

// checker is an n x n image of 2x2 blocks of opaque red and transparent.
fn checker(int n) : png.Image {
    var img = png.newImage(n, n);
    var y = 0;
    while y < n {
        var x = 0;
        while x < n {
            if (x / 2 + y / 2) % 2 == 0 { png.putNRGBA8(ref img, x, y, 255, 0, 0, 255); }
            x += 1;
        }
        y += 1;
    }
    img
}

// rgbaAt is the premultiplied pixel at (x, y): r, g, b, a.
fn rgbaAt(view png.Image img, int x, int y) : List<int> {
    let p = 4 * (y * img.w + x);
    [int(img.pix[p]), int(img.pix[p + 1]), int(img.pix[p + 2]), int(img.pix[p + 3])]
}

fn sameImage(view png.Image a, view png.Image b) : bool {
    if a.w != b.w || a.h != b.h || a.pix.len() != b.pix.len() { return false; }
    var i = 0;
    while i < a.pix.len() {
        if a.pix[i] != b.pix[i] { return false; }
        i += 1;
    }
    true
}

fn decodeOrFail(ref t.T tt, view List<u8> data, ref bool ok) : icon.Icon {
    var err = "";
    let ic = icon.decode(data, ref err);
    ok = err == "";
    if !ok { ref tt.errorf(err); }
    ic
}

fn TestBoxResize(ref t.T tt) {
    var ok = false;
    var ic = decodeOrFail(ref tt, pngOf(checker(64)), ref ok);
    if !ok { return; }
    // 4x4 blocks average to half-transparent red, premultiplied 128/255
    let small = icon.resize(ic, 16);
    for p in [[0, 0], [7, 9], [15, 15]] {
        let c = rgbaAt(small, p[0], p[1]);
        if c[0] != 128 || c[1] != 0 || c[3] != 128 { ref tt.errorf("pixel {p[0]},{p[1]} = {c}"); }
    }
    // a non-integer ratio keeps the weights summing to 1: a uniform image
    // stays uniform
    var solid = png.newImage(100, 100);
    var y = 0;
    while y < 100 {
        var x = 0;
        while x < 100 {
            png.putNRGBA8(ref solid, x, y, 10, 200, 30, 255);
            x += 1;
        }
        y += 1;
    }
    ic = decodeOrFail(ref tt, pngOf(solid), ref ok);
    if !ok { return; }
    let r = icon.resize(ic, 48);
    y = 0;
    while y < 48 {
        var x = 0;
        while x < 48 {
            let c = rgbaAt(r, x, y);
            if c[0] != 10 || c[1] != 200 || c[2] != 30 || c[3] != 255 {
                ref tt.errorf("({x},{y}) = {c}");
                return;
            }
            x += 1;
        }
        y += 1;
    }
    if !sameImage(icon.resize(ic, 100), ic.img) || !sameImage(icon.resize(ic, 200), ic.img) {
        ref tt.errorf("resizing to the source's size or larger should return it");
    }
}

fn TestNotSquare(ref t.T tt) {
    var ok = false;
    let ic = decodeOrFail(ref tt, pngOf(png.newImage(40, 20)), ref ok);
    if !ok { return; }
    if icon.size(ic) != 40 { ref tt.errorf("size {icon.size(ic)}, want 40"); }
    var err = "";
    icon.decode(pngOf(png.newImage(8, 8)), ref err);
    if err == "" { ref tt.errorf("an 8x8 icon was accepted"); }
    err = "";
    icon.decode("GIF89a".bytes(), ref err);
    if err == "" { ref tt.errorf("a GIF was accepted"); }
}

fn le16(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) }
fn le32(view List<u8> b, int o) : int { le16(b, o) | (le16(b, o + 2) << 16) }
fn be32(view List<u8> b, int o) : int { (int(b[o]) << 24) | (int(b[o + 1]) << 16) | (int(b[o + 2]) << 8) | int(b[o + 3]) }

fn slice(view List<u8> b, int from, int to) : List<u8> {
    var out = List<u8>.withCapacity(to - from);
    var i = from;
    while i < to {
        ref out.push(b[i]);
        i += 1;
    }
    out
}

fn readFile(ref t.T tt, view str path, ref bool ok) : List<u8> {
    ok = false;
    match fs.read(path) {
        Ok(d) => {
            ok = true;
            return d;
        },
        Err(_) => {
            ref tt.errorf("cannot read {path}");
            return List<u8>();
        },
    }
}

fn TestICOFromPNG(ref t.T tt) {
    var ok = false;
    let src = readFile(ref tt, APP_ICON, ref ok);
    if !ok { return; }
    var ic = decodeOrFail(ref tt, src, ref ok);
    if !ok { return; }
    if icon.size(ic) != 1024 {
        ref tt.errorf("bismuth-app.png is {icon.size(ic)} pixels, want 1024");
        return;
    }
    let ico = icon.ico(ic);
    let n = le16(ico, 4);
    let sizes = icon.icoSizes();
    if le16(ico, 0) != 0 || le16(ico, 2) != 1 || n != sizes.len() {
        ref tt.errorf("header {slice(ico, 0, 6)}");
        return;
    }
    var i = 0;
    while i < n {
        let e = 6 + 16 * i;
        var w = int(ico[e]);
        if w == 0 { w = 256; }
        let size = le32(ico, e + 8);
        let off = le32(ico, e + 12);
        let d = slice(ico, off, off + size);
        if w != sizes[i] || int(ico[e + 1]) != int(ico[e]) || le16(ico, e + 6) != 32 { ref tt.errorf("entry {i}: {slice(ico, e, e + 16)}"); }
        if w == 256 {
            var err = "";
            let img = png.decode(d, ref err);
            if err != "" || img.w != 256 { ref tt.errorf("256 entry: {err}"); }
        } else {
            // a DIB: header, w*w BGRA, mask rows of whole 32-bit words
            let mask = (w + 31) / 32 * 4 * w;
            if le32(d, 0) != 40 || le32(d, 4) != w || le32(d, 8) != 2 * w || le16(d, 14) != 32 || d.len() != 40 + 4 * w * w + mask {
                ref tt.errorf("{w}x{w} DIB header {slice(d, 0, 16)}, {d.len()} bytes");
            }
            // read back through decodeEntry: the centre is the crystal
            // (opaque), the corner outside the rounded square is transparent
            var dok = false;
            let img = icon.decodeEntry(d, ref dok);
            if !dok {
                ref tt.errorf("{w}: decodeEntry failed");
                return;
            }
            let corner = rgbaAt(img, 0, 0)[3];
            if corner != 0 { ref tt.errorf("{w}: corner alpha {corner}"); }
            let centre = rgbaAt(img, w / 2, w / 2)[3];
            if centre != 255 { ref tt.errorf("{w}: centre alpha {centre}"); }
        }
        i += 1;
    }
    // a small source gives only the sizes up to its own
    ic = decodeOrFail(ref tt, pngOf(checker(32)), ref ok);
    if !ok { return; }
    let k = le16(icon.ico(ic), 4);
    if k != 4 { ref tt.errorf("{k} images from a 32x32 source"); } // 16, 20, 24, 32
}

fn TestICOSource(ref t.T tt) {
    var ok = false;
    let data = readFile(ref tt, ICO, ref ok);
    if !ok { return; }
    let ic = decodeOrFail(ref tt, data, ref ok);
    if !ok { return; }
    let got = icon.ico(ic);
    var same = got.len() == data.len();
    var i = 0;
    while same && i < got.len() {
        if got[i] != data[i] { same = false; }
        i += 1;
    }
    if !same { ref tt.errorf("a .ico source should be used as it is"); }
    if icon.size(ic) != 256 { ref tt.errorf("largest image {icon.size(ic)}, want the 256 PNG"); }
}

// countOf is bytes.Count.
fn countOf(view List<u8> b, view str sub) : int {
    var n = 0;
    var i = 0;
    while i + sub.len() <= b.len() {
        var k = 0;
        while k < sub.len() && b[i + k] == sub.byteAt(k) { k += 1; }
        if k == sub.len() {
            n += 1;
            i += sub.len();
        } else {
            i += 1;
        }
    }
    n
}

fn TestICNS(ref t.T tt) {
    var ok = false;
    let src = readFile(ref tt, APP_ICON, ref ok);
    if !ok { return; }
    var ic = decodeOrFail(ref tt, src, ref ok);
    if !ok { return; }
    let icns = icon.icns(ic);
    if icns.len() < 8 || strOf(slice(icns, 0, 4)) != "icns" || be32(icns, 4) != icns.len() {
        ref tt.errorf("header, {icns.len()} bytes");
        return;
    }
    let List<str> types = ["icp4", "ic11", "icp5", "ic12", "ic07", "ic13", "ic08", "ic14", "ic09", "ic10"];
    let List<int> tsizes = [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024];
    var seen = 0;
    var p = 8;
    while p < icns.len() {
        let typ = strOf(slice(icns, p, p + 4));
        let n = be32(icns, p + 4);
        if n < 8 || p + n > icns.len() {
            ref tt.errorf("{typ}: length {n} at {p}");
            return;
        }
        var err = "";
        let img = png.decode(slice(icns, p + 8, p + n), ref err);
        if err != "" {
            ref tt.errorf("{typ}: {err}");
            return;
        }
        var want = 0;
        var k = 0;
        while k < types.len() {
            if types[k] == typ { want = tsizes[k]; }
            k += 1;
        }
        if img.w != want || img.h != want { ref tt.errorf("{typ} is {img.w}x{img.h}, want {want} pixels"); }
        seen += 1;
        p += n;
    }
    if seen != types.len() { ref tt.errorf("{seen} entries"); }
    // from 256 pixels: nothing larger
    ic = decodeOrFail(ref tt, pngOf(checker(256)), ref ok);
    if !ok { return; }
    let c = countOf(icon.icns(ic), "IHDR");
    if c != 7 { ref tt.errorf("{c} PNGs from a 256 source"); } // 16..256 at 1x, 16..128 at 2x
}

fn strOf(view List<u8> b) : str {
    var sb = StrBuf.new();
    for c in b { ref sb.writeByte(c); }
    sb.str()
}
