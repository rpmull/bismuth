// checks.bi: things an engine would trip over, found before it does.
// Each kind of finding is an enum variant carrying its details; adding a
// variant makes severity and describe stop compiling until they say what
// it means.

import std.gfx.model;

enum Severity { Note, Warning, Problem }

enum Finding {
    NoMeshes,
    EmptyMesh(str mesh),
    NoNormals(str mesh),
    NotTriangles(str mesh, int faces),
    MissingTexture(str material, str path),
    UnusedMaterial(str material),
    OddSize(f32 extent),
}

fn severity(Finding f) : Severity {
    match f {
        NoMeshes => .Problem,
        EmptyMesh(_) => .Warning,
        NoNormals(_) => .Warning,
        NotTriangles(_, _) => .Note,
        MissingTexture(_, _) => .Problem,
        UnusedMaterial(_) => .Note,
        OddSize(_) => .Warning,
    }
}

fn describe(Finding f) : str {
    match f {
        NoMeshes => "the file has no meshes",
        EmptyMesh(m) => "mesh {m} has no faces",
        NoNormals(m) => "mesh {m} has no normals (--process makes smooth ones)",
        NotTriangles(m, n) => "mesh {m} is not all triangles ({n} faces; --process triangulates)",
        MissingTexture(mat, p) => "material {mat} uses {p}, which isn't there",
        UnusedMaterial(mat) => "material {mat} is never used",
        OddSize(e) => "the model is {e:.3} units across: check its units",
    }
}

// check looks at a scene. Whether a texture file exists is asked through
// fileExists, so the caller decides what "exists" means (relative to the
// model's folder here, a fake in a test).
fn check(view model.Scene s, fn(str) : bool fileExists) : List<Finding> {
    var List<Finding> out = [];
    if !s.hasMeshes() { ref out.push(Finding.NoMeshes); }

    var used = List<bool>();
    for i in 0..s.materials.len { ref used.push(false); }
    for m in s.meshes {
        if m.material < used.len { used[m.material] = true; }
        if m.faceCount() == 0 {
            ref out.push(Finding.EmptyMesh(m.name));
            continue;
        }
        if !m.hasNormals() { ref out.push(Finding.NoNormals(m.name)); }
        if !m.isTriangles() { ref out.push(Finding.NotTriangles(m.name, m.faceCount())); }
    }

    for i, mat in s.materials {
        if !used[i] { ref out.push(Finding.UnusedMaterial(mat.name)); }
        for t in mat.textures {
            let embedded = t.path.startsWith("*");
            if !embedded && !fileExists(t.path) {
                ref out.push(Finding.MissingTexture(mat.name, t.path));
            }
        }
    }

    if s.hasMeshes() {
        let box = s.bounds();
        let size = box.max - box.min;
        let extent = max(size.x, max(size.y, size.z));
        if extent > 1000.0 || extent < 0.01 { ref out.push(Finding.OddSize(extent)); }
    }
    out
}
