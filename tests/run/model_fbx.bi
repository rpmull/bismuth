// std.gfx.model: FBX, binary and ASCII. rig.fbx and rig_ascii.fbx hold
// the same document (tools/genmodels.py), so both must read the same:
// the node tree and transforms, a mesh split by material, uv sets, a skin,
// materials with an embedded texture, and an animation.
import std.gfx.model;

fn describe(view model.Scene s) {
    print("{s.meta.getStr("SourceAsset_Format") ?? "?"} {s.meta.getInt("SourceAsset_FormatVersion") ?? 0}, up axis {s.meta.getInt("UpAxis") ?? -1}, unit {s.meta.getFloat("UnitScaleFactor") ?? 0.0}, {s.meta.getFloat("FrameRate") ?? 0.0} fps, {s.warnings.len} warnings");
    for i in 0..s.nodes.len { print("node {i} {s.nodes[i].name}, parent {s.nodes[i].parent}, meshes {s.nodes[i].meshes}"); }
    print("Plane tag {s.nodes[1].meta.getStr("Tag") ?? "?"}, (1, 0, 0) lands at {model.transformPoint(s.globalTransform(1), vec3(1, 0, 0)):.3}");
    for m in s.meshes {
        let b = m.bones[0];
        print("mesh {m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, material {s.materials[m.material].name}, uv set {m.uvNames[0]} {m.uvs[0][m.vertexCount() - 1]}, bone {b.name} with {b.weights.len} weights, offset {model.transformPoint(b.offset, vec3(0))}");
    }
    let green = s.materials[0];
    let t = green.textures[0];
    print("{green.name}: diffuse {green.diffuse}, shininess {green.shininess}, phong {green.shading == model.ShadingModel.Phong}; texture {t.path}, uv set {t.uvSet}, scale {t.transform.scaling}");
    let plain = s.materials[1];
    print("{plain.name}: diffuse {plain.diffuse}, gouraud {plain.shading == model.ShadingModel.Gouraud}");
    let tex = s.textures[t.embedded() ?? 0];
    print("embedded {tex.filename} ({tex.formatHint}): {tex.width} bytes, compressed {tex.isCompressed()}");
    let a = s.animations[0];
    let ch = a.channels[0];
    print("animation {a.name}: {a.duration} ticks at {a.ticksPerSecond} per second, {a.channels.len} channel: {ch.node}, {ch.positions.len} keys, x {ch.positions[0].value.x} -> {ch.positions[1].value.x} at {ch.positions[1].time}");
    let pose = s.pose(0, 15.0);
    print("pose at 15: Bone at {model.transformPoint(pose[2], vec3(0))}, Bone_1 at {model.transformPoint(pose[3], vec3(0))}");
}

fn main() : void ! model.ModelError {
    let bin = model.load("testdata/models/rig.fbx")?;
    describe(bin);
    let txt = model.load("testdata/models/rig_ascii.fbx")?;
    describe(txt);

    // the real-time preset: triangles, tangents, weights summing to one
    let q = model.load("testdata/models/rig.fbx", model.Options { steps: model.Steps.realtimeQuality() })?;
    for m in q.meshes {
        var sum = 0.0;
        for w in m.bones[0].weights { sum += w.weight; }
        print("quality {m.name}: {m.vertexCount()} vertices, {m.faceCount()} triangles, tangents {m.hasTangents()}, weight sum {sum}");
    }

    // baked into one node, ready to draw without a hierarchy
    let flat = model.load("testdata/models/rig_ascii.fbx", model.Options { steps: model.Steps { preTransformVertices: true } })?;
    print("pre-transformed: {flat.nodes.len} node, {flat.meshes.len} meshes, {flat.animations.len} animations, bones {flat.meshes[0].bones.len}, vertex 1 at {flat.meshes[0].positions[1]:.3}");

    // what an older FBX gets
    let old = "; FBX 6.1.0 project file\nFBXHeaderExtension:  \{\n\tFBXVersion: 6100\n\}\nObjects:  \{\n\}\n";
    match model.loadBytes(old.bytes(), model.Options { format: model.Format.Fbx }) {
        Ok(x) => print("loaded"),
        Err(e) => print(e.message()),
    }
}
