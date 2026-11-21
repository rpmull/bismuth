// icon: turns a program's icon, a PNG or a .ico file, into the forms the
// platforms want: a .ico (for the Windows resources mpe writes) and a .icns
// (for a macOS .app bundle) (a port of compiler/icon/icon.go).
//
// Missing sizes are made by shrinking the largest image with a box filter
// (each output pixel is the area-weighted average of the source pixels it
// covers, in premultiplied alpha). Images are never enlarged. A source
// that isn't square is centred on a transparent square first.

import micon.png;

// Icon is a decoded icon: the largest image, square, and the .ico file it
// came from, if it did.
struct Icon {
    png.Image img;
    bool hasIco;
    List<u8> ico;
}

fn le16(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) }
fn le32(view List<u8> b, int o) : int { le16(b, o) | (le16(b, o + 2) << 16) }

fn isPNG(view List<u8> d) : bool {
    let m = [137, 80, 78, 71, 13, 10, 26, 10];
    if d.len() < 8 { return false; }
    var i = 0;
    while i < 8 {
        if int(d[i]) != m[i] { return false; }
        i += 1;
    }
    true
}

// decode reads a PNG or .ico file; err is set on failure.
fn decode(view List<u8> data, ref str err) : Icon {
    if isPNG(data) {
        var e = "";
        let img = png.decode(data, ref e);
        if e != "" {
            err = "icon: {e}";
            return emptyIcon();
        }
        return fromImage(img, false, List<u8>(), ref err);
    }
    if data.len() >= 6 && le16(data, 0) == 0 && le16(data, 2) == 1 { return decodeICO(data, ref err); }
    err = "icon: not a PNG or .ico file";
    emptyIcon()
}

fn emptyIcon() : Icon { Icon { img: png.newImage(0, 0), hasIco: false, ico: List<u8>() } }

fn fromImage(view png.Image img, bool hasIco, view List<u8> ico, ref str err) : Icon {
    let w = img.w;
    let h = img.h;
    if w < 16 || h < 16 {
        err = "icon: {w}x{h} is too small (16x16 at least; 1024x1024 gives every size)";
        return emptyIcon();
    }
    var n = w;
    if h > n { n = h; }
    var sq = png.newImage(n, n);
    let x0 = (n - w) / 2;
    let y0 = (n - h) / 2;
    var y = 0;
    while y < h {
        var k = 0;
        while k < 4 * w {
            sq.pix[4 * ((y0 + y) * n + x0) + k] = img.pix[4 * y * w + k];
            k += 1;
        }
        y += 1;
    }
    Icon { img: sq, hasIco: hasIco, ico: ico }
}

// decodeICO keeps the file for Windows and decodes its largest image that
// is a PNG or a 32-bit DIB.
fn decodeICO(view List<u8> data, ref str err) : Icon {
    let n = le16(data, 4);
    if n == 0 || data.len() < 6 + 16 * n {
        err = "icon: truncated .ico file";
        return emptyIcon();
    }
    var best = png.newImage(0, 0);
    var have = false;
    var i = 0;
    while i < n {
        let e = 6 + 16 * i;
        let size = le32(data, e + 8);
        let off = le32(data, e + 12);
        if size == 0 || off + size > data.len() {
            err = "icon: .ico image {i} lies outside the file";
            return emptyIcon();
        }
        var d = List<u8>.withCapacity(size);
        var k = 0;
        while k < size {
            ref d.push(data[off + k]);
            k += 1;
        }
        var ok = false;
        let img = decodeEntry(d, ref ok);
        if ok && (!have || img.w > best.w) {
            best = img;
            have = true;
        }
        i += 1;
    }
    if !have {
        err = "icon: no PNG or 32-bit image in the .ico file";
        return emptyIcon();
    }
    fromImage(best, true, data, ref err)
}

fn decodeEntry(view List<u8> d, ref bool ok) : png.Image {
    if isPNG(d) {
        var e = "";
        let img = png.decode(d, ref e);
        ok = e == "";
        return img;
    }
    if d.len() < 40 || le32(d, 0) != 40 || le16(d, 14) != 32 || le32(d, 16) != 0 {
        ok = false;
        return png.newImage(0, 0);
    }
    let w = toI32(le32(d, 4));
    let h = toI32(le32(d, 8)) / 2;
    if w <= 0 || h <= 0 || w > 256 || h > 256 || d.len() < 40 + 4 * w * h {
        ok = false;
        return png.newImage(0, 0);
    }
    var img = png.newImage(w, h);
    var y = 0;
    while y < h {
        let row = 40 + 4 * w * (h - 1 - y);
        var x = 0;
        while x < w {
            let p = row + 4 * x;
            png.putNRGBA8(ref img, x, y, int(d[p + 2]), int(d[p + 1]), int(d[p]), int(d[p + 3]));
            x += 1;
        }
        y += 1;
    }
    ok = true;
    img
}

