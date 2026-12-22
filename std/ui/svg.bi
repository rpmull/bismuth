// SVG: the subset of SVG that icon sets are drawn in, parsed (Svg.parse)
// and rasterized anti-aliased at any size, so a GUI can show an icon
// crisp at every size and DPI scale (icons.bi bakes it into the atlas).
//
// Supported: <svg> with width, height and viewBox (fitted, centred, its
// aspect ratio kept); <g> and nested <svg> as groups; <path> (every
// command, absolute and relative, implicit repeats, arcs), <rect> (with
// rx, ry), <circle>, <ellipse>, <line>, <polyline>, <polygon>;
// transform (matrix, translate, scale, rotate, skewX, skewY) on any of
// them; <linearGradient> and <radialGradient> (its focus taken as its
// centre) in <defs> or anywhere, with gradientUnits, gradientTransform,
// stops (offset, stop-color, stop-opacity) and href to another's stops;
// fill and stroke (colours: #rgb, #rrggbb, #rrggbbaa, rgb(), rgba(), the
// basic names, none, currentColor, url(#id)), fill-rule, fill-opacity,
// stroke-opacity, opacity, color, stroke-width, stroke-linecap,
// stroke-linejoin, stroke-miterlimit, stroke-dasharray, stroke-dashoffset
// and display: none, as attributes, in a style attribute or in a <style>
// element, whose rules may select by tag, class and id (path, .a, #b,
// path.a.b, *; lists of them).
//
// Not supported: text, images, <use>, clip paths, masks, patterns,
// filters, markers, and in <style> the other selectors and the
// at-rules (@media); their elements draw nothing. opacity is applied to each shape of a group rather than
// to the group as one layer, which differs only where its shapes overlap.
//
// Shapes are rasterized with raster.bi's exact area coverage (as glyphs
// are): curves flattened to within a twentieth of a pixel, then each pixel
// covered by the fraction of it inside, by the nonzero or even-odd rule.
// A stroke is filled as the union of a quad per segment and its joins
// and caps. Everything is plain arithmetic (arcs use this file's own
// trigonometry), so an icon rasterizes to the same pixels everywhere.

import std.gfx.image;

// SvgError is why an SVG could not be read.
enum SvgError {
    NotSvg,                 // no <svg> element
    BadXml(int offset),     // the markup is broken at this byte
    Io(str message),        // loadIconFile: the file could not be read
}

// SvgMatrix is a 2D transform: (x, y) to (a x + c y + e, b x + d y + f),
// as SVG's matrix(a b c d e f).
struct SvgMatrix {
    f32 a = 1.0;
    f32 b = 0.0;
    f32 c = 0.0;
    f32 d = 1.0;
    f32 e = 0.0;
    f32 f = 0.0;
}

impl SvgMatrix {
    fn apply(view self, vec2 p) : vec2 { vec2(self.a * p.x + self.c * p.y + self.e, self.b * p.x + self.d * p.y + self.f) }

    // then is self after o: o applied first, then self.
    fn then(view self, view SvgMatrix o) : SvgMatrix {
        SvgMatrix {
            a: self.a * o.a + self.c * o.b,
            b: self.b * o.a + self.d * o.b,
            c: self.a * o.c + self.c * o.d,
            d: self.b * o.c + self.d * o.d,
            e: self.a * o.e + self.c * o.f + self.e,
            f: self.b * o.e + self.d * o.f + self.f,
        }
    }

    fn det(view self) : f32 { self.a * self.d - self.b * self.c }

    // inverse undoes the transform (the identity for one that can't be undone).
    fn inverse(view self) : SvgMatrix {
        let dt = self.det();
        if dt == 0.0 { return SvgMatrix {}; }
        let ia = self.d / dt;
        let ib = -self.b / dt;
        let ic = -self.c / dt;
        let id = self.a / dt;
        SvgMatrix { a: ia, b: ib, c: ic, d: id, e: -(ia * self.e + ic * self.f), f: -(ib * self.e + id * self.f) }
    }
}

// SvgPaint is what fills or strokes a shape.
enum SvgPaint {
    None,
    Solid(Rgba8 color),
    Current,                // currentColor: the colour the icon is drawn in
    Url(str id),            // a gradient
}

enum SvgCap { Butt, Round, Square }
enum SvgJoin { Miter, Round, Bevel }

// PathKind and PathOp are a path's commands, absolute, arcs turned into
// cubic curves: p is the end point, c1 and c2 the control points.
enum PathKind { Move, Line, Quad, Cubic, Close }

struct PathOp {
    PathKind kind;
    vec2 p;
    vec2 c1 = vec2(0.0, 0.0);
    vec2 c2 = vec2(0.0, 0.0);
}

// SvgShape is one element to draw, in the root's user space (viewBox
// units) through transform.
struct SvgShape {
    List<PathOp> path;
    SvgMatrix transform;
    SvgPaint fill;
    SvgPaint stroke;
    f32 fillAlpha;          // opacity times fill-opacity
    f32 strokeAlpha;
    f32 strokeWidth;
    SvgCap cap;
    SvgJoin join;
    f32 miterLimit;
    bool evenOdd;
    vec4 bbox;              // the path's box (x0, y0, x1, y1), for objectBoundingBox gradients
    List<f32> dashes = List<f32>();     // lengths on, off, on, ...; empty: a solid line
    f32 dashOffset = 0.0;
}

struct SvgStop {
    f32 offset;
    vec4 color;             // straight RGBA, 0 to 1
}

// SvgGradient is a linear gradient from (x1, y1) to (x2, y2), or a radial
// one around (x1, y1) of radius r.
struct SvgGradient {
    str id;
    bool radial = false;
    bool userSpace = false;     // gradientUnits="userSpaceOnUse", else objectBoundingBox
    f32 x1 = 0.0;
    f32 y1 = 0.0;
    f32 x2 = 1.0;
    f32 y2 = 0.0;
    f32 r = 0.5;
    SvgMatrix transform = SvgMatrix {};
    List<SvgStop> stops = List<SvgStop>();
    str href = "";
}

// Svg is a parsed SVG image.
struct Svg {
    f32 width;              // its size: the width and height attributes, else the viewBox's
    f32 height;
    vec4 viewBox;           // min x, min y, width, height
    List<SvgShape> shapes;
    List<SvgGradient> gradients;
}

// ---------------------------------------------------------------- numbers

priv fn isWs(u8 c) : bool { c == 32 || c == 9 || c == 10 || c == 13 }
priv fn isDigitB(u8 c) : bool { c >= 48 && c <= 57 }
priv fn isAlphaB(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }

priv fn skipWs(view str s, ref int i) {
    while i < s.len() && isWs(s.byteAt(i)) { i += 1; }
}

// skipSep skips white space with at most one comma in it.
priv fn skipSep(view str s, ref int i) {
    skipWs(s, ref i);
    if i < s.len() && s.byteAt(i) == 44 {
        i += 1;
        skipWs(s, ref i);
    }
}

priv fn tenPow(int e) : f64 {
    var f64 p = 1.0;
    for k in 0..e { p *= 10.0; }
    p
}

// scanNumber reads a number at i (after white space): sign, digits,
// fraction and exponent, as SVG writes them ("-.5", "1e-3", and "1.5.5"
// as 1.5 then .5). Null, with i unmoved, when there is none.
priv fn scanNumber(view str s, ref int i) : f32? {
    let n = s.len();
    var j = i;
    skipWs(s, ref j);
    var neg = false;
    if j < n && (s.byteAt(j) == 43 || s.byteAt(j) == 45) {
        neg = s.byteAt(j) == 45;
        j += 1;
    }
    var f64 mant = 0.0;
    var exp = 0;
    var digits = 0;
    var sig = 0;
    while j < n && isDigitB(s.byteAt(j)) {
        if sig < 17 {
            mant = mant * 10.0 + f64(int(s.byteAt(j)) - 48);
            if mant > 0.0 { sig += 1; }
        } else {
            exp += 1;
        }
        digits += 1;
        j += 1;
    }
    if j < n && s.byteAt(j) == 46 {
        j += 1;
        while j < n && isDigitB(s.byteAt(j)) {
            if sig < 17 {
                mant = mant * 10.0 + f64(int(s.byteAt(j)) - 48);
                if mant > 0.0 { sig += 1; }
                exp -= 1;
            }
            digits += 1;
            j += 1;
        }
    }
    if digits == 0 { return null; }
    if j < n && (s.byteAt(j) == 101 || s.byteAt(j) == 69) {
        var k = j + 1;
        var eneg = false;
        if k < n && (s.byteAt(k) == 43 || s.byteAt(k) == 45) {
            eneg = s.byteAt(k) == 45;
            k += 1;
        }
        if k < n && isDigitB(s.byteAt(k)) {
            var e = 0;
            while k < n && isDigitB(s.byteAt(k)) {
                if e < 10000 { e = e * 10 + int(s.byteAt(k)) - 48; }
                k += 1;
            }
            exp += eneg ? -e : e;
            j = k;
        }
    }
    i = j;
    var v = mant;
    if exp > 0 {
        var e = exp;
        while e > 22 && v < 1e30 {
            v *= tenPow(22);
            e -= 22;
        }
        v *= tenPow(min(e, 22));
    } else if exp < 0 {
        var e = -exp;
        while e > 22 && v > 0.0 {
            v /= tenPow(22);
            e -= 22;
        }
        v /= tenPow(min(e, 22));
    }
    f32(neg ? -v : v)
}

