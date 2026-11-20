// Writing scenes: Wavefront OBJ with its MTL library, and STL (ASCII or
// binary). Like Assimp's exporters, both write every mesh instance with
// its node's global transform applied.
//
//     model.save(scene, "out.obj")?;         // writes out.obj and out.mtl
//     model.save(scene, "out.stl")?;         // binary STL
//     let text = model.encodeStlAscii(scene);

import std.io.fs;

// ExportFormat picks what save() writes.
enum ExportFormat { Auto, Obj, Stl, StlAscii }

// save writes a scene in the format its extension names (".obj",
// ".stl"), or the one given. OBJ also writes a .mtl beside it.
fn save(view Scene s, str path, ExportFormat format = ExportFormat.Auto) : void ! ModelError {
    var f = format;
    if f == ExportFormat.Auto {
        let e = extension(path);
        if e == "obj" { f = ExportFormat.Obj; }
        else if e == "stl" { f = ExportFormat.Stl; }
        else { return ModelError.UnknownFormat("no exporter for .{e} files (obj, stl)"); }
    }
    match f {
        Obj => {
            let base = baseName(path);
            let dot = base.rfind(".");
            var stem = base;
            if dot != null { stem = base.sub(0, dot); }
            let mtl = "{stem}.mtl";
            let out = encodeObj(s, mtl);
            fs.write(path, out.0)?;
            fs.write("{dirName(path)}{mtl}", out.1)?;
        },
        Stl => { fs.writeBytes(path, encodeStl(s))?; },
        StlAscii => { fs.write(path, encodeStlAscii(s))?; },
        Auto => { },
    }
}

// Instance is one mesh drawn at one node, with the node's global
// transform.
struct Instance {
    int node;
    int mesh;
    mat4 world;
}

// instances lists every mesh instance, depth first.
fn instances(view Scene s) : List<Instance> {
    var out = List<Instance>();
    for ni in s.depthFirst() {
        if s.nodes[ni].meshes.len == 0 { continue; }
        let g = s.globalTransform(ni);
        for mi in s.nodes[ni].meshes {
            if mi >= 0 && mi < s.meshes.len { ref out.push(Instance { node: ni, mesh: mi, world: g }); }
        }
    }
    out
}

// objName makes a name safe for an OBJ or MTL statement.
fn objName(view str s) : str {
    if s == "" { return "unnamed"; }
    s.replace(" ", "_").replace("\t", "_").replace("\n", "_")
}

fn writeVec3(ref StrBuf b, view str tag, vec3 v) {
    ref b.write(tag);
    ref b.write(" {v.x} {v.y} {v.z}\n");
}

// encodeObj writes a scene as OBJ text, and the MTL text its mtllib line
// names (mtlName; "" leaves the line out).
fn encodeObj(view Scene s, str mtlName = "") : (str, str) {
    var b = StrBuf.new();
    ref b.write("# written by Bismuth std.gfx.model\n");
    if mtlName != "" { ref b.write("mtllib {mtlName}\n"); }
    var vBase = 1;
    var tBase = 1;
    var nBase = 1;
    for inst in instances(s) {
        ref b.write("o {objName(s.nodes[inst.node].name)}\n");
        objMesh(ref b, s, s.meshes[inst.mesh], inst, ref vBase, ref tBase, ref nBase);
    }
    let text = ref b.take();
    (text, encodeMtl(s))
}

