// noise: seedable coherent noise for terrain, textures and motion.
//
// A Noise holds its seed and small tables (about 1.3 KB) built once in
// Noise.new; sampling allocates nothing. Pass it by view. Every function
// uses only f32 +, -, *, / and integer hashing (no libm), so a seed gives
// the same values on every OS and at every optimization level.

// Basis is the noise a fractal sums.
enum Basis { Perlin, Simplex, Value }

// Metric is how cellular noise measures distance.
enum Metric { Euclidean, EuclideanSq, Manhattan, Chebyshev }

// Fractal sets up fbm, ridged and turbulence. Every field has a default.
struct Fractal {
    Basis basis = Basis.Simplex;
    int octaves = 5;
    f32 lacunarity = 2.0;      // frequency factor from one octave to the next
    f32 gain = 0.5;            // amplitude factor from one octave to the next
}

// Cell is one cellular (Worley) sample.
struct Cell {
    f32 f1;    // distance to the nearest feature point
    f32 f2;    // distance to the second nearest
    u32 id;    // a hash of the nearest point's cell: the same for the whole cell
}

impl Cell {
    // value is id as a float in [0, 1): a random value per cell.
    fn value(self) : f32 { f32(self.id >> 8) * (1.0 / 16777216.0) }
}

const PRIME_X = 0x5205402B9270C86F;
const PRIME_Y = 0x598CD327003817B5;
const PRIME_Z = 0x5BCC226E9FA0BACB;
const HASH_MUL = 0x53A3F72DEECB7AD9;

struct Noise {
    priv u64 seed;
    priv [512]u8 perm;     // Perlin's permutation, twice over
    priv [48]f32 g2;       // OpenSimplex2's 24 2D gradients, normalized
    priv [144]f32 g3;      // its 48 3D gradients, normalized
}

impl Noise {
    fn new(u64 seed) : Noise {
        var [512]u8 perm;
        var [48]f32 g2;
        var [144]f32 g3;
        // Perlin's permutation: a Fisher-Yates shuffle driven by splitmix64
        var s = seed;
        var [256]u8 p;
        for i in 0..256 { p[i] = u8(i); }
        var i = 255;
        while i > 0 {
            s = s + 0x9e3779b97f4a7c15;
            var z = s;
            z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
            z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
            z = z ^ (z >> 31);
            let j = int(((z >> 32) * u64(i + 1)) >> 32);
            let t = p[i];
            p[i] = p[j];
            p[j] = t;
            i -= 1;
        }
        for k in 0..512 { perm[k] = p[k & 255]; }

        // 2D: 24 unit directions at 7.5 + 15k degrees, scaled so the
        // noise spans about [-1, 1]
        let f32 n2 = 1.0 / 0.01001634121365712;
        var [6]f32 q;
        q[0] = 0.130526192220052; q[1] = 0.38268343236509; q[2] = 0.608761429008721;
        q[3] = 0.793353340291235; q[4] = 0.923879532511287; q[5] = 0.99144486137381;
        for k in 0..6 {
            let x = q[5 - k] * n2;
            let y = q[k] * n2;
            g2[k * 2] = x;       g2[k * 2 + 1] = y;
            g2[12 + k * 2] = -y; g2[12 + k * 2 + 1] = x;
            g2[24 + k * 2] = -x; g2[24 + k * 2 + 1] = -y;
            g2[36 + k * 2] = y;  g2[36 + k * 2 + 1] = -x;
        }

        // 3D: the 48 directions (±a, ±a, ±1) in every order and
        // (±b, ±c, 0) in every order, all of one length
        let f32 n3 = 1.0 / 0.07969837668935331;
        let f32 a = 2.22474487139 * n3;
        let f32 b = 3.0862664687972017 * n3;
        let f32 c = 1.1721513422464978 * n3;
        var g = 0;
        for one in 0..3 {
            for sg in 0..8 {
                let sx = (sg & 1) == 0 ? a : -a;
                let sy = (sg & 2) == 0 ? a : -a;
                let s1 = (sg & 4) == 0 ? n3 : -n3;
                if one == 0 { g3[g] = s1; g3[g + 1] = sx; g3[g + 2] = sy; }
                if one == 1 { g3[g] = sx; g3[g + 1] = s1; g3[g + 2] = sy; }
                if one == 2 { g3[g] = sx; g3[g + 1] = sy; g3[g + 2] = s1; }
                g += 3;
            }
        }
        for zero in 0..3 {
            for sg in 0..8 {
                let u = (sg & 4) == 0 ? b : c;
                let v = (sg & 4) == 0 ? c : b;
                let su = (sg & 1) == 0 ? u : -u;
                let sv = (sg & 2) == 0 ? v : -v;
                if zero == 0 { g3[g] = 0.0; g3[g + 1] = su; g3[g + 2] = sv; }
                if zero == 1 { g3[g] = su; g3[g + 1] = 0.0; g3[g + 2] = sv; }
                if zero == 2 { g3[g] = su; g3[g + 1] = sv; g3[g + 2] = 0.0; }
                g += 3;
            }
        }
        Noise { seed: seed, perm: perm, g2: g2, g3: g3 }
    }

