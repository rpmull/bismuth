// std.gfx.model: Wavefront OBJ and MTL (testdata/models, written by
// tools/genmodels.py), post-processing steps on them, and writing OBJ.
import std.io.fs;
import std.gfx.model;

fn main() : void ! model.ModelError {
    let s = model.load("testdata/models/cube.obj")?;
    print("{s.meta.getStr("SourceAsset_Format") ?? "?"}: {s.nodes.len} nodes, {s.meshes.len} meshes, {s.materials.len} materials, {s.warnings.len} warnings");
    for i in 1..s.nodes.len { print("node {s.nodes[i].name}, parent {s.nodes[i].parent}, meshes {s.nodes[i].meshes}"); }
    for m in s.meshes {
        print("{m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, {m.triangleCount()} triangles, uv sets {m.uvs.len}, normals {m.hasNormals()}, material {s.materials[m.material].name}, bounds {m.bounds.min} {m.bounds.max}");
    }

    // materials and their maps
    let red = s.materials[s.findMaterial("red") ?? 0];
    print("red: Kd {red.diffuse}, Ks {red.specular}, Ns {red.shininess}, d {red.opacity}, illum {red.illumination}, phong {red.shading == model.ShadingModel.Phong}");
    let rt = red.textures[0];
    print("red map: {rt.path}, diffuse {rt.kind == model.TextureType.Diffuse}, scale {rt.transform.scaling}, clamped {rt.wrapU == model.MapMode.Clamp}");
    let blue = s.materials[s.findMaterial("blue") ?? 0];
    print("blue: base colour {blue.baseColor}, roughness {blue.roughness}, metallic {blue.metallic}, pbr {blue.shading == model.ShadingModel.PbrMetallicRoughness}, translucent {blue.isTranslucent()}");
    let bt = blue.textures[0];
    print("blue map: {bt.path}, normals {bt.kind == model.TextureType.Normals}, strength {bt.strength}");

    // triangulate and share vertices
    let tri = model.load("testdata/models/cube.obj", model.Options { steps: model.Steps { triangulate: true, joinIdenticalVertices: true } })?;
    for m in tri.meshes { print("triangulated {m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, all triangles {m.isTriangles()}"); }

    // smooth normals over bare positions: one vertex per corner of the cube
    let smooth = model.load("testdata/models/cube.obj", model.Options {
        steps: model.Steps {
            removeComponent: true,
            remove: model.Components { normals: true, uvs: true },
            triangulate: true,
            genSmoothNormals: true,
            joinIdenticalVertices: true,
        },
    })?;
    for m in smooth.meshes {
        print("smoothed {m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, uv sets {m.uvs.len}, unit normals {m.normals.all(n => (n.length - 1.0).abs() < 0.0001)}");
    }

    // the full real-time preset
    let q = model.load("testdata/models/cube.obj", model.Options { steps: model.Steps.realtimeMaxQuality() })?;
    for m in q.meshes { print("max quality {m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, tangents {m.hasTangents()}"); }
    print("validated {q.validated}");

    // left-handed coordinates for Direct3D
    let lh = model.load("testdata/models/cube.obj", model.Options { steps: model.Steps.convertToLeftHanded() })?;
    print("left-handed: {lh.meshes[0].positions[0]} uv {lh.meshes[0].uvs[0][0]} first index {lh.meshes[0].indices[0]}");

    // a concave polygon, a polyline and a point, with vertex colours
    var shapes = model.load("testdata/models/shapes.obj")?;
    let sm = shapes.meshes[0];
    print("shapes: {shapes.materials[0].name}, {sm.vertexCount()} vertices, {sm.faceCount()} faces, primitives {sm.primitives}, colour {sm.colors[0][0]}");
    model.process(ref shapes, model.Steps { triangulate: true, sortByPrimitiveType: true })?;
    for m in shapes.meshes { print("sorted: {m.faceCount()} faces of kind {m.primitives}, {m.vertexCount()} vertices"); }
    let t = shapes.meshes[2];
    var area = 0.0;
    for k in 0..t.faceCount() {
        let a = t.positions[int(t.indices[3 * k])];
        let b = t.positions[int(t.indices[3 * k + 1])];
        let c = t.positions[int(t.indices[3 * k + 2])];
        area += (b - a).cross(c - a).length * 0.5;
    }
    print("ear clipped area {area}, node meshes {shapes.nodes[1].meshes}");
    let onlyTris = model.load("testdata/models/shapes.obj", model.Options { steps: model.Steps { triangulate: true, sortByPrimitiveType: true, sortRemove: model.PRIM_POINT | model.PRIM_LINE } })?;
    print("without points and lines: {onlyTris.meshes.len} mesh, {onlyTris.meshes[0].faceCount()} faces");

    // write OBJ and MTL, and read them back
    model.save(s, "model_obj_test.obj")?;
    let back = model.load("model_obj_test.obj")?;
    var same = back.meshes.len == s.meshes.len;
    for k in 0..s.meshes.len {
        for i in 0..s.meshes[k].positions.len {
            if back.meshes[k].positions[i] != s.meshes[k].positions[i] || back.meshes[k].normals[i] != s.meshes[k].normals[i] || back.meshes[k].uvs[0][i] != s.meshes[k].uvs[0][i] { same = false; }
        }
    }
    let br = back.materials[back.findMaterial("red") ?? 0];
    print("written and read: {back.meshes.len} meshes, {back.materials.len} materials, same vertices {same}, red Kd {br.diffuse}, map {br.textures[0].path} scale {br.textures[0].transform.scaling}");
    fs.remove("model_obj_test.obj")?;
    fs.remove("model_obj_test.mtl")?;

    // a broken scene fails validation
    var bad = model.Scene.new();
    ref bad.meshes.push(model.Mesh { name: "m" });
    ref bad.nodes[0].meshes.push(0);
    match model.validateDataStructure(ref bad) {
        Ok => print("valid"),
        Err(e) => print(e.message()),
    }
}