// parseLength is a length attribute's number, its unit ignored but for
// %, which gives a fraction of pct.
priv fn parseLength(view str s, f32 pct = 0.0) : f32? {
    var i = 0;
    let v = scanNumber(s, ref i);
    if v == null { return null; }
    skipWs(s, ref i);
    if i < s.len() && s.byteAt(i) == 37 { return v / 100.0 * pct; }
    v
}

// parseOffset is a gradient stop's offset or a coordinate in
// objectBoundingBox units: a number, or a percentage of 1.
priv fn parseFraction(view str s) : f32? {
    var i = 0;
    let v = scanNumber(s, ref i);
    if v == null { return null; }
    skipWs(s, ref i);
    if i < s.len() && s.byteAt(i) == 37 { return v / 100.0; }
    v
}

// ---------------------------------------------------------------- trigonometry

// angles in f64 radians, from shapes.bi's quarter-circle polynomials, so
// arcs come out the same on every platform

priv fn sinCos(f64 x) : (f64, f64) {
    // an angle this large keeps no part of a turn, and NaN has none
    if !(x.abs() < 1e15) { return (0.0, 1.0); }
    let f64 q = PI * 0.5;
    var r = x - TAU * (x / TAU).floor();
    var quadrant = int((r / q).floor());
    if quadrant > 3 { quadrant = 3; }
    r -= f64(quadrant) * q;
    if r < 0.0 { r = 0.0; }
    if r > q { r = q; }
    let s = sinQ(r);
    let c = cosQ(r);
    match quadrant {
        0 => (s, c),
        1 => (c, -s),
        2 => (-s, -c),
        _ => (-c, s),
    }
}

// atanD is the arc tangent: the argument halved twice, then its series.
priv fn atanD(f64 x) : f64 {
    var t = x.abs();
    let inv = t > 1.0;
    if inv { t = 1.0 / t; }
    t = t / (1.0 + (1.0 + t * t).sqrt());
    t = t / (1.0 + (1.0 + t * t).sqrt());
    let t2 = t * t;
    var f64 sum = 0.0;
    var term = t;
    var k = 0;
    while k < 9 {
        let f64 den = f64(2 * k + 1);
        sum += k % 2 == 0 ? term / den : -term / den;
        term *= t2;
        k += 1;
    }
    var r = 4.0 * sum;
    if inv { r = PI * 0.5 - r; }
    x < 0.0 ? -r : r
}

priv fn atan2D(f64 y, f64 x) : f64 {
    if x > 0.0 { return atanD(y / x); }
    if x < 0.0 { return y >= 0.0 ? atanD(y / x) + PI : atanD(y / x) - PI; }
    if y > 0.0 { return PI * 0.5; }
    if y < 0.0 { return -PI * 0.5; }
    0.0
}

// ---------------------------------------------------------------- paths

// PathBuilder collects a path's commands, absolute.
struct PathBuilder {
    List<PathOp> ops;
    vec2 cur = vec2(0.0, 0.0);
    vec2 start = vec2(0.0, 0.0);
    vec2 ctrl = vec2(0.0, 0.0);     // the last curve's second control point, for S and T
    int last = 0;                   // the last command, upper case: for S (after C, S) and T (after Q, T)
}

impl PathBuilder {
    fn new() : PathBuilder { PathBuilder { ops: List<PathOp>() } }

    fn moveTo(ref self, vec2 p) {
        ref self.ops.push(PathOp { kind: PathKind.Move, p: p });
        self.cur = p;
        self.start = p;
    }

    fn lineTo(ref self, vec2 p) {
        ref self.ops.push(PathOp { kind: PathKind.Line, p: p });
        self.cur = p;
    }

    fn quadTo(ref self, vec2 c, vec2 p) {
        ref self.ops.push(PathOp { kind: PathKind.Quad, p: p, c1: c });
        self.ctrl = c;
        self.cur = p;
    }

    fn cubicTo(ref self, vec2 c1, vec2 c2, vec2 p) {
        ref self.ops.push(PathOp { kind: PathKind.Cubic, p: p, c1: c1, c2: c2 });
        self.ctrl = c2;
        self.cur = p;
    }

    fn close(ref self) {
        ref self.ops.push(PathOp { kind: PathKind.Close, p: self.start });
        self.cur = self.start;
    }

    // arcTo adds an elliptical arc to p as cubic curves (SVG 1.1 F.6.5:
    // the endpoints and flags give the centre and the angles, and each
    // quarter turn or less is one curve).
    fn arcTo(ref self, f32 rx0, f32 ry0, f32 rotation, bool large, bool sweep, vec2 p) {
        let p0 = self.cur;
        if p0 == p { return; }
        var rx = f64(rx0.abs());
        var ry = f64(ry0.abs());
        if rx == 0.0 || ry == 0.0 {
            ref self.lineTo(p);
            return;
        }
        let (sinPhi, cosPhi) = sinCos(f64(rotation) * PI / 180.0);
        let hx = (f64(p0.x) - f64(p.x)) * 0.5;
        let hy = (f64(p0.y) - f64(p.y)) * 0.5;
        let x1 = cosPhi * hx + sinPhi * hy;
        let y1 = -sinPhi * hx + cosPhi * hy;
        let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
        if lambda > 1.0 {
            let k = lambda.sqrt();
            rx *= k;
            ry *= k;
        }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var f64 coef = 0.0;
        if den > 0.0 && num > 0.0 { coef = (num / den).sqrt(); }
        if large == sweep { coef = -coef; }
        let cxp = coef * rx * y1 / ry;
        let cyp = -coef * ry * x1 / rx;
        let cx = cosPhi * cxp - sinPhi * cyp + (f64(p0.x) + f64(p.x)) * 0.5;
        let cy = sinPhi * cxp + cosPhi * cyp + (f64(p0.y) + f64(p.y)) * 0.5;
        let ux = (x1 - cxp) / rx;
        let uy = (y1 - cyp) / ry;
        let vx = (-x1 - cxp) / rx;
        let vy = (-y1 - cyp) / ry;
        var delta = atan2D(ux * vy - uy * vx, ux * vx + uy * vy);
        if !sweep && delta > 0.0 { delta -= TAU; }
        if sweep && delta < 0.0 { delta += TAU; }
        if !(delta.abs() < 7.0) {     // NaN: an end of the arc is not finite
            ref self.lineTo(p);
            return;
        }
        var n = int((delta.abs() / (PI * 0.5) - 0.000001).ceil());
        if n < 1 { n = 1; }
        let step = delta / f64(n);
        let (sq, cq) = sinCos(step * 0.25);
        let k = 4.0 / 3.0 * sq / cq;
        let (sd, cd) = sinCos(step);
        // the start on the unit circle, normalized against rounding
        let ul = (ux * ux + uy * uy).sqrt();
        var ax = ul > 0.0 ? ux / ul : 1.0;
        var ay = ul > 0.0 ? uy / ul : 0.0;
        for i in 0..n {
            let bx = ax * cd - ay * sd;
            let by = ax * sd + ay * cd;
            let c1 = arcPoint(ax - k * ay, ay + k * ax, cx, cy, rx, ry, sinPhi, cosPhi);
            let c2 = arcPoint(bx + k * by, by - k * bx, cx, cy, rx, ry, sinPhi, cosPhi);
            let end = i == n - 1 ? p : arcPoint(bx, by, cx, cy, rx, ry, sinPhi, cosPhi);
            ref self.cubicTo(c1, c2, end);
            ax = bx;
            ay = by;
        }
    }
}

priv fn arcPoint(f64 x, f64 y, f64 cx, f64 cy, f64 rx, f64 ry, f64 sinPhi, f64 cosPhi) : vec2 {
    vec2(f32(cx + rx * x * cosPhi - ry * y * sinPhi), f32(cy + rx * x * sinPhi + ry * y * cosPhi))
}

// scanFlag reads an arc's flag, a lone 0 or 1 (the next number may follow
// with no space: "a1 1 0 011 1").
priv fn scanFlag(view str s, ref int i) : bool? {
    var j = i;
    skipSep(s, ref j);
    if j < s.len() && (s.byteAt(j) == 48 || s.byteAt(j) == 49) {
        i = j + 1;
        return s.byteAt(j) == 49;
    }
    null
}

// scanArgs reads count numbers, separated by white space or commas, into
// out; false when one is missing.
priv fn scanArgs(view str s, ref int i, int count, ref [7]f32 out) : bool {
    var j = i;
    for k in 0..count {
        if k > 0 { skipSep(s, ref j); }
        let v = scanNumber(s, ref j);
        if v == null { return false; }
        out[k] = v;
    }
    i = j;
    true
}

