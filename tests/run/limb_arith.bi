// core.mulHi, core.mulWide, core.addCarry and core.subBorrow against a
// reference written in 32-bit limbs (each product of two halves fits in
// a u64), on edge values, many pseudo-random inputs and a 256-bit
// schoolbook multiply. The optimizer folds the calls with constant
// arguments; @noinline keeps the others for the backend.

// Rng is splitmix64.
struct Rng {
    u64 s;

    fn next(ref self) : u64 {
        self.s += 0x9e3779b97f4a7c15;
        var z = self.s;
        z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
        z ^ (z >> 31)
    }
}

// refMul is the 128-bit product of a and b as (hi, lo), in 32-bit limbs.
fn refMul(u64 a, u64 b) : (u64, u64) {
    let a0 = a & 0xffffffff;
    let a1 = a >> 32;
    let b0 = b & 0xffffffff;
    let b1 = b >> 32;
    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let p11 = a1 * b1;
    let mid = (p00 >> 32) + (p01 & 0xffffffff) + (p10 & 0xffffffff);
    let lo = (mid << 32) | (p00 & 0xffffffff);
    let hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
    (hi, lo)
}

// refAdd is a + b + c with its carry out, in 32-bit limbs.
fn refAdd(u64 a, u64 b, u64 c) : (u64, u64) {
    let l = (a & 0xffffffff) + (b & 0xffffffff) + c;
    let h = (a >> 32) + (b >> 32) + (l >> 32);
    (((h & 0xffffffff) << 32) | (l & 0xffffffff), h >> 32)
}

// refSub is a - b - c with its borrow out, in 32-bit limbs.
fn refSub(u64 a, u64 b, u64 c) : (u64, u64) {
    let l = (a & 0xffffffff) - (b & 0xffffffff) - c;
    let lb = (l >> 32) & 1;
    let h = (a >> 32) - (b >> 32) - lb;
    (((h & 0xffffffff) << 32) | (l & 0xffffffff), (h >> 32) & 1)
}

@noinline
fn mulHi(u64 a, u64 b) : u64 { core.mulHi(a, b) }

@noinline
fn mulWide(u64 a, u64 b) : (u64, u64) { core.mulWide(a, b) }

@noinline
fn addCarry(u64 a, u64 b, u64 c) : (u64, u64) { core.addCarry(a, b, c) }

@noinline
fn subBorrow(u64 a, u64 b, u64 c) : (u64, u64) { core.subBorrow(a, b, c) }

// mulHiLive keeps values live across the multiply (on x86-64 it uses RAX
// and RDX, where c arrives under SysV).
@noinline
fn mulHiLive(u64 a, u64 b, u64 c) : u64 { core.mulHi(a, b) + c * 3 + (a ^ c) }

// check compares every operation on (a, b) with the reference and
// returns the number of mismatches, printing the first few.
fn check(u64 a, u64 b, ref int shown) : int {
    var bad = 0;
    let (rh, rl) = refMul(a, b);
    let (wh, wl) = mulWide(a, b);
    if mulHi(a, b) != rh || wh != rh || wl != rl || wl != a * b {
        bad += 1;
        if shown < 5 { print("mul {a} {b}: got {mulHi(a, b)} ({wh}, {wl}), want ({rh}, {rl})"); }
        shown += 1;
    }
    if mulHiLive(a, b, b ^ 0x5555) != rh + (b ^ 0x5555) * 3 + (a ^ (b ^ 0x5555)) {
        bad += 1;
        if shown < 5 { print("mulHiLive {a} {b}"); }
        shown += 1;
    }
    for c in [u64(0), u64(1)] {
        let (rs, rc) = refAdd(a, b, c);
        let (s, k) = addCarry(a, b, c);
        if s != rs || k != rc {
            bad += 1;
            if shown < 5 { print("add {a} {b} {c}: got ({s}, {k}), want ({rs}, {rc})"); }
            shown += 1;
        }
        let (rd, rb) = refSub(a, b, c);
        let (d, w) = subBorrow(a, b, c);
        if d != rd || w != rb {
            bad += 1;
            if shown < 5 { print("sub {a} {b} {c}: got ({d}, {w}), want ({rd}, {rb})"); }
            shown += 1;
        }
    }
    bad
}

