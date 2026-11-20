// The complete program of wiki/JSON.md: keep the two in step, so the
// page's code is known to run as printed.
import std.encoding.json;

struct Settings {
    str       player;
    int       volume = 80;
    bool      fullscreen = false;
    List<str> recent = List<str>();
    str?      lastLevel;
}

fn main() {
    // walking a document
    let scene = json.parse("\{\"asset\": \{\"version\": \"2.0\"\}, \"nodes\": [\{\"name\": \"root\", \"children\": [1, 2]\}, \{\"name\": \"wheel\", \"mesh\": 0, \"translation\": [1, 0, -0.5]\}, \{\"name\": \"light\"\}], \"meshes\": [\{\"name\": \"tire\"\}]\}").expect("scene");
    print("glTF {scene["asset"]["version"].str() ?? "?"}, {scene["nodes"].len()} nodes");
    for node in scene["nodes"] {
        let name = node["name"].str() ?? "unnamed";
        let mesh = node["mesh"].int();
        if mesh != null {
            print("{name}: mesh {scene["meshes"][mesh]["name"].str() ?? "?"} at x {node["translation"][0].float() ?? 0.0}");
        } else {
            print("{name}: {node["children"].len()} children");
        }
    }
    match json.parse("\{\"a\": [1, 2,]\}") {
        Ok(v) => print("parsed"),
        Err(e) => print("error at {e.message()}"),
    }

    // structs to JSON and back
    var s = Settings { player: "ryan", recent: ["forest", "caves"], lastLevel: "caves" };
    s.volume = 65;
    let text = json.encode(s);
    print(text);
    let back = json.decode<Settings>(text).expect("settings");
    print("{back.player} {back.volume} {back.recent.len} {back.lastLevel ?? "none"}");
    let old = json.decode<Settings>("\{\"player\": \"alex\"\}").expect("old");
    print("{old.player} {old.volume} {old.fullscreen} {old.recent.len} {old.lastLevel ?? "none"}");
    match json.decode<Settings>("\{\"player\": \"sam\", \"volume\": \"loud\"\}") {
        Ok(v) => print("?"),
        Err(e) => print("error at {e.message()}"),
    }
    print(json.encodePretty(old));
}
