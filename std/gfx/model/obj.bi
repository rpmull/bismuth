// Wavefront OBJ and its MTL material libraries.
//
// Every object (o) or group (g) becomes a node under the root, and its
// faces a mesh per material (usemtl). Faces may be points (p), polylines
// (l, split into segments) and polygons (f) with positions, texture
// coordinates (u, v and optional w) and normals, indexed from 1 or
// backwards from -1. "v x y z r g b" vertex colours become colour set 0.
// Free-form geometry (curv, surf, ...) is skipped with a warning.
//
// MTL: Ka Kd Ks Ke Tf Ns Ni d Tr illum, the PBR extension (Pr Pm Ps Pc
// Pcr aniso anisor), and maps (map_Ka map_Kd map_Ks map_Ke map_d map_Ns
// map_bump/bump norm disp decal refl map_Pr map_Pm map_Ps map_ao) with
// their options (-o -s for the uv transform, -clamp, -bm, -blendu/v,
// -mm, -imfchan, -type, -texres, -boost).

import std.io.fs;

// ObjPart is an o or g section of the file.
struct ObjPart {
    str name;
    List<int> meshes = List<int>();       // scene meshes, one per material used
    List<int> materials = List<int>();    // the material of each
}

struct ObjBuild {
    List<vec3> v = List<vec3>();
    List<vec4> vc = List<vec4>();         // colours, one per v once any v has one
    bool anyColor = false;
    List<vec3> vt = List<vec3>();
    bool uvw = false;
    List<vec3> vn = List<vec3>();
    List<ObjPart> parts = List<ObjPart>();
    int part = -1;
    int material = -1;                    // scene material of usemtl, -1 before any
    List<Mesh> meshes = List<Mesh>();
    List<bool> meshHasUv = List<bool>();
    List<bool> meshHasNormal = List<bool>();
    Map<str, int> materialIndex = Map<str, int>();
    List<Material> materials = List<Material>();
    List<str> warnings = List<str>();
    bool warnedFreeForm = false;
}

impl ObjBuild {
    fn startPart(ref self, str name) {
        if self.part >= 0 && self.parts[self.part].meshes.len == 0 {
            // nothing drawn yet: a g right after an o names the same part
            if self.parts[self.part].name == "" || self.parts[self.part].name == "defaultobject" { self.parts[self.part].name = name; }
            return;
        }
        ref self.parts.push(ObjPart { name: name });
        self.part = self.parts.len - 1;
    }

    // mesh is the mesh faces go to now: the part's mesh for the current
    // material.
    fn mesh(ref self) : int {
        if self.part < 0 { ref self.startPart("defaultobject"); }
        let pi = self.part;
        for k in 0..self.parts[pi].materials.len {
            if self.parts[pi].materials[k] == self.material { return self.parts[pi].meshes[k]; }
        }
        let mi = self.meshes.len;
        var nm = self.parts[pi].name;
        if self.parts[pi].meshes.len > 0 && self.material >= 0 { nm = "{nm}_{self.materials[self.material].name}"; }
        ref self.meshes.push(Mesh { name: nm, material: self.material });
        ref self.meshHasUv.push(false);
        ref self.meshHasNormal.push(false);
        ref self.parts[pi].meshes.push(mi);
        ref self.parts[pi].materials.push(self.material);
        mi
    }

    fn useMaterial(ref self, str name) {
        let have = self.materialIndex.get(name);
        if have != null {
            self.material = have;
            return;
        }
        // a material the libraries don't define: make an empty one
        let i = self.materials.len;
        ref self.materials.push(Material { name: name });
        ref self.materialIndex.set(name, i);
        self.material = i;
    }
}

// objIndex turns a 1-based or negative OBJ index into a 0-based one.
fn objIndex(int i, int count) : int { i < 0 ? count + i : i - 1 }