    // ------------------------------------------------------------ Perlin

    // perlin is Ken Perlin's improved gradient noise (2002), about [-1, 1].
    // It repeats every 256 units.
    fn perlin(view self, f32 x, f32 y) : f32 {
        let xi = ffloor(x);
        let yi = ffloor(y);
        let xf = x - f32(xi);
        let yf = y - f32(yi);
        let u = fade(xf);
        let v = fade(yf);
        let xm = xi & 255;
        let ym = yi & 255;
        let ha = int(self.perm[xm]) + ym;
        let hb = int(self.perm[xm + 1]) + ym;
        let n00 = grad2(self.perm[ha], xf, yf);
        let n10 = grad2(self.perm[hb], xf - 1.0, yf);
        let n01 = grad2(self.perm[ha + 1], xf, yf - 1.0);
        let n11 = grad2(self.perm[hb + 1], xf - 1.0, yf - 1.0);
        let nx0 = n00 + u * (n10 - n00);
        let nx1 = n01 + u * (n11 - n01);
        nx0 + v * (nx1 - nx0)
    }

    fn perlin(view self, f32 x, f32 y, f32 z) : f32 {
        let xi = ffloor(x);
        let yi = ffloor(y);
        let zi = ffloor(z);
        let xf = x - f32(xi);
        let yf = y - f32(yi);
        let zf = z - f32(zi);
        let u = fade(xf);
        let v = fade(yf);
        let w = fade(zf);
        let xm = xi & 255;
        let ym = yi & 255;
        let zm = zi & 255;
        let ha = int(self.perm[xm]) + ym;
        let aa = int(self.perm[ha]) + zm;
        let ab = int(self.perm[ha + 1]) + zm;
        let hb = int(self.perm[xm + 1]) + ym;
        let ba = int(self.perm[hb]) + zm;
        let bb = int(self.perm[hb + 1]) + zm;
        let x1 = xf - 1.0;
        let y1 = yf - 1.0;
        let z1 = zf - 1.0;
        let a0 = grad3(self.perm[aa], xf, yf, zf);
        let b0 = grad3(self.perm[ba], x1, yf, zf);
        let c0 = grad3(self.perm[ab], xf, y1, zf);
        let d0 = grad3(self.perm[bb], x1, y1, zf);
        let a1 = grad3(self.perm[aa + 1], xf, yf, z1);
        let b1 = grad3(self.perm[ba + 1], x1, yf, z1);
        let c1 = grad3(self.perm[ab + 1], xf, y1, z1);
        let d1 = grad3(self.perm[bb + 1], x1, y1, z1);
        let e0 = a0 + u * (b0 - a0);
        let f0 = c0 + u * (d0 - c0);
        let e1 = a1 + u * (b1 - a1);
        let f1 = c1 + u * (d1 - c1);
        let g0 = e0 + v * (f0 - e0);
        let g1 = e1 + v * (f1 - e1);
        g0 + w * (g1 - g0)
    }

