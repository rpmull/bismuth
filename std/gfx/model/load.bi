// Loading: picking the format, reading the file, the importers' options
// and the post-processing steps to run afterwards.

import std.io.fs;

// Format is a file format the module reads.
enum Format { Auto, Obj, Stl, Fbx }

// ModelError says why a file could not be loaded.
enum ModelError {
    from fs.IoError,
    UnknownFormat(str what),               // neither the name nor the bytes say FBX, OBJ or STL
    Syntax(str format, int line, str msg), // a text file that doesn't parse
    BadData(str format, str msg),          // a binary file that is cut short or inconsistent
    Unsupported(str format, str what),     // valid but not supported (FBX before 7.1, ...)
    Invalid(str msg),                      // validateDataStructure found a broken scene
}

impl ModelError {
    fn message(view self) : str {
        match self {
            UnknownFormat(w) => "unknown model format: {w}",
            Syntax(f, l, m) => "{f}:{l}: {m}",
            BadData(f, m) => "{f}: {m}",
            Unsupported(f, w) => "{f}: not supported: {w}",
            Invalid(m) => "invalid scene: {m}",
            _ => "{self}",
        }
    }
}

// ObjOptions are the OBJ importer's settings.
struct ObjOptions {
    bool readMaterials = true;        // read the mtllib files
    bool flipUvsOnLoad = false;       // v = 1 - v while reading
}

// FbxOptions are the FBX importer's settings, as Assimp's
// AI_CONFIG_IMPORT_FBX_*.
struct FbxOptions {
    bool readAllGeometryLayers = true;  // every uv and colour layer, not only the first
    bool readAllMaterials = false;      // materials no mesh uses too
    bool readMaterials = true;
    bool readTextures = true;           // texture references and embedded textures
    bool readCameras = true;
    bool readLights = true;
    bool readAnimations = true;
    bool readWeights = true;            // skins: bones and their weights
    bool readBlendShapes = true;        // morph targets and their animation
    bool strictMode = false;            // refuse files with problems instead of warning
    bool convertToMeters = false;       // scale by UnitScaleFactor to metres
    bool optimizeEmptyAnimationCurves = true;  // drop channels whose keys never change
    bool removeEmptyBones = true;       // drop bones without weights
}

// StlOptions are the STL importer's settings.
struct StlOptions {
    bool keepFacetNormals = true;       // use the file's facet normals (else none)
}

// Options are what load() reads and does.
struct Options {
    Format format = Format.Auto;
    Steps steps = Steps {};
    ObjOptions obj = ObjOptions {};
    FbxOptions fbx = FbxOptions {};
    StlOptions stl = StlOptions {};
    str baseDir = "";                   // where an OBJ's mtllib and textures are; set by load()
}

// formats lists the file extensions load() reads.
fn formats() : List<str> {
    var out = List<str>();
    ref out.push("fbx");
    ref out.push("obj");
    ref out.push("stl");
    out
}

// canLoad says load() reads files with this path's extension.
fn canLoad(view str path) : bool {
    let e = extension(path);
    e == "fbx" || e == "obj" || e == "stl"
}

// load reads a model file, then runs opts.steps over it.
fn load(str path, Options opts = Options {}) : Scene ! ModelError {
    let data = fs.read(path)?;
    var o = opts;
    if o.baseDir == "" { o.baseDir = dirName(path); }
    var f = o.format;
    if f == Format.Auto { f = detect(data, extension(path)); }
    if f == Format.Auto { return ModelError.UnknownFormat(path); }
    o.format = f;
    var s = loadBytes(data, o)?;
    if !s.meta.has("SourceAsset_FileName") { ref s.meta.set("SourceAsset_FileName", MetaValue.Str(baseName(path))); }
    s
}