fn loadObj(view List<u8> data, view Options opts) : Scene ! ModelError unsafe {
    var b = ObjBuild {};
    var sc = Scan.over(data.asSlice().data(), data.len);
    while !sc.atEnd() {
        ref sc.skipSpace();
        if sc.atEnd() { break; }
        let c = sc.peek();
        if c == 35 {                       // # comment
            ref sc.nextLine();
            continue;
        }
        let w = (ref sc.word());
        if w == "v" {
            let x = (ref sc.float());
            let y = (ref sc.float());
            let z = (ref sc.float());
            if x == null || y == null { return ModelError.Syntax("OBJ", sc.line, "v needs at least two numbers"); }
            ref b.v.push(vec3(x, y, z ?? 0.0));
            // x y z w, or x y z r g b
            let r = (ref sc.float());
            let g = (ref sc.float());
            let bb = (ref sc.float());
            if r != null && g != null && bb != null {
                if !b.anyColor {
                    b.anyColor = true;
                    while b.vc.len < b.v.len - 1 { ref b.vc.push(vec4(1)); }
                }
                ref b.vc.push(vec4(r, g, bb, (ref sc.float()) ?? 1.0));
            } else if b.anyColor {
                ref b.vc.push(vec4(1));
            }
        } else if w == "vt" {
            let u = (ref sc.float());
            if u == null { return ModelError.Syntax("OBJ", sc.line, "vt needs a number"); }
            var v = (ref sc.float()) ?? 0.0;
            if opts.obj.flipUvsOnLoad { v = 1.0 - v; }
            let ww = (ref sc.float());
            if (ww ?? 0.0) != 0.0 { b.uvw = true; }
            ref b.vt.push(vec3(u, v, ww ?? 0.0));
        } else if w == "vn" {
            let x = (ref sc.float());
            let y = (ref sc.float());
            let z = (ref sc.float());
            if x == null || y == null || z == null { return ModelError.Syntax("OBJ", sc.line, "vn needs three numbers"); }
            ref b.vn.push(vec3(x, y, z));
        } else if w == "f" || w == "fo" {
            objFace(ref b, ref sc, 3)?;
        } else if w == "l" {
            objFace(ref b, ref sc, 2)?;
        } else if w == "p" {
            objFace(ref b, ref sc, 1)?;
        } else if w == "o" {
            ref b.startPart((ref sc.rest()));
        } else if w == "g" {
            var nm = (ref sc.rest());
            if nm == "" { nm = "default"; }
            ref b.startPart(nm);
        } else if w == "usemtl" {
            ref b.useMaterial((ref sc.rest()));
        } else if w == "mtllib" {
            let libs = (ref sc.rest());
            if opts.obj.readMaterials { objLibraries(ref b, libs, opts.baseDir); }
        } else if w == "s" || w == "vp" || w == "mg" || w == "lod" || w == "shadow_obj" || w == "trace_obj" || w == "bevel" || w == "c_interp" || w == "d_interp" || w == "maplib" || w == "usemap" || w == "call" || w == "csh" {
            // smoothing groups and display attributes don't change the mesh
        } else if w == "cstype" || w == "curv" || w == "curv2" || w == "surf" || w == "parm" || w == "trim" || w == "hole" || w == "scrv" || w == "sp" || w == "end" || w == "con" || w == "deg" || w == "bmat" || w == "step" {
            if !b.warnedFreeForm {
                ref b.warnings.push("OBJ: free-form curves and surfaces are skipped");
                b.warnedFreeForm = true;
            }
        } else {
            ref b.warnings.push("OBJ: line {sc.line}: unknown statement {w}");
        }
        ref sc.nextLine();
    }
    objScene(ref b)
}

