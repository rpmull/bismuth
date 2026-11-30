// str? is one str (24 bytes) with no flag: null is the all-zero value,
// told apart by a null data pointer, which a live str never has (an empty
// one points at an empty literal). Every nullable operation must behave as
// with a flag, and "" is a present value, not null (#399).
import std.encoding.json;

struct Person {
    str name;
    str? nick = null;
    int age = 0;
}

struct Bare {
    int id;
    str? note;
    str label;
    (str, str?) pair;
    [3]str words;
}

enum Tag { Named(str n), Plain }

distinct type Label = str;

fn wipe(ref str s) {
    var str z;
    s = z;
}

fn describe(str? s) : str {
    match s {
        null => "null",
        "" => "empty",
        "hi" => "greeting",
        x => "other {x}",
    }
}

fn firstLong(view List<str> xs) : str? {
    for x in xs {
        if x.len() > 3 { return x; }
    }
    null
}

fn main() {
    comptime assert sizeof(str?) == 24;
    comptime assert sizeof(Label?) == 24;
    print("sizes: str {sizeof(str)} str? {sizeof(str?)} Label? {sizeof(Label?)} Person {sizeof(Person)} (str, str?) {sizeof((str, str?))}");

    // null and present round trips; "" is present
    var str? a = null;
    let str? e = "";
    let str? h = "hi";
    print("a null {a == null}, e null {e == null}, h null {h == null}");
    print("{describe(a)} {describe(e)} {describe(h)} {describe("bye")}");
    print("len via ?.: {a?.len() ?? -1} {e?.len() ?? -1} {h?.len() ?? -1}");
    print("??: [{a ?? "dflt"}] [{e ?? "dflt"}] [{h ?? "dflt"}]");
    print("format: {a} {e:?} {h} {h:?}");
    a = "now set";
    if a != null { print("narrowed: {a.toUpper()} {a.len()}"); }
    a = null;
    print("cleared: {a == null}");
    let str? e2 = "";
    let str? h2 = "hi";
    print("eq: {e == e2} {h == h2} {h == e} {a == e} {a == null} {e != null}");

    // built strings: sub, StrBuf, interpolation, split all give present values
    let src = "hello world";
    let str? s0 = src.sub(3, 3);
    let str? s1 = src.sub(0, 5);
    var b = StrBuf.new();
    let str? s2 = ref b.take();
    let str? s3 = b.str();
    let empty = "";
    let str? s4 = "{empty}";
    print("built: {s0 == null} {s1 ?? "-"} {s2 == null} {s3 == null} {s4 == null} {s4?.len() ?? -1}");
    print("find: {firstLong(["a", "bb"]) ?? "none"} {firstLong(["a", "longer"]) ?? "none"}");

    // a declaration without an initializer holds "" in every str
    var Bare bare;
    print("bare: note null {bare.note == null}, label [{bare.label}], pair.1 null {bare.pair.1 == null}, words {bare.words}");
    let str? fromLabel = bare.label;
    let str? fromWord = bare.words[2];
    print("zeroed str wraps present: {fromLabel != null} {fromWord != null} {describe(bare.label)}");
    var Tag tag;
    match tag {
        Named(n) => {
            let str? o = n;
            print("tag {tag} present {o != null}");
        },
        Plain => print("plain"),
    }
    unsafe { print("cstr of a zeroed str is not null: {!mem.isNull(bare.label.cstr())}"); }

    // writing a declared-empty str through a narrowed str? keeps it present
    var str? kept = "x";
    if kept != null { wipe(ref kept); }
    print("kept after wipe: {kept != null} [{kept ?? "-"}]");

    // a str from zeroed memory made by unsafe code wraps as "", not null
    unsafe {
        let p = mem.allocZeroed<str>(1);
        let str? z = mem.read(p, 0);
        print("allocZeroed str wraps present: {z != null} [{z ?? "-"}]");
        mem.free(p);
    }

    // str? in structs, lists and maps
    var List<Person> people = [
        Person { name: "ann", nick: "a" },
        Person { name: "bob" },
        Person { name: "cy", nick: "" },
    ];
    for p in people { print("{p.name}: {p.nick ?? "(none)"} null {p.nick == null}"); }
    print("people {people}");
    var List<str?> xs = ["one", null, "", "two"];
    ref xs.push(null);
    var nulls = 0;
    for x in xs { if x == null { nulls += 1; } }
    let copies = xs.clone();
    print("list {xs} nulls {nulls} copy eq {copies == xs} popped {ref xs.pop()}");
    var m = Map<str, str?>();
    ref m.set("a", "alpha");
    ref m.set("n", null);
    ref m.set("e", "");
    print("map get a {m.get("a")} n {m.get("n")} e {m.get("e")} missing {m.get("zz")}");
    var keyed = Map<str?, int>();
    ref keyed.set(null, 1);
    ref keyed.set("", 2);
    ref keyed.set("k", 3);
    print("nullable keys: {keyed.get(null) ?? 0} {keyed.get("") ?? 0} {keyed.get("k") ?? 0} len {keyed.len()}");

    // JSON keeps null, "" and text apart
    let text = json.encode(people);
    print("json {text}");
    let back = json.decode<List<Person>>(text).expect("decode");
    print("json round trip equal {back == people}, nulls {back.countWhere(p => p.nick == null)}");
    let partial = json.decode<Person>("\{\"name\": \"dee\"\}").expect("partial");
    print("missing nick is null {partial.nick == null}");

    // the binary encoding keeps its flag byte
    var wire = StrBuf.new();
    for p in people { core.encode(p, ref wire); }
    var pos = 0;
    var round = List<Person>();
    for i in 0..people.len() {
        ref round.push(core.decode<Person>(wire.rawData(), wire.len, ref pos).expect("wire"));
    }
    print("wire round trip equal {round == people}");
}