    fn perlin(view self, vec2 p) : f32 { self.perlin(p.x, p.y) }
    fn perlin(view self, vec3 p) : f32 { self.perlin(p.x, p.y, p.z) }

    // ------------------------------------------------------------ OpenSimplex2

    // simplex is OpenSimplex2 noise (KdotJPG's patent-free simplex-style
    // noise), about [-1, 1]. It does not repeat.
    fn simplex(view self, f32 x, f32 y) : f32 { self.simplexSeeded(self.seed, x, y) }

    // The 3D form uses OpenSimplex2's general orientation of the lattice;
    // simplexXY suits terrain where z is height or time.
    fn simplex(view self, f32 x, f32 y, f32 z) : f32 {
        let r = (2.0 / 3.0) * (x + y + z);
        self.simplex3Base(self.seed, r - x, r - y, r - z)
    }

    // simplexXY is 3D OpenSimplex2 oriented so that its XY slices look
    // best: for 2D maps that change along z (height or time).
    fn simplexXY(view self, f32 x, f32 y, f32 z) : f32 {
        let xy = x + y;
        let s2 = xy * -0.211324865405187;
        let zz = z * 0.577350269189626;
        self.simplex3Base(self.seed, x + s2 + zz, y + s2 + zz, xy * -0.577350269189626 + zz)
    }

    fn simplex(view self, vec2 p) : f32 { self.simplex(p.x, p.y) }
    fn simplex(view self, vec3 p) : f32 { self.simplex(p.x, p.y, p.z) }

    priv fn simplexSeeded(view self, u64 seed, f32 x, f32 y) : f32 {
        let f32 unskew = -0.21132486540518713;
        let s = 0.366025403784439 * (x + y);
        let xs = x + s;
        let ys = y + s;
        let xsb = ffloor(xs);
        let ysb = ffloor(ys);
        let xi = xs - f32(xsb);
        let yi = ys - f32(ysb);
        let xp = u64.wrap(xsb) * PRIME_X;
        let yp = u64.wrap(ysb) * PRIME_Y;
        let t = (xi + yi) * unskew;
        let dx0 = xi + t;
        let dy0 = yi + t;
        var f32 value = 0.0;
        let a0 = 0.5 - dx0 * dx0 - dy0 * dy0;
        if a0 > 0.0 { value = (a0 * a0) * (a0 * a0) * self.sgrad2(seed, xp, yp, dx0, dy0); }
        let a1 = -3.1547005383792515 * t + (-0.6666666666666666 + a0);
        if a1 > 0.0 {
            let dx1 = dx0 - 0.5773502691896257;
            let dy1 = dy0 - 0.5773502691896257;
            value += (a1 * a1) * (a1 * a1) * self.sgrad2(seed, xp + PRIME_X, yp + PRIME_Y, dx1, dy1);
        }
        if dy0 > dx0 {
            let dx2 = dx0 - unskew;
            let dy2 = dy0 - 0.7886751345948129;
            let a2 = 0.5 - dx2 * dx2 - dy2 * dy2;
            if a2 > 0.0 { value += (a2 * a2) * (a2 * a2) * self.sgrad2(seed, xp, yp + PRIME_Y, dx2, dy2); }
        } else {
            let dx2 = dx0 - 0.7886751345948129;
            let dy2 = dy0 - unskew;
            let a2 = 0.5 - dx2 * dx2 - dy2 * dy2;
            if a2 > 0.0 { value += (a2 * a2) * (a2 * a2) * self.sgrad2(seed, xp + PRIME_X, yp, dx2, dy2); }
        }
        value
    }

    priv fn sgrad2(view self, u64 seed, u64 xp, u64 yp, f32 dx, f32 dy) : f32 {
        let h = (seed ^ xp ^ yp) * HASH_MUL;
        let gi = int(((h >> 32) * 24) >> 32) * 2;
        self.g2[gi] * dx + self.g2[gi + 1] * dy
    }