// objFace reads the corners of an f (kind 3), l (2) or p (1) statement.
fn objFace(ref ObjBuild b, ref Scan sc, int kind) : void ! ModelError unsafe {
    var pos = List<int>();
    var uv = List<int>();
    var nor = List<int>();
    while !(ref sc.atLineEnd()) {
        let v = (ref sc.integer());
        if v == null { return ModelError.Syntax("OBJ", sc.line, "a face corner must start with a vertex index"); }
        var t = 0;
        var nn = 0;
        if sc.peek() == 47 {
            sc.i += 1;
            if sc.peek() != 47 {
                let tv = (ref sc.integer());
                if tv == null { return ModelError.Syntax("OBJ", sc.line, "bad texture coordinate index"); }
                t = tv;
            }
            if sc.peek() == 47 {
                sc.i += 1;
                let nv = (ref sc.integer());
                if nv == null { return ModelError.Syntax("OBJ", sc.line, "bad normal index"); }
                nn = nv;
            }
        }
        let pi = objIndex(v, b.v.len);
        if pi < 0 || pi >= b.v.len { return ModelError.Syntax("OBJ", sc.line, "vertex index {v} is out of range (1..{b.v.len})"); }
        ref pos.push(pi);
        if t != 0 {
            let ti = objIndex(t, b.vt.len);
            if ti < 0 || ti >= b.vt.len { return ModelError.Syntax("OBJ", sc.line, "texture coordinate index {t} is out of range (1..{b.vt.len})"); }
            ref uv.push(ti);
        } else {
            ref uv.push(-1);
        }
        if nn != 0 {
            let ni = objIndex(nn, b.vn.len);
            if ni < 0 || ni >= b.vn.len { return ModelError.Syntax("OBJ", sc.line, "normal index {nn} is out of range (1..{b.vn.len})"); }
            ref nor.push(ni);
        } else {
            ref nor.push(-1);
        }
    }
    if pos.len == 0 { return; }
    if kind == 3 && pos.len < 3 {
        let what = pos.len == 1 ? "point" : "line";
        ref b.warnings.push("OBJ: line {sc.line}: a face with {pos.len} corners became a {what}");
    }
    let mi = ref b.mesh();
    // each corner becomes its own vertex
    let first = u32(b.meshes[mi].positions.len);
    for k in 0..pos.len {
        objCorner(ref b, mi, pos[k], uv[k], nor[k]);
    }
    if kind == 1 {
        for k in 0..pos.len {
            ref b.meshes[mi].indices.push(first + u32(k));
            ref b.meshes[mi].faceSizes.push(1);
        }
    } else if kind == 2 {
        if pos.len == 1 {
            ref b.meshes[mi].indices.push(first);
            ref b.meshes[mi].faceSizes.push(1);
        }
        for k in 0..pos.len - 1 {
            ref b.meshes[mi].indices.push(first + u32(k));
            ref b.meshes[mi].indices.push(first + u32(k + 1));
            ref b.meshes[mi].faceSizes.push(2);
        }
    } else {
        for k in 0..pos.len { ref b.meshes[mi].indices.push(first + u32(k)); }
        ref b.meshes[mi].faceSizes.push(u32(pos.len));
    }
}

// objCorner appends one vertex to mesh mi.
fn objCorner(ref ObjBuild b, int mi, int p, int t, int n) {
    let vi = b.meshes[mi].positions.len;
    ref b.meshes[mi].positions.push(b.v[p]);
    if b.anyColor {
        if b.meshes[mi].colors.len == 0 {
            var cs = List<vec4>();
            for k in 0..vi { ref cs.push(vec4(1)); }
            ref b.meshes[mi].colors.push(cs);
        }
        ref b.meshes[mi].colors[0].push(p < b.vc.len ? b.vc[p] : vec4(1));
    }
    if t >= 0 && !b.meshHasUv[mi] {
        b.meshHasUv[mi] = true;
        var us = List<vec3>();
        for k in 0..vi { ref us.push(vec3(0)); }
        ref b.meshes[mi].uvs.push(us);
    }
    if b.meshHasUv[mi] { ref b.meshes[mi].uvs[0].push(t >= 0 ? b.vt[t] : vec3(0)); }
    if n >= 0 && !b.meshHasNormal[mi] {
        b.meshHasNormal[mi] = true;
        for k in 0..vi { ref b.meshes[mi].normals.push(vec3(0)); }
    }
    if b.meshHasNormal[mi] { ref b.meshes[mi].normals.push(n >= 0 ? b.vn[n] : vec3(0)); }
}

// objScene builds the scene: a node per part holding its meshes.
fn objScene(ref ObjBuild b) : Scene {
    var s = Scene.new();
    var needDefault = false;
    for m in b.meshes { if m.material < 0 { needDefault = true; } }
    // materials keep their file order; a default one comes last when needed
    for m in b.materials { ref s.materials.push(m); }
    var defIndex = -1;
    if needDefault || s.materials.len == 0 {
        defIndex = s.materials.len;
        ref s.materials.push(defaultMaterial());
    }
    for k in 0..b.meshes.len {
        var m = mem.take(b.meshes[k]);
        if m.material < 0 { m.material = defIndex; }
        if m.uvs.len > 0 { ref m.uvComponents.push(b.uvw ? 3 : 2); ref m.uvNames.push(""); }
        ref s.meshes.push(m);
    }
    if b.parts.len == 1 && b.parts[0].name == "defaultobject" {
        for mi in b.parts[0].meshes { ref s.nodes[0].meshes.push(mi); }
    } else {
        for part in b.parts {
            if part.meshes.len == 0 { continue; }
            let ni = ref s.addNode(part.name, 0);
            for mi in part.meshes { ref s.nodes[ni].meshes.push(mi); }
        }
    }
    s.warnings = mem.take(b.warnings);
    ref s.meta.set("SourceAsset_Format", MetaValue.Str("Wavefront OBJ"));
    s
}

