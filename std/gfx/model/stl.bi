// STL, ASCII and binary. Each ASCII solid becomes a mesh. Binary files
// keep per-facet colours in the attribute word as VisCAM and SolidView
// write them (bit 15 set, 5 bits per channel), or Materialise Magics when
// the header has "COLOR=" (which also gives the default colour).

import std.io.fs;

fn loadStl(view List<u8> data, view Options opts) : Scene ! ModelError unsafe {
    let p = data.asSlice().data();
    let n = data.len;
    var ascii = false;
    var i = 0;
    while i < n && (p[i] == 32 || p[i] == 9 || p[i] == 10 || p[i] == 13) { i += 1; }
    if startsWithBytes(mem.offset(p, i), n - i, "solid") {
        // binary files may start with "solid" too: their size says so
        ascii = !(n >= 84 && 84 + 50 * rdU32(p, 80) == n);
    }
    var s = Scene {};
    if ascii { s = stlAscii(p, n, opts)?; } else { s = stlBinary(p, n, opts)?; }
    ref s.meta.set("SourceAsset_Format", MetaValue.Str(ascii ? "STL (ASCII)" : "STL (binary)"));
    s
}

fn stlNormal(vec3 n, vec3 a, vec3 b, vec3 c) : vec3 {
    if n.lengthSq() > 0.0 && finite3(n) { return n.normalized; }
    let f = (b - a).cross(c - a);
    let l = f.length;
    l > 0.0 ? f / l : vec3(0)
}

fn stlBinary(*u8 p, int n, view Options opts) : Scene ! ModelError unsafe {
    if n < 84 { return ModelError.BadData("STL", "a binary STL has an 80 byte header and a facet count"); }
    let count = rdU32(p, 80);
    if count == 0 { return ModelError.BadData("STL", "no facets"); }
    if 84 + 50 * count > n { return ModelError.BadData("STL", "{count} facets need {84 + 50 * count} bytes, the file has {n}"); }
    // Materialise: "COLOR=" and four bytes of RGBA in the header
    var materialise = false;
    var defColor = vec4(0.6, 0.6, 0.6, 1.0);
    let at = findBytes(p, 80, "COLOR=");
    if at >= 0 && at + 10 <= 80 {
        materialise = true;
        defColor = vec4(f32(p[at + 6]) / 255.0, f32(p[at + 7]) / 255.0, f32(p[at + 8]) / 255.0, f32(p[at + 9]) / 255.0);
    }
    var m = Mesh { name: "mesh" };
    ref m.positions.reserve(3 * count);
    ref m.normals.reserve(3 * count);
    ref m.indices.reserve(3 * count);
    ref m.faceSizes.reserve(count);
    var anyColor = false;
    for f in 0..count {
        let o = 84 + 50 * f;
        if (rdU16(p, o + 48) & 32768) != 0 { anyColor = true; }
    }
    var colors = List<vec4>();
    for f in 0..count {
        let o = 84 + 50 * f;
        let fn0 = vec3(rdF32(p, o), rdF32(p, o + 4), rdF32(p, o + 8));
        let a = vec3(rdF32(p, o + 12), rdF32(p, o + 16), rdF32(p, o + 20));
        let b = vec3(rdF32(p, o + 24), rdF32(p, o + 28), rdF32(p, o + 32));
        let c = vec3(rdF32(p, o + 36), rdF32(p, o + 40), rdF32(p, o + 44));
        let base = u32(m.positions.len);
        ref m.positions.push(a);
        ref m.positions.push(b);
        ref m.positions.push(c);
        if opts.stl.keepFacetNormals {
            let nn = stlNormal(fn0, a, b, c);
            ref m.normals.push(nn);
            ref m.normals.push(nn);
            ref m.normals.push(nn);
        }
        ref m.addTriangle(base, base + 1, base + 2);
        if anyColor {
            let w = rdU16(p, o + 48);
            var col = defColor;
            if (w & 32768) != 0 {
                let lo = f32(w & 31) / 31.0;
                let mid = f32((w >> 5) & 31) / 31.0;
                let hi = f32((w >> 10) & 31) / 31.0;
                col = materialise ? vec4(lo, mid, hi, 1.0) : vec4(hi, mid, lo, 1.0);
            }
            ref colors.push(col);
            ref colors.push(col);
            ref colors.push(col);
        }
    }
    if anyColor { ref m.colors.push(colors); }
    var s = Scene.new();
    ref s.meshes.push(m);
    ref s.nodes[0].meshes.push(0);
    var mat = defaultMaterial();
    if materialise {
        mat.diffuse = defColor.xyz;
        mat.baseColor = defColor;
    }
    ref s.materials.push(mat);
    s
}

