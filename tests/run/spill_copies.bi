// Many variables live around a loop whose body is a match on a state:
// most are spilled, and the phi copies between their slots must keep
// every value (spill slots joined by copies share one slot).

fn run(int n) : int {
    var int x0 = 1;
    var int x1 = 4;
    var int x2 = 7;
    var int x3 = 10;
    var int x4 = 13;
    var int x5 = 16;
    var int x6 = 19;
    var int x7 = 22;
    var int x8 = 25;
    var int x9 = 28;
    var int x10 = 31;
    var int x11 = 34;
    var int x12 = 37;
    var int x13 = 40;
    var int x14 = 43;
    var int x15 = 46;
    var int x16 = 49;
    var int x17 = 52;
    var int x18 = 55;
    var int x19 = 58;
    var int x20 = 61;
    var int x21 = 64;
    var int x22 = 67;
    var int x23 = 70;
    var int x24 = 73;
    var int x25 = 76;
    var int x26 = 79;
    var int x27 = 82;
    var int x28 = 85;
    var int x29 = 88;
    var int x30 = 91;
    var int x31 = 94;
    var int x32 = 97;
    var int x33 = 100;
    var int x34 = 103;
    var int x35 = 106;
    var int x36 = 109;
    var int x37 = 112;
    var int x38 = 115;
    var int x39 = 118;
    var int st = 0;
    var int k = 0;
    loop {
        k += 1;
        if k > n { break; }
        match st {
            0 => { x22 = (x22 + x21 * 74) % 1000003; x32 = x32 ^ x22; st = (x22 + x32) % 24; continue; },
            1 => { x38 = (x38 + x30 * 72) % 1000003; x39 = x39 ^ x38; st = (x38 + x39) % 24; continue; },
            2 => { x37 = (x37 + x39 * 91) % 1000003; x2 = x2 ^ x37; st = (x37 + x2) % 24; continue; },
            3 => { x34 = (x34 + x17 * 3) % 1000003; x13 = x13 ^ x34; st = (x34 + x13) % 24; continue; },
            4 => { x18 = (x18 + x17 * 82) % 1000003; x32 = x32 ^ x18; st = (x18 + x32) % 24; continue; },
            5 => { x3 = (x3 + x17 * 91) % 1000003; x23 = x23 ^ x3; st = (x3 + x23) % 24; continue; },
            6 => { x28 = (x28 + x2 * 51) % 1000003; x15 = x15 ^ x28; st = (x28 + x15) % 24; continue; },
            7 => { x37 = (x37 + x0 * 5) % 1000003; x30 = x30 ^ x37; st = (x37 + x30) % 24; continue; },
            8 => { x2 = (x2 + x31 * 87) % 1000003; x0 = x0 ^ x2; st = (x2 + x0) % 24; continue; },
            9 => { x10 = (x10 + x12 * 85) % 1000003; x2 = x2 ^ x10; st = (x10 + x2) % 24; continue; },
            10 => { x9 = (x9 + x33 * 13) % 1000003; x26 = x26 ^ x9; st = (x9 + x26) % 24; continue; },
            11 => { x16 = (x16 + x10 * 36) % 1000003; x12 = x12 ^ x16; st = (x16 + x12) % 24; continue; },
            12 => { x25 = (x25 + x29 * 90) % 1000003; x5 = x5 ^ x25; st = (x25 + x5) % 24; continue; },
            13 => { x15 = (x15 + x9 * 95) % 1000003; x30 = x30 ^ x15; st = (x15 + x30) % 24; continue; },
            14 => { x35 = (x35 + x30 * 62) % 1000003; x32 = x32 ^ x35; st = (x35 + x32) % 24; continue; },
            15 => { x38 = (x38 + x37 * 18) % 1000003; x12 = x12 ^ x38; st = (x38 + x12) % 24; continue; },
            16 => { x35 = (x35 + x38 * 32) % 1000003; x11 = x11 ^ x35; st = (x35 + x11) % 24; continue; },
            17 => { x13 = (x13 + x39 * 35) % 1000003; x16 = x16 ^ x13; st = (x13 + x16) % 24; continue; },
            18 => { x2 = (x2 + x21 * 65) % 1000003; x37 = x37 ^ x2; st = (x2 + x37) % 24; continue; },
            19 => { x31 = (x31 + x13 * 19) % 1000003; x24 = x24 ^ x31; st = (x31 + x24) % 24; continue; },
            20 => { x28 = (x28 + x14 * 39) % 1000003; x20 = x20 ^ x28; st = (x28 + x20) % 24; continue; },
            21 => { x39 = (x39 + x1 * 5) % 1000003; x20 = x20 ^ x39; st = (x39 + x20) % 24; continue; },
            22 => { x34 = (x34 + x16 * 25) % 1000003; x27 = x27 ^ x34; st = (x34 + x27) % 24; continue; },
            23 => { x32 = (x32 + x35 * 38) % 1000003; x18 = x18 ^ x32; st = (x32 + x18) % 24; continue; },
            _ => { break; },
        }
    }
    var int h = 0;
    h = (h * 31 + x0) % 1000000007;
    h = (h * 31 + x1) % 1000000007;
    h = (h * 31 + x2) % 1000000007;
    h = (h * 31 + x3) % 1000000007;
    h = (h * 31 + x4) % 1000000007;
    h = (h * 31 + x5) % 1000000007;
    h = (h * 31 + x6) % 1000000007;
    h = (h * 31 + x7) % 1000000007;
    h = (h * 31 + x8) % 1000000007;
    h = (h * 31 + x9) % 1000000007;
    h = (h * 31 + x10) % 1000000007;
    h = (h * 31 + x11) % 1000000007;
    h = (h * 31 + x12) % 1000000007;
    h = (h * 31 + x13) % 1000000007;
    h = (h * 31 + x14) % 1000000007;
    h = (h * 31 + x15) % 1000000007;
    h = (h * 31 + x16) % 1000000007;
    h = (h * 31 + x17) % 1000000007;
    h = (h * 31 + x18) % 1000000007;
    h = (h * 31 + x19) % 1000000007;
    h = (h * 31 + x20) % 1000000007;
    h = (h * 31 + x21) % 1000000007;
    h = (h * 31 + x22) % 1000000007;
    h = (h * 31 + x23) % 1000000007;
    h = (h * 31 + x24) % 1000000007;
    h = (h * 31 + x25) % 1000000007;
    h = (h * 31 + x26) % 1000000007;
    h = (h * 31 + x27) % 1000000007;
    h = (h * 31 + x28) % 1000000007;
    h = (h * 31 + x29) % 1000000007;
    h = (h * 31 + x30) % 1000000007;
    h = (h * 31 + x31) % 1000000007;
    h = (h * 31 + x32) % 1000000007;
    h = (h * 31 + x33) % 1000000007;
    h = (h * 31 + x34) % 1000000007;
    h = (h * 31 + x35) % 1000000007;
    h = (h * 31 + x36) % 1000000007;
    h = (h * 31 + x37) % 1000000007;
    h = (h * 31 + x38) % 1000000007;
    h = (h * 31 + x39) % 1000000007;
    h
}

fn main() {
    print("{run(100000)} {run(7)}");
}