// objLibraries reads the material libraries an mtllib line names
// (separated by spaces, unless one file with that whole name exists).
fn objLibraries(ref ObjBuild b, view str libs, view str baseDir) {
    if fs.exists("{baseDir}{libs}") {
        objLibrary(ref b, libs, baseDir);
        return;
    }
    for name in libs.split(" ") {
        if name != "" { objLibrary(ref b, name, baseDir); }
    }
}

fn objLibrary(ref ObjBuild b, view str name, view str baseDir) {
    match fs.read("{baseDir}{name}") {
        Ok(bytes) => {
            match parseMtl(bytes) {
                Ok(mats) => {
                    for m in mats {
                        if b.materialIndex.has(m.name) { continue; }
                        ref b.materialIndex.set(m.name, b.materials.len);
                        ref b.materials.push(m);
                    }
                },
                Err(e) => { ref b.warnings.push("OBJ: material library {name}: {e.message()}"); },
            }
        },
        Err(e) => { ref b.warnings.push("OBJ: material library {name} could not be read: {e}"); },
    }
}

// parseMtl parses an MTL file's materials.
fn parseMtl(view List<u8> data) : List<Material> ! ModelError unsafe {
    var out = List<Material>();
    var sc = Scan.over(data.asSlice().data(), data.len);
    var cur = -1;
    while !sc.atEnd() {
        ref sc.skipSpace();
        if sc.atEnd() { break; }
        if sc.peek() == 35 {
            ref sc.nextLine();
            continue;
        }
        let w = (ref sc.word());
        let key = w.toLower();
        if key == "newmtl" {
            ref out.push(Material { name: (ref sc.rest()), shading: ShadingModel.Gouraud });
            cur = out.len - 1;
            ref sc.nextLine();
            continue;
        }
        if cur < 0 {
            ref sc.nextLine();
            continue;
        }
        if key == "ka" {
            out[cur].ambient = mtlColor(ref sc)?;
        } else if key == "kd" {
            let c = mtlColor(ref sc)?;
            out[cur].diffuse = c;
            out[cur].baseColor = vec4(c, out[cur].baseColor.w);
        } else if key == "ks" {
            out[cur].specular = mtlColor(ref sc)?;
        } else if key == "ke" {
            out[cur].emissive = mtlColor(ref sc)?;
        } else if key == "tf" {
            out[cur].transparent = mtlColor(ref sc)?;
        } else if key == "ns" {
            out[cur].shininess = mtlFloat(ref sc)?;
        } else if key == "ni" {
            out[cur].refraction = mtlFloat(ref sc)?;
        } else if key == "d" {
            if (ref sc.isWord("-halo")) { }
            let d = mtlFloat(ref sc)?;
            out[cur].opacity = d;
            out[cur].baseColor.w = d;
        } else if key == "tr" {
            let t = mtlFloat(ref sc)?;
            out[cur].opacity = 1.0 - t;
            out[cur].transparencyFactor = t;
            out[cur].baseColor.w = 1.0 - t;
        } else if key == "illum" {
            let i = (ref sc.integer()) ?? 1;
            out[cur].illumination = i;
            if out[cur].shading != ShadingModel.PbrMetallicRoughness {
                out[cur].shading = match i {
                    0 => ShadingModel.NoShading,
                    1 => ShadingModel.Gouraud,
                    2 => ShadingModel.Phong,
                    _ => ShadingModel.Gouraud,
                };
            }
        } else if key == "pr" {
            out[cur].roughness = mtlFloat(ref sc)?;
            out[cur].shading = ShadingModel.PbrMetallicRoughness;
        } else if key == "pm" {
            out[cur].metallic = mtlFloat(ref sc)?;
            out[cur].shading = ShadingModel.PbrMetallicRoughness;
        } else if key == "ps" {
            out[cur].sheenColor = mtlColor(ref sc)?;
        } else if key == "pc" {
            out[cur].clearcoat = mtlFloat(ref sc)?;
        } else if key == "pcr" {
            out[cur].clearcoatRoughness = mtlFloat(ref sc)?;
        } else if key == "aniso" {
            out[cur].anisotropy = mtlFloat(ref sc)?;
        } else if key == "anisor" {
            out[cur].anisotropyRotation = mtlFloat(ref sc)?;
        } else if key == "sharpness" {
            ref out[cur].extra.set("sharpness", MetaValue.Float(f64(mtlFloat(ref sc)?)));
        } else {
            let kind = mtlMap(key);
            if kind != null {
                let t = mtlTexture(ref sc, kind);
                if t.path != "" {
                    if kind == TextureType.Height || kind == TextureType.Normals { out[cur].bumpScaling = t.strength; }
                    ref out[cur].textures.push(t);
                }
            } else {
                // keep what we don't model
                let v = (ref sc.rest());
                if v != "" { ref out[cur].extra.set(w, MetaValue.Str(v)); }
            }
        }
        ref sc.nextLine();
    }
    out
}

