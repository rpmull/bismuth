// A T? ! E result whose value is null: `return null`, a null T? variable,
// and both through `?` and match.

struct Status {
    int? code;
    int? signal;
}

enum Fail { Bad }

fn find(int x) : Status? ! Fail {
    if x < 0 { return Fail.Bad; }
    if x == 0 { return null; }
    if x == 1 {
        let Status? none = null;
        return none;
    }
    Status { code: x, signal: null }
}

fn count(int x) : int? ! Fail {
    if x == 0 { return null; }
    x * 2
}

fn viaTry(int x) : str ! Fail {
    let s = find(x)?;
    if s == null { return "none"; }
    "code {s.code ?? -1}"
}

fn main() {
    for x in [-1, 0, 1, 2] {
        match find(x) {
            Ok(v) => print("find({x}): null {v == null}, {v?.code ?? -1}"),
            Err(e) => print("find({x}): {e}"),
        }
    }
    print("{find(0)} {find(1)} {find(5)}");
    print("{count(0)} {count(4)}");
    print("{viaTry(0)} {viaTry(1)} {viaTry(7)}");
}
