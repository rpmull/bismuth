// checks_test.bi: a scene built in code, checked with a fake file system.
// Run it with `bic run checks_test.bi`.

import std.gfx.model;
import checks;

fn main() {
    var s = model.Scene.new();
    var m = model.Mesh { name: "tri" };
    ref m.positions.push(vec3(0, 0, 0));
    ref m.positions.push(vec3(1, 0, 0));
    ref m.positions.push(vec3(0, 1, 0));
    ref m.addTriangle(0, 1, 2);
    ref s.meshes.push(m);
    let List<model.TextureRef> skin = [model.TextureRef { kind: .Diffuse, path: "skin.png" }];
    ref s.materials.push(model.Material { name: "skin", textures: skin });
    let n = ref s.addNode("tri", 0);
    ref s.nodes[n].meshes.push(0);

    // every file exists: only the missing normals are left
    let found = checks.check(s, p => true);
    assert(found.len() == 1, "one finding, not {found.len()}");
    assert(checks.describe(found[0]) == "mesh tri has no normals (--process makes smooth ones)", "no normals");

    // no file exists: the texture is a problem too
    let missing = checks.check(s, p => false);
    assert(missing.countWhere(f => checks.severity(f) == checks.Severity.Problem) == 1, "a missing texture is a problem");

    print("checks: ok");
}
