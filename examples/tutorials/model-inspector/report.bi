// report.bi: text for people and JSON for programs. Every function takes
// data and returns a str; main decides where it goes.

import std.gfx.model;
import std.encoding.json;
import summary;
import checks;

fn text(view summary.Summary s) : str {
    var b = StrBuf.new();
    ref b.write("{s.file} ({s.format})\n");
    ref b.write("  {s.nodes} nodes, {s.meshes.len()} meshes, {s.materials} materials, {s.textures} embedded textures, {s.animations} animations\n");
    ref b.write("  {s.vertices} vertices, {s.faces} faces, {s.triangles} triangles\n");
    ref b.write("  bounds {s.min:.2} to {s.max:.2}\n");
    ref b.write("\n  {"mesh":<12} {"material":<10} {"verts":>6} {"faces":>6} {"tris":>6}  normals  uvs\n");
    for m in s.meshes {
        let normals = m.normals ? "yes" : "no";
        ref b.write("  {m.name:<12} {m.material:<10} {m.vertices:>6} {m.faces:>6} {m.triangles:>6}  {normals:<7}  {m.uvSets}\n");
    }
    b.str()
}

// tree draws the node hierarchy, children indented under their parent.
fn tree(view model.Scene s) : str {
    var b = StrBuf.new();
    if s.nodes.len > 0 { node(s, 0, 1, ref b); }
    b.str()
}

fn node(view model.Scene s, int i, int depth, ref StrBuf b) {
    let n = s.nodes[i];
    ref b.write("  ".repeat(depth));
    ref b.write(n.name.isEmpty() ? "(unnamed)" : n.name);
    for mi in n.meshes { ref b.write("  [mesh {s.meshes[mi].name}]"); }
    ref b.write("\n");
    for c in n.children { node(s, c, depth + 1, ref b); }
}

fn findings(view List<checks.Finding> found) : str {
    if found.isEmpty() { return "  no findings\n"; }
    var b = StrBuf.new();
    for f in found {
        let level = match checks.severity(f) {
            Note => "note",
            Warning => "warning",
            Problem => "problem",
        };
        ref b.write("  {level:<8} {checks.describe(f)}\n");
    }
    b.str()
}

// JsonReport is the shape of --json output: a struct, so json.encode
// writes it with no code of ours.
struct JsonReport {
    summary.Summary summary;
    List<str> findings;
}

fn jsonText(view summary.Summary s, view List<checks.Finding> found) : str {
    json.encodePretty(JsonReport { summary: s, findings: found.map(f => checks.describe(f)) })
}
