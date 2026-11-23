// json.encode and json.decode<T> on types declared in std: a struct of
// public fields (webview.Geometry, webview.Color, single.Message) serializes
// as a user struct does, field defaults fill missing members, std enums
// (time.Weekday, a std error enum with data) round-trip, and std structs
// nest inside user ones, in a List and in a Map.
import std.desktop.single;
import std.encoding.json;
import std.time;
import std.webview;

struct Saved {
    str label;
    webview.Geometry place;
    time.Weekday day;
    List<webview.Color> colors;
    Map<str, webview.Geometry> others;
}

fn main() {
    // a std struct, written field by field in declaration order
    let g = webview.Geometry { x: 40, y: -30, width: 640, height: 480, maximized: true };
    let text = json.encode(g);
    print(text);
    let back = json.decode<webview.Geometry>(text).expect("decode a Geometry");
    assert(back == g, "Geometry round-trips: {back}");

    // a missing member takes the field's default (maximized = false)
    let partial = json.decode<webview.Geometry>("\{\"x\":1,\"y\":2,\"width\":3,\"height\":4\}").expect("decode without maximized");
    print("defaulted: {partial.maximized}");

    // a std enum, and one with data
    let day = time.Weekday.Friday;
    print(json.encode(day));
    assert(json.decode<time.Weekday>(json.encode(day)).expect("decode a Weekday") == day, "Weekday round-trips");
    let err = single.SingleError.BadAppId("../x");
    print(json.encode(err));
    match json.decode<single.SingleError>(json.encode(err)).expect("decode a SingleError") {
        BadAppId(id) => print("error back: BadAppId {id}"),
        _ => assert(false, "the wrong variant"),
    }

    // a std struct holding a List
    let m = single.Message { args: ["app", "--open", "a b.txt"], cwd: "/home/u" };
    print(json.encode(m));
    let mBack = json.decode<single.Message>(json.encode(m)).expect("decode a Message");
    assert(mBack.args == m.args && mBack.cwd == m.cwd, "Message round-trips");

    // std structs and enums inside a user struct
    var others = Map<str, webview.Geometry>();
    ref others.set("tools", webview.Geometry { x: 0, y: 0, width: 200, height: 100 });
    let s = Saved {
        label: "main",
        place: g,
        day: .Sunday,
        colors: [webview.Color { r: 16, g: 32, b: 48 }],
        others: others,
    };
    let sText = json.encode(s);
    print(sText);
    let sBack = json.decode<Saved>(sText).expect("decode Saved");
    assert(sBack == s, "Saved round-trips: {sBack}");
    print("round trips: ok");
}