// parsePath reads path data (the d attribute). Drawing stops at the first
// error, as SVG renders a path up to it.
fn parsePath(view str d) : List<PathOp> {
    var b = PathBuilder.new();
    var i = 0;
    let n = d.len();
    var cmd = 0;
    var [7]f32 a = [0.0; 7];
    loop {
        skipSep(d, ref i);
        if i >= n { break; }
        let ch = d.byteAt(i);
        if isAlphaB(ch) {
            cmd = int(ch);
            i += 1;
        } else if cmd == 0 || cmd == 90 || cmd == 122 {
            break;          // numbers with no command, or after Z
        }
        let rel = cmd >= 97;
        let up = rel ? cmd - 32 : cmd;
        let o = rel ? b.cur : vec2(0.0, 0.0);
        if up == 90 {                                   // Z
            ref b.close();
        } else if up == 77 {                            // M, then implicit L
            if !scanArgs(d, ref i, 2, ref a) { break; }
            ref b.moveTo(o + vec2(a[0], a[1]));
            cmd = rel ? 108 : 76;
        } else if up == 76 {                            // L
            if !scanArgs(d, ref i, 2, ref a) { break; }
            ref b.lineTo(o + vec2(a[0], a[1]));
        } else if up == 72 {                            // H
            if !scanArgs(d, ref i, 1, ref a) { break; }
            ref b.lineTo(vec2(o.x + a[0], b.cur.y));
        } else if up == 86 {                            // V
            if !scanArgs(d, ref i, 1, ref a) { break; }
            ref b.lineTo(vec2(b.cur.x, o.y + a[0]));
        } else if up == 67 {                            // C
            if !scanArgs(d, ref i, 6, ref a) { break; }
            ref b.cubicTo(o + vec2(a[0], a[1]), o + vec2(a[2], a[3]), o + vec2(a[4], a[5]));
        } else if up == 83 {                            // S
            if !scanArgs(d, ref i, 4, ref a) { break; }
            let c1 = b.last == 67 || b.last == 83 ? b.cur * 2.0 - b.ctrl : b.cur;
            ref b.cubicTo(c1, o + vec2(a[0], a[1]), o + vec2(a[2], a[3]));
        } else if up == 81 {                            // Q
            if !scanArgs(d, ref i, 4, ref a) { break; }
            ref b.quadTo(o + vec2(a[0], a[1]), o + vec2(a[2], a[3]));
        } else if up == 84 {                            // T
            if !scanArgs(d, ref i, 2, ref a) { break; }
            let c = b.last == 81 || b.last == 84 ? b.cur * 2.0 - b.ctrl : b.cur;
            ref b.quadTo(c, o + vec2(a[0], a[1]));
        } else if up == 65 {                            // A
            if !scanArgs(d, ref i, 3, ref a) { break; }
            let large = scanFlag(d, ref i);
            if large == null { break; }
            let sweep = scanFlag(d, ref i);
            if sweep == null { break; }
            skipSep(d, ref i);
            var [7]f32 e = [0.0; 7];
            if !scanArgs(d, ref i, 2, ref e) { break; }
            ref b.arcTo(a[0], a[1], a[2], large, sweep, o + vec2(e[0], e[1]));
        } else {
            break;                                      // not a path command
        }
        b.last = up;
    }
    b.ops
}

// ---------------------------------------------------------------- colours and transforms

priv fn hexDigit(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    -1
}

priv fn namedColor(view str name) : int {
    match name {
        "black" => 0x000000, "white" => 0xffffff, "red" => 0xff0000, "green" => 0x008000,
        "blue" => 0x0000ff, "yellow" => 0xffff00, "cyan" => 0x00ffff, "aqua" => 0x00ffff,
        "magenta" => 0xff00ff, "fuchsia" => 0xff00ff, "gray" => 0x808080, "grey" => 0x808080,
        "silver" => 0xc0c0c0, "maroon" => 0x800000, "olive" => 0x808000, "lime" => 0x00ff00,
        "teal" => 0x008080, "navy" => 0x000080, "purple" => 0x800080, "orange" => 0xffa500,
        _ => -1,
    }
}

// parseColor reads a colour: #rgb, #rgba, #rrggbb, #rrggbbaa, rgb(),
// rgba() or a basic name; null for anything else.
fn parseColor(view str text) : Rgba8? {
    let s = text.trim();
    if s.startsWith("#") {
        let h = s.sub(1, s.len());
        var List<int> v = List<int>();
        for i in 0..h.len() {
            let d = hexDigit(h.byteAt(i));
            if d < 0 { return null; }
            ref v.push(d);
        }
        if v.len() == 3 || v.len() == 4 {
            let a = v.len() == 4 ? v[3] * 17 : 255;
            return rgba(v[0] * 17, v[1] * 17, v[2] * 17, a);
        }
        if v.len() == 6 || v.len() == 8 {
            let a = v.len() == 8 ? v[6] * 16 + v[7] : 255;
            return rgba(v[0] * 16 + v[1], v[2] * 16 + v[3], v[4] * 16 + v[5], a);
        }
        return null;
    }
    let lower = s.toLower();
    if lower.startsWith("rgb") {
        let open = lower.find("(");
        if open == null { return null; }
        var i = open + 1;
        var [4]f32 ch = [0.0, 0.0, 0.0, 1.0];
        for k in 0..4 {
            if k > 0 {
                skipWs(lower, ref i);
                if i < lower.len() && (lower.byteAt(i) == 44 || lower.byteAt(i) == 47) { i += 1; }
            }
            let v = scanNumber(lower, ref i);
            if v == null {
                if k == 3 { break; }
                return null;
            }
            var x = v;
            skipWs(lower, ref i);
            if i < lower.len() && lower.byteAt(i) == 37 {
                x = k == 3 ? v / 100.0 : v * 2.55;
                i += 1;
            }
            ch[k] = x;
        }
        return rgba(int(ch[0].round()), int(ch[1].round()), int(ch[2].round()), int((ch[3] * 255.0).round()));
    }
    let named = namedColor(lower);
    if named >= 0 { return rgba((named >> 16) & 255, (named >> 8) & 255, named & 255, 255); }
    if lower == "transparent" { return rgba(0, 0, 0, 0); }
    null
}

// parsePaint reads a fill or stroke; null to keep the inherited one.
priv fn parsePaint(view str text) : SvgPaint? {
    let s = text.trim();
    if s == "none" { return SvgPaint.None; }
    if s == "currentColor" { return SvgPaint.Current; }
    if s.startsWith("url(") {
        let close = s.find(")");
        if close == null { return null; }
        var id = s.sub(4, close).trim();
        if id.startsWith("'") || id.startsWith("\"") { id = id.sub(1, id.len() - 1); }
        if id.startsWith("#") { id = id.sub(1, id.len()); }
        return SvgPaint.Url(id);
    }
    let c = parseColor(s);
    if c == null { return null; }
    SvgPaint.Solid(c)
}

priv fn degToRad(f32 deg) : f64 { f64(deg) * PI / 180.0 }

// parseTransform reads a transform list, each applied after the ones to
// its right, as SVG composes them.
fn parseTransform(view str text) : SvgMatrix {
    var m = SvgMatrix {};
    var i = 0;
    let s = text;
    loop {
        skipSep(s, ref i);
        let at = i;
        while i < s.len() && isAlphaB(s.byteAt(i)) { i += 1; }
        if i == at { break; }
        let name = s.sub(at, i);
        skipWs(s, ref i);
        if i >= s.len() || s.byteAt(i) != 40 { break; }
        i += 1;
        var List<f32> args = List<f32>();
        loop {
            skipSep(s, ref i);
            let v = scanNumber(s, ref i);
            if v == null { break; }
            ref args.push(v);
        }
        skipWs(s, ref i);
        if i >= s.len() || s.byteAt(i) != 41 { break; }
        i += 1;
        let n = args.len();
        var t = SvgMatrix {};
        if name == "matrix" && n == 6 {
            t = SvgMatrix { a: args[0], b: args[1], c: args[2], d: args[3], e: args[4], f: args[5] };
        } else if name == "translate" && n >= 1 {
            t = SvgMatrix { e: args[0], f: n > 1 ? args[1] : 0.0 };
        } else if name == "scale" && n >= 1 {
            t = SvgMatrix { a: args[0], d: n > 1 ? args[1] : args[0] };
        } else if name == "rotate" && n >= 1 {
            let (sn, cs) = sinCos(degToRad(args[0]));
            t = SvgMatrix { a: f32(cs), b: f32(sn), c: f32(-sn), d: f32(cs) };
            if n >= 3 {
                let to = SvgMatrix { e: args[1], f: args[2] };
                let back = SvgMatrix { e: -args[1], f: -args[2] };
                t = to.then(t).then(back);
            }
        } else if name == "skewX" && n >= 1 {
            let (sn, cs) = sinCos(degToRad(args[0]));
            t = SvgMatrix { c: f32(sn / cs) };
        } else if name == "skewY" && n >= 1 {
            let (sn, cs) = sinCos(degToRad(args[0]));
            t = SvgMatrix { b: f32(sn / cs) };
        }
        m = m.then(t);
    }
    m
}

// ---------------------------------------------------------------- XML

