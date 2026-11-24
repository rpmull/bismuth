// str.bytes copies with one memcpy, json.Pull.feed appends a chunk in one
// copy, and Chan.send / Sender.send / trySend hand their value on without
// copying it. Each must still give the same bytes and values as before.

import std.encoding.json;

// pullAll feeds pieces one at a time, taking the tokens each completes,
// so feed both appends and moves the unread rest down.
fn pullAll(view List<List<u8>> pieces) : str {
    var p = json.Pull.new();
    var out = StrBuf.new();
    var i = 0;
    loop {
        if i < pieces.len() {
            ref p.feed(pieces[i]);
        } else {
            ref p.finish();
        }
        i += 1;
        var more = true;
        while more {
            match ref p.next() {
                Ok(t) => match t {
                    NeedMore => { more = false; },
                    End => { return out.str().trimEnd(); },
                    _ => ref out.write("{t} "),
                },
                Err(e) => {
                    ref out.write("error {e}");
                    return out.str();
                },
            }
        }
        if i > pieces.len() { return out.str(); }
    }
}

fn main() {
    // str.bytes
    print("{"".bytes()} {"".bytes().len()}");
    print("{"abc".bytes()}");
    let u = "h\u{e9}llo \u{1f600}";
    let ub = u.bytes();
    print("{ub.len()} {ub}");
    var b = u.bytes();
    ref b.push(33);
    print("{b.len()} {ub.len()}");
    let long = "0123456789".repeat(10000);
    let lb = long.bytes();
    var same = lb.len() == long.len();
    for i in 0..lb.len() { if lb[i] != long.byteAt(i) { same = false; } }
    print("long {lb.len()} {same}");

    // json.Pull.feed in pieces of every size gives the same tokens
    let doc = "\{\"a\": [1, 2.5, \"x\\\"y\", true, null], \"b\": \{\"c\": -3\}\}";
    let whole = pullAll([doc.bytes()]);
    print(whole);
    var allSame = true;
    for size in 1..12 {
        var pieces = List<List<u8>>();
        var at = 0;
        let db = doc.bytes();
        while at < db.len() {
            let end = min(at + size, db.len());
            ref pieces.push(db.asSlice().sub(at, end).toList());
            at = end;
        }
        if pullAll(pieces) != whole { allSame = false; print("differs at piece size {size}"); }
    }
    print("pieces same: {allSame}");

    // Chan.send, Sender.send and trySend move the list in, intact
    let ch = Chan<List<u8>>(2);
    var List<u8> big = List<u8>.withCapacity(1000000);
    for i in 0..1000000 { ref big.push(u8.wrap(i * 7)); }
    print("send {ch.send(big)}");
    let s = ch.sender();
    var List<u8> two = [1, 2, 3];
    print("sender send {s.send(two)}");
    var List<u8> three = [4];
    print("trySend full {ch.trySend(three)}");
    let got = ch.recv() ?? List<u8>();
    var ok = got.len() == 1000000;
    for i in 0..got.len() { if got[i] != u8.wrap(i * 7) { ok = false; } }
    print("recv {got.len()} {ok}");
    print("recv {ch.recv() ?? List<u8>()}");
    let strs = Chan<str>(1);
    let msg = "moved {got.len()}";
    print("str send {strs.trySend(msg)} {strs.recv() ?? "-"}");
}
