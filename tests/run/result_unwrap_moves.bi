// unwrapping a result moves its value (#837): expect, unwrap, or, orElse,
// ok, a match arm that is only its binding, and ?? on a temporary keep the
// list's buffer (the same data pointer) instead of copying it; a result
// still read afterwards is copied and keeps its value.
struct Image { List<u8> bytes; int entry; }

fn res(int n, ref int addr) : Image ! str {
    var List<u8> b = [];
    for i in 0..n { ref b.push(u8(i % 251)); }
    addr = unsafe { core.bitcast<int>(b.data()) };
    Image { bytes: b, entry: n }
}
fn fail() : Image ! str { return "no image"; }
fn empty() : Image { Image { bytes: List<u8>(), entry: 0 } }
fn same(view Image im, int addr) : bool { unsafe { core.bitcast<int>(im.bytes.data()) == addr } }
fn take(Image ! str r) : Image {
    match r {
        Ok(v) => v,
        Err(e) => empty(),
    }
}
fn maybe(int n, ref int addr) : Image? { res(n, ref addr).ok() }

fn main() {
    var addr = 0;
    let a = res(64, ref addr).expect("a");
    print("expect {same(a, addr)} {a.bytes.len()}");
    let b = res(64, ref addr).unwrap();
    print("unwrap {same(b, addr)}");
    let c = res(64, ref addr).or(empty());
    print("or {same(c, addr)}");
    let d = res(64, ref addr).orElse(e => empty());
    print("orElse {same(d, addr)}");
    let e = res(64, ref addr).ok() ?? empty();
    print("ok ?? {same(e, addr)}");
    let f = match res(64, ref addr) {
        Ok(v) => v,
        Err(x) => empty(),
    };
    print("match temp {same(f, addr)}");
    let r = res(64, ref addr);
    let g = match r {
        Ok(v) => v,
        Err(x) => empty(),
    };
    print("match last use {same(g, addr)}");
    let h = take(res(64, ref addr));
    print("parameter {same(h, addr)}");
    let i = maybe(64, ref addr) ?? empty();
    print("?? temp {same(i, addr)} {i.entry}");

    // still read afterwards: a copy, and the original keeps its value
    let kept = res(8, ref addr);
    let k = kept.expect("k");
    print("copied {!same(k, addr)} {same(kept.expect("again"), addr)} {kept.isOk()}");
    let m = match kept {
        Ok(v) => v.bytes.len(),
        Err(x) => 0,
    };
    print("kept {m} {kept.unwrap().bytes}");

    // a nullable: matched whole, or ?? on a local at its last use
    let j = match maybe(64, ref addr) {
        null => empty(),
        v => v,
    };
    print("match nullable {same(j, addr)}");
    let mb = maybe(64, ref addr);
    let l = mb ?? empty();
    print("?? last use {same(l, addr)}");
    let mk2 = maybe(8, ref addr);
    let l2 = mk2 ?? empty();
    let j2 = match mk2 {
        null => empty(),
        v => v,
    };
    print("?? kept {!same(l2, addr)} {!same(j2, addr)} {mk2?.entry ?? 0} {same(mk2 ?? empty(), addr)}");

    // errors
    print("{fail().err() ?? "-"} {fail().or(empty()).entry} {fail().ok() == null} {take(fail()).entry}");
    var mp = Map<str, List<int>>();
    let List<int> li = [1, 2, 3];
    ref mp.set("a", li);
    let got = mp.get("a") ?? List<int>();
    print("{got} {mp.get("a")} {mp.get("b") ?? [9]}");
}