// XmlTag is a start tag with its attributes (empty: written <name .../>)
// or an end tag; name is "" at the end of the text.
struct XmlTag {
    str name = "";
    List<(str, str)> attrs = List<(str, str)>();
    bool end = false;
    bool empty = false;
    List<(str, str)> css = List<(str, str)>();     // from style sheets and its style, the strongest last
}

impl XmlTag {
    fn attr(view self, view str name) : str? {
        for a in self.attrs {
            if a.0 == name { return a.1; }
        }
        null
    }

    // prop is a presentation property: as CSS sets it, else the attribute.
    fn prop(view self, view str name) : str? {
        var k = self.css.len() - 1;
        while k >= 0 {
            if self.css[k].0 == name { return self.css[k].1; }
            k -= 1;
        }
        self.attr(name)
    }

    fn num(view self, view str name, f32 dflt) : f32 {
        let v = self.attr(name);
        if v == null { return dflt; }
        parseLength(v) ?? dflt
    }
}

priv fn atText(view str s, int i, view str what) : bool {
    i + what.len() <= s.len() && s.sub(i, i + what.len()) == what
}

priv fn isNameEnd(u8 c) : bool { isWs(c) || c == 47 || c == 62 || c == 61 }

// decodeEntities turns &amp; &lt; &gt; &quot; &apos; and &#...; into text.
priv fn decodeEntities(view str s) : str {
    if s.find("&") == null { return s; }
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 38 {
            let semi = s.find(";", i);
            if semi != null && semi - i < 12 {
                let ent = s.sub(i + 1, semi);
                var cp = -1;
                if ent == "amp" { cp = 38; }
                else if ent == "lt" { cp = 60; }
                else if ent == "gt" { cp = 62; }
                else if ent == "quot" { cp = 34; }
                else if ent == "apos" { cp = 39; }
                else if ent.startsWith("#x") { cp = hexNumber(ent.sub(2, ent.len())); }
                else if ent.startsWith("#") { cp = ent.sub(1, ent.len()).parseInt().or(-1); }
                if cp >= 0 {
                    utf8Write(ref b, cp);
                    i = semi + 1;
                    continue;
                }
            }
        }
        ref b.writeByte(c);
        i += 1;
    }
    ref b.take()
}

priv fn hexNumber(view str s) : int {
    if s.isEmpty() { return -1; }
    var v = 0;
    for i in 0..s.len() {
        let d = hexDigit(s.byteAt(i));
        if d < 0 || v > 0x10ffff { return -1; }
        v = v * 16 + d;
    }
    v
}

// nextTag reads the next tag from i, skipping text, comments, processing
// instructions, the doctype and CDATA.
priv fn nextTag(view str s, ref int i) : XmlTag ! SvgError {
    let n = s.len();
    loop {
        let lt = s.find("<", i);
        if lt == null {
            i = n;
            return XmlTag {};
        }
        i = lt;
        if atText(s, i, "<!--") {
            let e = s.find("-->", i + 4);
            if e == null { return SvgError.BadXml(i); }
            i = e + 3;
            continue;
        }
        if atText(s, i, "<![CDATA[") {
            let e = s.find("]]>", i + 9);
            if e == null { return SvgError.BadXml(i); }
            i = e + 3;
            continue;
        }
        if atText(s, i, "<?") {
            let e = s.find("?>", i + 2);
            if e == null { return SvgError.BadXml(i); }
            i = e + 2;
            continue;
        }
        if atText(s, i, "<!") {
            // a doctype, with any internal subset in brackets
            var j = i + 2;
            var depth = 0;
            while j < n && (s.byteAt(j) != 62 || depth > 0) {
                if s.byteAt(j) == 91 { depth += 1; }
                if s.byteAt(j) == 93 { depth -= 1; }
                j += 1;
            }
            if j >= n { return SvgError.BadXml(i); }
            i = j + 1;
            continue;
        }
        let start = i;
        var tag = XmlTag {};
        var j = i + 1;
        if j < n && s.byteAt(j) == 47 {
            tag.end = true;
            j += 1;
        }
        let nameAt = j;
        while j < n && !isNameEnd(s.byteAt(j)) { j += 1; }
        if j == nameAt { return SvgError.BadXml(start); }
        tag.name = s.sub(nameAt, j);
        loop {
            skipWs(s, ref j);
            if j >= n { return SvgError.BadXml(start); }
            let c = s.byteAt(j);
            if c == 62 {
                j += 1;
                break;
            }
            if c == 47 {
                if j + 1 < n && s.byteAt(j + 1) == 62 {
                    tag.empty = true;
                    j += 2;
                    break;
                }
                return SvgError.BadXml(j);
            }
            let an = j;
            while j < n && !isNameEnd(s.byteAt(j)) { j += 1; }
            if j == an { return SvgError.BadXml(j); }
            let aname = s.sub(an, j);
            skipWs(s, ref j);
            if j >= n || s.byteAt(j) != 61 {
                ref tag.attrs.push((aname, ""));         // an attribute with no value (HTML style)
                continue;
            }
            j += 1;
            skipWs(s, ref j);
            if j >= n || (s.byteAt(j) != 34 && s.byteAt(j) != 39) { return SvgError.BadXml(j); }
            let q = s.byteAt(j);
            let vs = j + 1;
            var k = vs;
            while k < n && s.byteAt(k) != q { k += 1; }
            if k >= n { return SvgError.BadXml(j); }
            ref tag.attrs.push((aname, decodeEntities(s.sub(vs, k))));
            j = k + 1;
        }
        i = j;
        return tag;
    }
}

// localName drops a namespace prefix: svg:path is path.
priv fn localName(view str name) : str {
    let c = name.find(":");
    c == null ? name : name.sub(c + 1, name.len())
}

// ---------------------------------------------------------------- style sheets

// SvgRule is one selector of a <style> element's rule: a tag's name ("" any),
// an id ("" any) and classes, all of which the element must have.
struct SvgRule {
    str tag = "";
    str id = "";
    List<str> classes = List<str>();
    int weight = 0;
    List<(str, str)> set = List<(str, str)>();
}

impl SvgRule {
    fn matches(view self, view str name, view str id, view List<str> classes) : bool {
        if self.tag != "" && self.tag != name { return false; }
        if self.id != "" && self.id != id { return false; }
        self.classes.all(c => classes.contains(c))
    }
}

// declarations splits "fill: red; stroke: none" into names and values.
priv fn declarations(view str text) : List<(str, str)> {
    var out = List<(str, str)>();
    for decl in text.split(";") {
        let colon = decl.find(":");
        if colon == null { continue; }
        var v = decl.sub(colon + 1, decl.len()).trim();
        if v.endsWith("!important") { v = v.sub(0, v.len() - 10).trim(); }
        ref out.push((decl.sub(0, colon).trim(), v));
    }
    out
}

// words is a class attribute's names.
priv fn words(view str s) : List<str> {
    var out = List<str>();
    var i = 0;
    while i < s.len() {
        var j = i;
        while j < s.len() && !isWs(s.byteAt(j)) { j += 1; }
        if j > i { ref out.push(s.sub(i, j)); }
        i = j + 1;
    }
    out
}

// parseSelector reads "path", ".a", "#b", "path.a.b" or "*"; null for the
// selectors that look at other elements, at states or at attributes.
priv fn parseSelector(view str text) : SvgRule? {
    var r = SvgRule {};
    if text == "" { return null; }
    var i = text.byteAt(0) == 42 ? 1 : 0;
    while i < text.len() {
        let mark = text.byteAt(i);
        var from = i;
        if mark == 46 || mark == 35 { from += 1; } else if i > 0 { return null; }
        var j = from;
        while j < text.len() && isSelectorName(text.byteAt(j)) { j += 1; }
        if j == from { return null; }
        let name = text.sub(from, j);
        if mark == 46 {
            ref r.classes.push(name);
            r.weight += 10;
        } else if mark == 35 {
            r.id = name;
            r.weight += 100;
        } else {
            r.tag = name;
            r.weight += 1;
        }
        i = j;
    }
    r
}