fn mtlFloat(ref Scan sc) : f32 ! ModelError unsafe {
    let v = (ref sc.float());
    if v == null { return ModelError.Syntax("MTL", sc.line, "expected a number"); }
    v
}

// mtlColor reads "r [g b]"; a lone value is grey. "spectral" and "xyz"
// forms are read as grey from their first value or skipped.
fn mtlColor(ref Scan sc) : vec3 ! ModelError unsafe {
    if (ref sc.isWord("spectral")) {
        ref sc.word();
        return vec3(1);
    }
    let xyz = (ref sc.isWord("xyz"));
    let r = (ref sc.float());
    if r == null { return ModelError.Syntax("MTL", sc.line, "expected a colour"); }
    let g = (ref sc.float());
    let b = (ref sc.float());
    if g == null || b == null { return vec3(r); }
    if xyz {
        // CIE XYZ to linear sRGB
        return vec3(3.2406 * r - 1.5372 * g - 0.4986 * b, -0.9689 * r + 1.8758 * g + 0.0415 * b, 0.0557 * r - 0.2040 * g + 1.0570 * b);
    }
    vec3(r, g, b)
}

// mtlMap is the texture type of a map statement.
fn mtlMap(view str key) : TextureType? {
    if key == "map_kd" { return TextureType.Diffuse; }
    if key == "map_ka" { return TextureType.Ambient; }
    if key == "map_ks" { return TextureType.Specular; }
    if key == "map_ke" || key == "map_emissive" { return TextureType.Emissive; }
    if key == "map_d" || key == "map_tr" { return TextureType.Opacity; }
    if key == "map_ns" || key == "map_shininess" { return TextureType.Shininess; }
    if key == "map_bump" || key == "bump" { return TextureType.Height; }
    if key == "norm" || key == "map_kn" || key == "map_normal" { return TextureType.Normals; }
    if key == "disp" || key == "map_disp" { return TextureType.Displacement; }
    if key == "decal" { return TextureType.Opacity; }
    if key == "refl" || key == "map_refl" { return TextureType.Reflection; }
    if key == "map_pr" { return TextureType.DiffuseRoughness; }
    if key == "map_pm" { return TextureType.Metalness; }
    if key == "map_ps" { return TextureType.Sheen; }
    if key == "map_pc" { return TextureType.Clearcoat; }
    if key == "map_ao" || key == "map_occlusion" { return TextureType.AmbientOcclusion; }
    if key == "map_basecolor" { return TextureType.BaseColor; }
    null
}

// mtlTexture reads a map statement's options and file name.
fn mtlTexture(ref Scan sc, TextureType kind) : TextureRef unsafe {
    var t = TextureRef { kind: kind, path: "" };
    while true {
        ref sc.skipBlanks();
        if sc.peek() != 45 { break; }
        let save = sc.i;
        let opt = (ref sc.word()).toLower();
        if opt == "-o" || opt == "-s" || opt == "-t" {
            let u = (ref sc.float()) ?? (opt == "-s" ? 1.0 : 0.0);
            let v = (ref sc.float()) ?? (opt == "-s" ? 1.0 : 0.0);
            ref sc.float();
            if opt == "-o" { t.transform.translation = vec2(u, v); }
            if opt == "-s" { t.transform.scaling = vec2(u, v); }
        } else if opt == "-clamp" {
            let on = (ref sc.word()).toLower() == "on";
            t.wrapU = on ? MapMode.Clamp : MapMode.Wrap;
            t.wrapV = t.wrapU;
        } else if opt == "-bm" {
            t.strength = (ref sc.float()) ?? 1.0;
        } else if opt == "-blendu" || opt == "-blendv" || opt == "-cc" || opt == "-imfchan" || opt == "-texres" {
            ref sc.word();
        } else if opt == "-boost" {
            ref sc.float();
        } else if opt == "-mm" {
            ref sc.float();
            ref sc.float();
        } else if opt == "-type" {
            let ty = (ref sc.word()).toLower();
            if ty == "sphere" { t.mapping = TextureMapping.Sphere; }
        } else {
            // not an option: a file name starting with '-'
            sc.i = save;
            break;
        }
    }
    t.path = (ref sc.rest());
    t
}
