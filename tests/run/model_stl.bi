// std.gfx.model: STL, ASCII and binary, colours, writing, and errors.
import std.gfx.model;

fn main() : void ! model.ModelError {
    let s = model.load("testdata/models/tetra.stl")?;
    let m = s.meshes[0];
    print("{s.meta.getStr("SourceAsset_Format") ?? "?"}: root {s.nodes[0].name}, {s.meshes.len} mesh, {m.vertexCount()} vertices, {m.faceCount()} faces, normals {m.hasNormals()}");
    print("first normal {m.normals[0]}, bounds {m.bounds.min} {m.bounds.max}, material {s.materials[m.material].name}");

    let joined = model.load("testdata/models/tetra.stl", model.Options {
        steps: model.Steps { removeComponent: true, remove: model.Components { normals: true }, joinIdenticalVertices: true },
    })?;
    print("joined: {joined.meshes[0].vertexCount()} vertices, {joined.meshes[0].faceCount()} faces");

    // binary STL, written and read back (the format is found from the size)
    let bin = model.encodeStl(s);
    let b = model.loadBytes(bin)?;
    var same = b.meshes[0].vertexCount() == m.vertexCount();
    for i in 0..m.vertexCount() { if b.meshes[0].positions[i] != m.positions[i] { same = false; } }
    print("{b.meta.getStr("SourceAsset_Format") ?? "?"}: {bin.len} bytes, {b.meshes[0].faceCount()} faces, same positions {same}, colours {b.meshes[0].colors.len}");

    // VisCAM/SolidView colours: bit 15 and 5 bits each of blue, green, red
    var coloured = bin.clone();
    coloured[84 + 48] = 0;
    coloured[84 + 49] = 252;
    let c = model.loadBytes(coloured)?;
    print("coloured: facet 0 {c.meshes[0].colors[0][0]}, facet 3 {c.meshes[0].colors[0][9]}");

    // ASCII STL, written and read back
    let text = model.encodeStlAscii(s);
    let a = model.loadBytes(text.bytes(), model.Options { format: model.Format.Stl })?;
    print("ascii: {text.lines()[0]}, {a.meshes[0].faceCount()} faces");

    // errors
    let broken = "solid x\n  facet normal 0 0 1\n    outer loop\n      vertex 1 2\n";
    match model.loadBytes(broken.bytes(), model.Options { format: model.Format.Stl }) {
        Ok(x) => print("loaded"),
        Err(e) => print(e.message()),
    }
    match model.loadBytes("hello".bytes()) {
        Ok(x) => print("loaded"),
        Err(e) => print(e.message()),
    }
    print("missing file: {model.load("testdata/models/nope.stl").isErr()}, can load {model.canLoad("a.STL")} {model.canLoad("a.gltf")}");
}