// objMesh writes one mesh instance; bases are the next v, vt and vn
// numbers.
fn objMesh(ref StrBuf b, view Scene s, view Mesh m, view Instance inst, ref int vBase, ref int tBase, ref int nBase) {
    let nm = normalMatrix(inst.world);
    let flip = determinant3(inst.world) < 0.0;
    if m.name != "" && m.name != s.nodes[inst.node].name { ref b.write("g {objName(m.name)}\n"); }
    let hasColor = m.colors.len > 0;
    for i in 0..m.positions.len {
        let p = transformPoint(inst.world, m.positions[i]);
        if hasColor {
            let c = m.colors[0][i];
            ref b.write("v {p.x} {p.y} {p.z} {c.x} {c.y} {c.z}\n");
        } else {
            writeVec3(ref b, "v", p);
        }
    }
    let hasUv = m.uvs.len > 0;
    if hasUv {
        let three = m.uvComponents.len > 0 && m.uvComponents[0] == 3;
        for uv in m.uvs[0] {
            if three { ref b.write("vt {uv.x} {uv.y} {uv.z}\n"); } else { ref b.write("vt {uv.x} {uv.y}\n"); }
        }
    }
    let hasN = m.hasNormals();
    if hasN {
        for n in m.normals { writeVec3(ref b, "vn", transformVector(nm, n).normalized); }
    }
    if m.material >= 0 && m.material < s.materials.len { ref b.write("usemtl {objName(s.materials[m.material].name)}\n"); }
    var o = 0;
    for fsz in m.faceSizes {
        let n = int(fsz);
        if n == 1 { ref b.write("p"); }
        else if n == 2 { ref b.write("l"); }
        else { ref b.write("f"); }
        for k in 0..n {
            let kk = flip && n >= 3 ? n - 1 - k : k;
            let v = int(m.indices[o + kk]);
            if n < 3 {
                ref b.write(" {vBase + v}");
            } else if hasUv && hasN {
                ref b.write(" {vBase + v}/{tBase + v}/{nBase + v}");
            } else if hasUv {
                ref b.write(" {vBase + v}/{tBase + v}");
            } else if hasN {
                ref b.write(" {vBase + v}//{nBase + v}");
            } else {
                ref b.write(" {vBase + v}");
            }
        }
        ref b.write("\n");
        o += n;
    }
    vBase += m.positions.len;
    if hasUv { tBase += m.positions.len; }
    if hasN { nBase += m.positions.len; }
}

// encodeMtl writes a scene's materials as an MTL library.
fn encodeMtl(view Scene s) : str {
    var b = StrBuf.new();
    ref b.write("# written by Bismuth std.gfx.model\n");
    for m in s.materials {
        ref b.write("\nnewmtl {objName(m.name)}\n");
        writeVec3(ref b, "Ka", m.ambient);
        writeVec3(ref b, "Kd", m.diffuse);
        writeVec3(ref b, "Ks", m.specular);
        writeVec3(ref b, "Ke", m.emissive);
        if m.transparent != vec3(0) { writeVec3(ref b, "Tf", m.transparent); }
        ref b.write("Ns {m.shininess}\n");
        ref b.write("Ni {m.refraction}\n");
        ref b.write("d {m.opacity}\n");
        var illum = m.illumination;
        if illum < 0 {
            illum = match m.shading {
                NoShading => 0,
                Flat => 1,
                Gouraud => 1,
                _ => 2,
            };
        }
        ref b.write("illum {illum}\n");
        if m.shading == ShadingModel.PbrMetallicRoughness || m.metallic != 0.0 {
            ref b.write("Pr {m.roughness}\n");
            ref b.write("Pm {m.metallic}\n");
        }
        if m.sheenColor != vec3(0) { writeVec3(ref b, "Ps", m.sheenColor); }
        if m.clearcoat != 0.0 { ref b.write("Pc {m.clearcoat}\n"); }
        if m.clearcoatRoughness != 0.0 { ref b.write("Pcr {m.clearcoatRoughness}\n"); }
        if m.anisotropy != 0.0 { ref b.write("aniso {m.anisotropy}\n"); }
        if m.anisotropyRotation != 0.0 { ref b.write("anisor {m.anisotropyRotation}\n"); }
        for t in m.textures {
            let key = mtlKey(t.kind);
            if key == "" || t.path == "" { continue; }
            var path = t.path;
            let e = t.embedded();
            if e != null && e >= 0 && e < s.textures.len && s.textures[e].filename != "" { path = s.textures[e].filename; }
            ref b.write(key);
            if t.wrapU == MapMode.Clamp { ref b.write(" -clamp on"); }
            if t.transform.translation != vec2(0) { ref b.write(" -o {t.transform.translation.x} {t.transform.translation.y} 0"); }
            if t.transform.scaling != vec2(1) { ref b.write(" -s {t.transform.scaling.x} {t.transform.scaling.y} 1"); }
            if (t.kind == TextureType.Height || t.kind == TextureType.Normals) && t.strength != 1.0 { ref b.write(" -bm {t.strength}"); }
            ref b.write(" {path}\n");
        }
    }
    ref b.take()
}