// mul256 multiplies two 4-limb numbers into 8 limbs with mulWide and
// addCarry (product scanning would do as well; this is schoolbook).
fn mul256(view List<u64> x, view List<u64> y) : List<u64> {
    var z = List<u64>();
    for i in 0..8 { ref z.push(0); }
    for i in 0..4 {
        var carry = u64(0);
        for j in 0..4 {
            let (hi, lo) = core.mulWide(x[i], y[j]);
            let (s1, c1) = core.addCarry(z[i + j], lo, 0);
            let (s2, c2) = core.addCarry(s1, carry, 0);
            z[i + j] = s2;
            carry = hi + c1 + c2;
        }
        z[i + 4] = carry;
    }
    z
}

// mul256Ref is the same product in 32-bit limbs.
fn mul256Ref(view List<u64> x, view List<u64> y) : List<u64> {
    var a = List<u64>();
    var b = List<u64>();
    for i in 0..4 {
        ref a.push(x[i] & 0xffffffff);
        ref a.push(x[i] >> 32);
        ref b.push(y[i] & 0xffffffff);
        ref b.push(y[i] >> 32);
    }
    var z = List<u64>();
    for i in 0..16 { ref z.push(0); }
    for i in 0..8 {
        var carry = u64(0);
        for j in 0..8 {
            let t = a[i] * b[j] + z[i + j] + carry;
            z[i + j] = t & 0xffffffff;
            carry = t >> 32;
        }
        z[i + 8] = carry;
    }
    var out = List<u64>();
    for i in 0..8 { ref out.push(z[2 * i] | (z[2 * i + 1] << 32)); }
    out
}

fn main() {
    // folded at compile time
    print("{core.mulHi(0xffffffffffffffff, 0xffffffffffffffff)}");
    print("{core.mulHi(0x123456789abcdef0, 0xfedcba9876543210)}");
    print("{core.mulHi(0x100000000, 0x100000000)}");
    let (h, l) = core.mulWide(0xffffffffffffffff, 2);
    print("{h} {l}");
    let (s, c) = core.addCarry(0xffffffffffffffff, 1, 1);
    print("{s} {c}");
    let (d, b) = core.subBorrow(0, 1, 1);
    print("{d} {b}");

    let edges = [u64(0), 1, 2, 3, 0x7fffffff, 0x80000000, 0xffffffff, 0x100000000, 0x100000001,
        0x7fffffffffffffff, 0x8000000000000000, 0xfffffffffffffffe, 0xffffffffffffffff, 0x123456789abcdef0];
    var shown = 0;
    var bad = 0;
    for a in edges {
        for x in edges { bad += check(a, x, ref shown); }
    }
    print("edges: {14 * 14} pairs, {bad} wrong");

    var rng = Rng { s: 78 };
    bad = 0;
    var sum = u64(0);
    let n = 200000;
    for i in 0..n {
        var a = ref rng.next();
        var x = ref rng.next();
        // short operands too, where carries are rare
        if i % 4 == 1 { a = a >> 40; }
        if i % 8 == 3 { x = x >> 33; }
        bad += check(a, x, ref shown);
        sum += mulHi(a, x);
    }
    print("random: {n} pairs, {bad} wrong, sum of high halves {sum}");

    bad = 0;
    for i in 0..2000 {
        var x = List<u64>();
        var y = List<u64>();
        for k in 0..4 {
            ref x.push(ref rng.next());
            ref y.push(i % 3 == 0 ? 0xffffffffffffffff : ref rng.next());
        }
        let z = mul256(x, y);
        let w = mul256Ref(x, y);
        for k in 0..8 {
            if z[k] != w[k] { bad += 1; }
        }
    }
    print("256-bit products: 2000, {bad} wrong limbs");
}