    priv fn sgrad3(view self, u64 seed, u64 xp, u64 yp, u64 zp, f32 dx, f32 dy, f32 dz) : f32 {
        let h = (seed ^ xp ^ yp ^ zp) * HASH_MUL;
        let gi = int(((h >> 32) * 48) >> 32) * 3;
        self.g3[gi] * dx + self.g3[gi + 1] * dy + self.g3[gi + 2] * dz
    }

    // simplex3Base: OpenSimplex2 on two offset cubic lattices (the BCC
    // lattice), in already rotated coordinates.
    priv fn simplex3Base(view self, u64 seedIn, f32 xr, f32 yr, f32 zr) : f32 {
        var seed = seedIn;
        let xrb = fround(xr);
        let yrb = fround(yr);
        let zrb = fround(zr);
        var xri = xr - f32(xrb);
        var yri = yr - f32(yrb);
        var zri = zr - f32(zrb);
        var xs = xri >= 0.0 ? -1 : 1;
        var ys = yri >= 0.0 ? -1 : 1;
        var zs = zri >= 0.0 ? -1 : 1;
        var ax0 = f32(xs) * -xri;
        var ay0 = f32(ys) * -yri;
        var az0 = f32(zs) * -zri;
        var xp = u64.wrap(xrb) * PRIME_X;
        var yp = u64.wrap(yrb) * PRIME_Y;
        var zp = u64.wrap(zrb) * PRIME_Z;
        var f32 value = 0.0;
        var a = (0.6 - xri * xri) - (yri * yri + zri * zri);
        var l = 0;
        while true {
            if a > 0.0 {
                value += (a * a) * (a * a) * self.sgrad3(seed, xp, yp, zp, xri, yri, zri);
            }
            if ax0 >= ay0 && ax0 >= az0 {
                var b = a + ax0 + ax0;
                if b > 1.0 {
                    b -= 1.0;
                    let px = xs < 0 ? xp + PRIME_X : xp - PRIME_X;
                    value += (b * b) * (b * b) * self.sgrad3(seed, px, yp, zp, xri + f32(xs), yri, zri);
                }
            } else if ay0 > ax0 && ay0 >= az0 {
                var b = a + ay0 + ay0;
                if b > 1.0 {
                    b -= 1.0;
                    let py = ys < 0 ? yp + PRIME_Y : yp - PRIME_Y;
                    value += (b * b) * (b * b) * self.sgrad3(seed, xp, py, zp, xri, yri + f32(ys), zri);
                }
            } else {
                var b = a + az0 + az0;
                if b > 1.0 {
                    b -= 1.0;
                    let pz = zs < 0 ? zp + PRIME_Z : zp - PRIME_Z;
                    value += (b * b) * (b * b) * self.sgrad3(seed, xp, yp, pz, xri, yri, zri + f32(zs));
                }
            }
            if l == 1 { break; }
            l = 1;
            // the second lattice, offset by half a cell
            ax0 = 0.5 - ax0;
            ay0 = 0.5 - ay0;
            az0 = 0.5 - az0;
            xri = f32(xs) * ax0;
            yri = f32(ys) * ay0;
            zri = f32(zs) * az0;
            a += (0.75 - ax0) - (ay0 + az0);
            if xs < 0 { xp += PRIME_X; }
            if ys < 0 { yp += PRIME_Y; }
            if zs < 0 { zp += PRIME_Z; }
            xs = -xs;
            ys = -ys;
            zs = -zs;
            seed = seed ^ 0xAD2AB84D169129D7;
        }
        value
    }

    // ------------------------------------------------------------ value

    // value is value noise: random values at integer points, blended
    // smoothly, in [-1, 1].
    fn value(view self, f32 x, f32 y) : f32 { valueSeeded(self.seed, x, y) }

    fn value(view self, f32 x, f32 y, f32 z) : f32 { valueSeeded3(self.seed, x, y, z) }

    fn value(view self, vec2 p) : f32 { valueSeeded(self.seed, p.x, p.y) }
    fn value(view self, vec3 p) : f32 { valueSeeded3(self.seed, p.x, p.y, p.z) }