fn toI32(int x) : int { ((x & 4294967295) ^ 2147483648) - 2147483648 }

// size is the side of the largest image, in pixels.
fn size(view Icon ic) : int { ic.img.w }

// resize shrinks the icon to n x n pixels (or returns it at its own size).
fn resize(view Icon ic, int n) : png.Image { boxResize(ic.img, n) }

// pngOf is the icon at n x n pixels as a PNG file (Go's PNG).
fn pngOf(view Icon ic, int n) : List<u8> { png.encode(resize(ic, n), 9) }

fn icoSizes() : List<int> {
    var l = List<int>();
    for x in [16, 20, 24, 32, 40, 48, 64, 256] { ref l.push(x); }
    l
}

fn push16(ref List<u8> b, int v) {
    ref b.push(u8(v & 255));
    ref b.push(u8((v >> 8) & 255));
}

fn push32(ref List<u8> b, int v) {
    push16(ref b, v);
    push16(ref b, v >> 16);
}

// ico returns a .ico file: the original if the icon came from one, else
// one with every size up to the source's, 32-bit DIBs below 256 pixels and
// a PNG at 256.
fn ico(view Icon ic) : List<u8> {
    if ic.hasIco { return ic.ico; }
    var imgs = List<List<u8>>();
    var sizes = List<int>();
    for n in icoSizes() {
        if n > size(ic) { break; }
        ref sizes.push(n);
        if n == 256 { ref imgs.push(pngOf(ic, n)); } else { ref imgs.push(dib(resize(ic, n))); }
    }
    var b = List<u8>();
    push16(ref b, 0);
    push16(ref b, 1);
    push16(ref b, imgs.len());
    var off = 6 + 16 * imgs.len();
    var i = 0;
    while i < imgs.len() {
        let n = sizes[i] & 255;
        ref b.push(u8(n));
        ref b.push(u8(n));
        ref b.push(u8(0));
        ref b.push(u8(0));
        push16(ref b, 1);
        push16(ref b, 32);
        push32(ref b, imgs[i].len());
        push32(ref b, off);
        off += imgs[i].len();
        i += 1;
    }
    for d in imgs {
        for x in d { ref b.push(x); }
    }
    b
}