// loadBytes reads a model held in memory. opts.format, or the bytes,
// say which format it is; an OBJ's material files are read from
// opts.baseDir.
fn loadBytes(view List<u8> data, Options opts = Options {}) : Scene ! ModelError {
    var f = opts.format;
    if f == Format.Auto { f = detect(data, ""); }
    var s = match f {
        Obj => loadObj(data, opts)?,
        Stl => loadStl(data, opts)?,
        Fbx => loadFbx(data, opts)?,
        Auto => { return ModelError.UnknownFormat("the bytes match no format"); },
    };
    finishImport(ref s);
    var st = opts.steps;
    if st.textureDir == "" { st.textureDir = opts.baseDir; }
    process(ref s, st)?;
    s
}

// detect guesses a format from the bytes, then the extension.
fn detect(view List<u8> data, view str ext) : Format unsafe {
    let p = data.asSlice().data();
    let n = data.len;
    if n >= 20 && startsWithBytes(p, n, "Kaydara FBX Binary") { return Format.Fbx; }
    if ext == "fbx" { return Format.Fbx; }
    if ext == "stl" { return Format.Stl; }
    if ext == "obj" { return Format.Obj; }
    // a binary STL is 84 bytes and 50 per triangle
    if n >= 84 && 84 + 50 * rdU32(p, 80) == n { return Format.Stl; }
    // skip leading blanks for the text formats
    var i = 0;
    while i < n && (p[i] == 32 || p[i] == 9 || p[i] == 10 || p[i] == 13) { i += 1; }
    let q = mem.offset(p, i);
    let m = n - i;
    if startsWithBytes(q, m, "; FBX") || startsWithBytes(q, m, "FBXHeaderExtension") { return Format.Fbx; }
    if startsWithBytes(q, m, "solid") {
        // an ASCII STL has facets; a binary one can start with "solid" too
        let k = n < 1024 ? n : 1024;
        if findBytes(p, k, "facet") >= 0 || findBytes(p, k, "endsolid") >= 0 { return Format.Stl; }
    }
    let k = n < 4096 ? n : 4096;
    var lines = 0;
    var objLike = 0;
    var j = 0;
    while j < k && lines < 64 {
        var e = j;
        while e < k && p[e] != 10 { e += 1; }
        if e - j >= 2 {
            let a = p[j];
            let b = p[j + 1];
            if (a == 118 && (b == 32 || b == 116 || b == 110)) || (a == 102 && b == 32) || startsWithBytes(mem.offset(p, j), e - j, "mtllib") || startsWithBytes(mem.offset(p, j), e - j, "usemtl") || (a == 111 && b == 32) || (a == 103 && b == 32) {
                objLike += 1;
            }
        }
        lines += 1;
        j = e + 1;
    }
    if objLike > 0 { return Format.Obj; }
    Format.Auto
}

fn startsWithBytes(*u8 p, int n, view str s) : bool unsafe {
    if n < s.len { return false; }
    for i in 0..s.len { if p[i] != s.byteAt(i) { return false; } }
    true
}

fn findBytes(*u8 p, int n, view str s) : int unsafe {
    let k = s.len;
    var i = 0;
    while i + k <= n {
        var ok = true;
        for j in 0..k {
            if p[i + j] != s.byteAt(j) {
                ok = false;
                break;
            }
        }
        if ok { return i; }
        i += 1;
    }
    -1
}

// finishImport fills what every importer leaves for the end: face
// kinds, bounds, and the incomplete flag.
fn finishImport(ref Scene s) {
    if s.nodes.len == 0 { ref s.nodes.push(Node { name: "RootNode" }); }
    for m in ref s.meshes {
        ref m.updatePrimitives();
        ref m.computeBounds();
    }
    if s.materials.len == 0 && s.meshes.len > 0 { ref s.materials.push(defaultMaterial()); }
    s.incomplete = s.meshes.len == 0;
}

// defaultMaterial is what meshes without one get, as Assimp's
// "DefaultMaterial": light grey and Gouraud shaded.
fn defaultMaterial() : Material {
    Material { name: "DefaultMaterial", diffuse: vec3(0.6), baseColor: vec4(0.6, 0.6, 0.6, 1.0) }
}