    // ------------------------------------------------------------ cellular

    // cellular is Worley noise: the distances from (x, y) to the nearest
    // and second nearest of a set of random feature points, one per unit
    // cell. jitter, from 0 to 1, is how far points stray from their cell's
    // center. F1 and F2 are exact: cells further out are searched whenever
    // they could hold a nearer point.
    fn cellular(view self, f32 x, f32 y, Metric metric = Metric.Euclidean, f32 jitter = 1.0) : Cell {
        match metric {
            Euclidean => {
                let c = self.cell2(x, y, jitter, true, (f32 a, f32 b) => a * a + b * b);
                Cell { f1: core.fsqrt(c.f1), f2: core.fsqrt(c.f2), id: c.id }
            },
            EuclideanSq => self.cell2(x, y, jitter, true, (f32 a, f32 b) => a * a + b * b),
            Manhattan => self.cell2(x, y, jitter, false, (f32 a, f32 b) => core.fabs(a) + core.fabs(b)),
            Chebyshev => self.cell2(x, y, jitter, false, (f32 a, f32 b) => max(core.fabs(a), core.fabs(b))),
        }
    }

    fn cellular(view self, f32 x, f32 y, f32 z, Metric metric = Metric.Euclidean, f32 jitter = 1.0) : Cell {
        match metric {
            Euclidean => {
                let c = self.cell3(x, y, z, jitter, true, (f32 a, f32 b, f32 c) => a * a + b * b + c * c);
                Cell { f1: core.fsqrt(c.f1), f2: core.fsqrt(c.f2), id: c.id }
            },
            EuclideanSq => self.cell3(x, y, z, jitter, true, (f32 a, f32 b, f32 c) => a * a + b * b + c * c),
            Manhattan => self.cell3(x, y, z, jitter, false, (f32 a, f32 b, f32 c) => core.fabs(a) + core.fabs(b) + core.fabs(c)),
            Chebyshev => self.cell3(x, y, z, jitter, false, (f32 a, f32 b, f32 c) => max(max(core.fabs(a), core.fabs(b)), core.fabs(c))),
        }
    }

    // cell2 finds F1 and F2 under dist (squared distances when squared).
    priv fn cell2(view self, f32 x, f32 y, f32 jitter, bool squared, fn(f32, f32) : f32 dist) : Cell {
        let j = jitter.clampTo(0.0, 1.0);
        let cx = ffloor(x);
        let cy = ffloor(y);
        let fx = x - f32(cx);
        let fy = y - f32(cy);
        let base = 0.5 - 0.5 * j;          // a point's lowest offset in its cell
        let k = j * (1.0 / 16777216.0);
        var f32 f1 = 3.4e38;
        var f32 f2 = 3.4e38;
        var u64 hn = 0;
        // the 3x3 block around (x, y), hashing incrementally
        let seed = self.seed;
        let hx0 = u64.wrap(cx - 1) * PRIME_X;
        var hy = u64.wrap(cy - 1) * PRIME_Y;
        var oy = base - 1.0 - fy;
        for dy in -1..=1 {
            var hx = hx0;
            var ox = base - 1.0 - fx;
            for dx in -1..=1 {
                let h = cellMix(seed ^ hx ^ hy);
                let d = dist(ox + f32(h & 0xffffff) * k, oy + f32((h >> 24) & 0xffffff) * k);
                if d < f1 {
                    f2 = f1;
                    f1 = d;
                    hn = h;
                } else if d < f2 {
                    f2 = d;
                }
                hx += PRIME_X;
                ox += 1.0;
            }
            hy += PRIME_Y;
            oy += 1.0;
        }
        // rings further out, only while one could hold a nearer point:
        // every point in ring r is at least r - 1 + edge away on one axis
        let edge = min(min(fx, 1.0 - fx), min(fy, 1.0 - fy));
        var r = 2;
        while true {
            let g = f32(r - 1) + edge;
            if f2 <= (squared ? g * g : g) { break; }
            for dy in -r..=r {
                for dx in -r..=r {
                    if max(dx.abs(), dy.abs()) != r { continue; }
                    let h = cellHash2(self.seed, cx + dx, cy + dy);
                    let d = dist(f32(dx) + base + f32(h & 0xffffff) * k - fx, f32(dy) + base + f32((h >> 24) & 0xffffff) * k - fy);
                    if d < f1 {
                        f2 = f1;
                        f1 = d;
                        hn = h;
                    } else if d < f2 {
                        f2 = d;
                    }
                }
            }
            r += 1;
        }
        Cell { f1: f1, f2: f2, id: u32((hn * 0x9e3779b97f4a7c15) >> 32) }
    }

