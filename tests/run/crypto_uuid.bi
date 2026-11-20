// Secure random bytes from the OS and UUIDs: v4's and v7's version and
// variant bits, v7's clock and ordering, parse and format in every
// accepted form, and the errors. Prints only what doesn't vary by run.
import std.crypto;
import std.time;
import std.uuid;

fn main() : void ! crypto.CryptoError {
    let a = crypto.randomBytes(32)?;
    let b = crypto.randomBytes(32)?;
    let none = crypto.randomBytes(0)?;
    let big = crypto.randomBytes(100000)?;
    print("lengths {a.len} {b.len} {none.len} {big.len}");
    print("differ {!crypto.constantTimeEqual(a, b)} nonzero {a.any(x => x != 0)}");
    var buf = List<u8>();
    for i in 0..64 { ref buf.push(0); }
    crypto.randomFill(ref buf)?;
    print("filled {buf.len} nonzero {buf.any(x => x != 0)}");
    var inRange = true;
    var List<bool> seen = [false, false, false, false, false, false];
    for i in 0..2000 {
        let r = crypto.randomRange(1, 6)?;
        if r < 1 || r > 6 { inRange = false; } else { seen[r - 1] = true; }
    }
    print("dice in range {inRange}, all six seen {seen.all(x => x)}");
    print("full range {crypto.randomRange(int.min, int.max).isOk()} one {crypto.randomRange(5, 5)?} bad {crypto.randomRange(2, 1).err()}");
    let u = crypto.randomU64()?;
    print("u64s differ {u != crypto.randomU64()?}");
    print("negative length {crypto.randomBytes(-1).err()}");

    let v4 = uuid.v4();
    print("v4 version {v4.version()} variant {v4.bytes()[8] >> 6} length {v4.str().len()} millis {v4.unixMillis()}");
    var same = 0;
    for i in 0..1000 {
        if uuid.v4() == v4 { same += 1; }
    }
    print("v4 repeats {same}");

    let before = time.unixMillis();
    let first = uuid.v7();
    var prev = first;
    var ordered = true;
    for i in 0..5000 {
        let next = uuid.v7();
        if !(prev < next) || prev.str() >= next.str() { ordered = false; }
        prev = next;
    }
    let after = time.unixMillis();
    let ms = first.unixMillis() ?? 0;
    print("v7 version {first.version()} variant {first.bytes()[8] >> 6} clock ok {ms >= before && ms <= after + 1000} ordered {ordered}");

    let text = "f81d4fae-7dec-11d0-a765-00a0c91e6bf6";
    let id = uuid.parse(text).expect("rfc example");
    print("{id} {id:X} version {id.version()}");
    let forms = ["F81D4FAE-7DEC-11D0-A765-00A0C91E6BF6", r"{f81d4fae-7dec-11d0-a765-00a0c91e6bf6}", "urn:uuid:f81d4fae-7dec-11d0-a765-00a0c91e6bf6", "f81d4fae7dec11d0a76500a0c91e6bf6"];
    for f in forms { print("{f} -> {uuid.parse(f).expect("form") == id}"); }
    for bad in ["", "f81d4fae-7dec-11d0-a765-00a0c91e6bf", "f81d4fae-7dec-11d0-a765_00a0c91e6bf6", "g81d4fae-7dec-11d0-a765-00a0c91e6bf6", "f81d4fae7-dec-11d0-a765-00a0c91e6bf6"] {
        print("bad [{bad}] {uuid.parse(bad).isErr()}");
    }
    let back = uuid.Uuid.fromBytes(id.bytes()).expect("16 bytes");
    print("bytes round trip {back == id} {back.bytes():hex} short {uuid.Uuid.fromBytes(a.asSlice().sub(0, 15).toList()).err()}");
    print("nil {uuid.nil()} {uuid.nil().isNil()} max {uuid.max()} {uuid.max().isNil()} {uuid.nil() < uuid.max()}");
    print("v7 round trip {uuid.parse(first.str()).expect("own") == first} {uuid.parse(v4.str()).expect("own") == v4}");
    var m = Map<uuid.Uuid, int>();
    ref m.set(id, 1);
    ref m.set(v4, 2);
    print("map {m.get(back)} {m.len()}");
}