fn stlAscii(*u8 p, int n, view Options opts) : Scene ! ModelError unsafe {
    var sc = Scan.over(p, n);
    var s = Scene.new();
    var solids = List<Mesh>();
    while true {
        ref sc.skipSpace();
        if sc.atEnd() { break; }
        if !(ref sc.isWord("solid")) {
            // tolerate junk between solids, as other readers do
            if solids.len > 0 {
                ref sc.nextLine();
                continue;
            }
            return ModelError.Syntax("STL", sc.line, "expected solid");
        }
        var m = Mesh { name: (ref sc.rest()) };
        ref sc.nextLine();
        var ended = false;
        while !ended {
            ref sc.skipSpace();
            if sc.atEnd() {
                ref s.warnings.push("STL: the file ends inside solid {m.name}");
                break;
            }
            let w = (ref sc.word());
            if w == "endsolid" {
                ref sc.nextLine();
                ended = true;
            } else if w == "facet" {
                var fnorm = vec3(0);
                if (ref sc.isWord("normal")) {
                    let x = (ref sc.float());
                    let y = (ref sc.float());
                    let z = (ref sc.float());
                    if x == null || y == null || z == null { return ModelError.Syntax("STL", sc.line, "facet normal needs three numbers"); }
                    fnorm = vec3(x, y, z);
                }
                ref sc.nextLine();
                var corners = List<vec3>();
                var done = false;
                while !done {
                    ref sc.skipSpace();
                    if sc.atEnd() { return ModelError.Syntax("STL", sc.line, "the file ends inside a facet"); }
                    let k = (ref sc.word());
                    if k == "vertex" {
                        let x = (ref sc.float());
                        let y = (ref sc.float());
                        let z = (ref sc.float());
                        if x == null || y == null || z == null { return ModelError.Syntax("STL", sc.line, "vertex needs three numbers"); }
                        ref corners.push(vec3(x, y, z));
                    } else if k == "endfacet" {
                        done = true;
                    } else if k == "endsolid" {
                        return ModelError.Syntax("STL", sc.line, "endsolid inside a facet");
                    } else if k != "outer" && k != "loop" && k != "endloop" {
                        return ModelError.Syntax("STL", sc.line, "unexpected {k} in a facet");
                    }
                    ref sc.nextLine();
                }
                if corners.len < 3 {
                    ref s.warnings.push("STL: line {sc.line}: a facet with {corners.len} vertices was skipped");
                    continue;
                }
                let base = u32(m.positions.len);
                let nn = stlNormal(fnorm, corners[0], corners[1], corners[2]);
                var idx = List<u32>();
                for c in corners {
                    ref idx.push(u32(m.positions.len));
                    ref m.positions.push(c);
                    if opts.stl.keepFacetNormals { ref m.normals.push(nn); }
                }
                ref m.addFace(idx);
            } else {
                return ModelError.Syntax("STL", sc.line, "unexpected {w}");
            }
        }
        ref solids.push(m);
    }
    if solids.len == 0 { return ModelError.Syntax("STL", sc.line, "no solid"); }
    if solids.len == 1 {
        ref s.meshes.push(solids[0]);
        ref s.nodes[0].meshes.push(0);
        if solids[0].name != "" { s.nodes[0].name = solids[0].name; }
    } else {
        for k in 0..solids.len {
            ref s.meshes.push(solids[k]);
            let nm = solids[k].name == "" ? "solid_{k}" : solids[k].name;
            let ni = ref s.addNode(nm, 0);
            ref s.nodes[ni].meshes.push(k);
        }
    }
    ref s.materials.push(defaultMaterial());
    s
}