// dib is an icon image as a 32-bit BGRA bitmap with an all-zero AND mask.
fn dib(view png.Image img) : List<u8> {
    let n = img.w;
    var b = List<u8>();
    let maskRow = (n + 31) / 32 * 4;
    push32(ref b, 40);
    push32(ref b, n);
    push32(ref b, 2 * n);
    push16(ref b, 1);
    push16(ref b, 32);
    push32(ref b, 0);
    push32(ref b, 4 * n * n + maskRow * n);
    var k = 0;
    while k < 4 {
        push32(ref b, 0);
        k += 1;
    }
    var y = n - 1;
    while y >= 0 {
        var x = 0;
        while x < n {
            let o = 4 * (y * n + x);
            // color.NRGBAModel.Convert of an RGBA color
            let r = int(img.pix[o]) * 257;
            let g = int(img.pix[o + 1]) * 257;
            let bl = int(img.pix[o + 2]) * 257;
            let a = int(img.pix[o + 3]) * 257;
            if a == 65535 {
                ref b.push(u8(bl >> 8));
                ref b.push(u8(g >> 8));
                ref b.push(u8(r >> 8));
                ref b.push(u8(255));
            } else if a == 0 {
                push32(ref b, 0);
            } else {
                ref b.push(u8(((bl * 65535 / a) >> 8) & 255));
                ref b.push(u8(((g * 65535 / a) >> 8) & 255));
                ref b.push(u8(((r * 65535 / a) >> 8) & 255));
                ref b.push(u8(a >> 8));
            }
            x += 1;
        }
        y -= 1;
    }
    var i = 0;
    while i < maskRow * n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

fn pushBE32(ref List<u8> b, int v) {
    ref b.push(u8((v >> 24) & 255));
    ref b.push(u8((v >> 16) & 255));
    ref b.push(u8((v >> 8) & 255));
    ref b.push(u8(v & 255));
}

fn pushStr(ref List<u8> b, view str s) {
    var i = 0;
    while i < s.len() {
        ref b.push(s.byteAt(i));
        i += 1;
    }
}

// icns returns a macOS .icns file: one PNG entry per size up to the
// source's.
fn icns(view Icon ic) : List<u8> {
    let types = ["icp4", "ic11", "icp5", "ic12", "ic07", "ic13", "ic08", "ic14", "ic09", "ic10"];
    let sizes = [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024];
    var cacheN = List<int>();
    var cacheP = List<List<u8>>();
    var body = List<u8>();
    var i = 0;
    while i < 10 {
        let sz = sizes[i];
        if sz > size(ic) {
            i += 1;
            continue;
        }
        var k = 0;
        while k < cacheN.len() && cacheN[k] != sz { k += 1; }
        if k == cacheN.len() {
            ref cacheN.push(sz);
            ref cacheP.push(pngOf(ic, sz));
        }
        pushStr(ref body, types[i]);
        pushBE32(ref body, 8 + cacheP[k].len());
        for x in cacheP[k] { ref body.push(x); }
        i += 1;
    }
    var b = List<u8>();
    pushStr(ref b, "icns");
    pushBE32(ref b, 8 + body.len());
    for x in body { ref b.push(x); }
    b
}

// roundHalfAway is math.Round.
fn roundHalfAway(f64 x) : f64 {
    let t = f64(int(x));
    if x - t >= 0.5 { return t + 1.0; }
    t
}

// boxResize shrinks a square premultiplied image to n x n by area
// averaging; it returns src itself when n is its size.
fn boxResize(view png.Image src, int n) : png.Image {
    let s = src.w;
    if n >= s { return src; }
    var wi = List<List<int>>();
    var ww = List<List<f64>>();
    boxWeights(s, n, ref wi, ref ww);
    var tmp = List<f64>.withCapacity(4 * s * n);
    var y = 0;
    while y < s {
        var x = 0;
        while x < n {
            var f64 a0 = 0.0;
            var f64 a1 = 0.0;
            var f64 a2 = 0.0;
            var f64 a3 = 0.0;
            var c = 0;
            while c < wi[x].len() {
                let p = 4 * (y * s + wi[x][c]);
                let f64 w = ww[x][c];
                a0 = a0 + w * f64(int(src.pix[p]));
                a1 = a1 + w * f64(int(src.pix[p + 1]));
                a2 = a2 + w * f64(int(src.pix[p + 2]));
                a3 = a3 + w * f64(int(src.pix[p + 3]));
                c += 1;
            }
            ref tmp.push(a0);
            ref tmp.push(a1);
            ref tmp.push(a2);
            ref tmp.push(a3);
            x += 1;
        }
        y += 1;
    }
    var dst = png.newImage(n, n);
    y = 0;
    while y < n {
        var x = 0;
        while x < n {
            var k = 0;
            while k < 4 {
                var f64 acc = 0.0;
                var c = 0;
                while c < wi[y].len() {
                    let f64 w = ww[y][c];
                    acc = acc + w * tmp[4 * (wi[y][c] * n + x) + k];
                    c += 1;
                }
                var f64 r = roundHalfAway(acc);
                if r > 255.0 { r = 255.0; }
                dst.pix[4 * (y * n + x) + k] = u8(int(r));
                k += 1;
            }
            x += 1;
        }
        y += 1;
    }
    dst
}

// boxWeights gives, for each of n output pixels along an axis of s source
// pixels, the source pixels it covers and their shares.
fn boxWeights(int s, int n, ref List<List<int>> wi, ref List<List<f64>> ww) {
    let f64 scale = f64(s) / f64(n);
    var x = 0;
    while x < n {
        let f64 lo = f64(x) * scale;
        let f64 hi = f64(x + 1) * scale;
        var li = List<int>();
        var lw = List<f64>();
        var i = int(lo);
        while i < s && f64(i) < hi {
            var f64 a = lo;
            if f64(i) > a { a = f64(i); }
            var f64 b = hi;
            if f64(i + 1) < b { b = f64(i + 1); }
            if b > a {
                ref li.push(i);
                ref lw.push((b - a) / scale);
            }
            i += 1;
        }
        ref wi.push(li);
        ref ww.push(lw);
        x += 1;
    }
}