// a letter, a digit, - and _, or anything past ASCII
priv fn isSelectorName(u8 c) : bool {
    (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 95 || c >= 128
}

// without is s with what lies from each open to the next close left out.
priv fn without(view str s, view str open, view str close) : str {
    var b = StrBuf.new();
    var i = 0;
    loop {
        let a = s.find(open, i);
        if a == null { break; }
        ref b.write(s.sub(i, a));
        let e = s.find(close, a + open.len());
        if e == null { return ref b.take(); }
        i = e + close.len();
    }
    ref b.write(s.sub(i, s.len()));
    ref b.take()
}

// parseSheet adds a style sheet's rules. An at-rule (@media, @font-face) is
// left out with its block.
priv fn parseSheet(view str sheet, ref List<SvgRule> rules) {
    let css = without(sheet, "/*", "*/");
    var i = 0;
    loop {
        let open = css.find("\{", i);
        if open == null { return; }
        let head = css.sub(i, open).trim();
        if head.startsWith("@") {
            let semi = css.find(";", i);
            if semi != null && semi < open {
                i = semi + 1;
                continue;
            }
            var depth = 1;
            i = open + 1;
            while i < css.len() && depth > 0 {
                if css.byteAt(i) == 123 { depth += 1; }
                if css.byteAt(i) == 125 { depth -= 1; }
                i += 1;
            }
            continue;
        }
        let close = css.find("\}", open) ?? css.len();
        let set = declarations(css.sub(open + 1, close));
        for one in head.split(",") {
            var r = parseSelector(one.trim());
            if r == null { continue; }
            r.set = set;
            ref rules.push(r);
        }
        if close == css.len() { return; }
        i = close + 1;
    }
}

// sheetRules is every rule of the document's <style> elements, the weakest
// first and, of the same weight, in their order.
priv fn sheetRules(view str text) : List<SvgRule> {
    var rules = List<SvgRule>();
    var at = 0;
    loop {
        let start = text.find("<style", at);
        if start == null { break; }
        let gt = text.find(">", start);
        if gt == null { break; }
        at = gt + 1;
        if text.byteAt(gt - 1) == 47 { continue; }
        let end = text.find("</style", at) ?? text.len();
        parseSheet(decodeEntities(text.sub(at, end).replace("<![CDATA[", "").replace("]]>", "").replace("<!--", "").replace("-->", "")), ref rules);
        at = end;
    }
    ref rules.stableSortByInPlace((a, b) => a.weight < b.weight);
    rules
}

// ---------------------------------------------------------------- the document

// SvgStyle is the inherited state while parsing: presentation properties
// and the transform to the root's user space.
struct SvgStyle {
    SvgPaint fill = SvgPaint.Solid(Rgba8.new(0, 0, 0, 255));
    SvgPaint stroke = SvgPaint.None;
    f32 fillOpacity = 1.0;
    f32 strokeOpacity = 1.0;
    f32 opacity = 1.0;              // the product of the element's and its groups'
    f32 strokeWidth = 1.0;
    SvgCap cap = SvgCap.Butt;
    SvgJoin join = SvgJoin.Miter;
    f32 miterLimit = 4.0;
    List<f32> dashes = List<f32>();
    f32 dashOffset = 0.0;
    bool evenOdd = false;
    Rgba8? color = null;            // the color property, what currentColor is when set
    SvgMatrix transform = SvgMatrix {};
    bool hidden = false;            // display: none
}

// SvgFrame is an open element: its style for its children, whether they
// draw (not in <defs>, <clipPath> and the like), and the gradient they
// add stops to.
struct SvgFrame {
    str name;
    SvgStyle style;
    bool hidden;
    int gradient;
}

priv fn opacityOf(view str s) : f32? {
    let v = parseFraction(s);
    if v == null { return null; }
    v.clampTo(0.0, 1.0)
}

// applyStyle applies an element's presentation properties and transform.
priv fn applyStyle(ref SvgStyle st, view XmlTag t) {
    let fill = t.prop("fill");
    if fill != null {
        let p = parsePaint(fill);
        if p != null { st.fill = p; }
    }
    let stroke = t.prop("stroke");
    if stroke != null {
        let p = parsePaint(stroke);
        if p != null { st.stroke = p; }
    }
    let color = t.prop("color");
    if color != null {
        let c = parseColor(color);
        if c != null { st.color = c; }
    }
    let fo = t.prop("fill-opacity");
    if fo != null { st.fillOpacity = opacityOf(fo) ?? st.fillOpacity; }
    let so = t.prop("stroke-opacity");
    if so != null { st.strokeOpacity = opacityOf(so) ?? st.strokeOpacity; }
    let op = t.prop("opacity");
    if op != null { st.opacity *= opacityOf(op) ?? 1.0; }
    let sw = t.prop("stroke-width");
    if sw != null {
        let v = parseLength(sw);
        if v != null && v >= 0.0 { st.strokeWidth = v; }
    }
    let cap = t.prop("stroke-linecap");
    if cap != null {
        let c = cap.trim();
        if c == "butt" { st.cap = SvgCap.Butt; }
        else if c == "round" { st.cap = SvgCap.Round; }
        else if c == "square" { st.cap = SvgCap.Square; }
    }
    let join = t.prop("stroke-linejoin");
    if join != null {
        let j = join.trim();
        if j == "miter" || j == "miter-clip" || j == "arcs" { st.join = SvgJoin.Miter; }
        else if j == "round" { st.join = SvgJoin.Round; }
        else if j == "bevel" { st.join = SvgJoin.Bevel; }
    }
    let ml = t.prop("stroke-miterlimit");
    if ml != null {
        let v = parseLength(ml);
        if v != null && v >= 1.0 { st.miterLimit = v; }
    }
    let da = t.prop("stroke-dasharray");
    if da != null { st.dashes = parseDashes(da); }
    let off = t.prop("stroke-dashoffset");
    if off != null { st.dashOffset = parseLength(off) ?? st.dashOffset; }
    let rule = t.prop("fill-rule");
    if rule != null {
        let r = rule.trim();
        if r == "evenodd" { st.evenOdd = true; }
        else if r == "nonzero" { st.evenOdd = false; }
    }
    let display = t.prop("display");
    if display != null && display.trim() == "none" { st.hidden = true; }
    let tr = t.attr("transform");
    if tr != null { st.transform = st.transform.then(parseTransform(tr)); }
}

// parseDashes reads "4 2" or "4,2,1": an odd list twice over, and none for
// "none", a negative length or lengths that are all 0.
priv fn parseDashes(view str text) : List<f32> {
    var out = List<f32>();
    var i = 0;
    var sum = 0.0;
    loop {
        skipSep(text, ref i);
        let from = i;
        while i < text.len() && !isWs(text.byteAt(i)) && text.byteAt(i) != 44 { i += 1; }
        if i == from { break; }
        let v = parseLength(text.sub(from, i));
        if v == null || !(v >= 0.0) { return List<f32>(); }
        ref out.push(v);
        sum += v;
    }
    if !(sum > 0.0) { return List<f32>(); }
    if out.len() % 2 == 1 { ref out.append(out.clone()); }
    out
}

// ROUND_K is how far a cubic's control points sit along the tangents to
// draw a quarter of a circle: 4/3 (sqrt(2) - 1).
const ROUND_K = 0.5522847498;

// shapePath is a basic shape's outline, or a path's; empty for elements
// that draw nothing.
priv fn shapePath(view str name, view XmlTag t) : List<PathOp> {
    var b = PathBuilder.new();
    if name == "path" {
        let d = t.attr("d");
        return d == null ? List<PathOp>() : parsePath(d);
    }
    if name == "rect" {
        let x = t.num("x", 0.0);
        let y = t.num("y", 0.0);
        let w = t.num("width", 0.0);
        let h = t.num("height", 0.0);
        if w <= 0.0 || h <= 0.0 { return b.ops; }
        let rxa = t.attr("rx");
        let rya = t.attr("ry");
        var rx = rxa == null ? -1.0 : (parseLength(rxa) ?? -1.0);
        var ry = rya == null ? -1.0 : (parseLength(rya) ?? -1.0);
        if rx < 0.0 { rx = ry; }
        if ry < 0.0 { ry = rx; }
        rx = rx.clampTo(0.0, w * 0.5);
        ry = ry.clampTo(0.0, h * 0.5);
        if rx <= 0.0 || ry <= 0.0 {
            ref b.moveTo(vec2(x, y));
            ref b.lineTo(vec2(x + w, y));
            ref b.lineTo(vec2(x + w, y + h));
            ref b.lineTo(vec2(x, y + h));
            ref b.close();
            return b.ops;
        }
        let kx = rx * ROUND_K;
        let ky = ry * ROUND_K;
        let r = x + w;
        let btm = y + h;
        ref b.moveTo(vec2(x + rx, y));
        ref b.lineTo(vec2(r - rx, y));
        ref b.cubicTo(vec2(r - rx + kx, y), vec2(r, y + ry - ky), vec2(r, y + ry));
        ref b.lineTo(vec2(r, btm - ry));
        ref b.cubicTo(vec2(r, btm - ry + ky), vec2(r - rx + kx, btm), vec2(r - rx, btm));
        ref b.lineTo(vec2(x + rx, btm));
        ref b.cubicTo(vec2(x + rx - kx, btm), vec2(x, btm - ry + ky), vec2(x, btm - ry));
        ref b.lineTo(vec2(x, y + ry));
        ref b.cubicTo(vec2(x, y + ry - ky), vec2(x + rx - kx, y), vec2(x + rx, y));
        ref b.close();
        return b.ops;
    }
    if name == "circle" || name == "ellipse" {
        let cx = t.num("cx", 0.0);
        let cy = t.num("cy", 0.0);
        var rx = 0.0;
        var ry = 0.0;
        if name == "circle" {
            rx = t.num("r", 0.0);
            ry = rx;
        } else {
            rx = t.num("rx", -1.0);
            ry = t.num("ry", -1.0);
            if rx < 0.0 { rx = ry; }
            if ry < 0.0 { ry = rx; }
        }
        if rx <= 0.0 || ry <= 0.0 { return b.ops; }
        let kx = rx * ROUND_K;
        let ky = ry * ROUND_K;
        ref b.moveTo(vec2(cx + rx, cy));
        ref b.cubicTo(vec2(cx + rx, cy + ky), vec2(cx + kx, cy + ry), vec2(cx, cy + ry));
        ref b.cubicTo(vec2(cx - kx, cy + ry), vec2(cx - rx, cy + ky), vec2(cx - rx, cy));
        ref b.cubicTo(vec2(cx - rx, cy - ky), vec2(cx - kx, cy - ry), vec2(cx, cy - ry));
        ref b.cubicTo(vec2(cx + kx, cy - ry), vec2(cx + rx, cy - ky), vec2(cx + rx, cy));
        ref b.close();
        return b.ops;
    }
    if name == "line" {
        ref b.moveTo(vec2(t.num("x1", 0.0), t.num("y1", 0.0)));
        ref b.lineTo(vec2(t.num("x2", 0.0), t.num("y2", 0.0)));
        return b.ops;
    }
    if name == "polyline" || name == "polygon" {
        let pts = t.attr("points");
        if pts == null { return b.ops; }
        var i = 0;
        var first = true;
        loop {
            skipSep(pts, ref i);
            let x = scanNumber(pts, ref i);
            if x == null { break; }
            skipSep(pts, ref i);
            let y = scanNumber(pts, ref i);
            if y == null { break; }
            if first { ref b.moveTo(vec2(x, y)); } else { ref b.lineTo(vec2(x, y)); }
            first = false;
        }
        if name == "polygon" && !first { ref b.close(); }
        return b.ops;
    }
    b.ops
}

priv fn pathBox(view List<PathOp> path) : vec4 {
    var lo = vec2(0.0, 0.0);
    var hi = vec2(0.0, 0.0);
    var any = false;
    for op in path {
        var List<vec2> pts = [op.p];
        if op.kind == PathKind.Quad { ref pts.push(op.c1); }
        if op.kind == PathKind.Cubic {
            ref pts.push(op.c1);
            ref pts.push(op.c2);
        }
        for q in pts {
            if !any {
                lo = q;
                hi = q;
                any = true;
            }
            lo = vec2(min(lo.x, q.x), min(lo.y, q.y));
            hi = vec2(max(hi.x, q.x), max(hi.y, q.y));
        }
    }
    vec4(lo.x, lo.y, hi.x, hi.y)
}

// noDraw are elements whose content never draws by itself.
priv fn noDraw(view str name) : bool {
    let List<str> names = ["defs", "title", "desc", "metadata", "clipPath", "mask", "symbol", "pattern", "marker", "filter",
        "style", "script", "text", "foreignObject", "image", "use", "switch"];
    names.contains(name)
}

impl Svg {
    // parse reads an SVG document (see the top of svg.bi for what it draws).
    fn parse(view str text) : Svg ! SvgError {
        var svg = Svg { width: 0.0, height: 0.0, viewBox: vec4(0.0, 0.0, 0.0, 0.0), shapes: List<SvgShape>(), gradients: List<SvgGradient>() };
        var seenRoot = false;
        var stack = List<SvgFrame>();
        let rules = sheetRules(text);
        var i = 0;
        loop {
            var t = nextTag(text, ref i)?;
            if t.name == "" { break; }
            let name = localName(t.name);
            if t.end {
                // close it, and any left open inside it
                var k = stack.len() - 1;
                while k >= 0 && stack[k].name != name { k -= 1; }
                if k >= 0 { ref stack.truncate(k); }
                continue;
            }
            if !rules.isEmpty() {
                let id = t.attr("id") ?? "";
                let classes = words(t.attr("class") ?? "");
                for r in rules {
                    if r.matches(name, id, classes) { ref t.css.append(r.set); }
                }
            }
            let own = t.attr("style");
            if own != null { ref t.css.append(declarations(own)); }
            let n = stack.len();
            var st = SvgStyle {};
            var hidden = false;
            if n > 0 {
                st = stack[n - 1].style;
                hidden = stack[n - 1].hidden;
            }
            let parentGrad = n > 0 ? stack[n - 1].gradient : -1;
            var grad = -1;
            applyStyle(ref st, t);
            if st.hidden { hidden = true; }
            if name == "svg" {
                if !seenRoot {
                    seenRoot = true;
                    ref svg.readSize(t);
                }
            } else if name == "linearGradient" || name == "radialGradient" {
                ref svg.gradients.push(readGradient(name, t));
                grad = svg.gradients.len() - 1;
                hidden = true;
            } else if name == "stop" {
                if parentGrad >= 0 {
                    let stop = readStop(t, svg.gradients[parentGrad].stops);
                    ref svg.gradients[parentGrad].stops.push(stop);
                }
            } else if noDraw(name) {
                hidden = true;
            } else if !hidden && seenRoot {
                let path = shapePath(name, t);
                if !path.isEmpty() {
                    ref svg.shapes.push(SvgShape {
                        path: path, transform: st.transform,
                        fill: resolvePaint(st.fill, st.color), stroke: resolvePaint(st.stroke, st.color),
                        fillAlpha: st.opacity * st.fillOpacity, strokeAlpha: st.opacity * st.strokeOpacity,
                        strokeWidth: st.strokeWidth, cap: st.cap, join: st.join, miterLimit: st.miterLimit,
                        dashes: st.dashes, dashOffset: st.dashOffset,
                        evenOdd: st.evenOdd, bbox: pathBox(path),
                    });
                }
            }
            if !t.empty {
                ref stack.push(SvgFrame { name: name, style: st, hidden: hidden, gradient: grad });
            }
        }
        if !seenRoot { return SvgError.NotSvg; }
        svg
    }

    // readSize takes the root's width, height and viewBox.
    priv fn readSize(ref self, view XmlTag t) {
        var vb = vec4(0.0, 0.0, 0.0, 0.0);
        var hasVb = false;
        let v = t.attr("viewBox");
        if v != null {
            var [7]f32 a = [0.0; 7];
            var i = 0;
            skipSep(v, ref i);
            if scanArgs(v, ref i, 4, ref a) && a[2] > 0.0 && a[3] > 0.0 {
                vb = vec4(a[0], a[1], a[2], a[3]);
                hasVb = true;
            }
        }
        // a percentage is of the viewport, which an icon doesn't have: the viewBox's size
        var w = t.num("width", -1.0);
        var h = t.num("height", -1.0);
        let wa = t.attr("width");
        let ha = t.attr("height");
        if wa != null && wa.trim().endsWith("%") { w = -1.0; }
        if ha != null && ha.trim().endsWith("%") { h = -1.0; }
        if !hasVb {
            vb = vec4(0.0, 0.0, w > 0.0 ? w : 300.0, h > 0.0 ? h : 150.0);
        }
        if w <= 0.0 && h <= 0.0 {
            w = vb.z;
            h = vb.w;
        } else if w <= 0.0 {
            w = h * vb.z / vb.w;
        } else if h <= 0.0 {
            h = w * vb.w / vb.z;
        }
        self.width = w;
        self.height = h;
        self.viewBox = vb;
    }

    // gradient finds a gradient by id.
    fn gradient(view self, view str id) : SvgGradient? {
        for g in self.gradients {
            if g.id == id { return g; }
        }
        null
    }

    // stopsOf is a gradient's stops, or those of the gradient its href
    // names when it has none.
    priv fn stopsOf(view self, view SvgGradient g) : List<SvgStop> {
        var cur = g;
        for hop in 0..8 {
            if !cur.stops.isEmpty() || cur.href == "" { return cur.stops; }
            let next = self.gradient(cur.href);
            if next == null { return cur.stops; }
            cur = next;
        }
        cur.stops
    }

    // fit is the transform from the viewBox to a w x h pixel image: as
    // large as fits, centred (preserveAspectRatio's xMidYMid meet).
    fn fit(view self, int w, int h) : SvgMatrix {
        let vb = self.viewBox;
        if vb.z <= 0.0 || vb.w <= 0.0 { return SvgMatrix {}; }
        let s = min(f32(w) / vb.z, f32(h) / vb.w);
        SvgMatrix { a: s, d: s, e: (f32(w) - vb.z * s) * 0.5 - vb.x * s, f: (f32(h) - vb.w * s) * 0.5 - vb.y * s }
    }

    // rasterizeRgba draws the image into w x h pixels (fitted as fit
    // says), with currentColor as current: RGBA8 bytes row by row,
    // straight (not premultiplied) alpha.
    fn rasterizeRgba(view self, int w, int h, Rgba8 current = Rgba8.new(255, 255, 255, 255)) : List<u8> {
        var out = List<u8>.withCapacity(max(w * h, 0) * 4);
        if w <= 0 || h <= 0 { return out; }
        var buf = List<f32>.withCapacity(w * h * 4);
        for k in 0..w * h * 4 { ref buf.push(0.0); }
        let fitted = self.fit(w, h);
        for shape in self.shapes {
            let m = fitted.then(shape.transform);
            let polys = flattenPath(shape.path, m);
            if shape.fillAlpha > 0.0 && !isNone(shape.fill) {
                let box = pixelBox(polys, 0.0, w, h);
                if box.w > 0 && box.h > 0 {
                    var r = Raster.part(w, h, box);
                    for p in polys { addContour(ref r, p.pts, false); }
                    let cov = r.cover(shape.evenOdd);
                    self.paint(ref buf, w, box, cov, shape.fill, shape.fillAlpha, current, m, shape.bbox);
                }
            }
            let sw = shape.strokeWidth * m.det().abs().sqrt();
            if shape.strokeAlpha > 0.0 && sw > 0.0 && !isNone(shape.stroke) {
                // a mitre reaches miterLimit times the half width, a square cap's corner 1.42 times
                let reach = sw * 0.5 * max(shape.join == SvgJoin.Miter ? shape.miterLimit : 1.0, 1.5);
                let box = pixelBox(polys, reach, w, h);
                if box.w > 0 && box.h > 0 {
                    var r = Raster.part(w, h, box);
                    let lines = shape.dashes.isEmpty() ? polys : dashPolys(polys, shape.dashes, shape.dashOffset, sw / shape.strokeWidth);
                    strokePolys(ref r, lines, sw * 0.5, shape.cap, shape.join, shape.miterLimit);
                    let cov = r.cover(false);
                    self.paint(ref buf, w, box, cov, shape.stroke, shape.strokeAlpha, current, m, shape.bbox);
                }
            }
        }
        for k in 0..w * h {
            let a = buf[k * 4 + 3];
            if a <= 0.0 {
                for c in 0..4 { ref out.push(0); }
                continue;
            }
            ref out.push(u8.clamp(int((buf[k * 4] / a * 255.0).round())));
            ref out.push(u8.clamp(int((buf[k * 4 + 1] / a * 255.0).round())));
            ref out.push(u8.clamp(int((buf[k * 4 + 2] / a * 255.0).round())));
            ref out.push(u8.clamp(int((a * 255.0).round())));
        }
        out
    }

    // rasterize is rasterizeRgba as an image.
    fn rasterize(view self, int w, int h, Rgba8 current = Rgba8.new(255, 255, 255, 255)) : image.Image {
        if w <= 0 || h <= 0 { return image.Image.new(0, 0); }
        image.Image.fromRgba(w, h, self.rasterizeRgba(w, h, current))
    }

    // paint blends a paint over buf (premultiplied RGBA, 0 to 1, w pixels a
    // row) where cov covers the pixels of box, alpha times.
    priv fn paint(view self, ref List<f32> buf, int w, PixelBox box, view List<f32> cov, view SvgPaint p, f32 alpha, Rgba8 current, SvgMatrix m, vec4 bbox) {
        var solid = vec4(0.0, 0.0, 0.0, 0.0);
        var grad = SvgGradient { id: "" };
        var isGrad = false;
        match p {
            None => { return; },
            Solid(c) => { solid = c.toVec4(); },
            Current => { solid = current.toVec4(); },
            Url(id) => {
                let g = self.gradient(id);
                if g == null { return; }
                grad = g;
                isGrad = true;
            },
        }
        var stops = List<SvgStop>();
        var inv = SvgMatrix {};
        if isGrad {
            stops = self.stopsOf(grad);
            if stops.isEmpty() { return; }
            var gm = grad.transform;
            if !grad.userSpace {
                let bw = bbox.z - bbox.x;
                let bh = bbox.w - bbox.y;
                if bw <= 0.0 || bh <= 0.0 {
                    // a box of no area: SVG draws nothing with such a gradient
                    return;
                }
                let unit = SvgMatrix { a: bw, d: bh, e: bbox.x, f: bbox.y };
                gm = unit.then(gm);
            }
            inv = m.then(gm).inverse();
        }
        let dx = grad.x2 - grad.x1;
        let dy = grad.y2 - grad.y1;
        let len2 = dx * dx + dy * dy;
        for y in box.y..box.y + box.h {
            for x in box.x..box.x + box.w {
                let c = cov[(y - box.y) * box.w + x - box.x];
                if c <= 0.0 { continue; }
                let k = y * w + x;
                var col = solid;
                if isGrad {
                    let g = inv.apply(vec2(f32(x) + 0.5, f32(y) + 0.5));
                    var t = 0.0;
                    if grad.radial {
                        let ox = g.x - grad.x1;
                        let oy = g.y - grad.y1;
                        t = grad.r > 0.0 ? (ox * ox + oy * oy).sqrt() / grad.r : 1.0;
                    } else if len2 > 0.0 {
                        t = ((g.x - grad.x1) * dx + (g.y - grad.y1) * dy) / len2;
                    }
                    col = stopAt(stops, t);
                }
                let sa = col.w * alpha * c;
                if sa <= 0.0 { continue; }
                let keep = 1.0 - sa;
                buf[k * 4] = col.x * sa + buf[k * 4] * keep;
                buf[k * 4 + 1] = col.y * sa + buf[k * 4 + 1] * keep;
                buf[k * 4 + 2] = col.z * sa + buf[k * 4 + 2] * keep;
                buf[k * 4 + 3] = sa + buf[k * 4 + 3] * keep;
            }
        }
    }
}

priv fn isNone(view SvgPaint p) : bool {
    match p {
        None => true,
        _ => false,
    }
}

// resolvePaint is currentColor as the color property where one is set.
priv fn resolvePaint(SvgPaint p, Rgba8? color) : SvgPaint {
    match p {
        Current => color != null ? SvgPaint.Solid(color) : p,
        _ => p,
    }
}

priv fn readGradient(view str name, view XmlTag t) : SvgGradient {
    var g = SvgGradient { id: t.attr("id") ?? "" };
    g.radial = name == "radialGradient";
    g.userSpace = (t.attr("gradientUnits") ?? "") == "userSpaceOnUse";
    let href = t.attr("href") ?? t.attr("xlink:href") ?? "";
    g.href = href.startsWith("#") ? href.sub(1, href.len()) : href;
    let tr = t.attr("gradientTransform");
    if tr != null { g.transform = parseTransform(tr); }
    if g.radial {
        g.x1 = fracAttr(t, "cx", 0.5);
        g.y1 = fracAttr(t, "cy", 0.5);
        g.r = fracAttr(t, "r", 0.5);
    } else {
        g.x1 = fracAttr(t, "x1", 0.0);
        g.y1 = fracAttr(t, "y1", 0.0);
        g.x2 = fracAttr(t, "x2", 1.0);
        g.y2 = fracAttr(t, "y2", 0.0);
    }
    g
}

priv fn fracAttr(view XmlTag t, view str name, f32 dflt) : f32 {
    let v = t.attr(name);
    if v == null { return dflt; }
    parseFraction(v) ?? dflt
}

priv fn readStop(view XmlTag t, view List<SvgStop> before) : SvgStop {
    var off = fracAttr(t, "offset", 0.0).clampTo(0.0, 1.0);
    let n = before.len();
    if n > 0 && off < before[n - 1].offset { off = before[n - 1].offset; }
    var c = parseColor(t.prop("stop-color") ?? "black") ?? Rgba8.new(0, 0, 0, 255);
    var col = c.toVec4();
    let op = t.prop("stop-opacity");
    if op != null { col.w *= opacityOf(op) ?? 1.0; }
    SvgStop { offset: off, color: col }
}

// stopAt is a gradient's colour at t (padded past its ends).
priv fn stopAt(view List<SvgStop> stops, f32 t) : vec4 {
    let n = stops.len();
    if t <= stops[0].offset { return stops[0].color; }
    for k in 1..n {
        if t <= stops[k].offset {
            let a = stops[k - 1];
            let b = stops[k];
            let span = b.offset - a.offset;
            if span <= 0.0 { return b.color; }
            return a.color + (b.color - a.color) * ((t - a.offset) / span);
        }
    }
    stops[n - 1].color
}

// ---------------------------------------------------------------- rasterizing

// SvgPoly is a flattened subpath in pixels.
struct SvgPoly {
    List<vec2> pts;
    bool closed;
}

// pixelBox is the pixels within reach of the polylines, in a w x h image,
// and one more on each side, for a line's end rounded past them.
priv fn pixelBox(view List<SvgPoly> polys, f32 reach, int w, int h) : PixelBox {
    var lo = vec2(f32(w), f32(h));
    var hi = vec2(0.0, 0.0);
    for p in polys {
        for q in p.pts {
            if q.x - reach < lo.x { lo.x = q.x - reach; }
            if q.y - reach < lo.y { lo.y = q.y - reach; }
            if q.x + reach > hi.x { hi.x = q.x + reach; }
            if q.y + reach > hi.y { hi.y = q.y + reach; }
        }
    }
    let x0 = max(int(lo.x.clampTo(0.0, f32(w))) - 1, 0);
    let y0 = max(int(lo.y.clampTo(0.0, f32(h))) - 1, 0);
    let x1 = min(int(hi.x.clampTo(0.0, f32(w)).ceil()) + 1, w);
    let y1 = min(int(hi.y.clampTo(0.0, f32(h)).ceil()) + 1, h);
    PixelBox { x: x0, y: y0, w: max(x1 - x0, 0), h: max(y1 - y0, 0) }
}

// TOLERANCE is how far, in pixels, a flattened curve may stray from it.
const TOLERANCE = 0.05;

priv fn endPoly(ref List<SvgPoly> out, ref List<vec2> cur, bool closed) {
    if cur.len() > 0 { ref out.push(SvgPoly { pts: cur, closed: closed }); }
    cur = List<vec2>();
}

// pieces is how many lines to draw a curve with: v rounded up, lo to hi
// (hi for a v that is no number, as a damaged file's can be).
priv fn pieces(f32 v, int lo, int hi) : int { v < f32(hi) ? max(int(v.ceil()), lo) : hi }

// flattenPath is a path through m as polylines.
fn flattenPath(view List<PathOp> path, SvgMatrix m) : List<SvgPoly> {
    var out = List<SvgPoly>();
    var cur = List<vec2>();
    var pen = vec2(0.0, 0.0);
    var start = vec2(0.0, 0.0);
    for op in path {
        match op.kind {
            Move => {
                endPoly(ref out, ref cur, false);
                pen = m.apply(op.p);
                start = pen;
                ref cur.push(pen);
            },
            Close => {
                endPoly(ref out, ref cur, true);
                pen = start;
            },
            _ => {
                if cur.isEmpty() { ref cur.push(pen); }
                let p = m.apply(op.p);
                if op.kind == PathKind.Quad {
                    let c = m.apply(op.c1);
                    let dd = (pen - c * 2.0 + p).length;
                    let n = pieces((dd / (4.0 * TOLERANCE)).sqrt(), 1, 100);
                    for i in 1..n {
                        let t = f32(i) / f32(n);
                        let u = 1.0 - t;
                        ref cur.push(pen * (u * u) + c * (2.0 * u * t) + p * (t * t));
                    }
                } else if op.kind == PathKind.Cubic {
                    let c1 = m.apply(op.c1);
                    let c2 = m.apply(op.c2);
                    let dd = max((pen - c1 * 2.0 + c2).length, (c1 - c2 * 2.0 + p).length);
                    let n = pieces((0.75 * dd / TOLERANCE).sqrt(), 1, 100);
                    for i in 1..n {
                        let t = f32(i) / f32(n);
                        let u = 1.0 - t;
                        ref cur.push(pen * (u * u * u) + c1 * (3.0 * u * u * t) + c2 * (3.0 * u * t * t) + p * (t * t * t));
                    }
                }
                ref cur.push(p);
                pen = p;
            },
        }
    }
    endPoly(ref out, ref cur, false);
    out
}

// circlePoly is a circle as a polygon whose sides stray from it by at
// most TOLERANCE (a side of a regular n-gon strays r (1 - cos(pi / n)),
// about r (pi / n)^2 / 2), with 8 sides at least: a round join or cap.
priv fn circlePoly(vec2 c, f32 r) : List<vec2> {
    let n = pieces(f32(PI) * (r / (2.0 * TOLERANCE)).sqrt(), 8, 256);
    var pts = List<vec2>.withCapacity(n);
    for k in 0..n {
        let (sn, cs) = sinCos(TAU * f64(k) / f64(n));
        ref pts.push(vec2(c.x + r * f32(cs), c.y + r * f32(sn)));
    }
    pts
}

// addContour adds a closed polygon's edges; clockwise turns it clockwise
// on screen first, so overlapping pieces of one stroke add up instead of
// cancelling.
priv fn addContour(ref Raster r, view List<vec2> pts, bool clockwise) {
    let n = pts.len();
    if n < 2 { return; }
    var rev = false;
    if clockwise {
        var area = 0.0;
        for k in 0..n {
            let a = pts[k];
            let b = pts[(k + 1) % n];
            area += a.x * b.y - b.x * a.y;
        }
        rev = area < 0.0;
    }
    for k in 0..n {
        let a = pts[k];
        let b = pts[(k + 1) % n];
        if rev { ref r.clippedLine(b.x, b.y, a.x, a.y); } else { ref r.clippedLine(a.x, a.y, b.x, b.y); }
    }
}

// addJoin adds the join at p between the segments a-p and p-b.
priv fn addJoin(ref Raster r, vec2 a, vec2 p, vec2 b, f32 hw, SvgJoin join, f32 limit) {
    let d0 = (p - a).normalized;
    let d1 = (b - p).normalized;
    let cr = d0.x * d1.y - d0.y * d1.x;
    let dt = dot(d0, d1);
    if cr.abs() < 0.000001 && dt > 0.0 { return; }
    if join == SvgJoin.Round {
        addContour(ref r, circlePoly(p, hw), true);
        return;
    }
    // the outer side of the turn
    let s = cr > 0.0 ? -hw : hw;
    let n0 = vec2(-d0.y, d0.x) * s;
    let n1 = vec2(-d1.y, d1.x) * s;
    if join == SvgJoin.Miter && dt > -0.9999 {
        // miter length / stroke width = 1 / sin(angle / 2)
        let ratio = 1.0 / ((1.0 + dt) * 0.5).sqrt();
        if ratio <= limit {
            addContour(ref r, [p, p + n0, p + (n0 + n1) * (1.0 / (1.0 + dt)), p + n1], true);
            return;
        }
    }
    addContour(ref r, [p, p + n0, p + n1], true);
}

// DASH_PIECES is the most dashes a subpath is cut into; one that would need
// more is drawn solid.
const DASH_PIECES = 20000.0;

// dashPolys cuts the polylines into dashes, their lengths times scale.
priv fn dashPolys(view List<SvgPoly> polys, view List<f32> dashes, f32 offset, f32 scale) : List<SvgPoly> {
    var out = List<SvgPoly>();
    let n = dashes.len();
    var total = 0.0;
    for d in dashes { total += d * scale; }
    for poly in polys {
        var pts = poly.pts;
        if poly.closed && pts.len() > 1 { ref pts.push(pts[0]); }
        var length = 0.0;
        for i in 1..pts.len() { length += (pts[i] - pts[i - 1]).length; }
        if pts.isEmpty() || !(length / total * f32(n) < DASH_PIECES) {
            ref out.push(poly);
            continue;
        }
        // the dash the line starts in, and what is left of it
        var at = offset * scale / total;
        at = (at - at.floor()) * total;
        if !(at >= 0.0 && at <= total) { at = 0.0; }
        var k = 0;
        while k < n - 1 && at >= dashes[k] * scale {
            at -= dashes[k] * scale;
            k += 1;
        }
        var left = max(dashes[k] * scale - at, 0.0);
        var cur = List<vec2>();
        if k % 2 == 0 { ref cur.push(pts[0]); }
        for i in 1..pts.len() {
            let a = pts[i - 1];
            let b = pts[i];
            let seg = (b - a).length;
            var done = 0.0;
            while seg - done > left {
                done += left;
                let p = a + (b - a) * (done / seg);
                if k % 2 == 0 {
                    ref cur.push(p);
                    endPoly(ref out, ref cur, false);
                } else {
                    ref cur.push(p);
                }
                k = (k + 1) % n;
                left = dashes[k] * scale;
            }
            left -= seg - done;
            if k % 2 == 0 { ref cur.push(b); }
        }
        endPoly(ref out, ref cur, false);
    }
    out
}

// strokePolys adds the outline of the polylines stroked hw pixels to
// each side: a quad per segment, the joins between them and the caps of
// open ones.
priv fn strokePolys(ref Raster r, view List<SvgPoly> polys, f32 hw, SvgCap cap, SvgJoin join, f32 limit) {
    for poly in polys {
        var p = List<vec2>();
        for q in poly.pts {
            if p.isEmpty() || (q - p[p.len() - 1]).lengthSq > 0.00000001 { ref p.push(q); }
        }
        var closed = poly.closed;
        if closed && p.len() > 1 && (p[0] - p[p.len() - 1]).lengthSq <= 0.00000001 { ref p.pop(); }
        let n = p.len();
        if n == 0 { continue; }
        if n == 1 {
            // a subpath of no length: a dot, for round and square caps
            if cap == SvgCap.Round { addContour(ref r, circlePoly(p[0], hw), true); }
            if cap == SvgCap.Square {
                let c = p[0];
                addContour(ref r, [c + vec2(-hw, -hw), c + vec2(hw, -hw), c + vec2(hw, hw), c + vec2(-hw, hw)], true);
            }
            continue;
        }
        let ns = closed ? n : n - 1;
        for i in 0..ns {
            let a = p[i];
            let b = p[(i + 1) % n];
            let d = (b - a).normalized;
            let nrm = vec2(-d.y, d.x) * hw;
            var a2 = a;
            var b2 = b;
            if !closed && cap == SvgCap.Square {
                if i == 0 { a2 = a - d * hw; }
                if i == ns - 1 { b2 = b + d * hw; }
            }
            addContour(ref r, [a2 + nrm, b2 + nrm, b2 - nrm, a2 - nrm], true);
        }
        let first = closed ? 0 : 1;
        let last = closed ? n : n - 1;
        for i in first..last {
            addJoin(ref r, p[(i + n - 1) % n], p[i], p[(i + 1) % n], hw, join, limit);
        }
        if !closed && cap == SvgCap.Round {
            addContour(ref r, circlePoly(p[0], hw), true);
            addContour(ref r, circlePoly(p[n - 1], hw), true);
        }
    }
}