    priv fn cell3(view self, f32 x, f32 y, f32 z, f32 jitter, bool squared, fn(f32, f32, f32) : f32 dist) : Cell {
        let j = jitter.clampTo(0.0, 1.0);
        let cx = ffloor(x);
        let cy = ffloor(y);
        let cz = ffloor(z);
        let fx = x - f32(cx);
        let fy = y - f32(cy);
        let fz = z - f32(cz);
        let base = 0.5 - 0.5 * j;
        let k = j * (1.0 / 2097152.0);
        var f32 f1 = 3.4e38;
        var f32 f2 = 3.4e38;
        var u64 hn = 0;
        let hx0 = u64.wrap(cx - 1) * PRIME_X;
        let hy0 = u64.wrap(cy - 1) * PRIME_Y;
        var hz = u64.wrap(cz - 1) * PRIME_Z;
        for dz in -1..=1 {
            var hy = hy0;
            for dy in -1..=1 {
                var hx = hx0;
                for dx in -1..=1 {
                    let h = cellMix(self.seed ^ hx ^ hy ^ hz);
                    let d = dist(f32(dx) + base + f32(h & 0x1fffff) * k - fx, f32(dy) + base + f32((h >> 21) & 0x1fffff) * k - fy, f32(dz) + base + f32((h >> 42) & 0x1fffff) * k - fz);
                    if d < f1 {
                        f2 = f1;
                        f1 = d;
                        hn = h;
                    } else if d < f2 {
                        f2 = d;
                    }
                    hx += PRIME_X;
                }
                hy += PRIME_Y;
            }
            hz += PRIME_Z;
        }
        let edge = min(min(min(fx, 1.0 - fx), min(fy, 1.0 - fy)), min(fz, 1.0 - fz));
        var r = 2;
        while true {
            let g = f32(r - 1) + edge;
            if f2 <= (squared ? g * g : g) { break; }
            for dz in -r..=r {
                for dy in -r..=r {
                    for dx in -r..=r {
                        if max(max(dx.abs(), dy.abs()), dz.abs()) != r { continue; }
                        let h = cellHash3(self.seed, cx + dx, cy + dy, cz + dz);
                        let d = dist(f32(dx) + base + f32(h & 0x1fffff) * k - fx, f32(dy) + base + f32((h >> 21) & 0x1fffff) * k - fy, f32(dz) + base + f32((h >> 42) & 0x1fffff) * k - fz);
                        if d < f1 {
                            f2 = f1;
                            f1 = d;
                            hn = h;
                        } else if d < f2 {
                            f2 = d;
                        }
                    }
                }
            }
            r += 1;
        }
        Cell { f1: f1, f2: f2, id: u32((hn * 0x9e3779b97f4a7c15) >> 32) }
    }

    fn cellular(view self, vec2 p, Metric metric = Metric.Euclidean, f32 jitter = 1.0) : Cell {
        self.cellular(p.x, p.y, metric, jitter)
    }
    fn cellular(view self, vec3 p, Metric metric = Metric.Euclidean, f32 jitter = 1.0) : Cell {
        self.cellular(p.x, p.y, p.z, metric, jitter)
    }

    // ------------------------------------------------------------ fractals