fn mtlKey(TextureType kind) : str {
    match kind {
        Diffuse => "map_Kd",
        BaseColor => "map_Kd",
        Ambient => "map_Ka",
        Specular => "map_Ks",
        Emissive => "map_Ke",
        EmissionColor => "map_Ke",
        Opacity => "map_d",
        Shininess => "map_Ns",
        Height => "map_bump",
        Normals => "norm",
        Displacement => "disp",
        Reflection => "refl",
        DiffuseRoughness => "map_Pr",
        Metalness => "map_Pm",
        Sheen => "map_Ps",
        AmbientOcclusion => "map_ao",
        _ => "",
    }
}

// worldTriangles lists every triangle of every mesh instance, in root
// space, three corners each.
fn worldTriangles(view Scene s) : List<vec3> {
    var out = List<vec3>();
    for inst in instances(s) { meshTriangles(s.meshes[inst.mesh], inst.world, ref out); }
    out
}

// meshTriangles appends a mesh's triangles moved by world.
fn meshTriangles(view Mesh m, view mat4 world, ref List<vec3> out) {
    let flip = determinant3(world) < 0.0;
    var o = 0;
    for fsz in m.faceSizes {
        let n = int(fsz);
        if n >= 3 {
            // fans; ear clipping is the triangulate step's job
            for k in 1..n - 1 {
                let a = transformPoint(world, m.positions[int(m.indices[o])]);
                let b = transformPoint(world, m.positions[int(m.indices[o + k])]);
                let c = transformPoint(world, m.positions[int(m.indices[o + k + 1])]);
                ref out.push(a);
                if flip {
                    ref out.push(c);
                    ref out.push(b);
                } else {
                    ref out.push(b);
                    ref out.push(c);
                }
            }
        }
        o += n;
    }
}

fn triNormal(vec3 a, vec3 b, vec3 c) : vec3 {
    let n = (b - a).cross(c - a);
    let l = n.length;
    l > 0.0 ? n / l : vec3(0)
}

// encodeStl writes a scene as binary STL: every triangle of every mesh
// instance (polygons as fans; points and lines are left out).
fn encodeStl(view Scene s) : List<u8> unsafe {
    let tris = worldTriangles(s);
    let count = tris.len / 3;
    let size = 84 + 50 * count;
    let p = mem.alloc<u8>(size);
    for i in 0..size { p[i] = 0; }
    let header = "Bismuth std.gfx.model binary STL";
    for i in 0..header.len { p[i] = header.byteAt(i); }
    putU32(p, 80, u32(count));
    for t in 0..count {
        let o = 84 + 50 * t;
        let a = tris[3 * t];
        let b = tris[3 * t + 1];
        let c = tris[3 * t + 2];
        let n = triNormal(a, b, c);
        putVec3(p, o, n);
        putVec3(p, o + 12, a);
        putVec3(p, o + 24, b);
        putVec3(p, o + 36, c);
    }
    List<u8>.fromRaw(p, size, size)
}

fn putU32(*u8 p, int o, u32 v) unsafe {
    let x = int(v);
    p[o] = u8.wrap(x & 255);
    p[o + 1] = u8.wrap((x >> 8) & 255);
    p[o + 2] = u8.wrap((x >> 16) & 255);
    p[o + 3] = u8.wrap((x >> 24) & 255);
}

fn putVec3(*u8 p, int o, vec3 v) unsafe {
    putU32(p, o, core.bitcast<u32>(v.x));
    putU32(p, o + 4, core.bitcast<u32>(v.y));
    putU32(p, o + 8, core.bitcast<u32>(v.z));
}

// encodeStlAscii writes a scene as ASCII STL, one solid per scene.
fn encodeStlAscii(view Scene s, str name = "") : str {
    let tris = worldTriangles(s);
    var nm = name;
    if nm == "" { nm = s.nodes.len > 0 ? objName(s.nodes[0].name) : "model"; }
    var b = StrBuf.new();
    ref b.write("solid {nm}\n");
    for t in 0..tris.len / 3 {
        let a = tris[3 * t];
        let bb = tris[3 * t + 1];
        let c = tris[3 * t + 2];
        let n = triNormal(a, bb, c);
        ref b.write("  facet normal {n.x} {n.y} {n.z}\n    outer loop\n");
        ref b.write("      vertex {a.x} {a.y} {a.z}\n");
        ref b.write("      vertex {bb.x} {bb.y} {bb.z}\n");
        ref b.write("      vertex {c.x} {c.y} {c.z}\n");
        ref b.write("    endloop\n  endfacet\n");
    }
    ref b.write("endsolid {nm}\n");
    ref b.take()
}
