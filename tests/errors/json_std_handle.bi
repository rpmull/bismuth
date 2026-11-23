// error: Window cannot be serialized: it is a std handle with private state, not plain data
// error: StrBuf cannot be serialized: it is a std handle with private state, not plain data
import std.encoding.json;
import std.webview;

struct HasWindow {
    str name;
    webview.Window w;
}

fn main() {
    let b = StrBuf.new();
    print(json.encode(b));
    let h = json.decode<HasWindow>("\{\}").expect("never");
    print(h.name);
}