    // basis is one octave of f's basis noise. Each octave gets its own
    // seed (Simplex, Value) or offset (Perlin), so octaves don't line up.
    priv fn basis(view self, Basis b, int octave, f32 x, f32 y) : f32 {
        match b {
            Perlin => self.perlin(x + f32(octave) * 17.31, y + f32(octave) * 9.73),
            Simplex => self.simplexSeeded(self.seed + u64(octave) * 0x9e3779b97f4a7c15, x, y),
            Value => valueSeeded(self.seed + u64(octave) * 0x9e3779b97f4a7c15, x, y),
        }
    }

    priv fn basis(view self, Basis b, int octave, f32 x, f32 y, f32 z) : f32 {
        match b {
            Perlin => self.perlin(x + f32(octave) * 17.31, y + f32(octave) * 9.73, z + f32(octave) * 13.19),
            Simplex => {
                let r = (2.0 / 3.0) * (x + y + z);
                self.simplex3Base(self.seed + u64(octave) * 0x9e3779b97f4a7c15, r - x, r - y, r - z)
            },
            Value => valueSeeded3(self.seed + u64(octave) * 0x9e3779b97f4a7c15, x, y, z),
        }
    }

    // fbm is fractal Brownian motion: octaves of the basis noise at rising
    // frequency and falling amplitude, about [-1, 1].
    fn fbm(view self, f32 x, f32 y, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        for o in 0..f.octaves {
            sum += amp * self.basis(f.basis, o, px, py);
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }

    fn fbm(view self, f32 x, f32 y, f32 z, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        var pz = z;
        for o in 0..f.octaves {
            sum += amp * self.basis(f.basis, o, px, py, pz);
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
            pz *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }

    // ridged is ridged multifractal noise in [0, 1]: sharp crests where
    // the basis crosses zero, for mountain ranges and veins.
    fn ridged(view self, f32 x, f32 y, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        for o in 0..f.octaves {
            let n = 1.0 - core.fabs(self.basis(f.basis, o, px, py));
            sum += amp * n * n;
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }

    fn ridged(view self, f32 x, f32 y, f32 z, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        var pz = z;
        for o in 0..f.octaves {
            let n = 1.0 - core.fabs(self.basis(f.basis, o, px, py, pz));
            sum += amp * n * n;
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
            pz *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }

    // turbulence sums the absolute value of each octave, in [0, 1]:
    // billowy shapes for smoke, fire and clouds.
    fn turbulence(view self, f32 x, f32 y, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        for o in 0..f.octaves {
            sum += amp * core.fabs(self.basis(f.basis, o, px, py));
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }

    fn turbulence(view self, f32 x, f32 y, f32 z, Fractal f = Fractal {}) : f32 {
        var f32 sum = 0.0;
        var f32 amp = 1.0;
        var f32 norm = 0.0;
        var px = x;
        var py = y;
        var pz = z;
        for o in 0..f.octaves {
            sum += amp * core.fabs(self.basis(f.basis, o, px, py, pz));
            norm += amp;
            amp *= f.gain;
            px *= f.lacunarity;
            py *= f.lacunarity;
            pz *= f.lacunarity;
        }
        norm > 0.0 ? sum / norm : 0.0
    }
}

// ---------------------------------------------------------------- helpers

// ffloor is floor(x) as an int; x must fit in an int.
priv fn ffloor(f32 x) : int {
    let i = int(x);
    f32(i) > x ? i - 1 : i
}

// fround rounds half away from zero, as OpenSimplex2's fastRound.
priv fn fround(f32 x) : int { x < 0.0 ? int(x - 0.5) : int(x + 0.5) }

// fade is Perlin's quintic 6t^5 - 15t^4 + 10t^3.
priv fn fade(f32 t) : f32 { t * t * t * (t * (t * 6.0 - 15.0) + 10.0) }

// grad2 is a dot product with one of eight directions, picked by h.
priv fn grad2(u8 h, f32 x, f32 y) : f32 {
    match h & 7 {
        0 => x + y,
        1 => -x + y,
        2 => x - y,
        3 => -x - y,
        4 => x,
        5 => -x,
        6 => y,
        _ => -y,
    }
}

// grad3 is improved Perlin's dot product with one of the twelve cube
// edge directions (four repeated), picked by h.
priv fn grad3(u8 h, f32 x, f32 y, f32 z) : f32 {
    let k = h & 15;
    let u = k < 8 ? x : y;
    let v = k < 4 ? y : (k == 12 || k == 14 ? x : z);
    ((k & 1) == 0 ? u : -u) + ((k & 2) == 0 ? v : -v)
}

priv fn latticeHash2(u64 seed, int x, int y) : u64 {
    let h = (seed ^ (u64.wrap(x) * PRIME_X) ^ (u64.wrap(y) * PRIME_Y)) * HASH_MUL;
    h ^ (h >> 29)
}

priv fn latticeHash3(u64 seed, int x, int y, int z) : u64 {
    let h = (seed ^ (u64.wrap(x) * PRIME_X) ^ (u64.wrap(y) * PRIME_Y) ^ (u64.wrap(z) * PRIME_Z)) * HASH_MUL;
    h ^ (h >> 29)
}

// cellMix finishes a cell hash; its bits become point offsets, so it
// mixes harder than the lattice hashes.
priv fn cellMix(u64 h0) : u64 {
    var h = h0 * HASH_MUL;
    h = h ^ (h >> 29);
    h = (h ^ (h >> 32)) * 0xd6e8feb86659fd93;
    h ^ (h >> 32)
}

priv fn cellHash2(u64 seed, int x, int y) : u64 { cellMix(seed ^ (u64.wrap(x) * PRIME_X) ^ (u64.wrap(y) * PRIME_Y)) }

priv fn cellHash3(u64 seed, int x, int y, int z) : u64 {
    cellMix(seed ^ (u64.wrap(x) * PRIME_X) ^ (u64.wrap(y) * PRIME_Y) ^ (u64.wrap(z) * PRIME_Z))
}

// latticeValue maps a hash to [-1, 1].
priv fn latticeValue(u64 h) : f32 { f32(i32.wrap(h >> 32)) * (1.0 / 2147483648.0) }

priv fn valueSeeded(u64 seed, f32 x, f32 y) : f32 {
    let xi = ffloor(x);
    let yi = ffloor(y);
    let u = fade(x - f32(xi));
    let v = fade(y - f32(yi));
    let a = latticeValue(latticeHash2(seed, xi, yi));
    let b = latticeValue(latticeHash2(seed, xi + 1, yi));
    let c = latticeValue(latticeHash2(seed, xi, yi + 1));
    let d = latticeValue(latticeHash2(seed, xi + 1, yi + 1));
    let ab = a + u * (b - a);
    let cd = c + u * (d - c);
    ab + v * (cd - ab)
}

priv fn valueSeeded3(u64 seed, f32 x, f32 y, f32 z) : f32 {
    let xi = ffloor(x);
    let yi = ffloor(y);
    let zi = ffloor(z);
    let u = fade(x - f32(xi));
    let v = fade(y - f32(yi));
    let w = fade(z - f32(zi));
    let a0 = latticeValue(latticeHash3(seed, xi, yi, zi));
    let b0 = latticeValue(latticeHash3(seed, xi + 1, yi, zi));
    let c0 = latticeValue(latticeHash3(seed, xi, yi + 1, zi));
    let d0 = latticeValue(latticeHash3(seed, xi + 1, yi + 1, zi));
    let a1 = latticeValue(latticeHash3(seed, xi, yi, zi + 1));
    let b1 = latticeValue(latticeHash3(seed, xi + 1, yi, zi + 1));
    let c1 = latticeValue(latticeHash3(seed, xi, yi + 1, zi + 1));
    let d1 = latticeValue(latticeHash3(seed, xi + 1, yi + 1, zi + 1));
    let e0 = a0 + u * (b0 - a0);
    let f0 = c0 + u * (d0 - c0);
    let e1 = a1 + u * (b1 - a1);
    let f1 = c1 + u * (d1 - c1);
    let g0 = e0 + v * (f0 - e0);
    let g1 = e1 + v * (f1 - e1);
    g0 + w * (g1 - g0)
}
