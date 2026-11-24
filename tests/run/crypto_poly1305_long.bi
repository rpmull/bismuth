// Poly1305 on long messages, where std.crypto runs four blocks at a time
// in AVX2 registers (x86-64 with AVX2; the interpreter's CPU has it):
// tags against Python's cryptography (OpenSSL) for patterned messages
// from 576 bytes (the four-block code's shortest run) to 64 KiB, and for
// the worst case of the 26-bit limbs' bounds, every byte of the message
// and of r 0xff. Then the same messages fed in pieces of awkward sizes,
// which start the four-block code with an accumulator already holding
// blocks. Everything runs with the AVX2 code on and off
// (crypto.useAvx2), which must agree.
import std.crypto;

fn pattern(int n, int seed) : List<u8> {
    var out = List<u8>();
    var x = seed;
    for i in 0..n {
        x = (x * 1103515245 + 12345) % 2147483648;
        ref out.push(u8.wrap((x >> 16) & 255));
    }
    out
}

fn ones(int n) : List<u8> {
    var out = List<u8>();
    for i in 0..n { ref out.push(255); }
    out
}

struct Case {
    str name;
    List<u8> key;
    List<u8> msg;
}

fn cases() : List<Case> {
    var List<Case> cs = [];
    for n in [576, 577, 1000, 1024, 1039, 4096, 65549] { ref cs.push(Case { name: "pattern {n}", key: pattern(32, n), msg: pattern(n, n + 1) }); }
    for n in [576, 1039, 8192] { ref cs.push(Case { name: "ones {n}", key: ones(32), msg: ones(n) }); }
    for n in [640, 4111] { ref cs.push(Case { name: "ones-msg {n}", key: pattern(32, 7), msg: ones(n) }); }
    cs
}

// pieces feeds msg to a Poly1305 in pieces of the sizes in turn.
fn pieces(view List<u8> key, view List<u8> msg) : List<u8> ! crypto.CryptoError {
    let sizes = [17, 600, 3, 1000, 16, 590, 4096, 1];
    var m = crypto.Poly1305.new(key)?;
    var at = 0;
    var k = 0;
    while at < msg.len() {
        let n = min(sizes[k % sizes.len], msg.len() - at);
        ref m.update(msg.asSlice().sub(at, at + n).toList());
        at += n;
        k += 1;
    }
    m.finish()
}

fn run(bool wide) : List<str> ! crypto.CryptoError unsafe {
    crypto.useAvx2(wide);
    var List<str> out = [];
    for c in cases() {
        let tag = crypto.poly1305(c.key, c.msg)?;
        let p = pieces(c.key, c.msg)?;
        ref out.push("{c.name} {tag:hex} pieces agree {p == tag}");
    }
    out
}

fn main() : void ! crypto.CryptoError {
    let scalar = run(false)?;
    let wide = run(true)?;
    for l in wide { print(l); }
    print("the 64-bit limbs agree {scalar == wide}");
}
