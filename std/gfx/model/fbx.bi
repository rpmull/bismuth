// FBX 2011 and later (versions 7.1 to 7.7), binary and ASCII, into a
// Scene, as Assimp's FBX importer does:
//
// - Models become nodes with their full transform (translation, rotation
//   in any order, scaling, pre- and post-rotation, pivots and offsets).
//   Geometric transforms are baked into the meshes.
// - Meshes are split by material; normals, tangents, binormals, every uv
//   and colour layer, by polygon vertex, control point, polygon or all
//   the same, direct or indexed.
// - Skins become bones (offset = TransformLink^-1 * Transform) with their
//   weights; blend shapes become morph targets.
// - Materials (Lambert, Phong, Maya and 3ds Max PBR properties) with their
//   textures and uv transforms; embedded textures (Video content).
// - Cameras, lights, line geometry.
// - Animation stacks become animations: each animated node is sampled at
//   every key time through the full transform; blend shape channels
//   become morph animations.
// - GlobalSettings go into scene.meta (UpAxis, UnitScaleFactor, ...).

import std.encoding.base64;

struct FbxObj {
    int node;          // its record
    int id;
    str kind;          // record name: Model, Geometry, Material, ...
    str sub;           // its class: Mesh, LimbNode, Skin, Cluster, ...
    str name;          // without the "Class::" prefix
}

struct FbxConn {
    int child;
    int parent;        // -1: the scene root
    str prop;          // the property of the parent for OP connections
}

// FbxCurve is an animation curve's keys.
struct FbxCurve {
    List<int> times = List<int>();
    List<f32> values = List<f32>();
    List<bool> step = List<bool>();
}

// FbxMorphRef ties a blend shape channel to the target it made.
struct FbxMorphRef {
    int channel;
    int mesh;
    int target;
}

// FbxXform is the static part of a model's transform.
struct FbxXform {
    vec3 t = vec3(0);
    vec3 r = vec3(0);
    vec3 s = vec3(1);
    vec3 rotOffset = vec3(0);
    vec3 rotPivot = vec3(0);
    vec3 preRot = vec3(0);
    vec3 postRot = vec3(0);
    vec3 scaleOffset = vec3(0);
    vec3 scalePivot = vec3(0);
    RotationOrder order = RotationOrder.Xyz;
}

struct Fbx {
    FbxDoc doc;
    FbxOptions o;
    List<FbxObj> objs = List<FbxObj>();
    Map<int, int> byId = Map<int, int>();
    List<FbxConn> conns = List<FbxConn>();
    List<List<int>> up = List<List<int>>();
    List<List<int>> down = List<List<int>>();
    List<int> top = List<int>();
    Map<str, int> templates = Map<str, int>();
    f64 fps = 30.0;
    Scene s;
    List<str> nodeName = List<str>();        // per object: unique node name (models)
    List<int> modelNode = List<int>();       // per object: scene node, -1
    Map<int, int> materials = Map<int, int>();
    Map<int, int> videos = Map<int, int>();
    Map<str, List<int>> meshCache = Map<str, List<int>>();
    List<FbxMorphRef> morphs = List<FbxMorphRef>();
    List<(int, int, str)> texUv = List<(int, int, str)>();   // material, texture, uv set name
    int defaultMat = -1;
}

fn loadFbx(view List<u8> data, view Options opts) : Scene ! ModelError {
    var doc = parseFbx(data)?;
    if doc.version != 0 && doc.version < 7100 {
        return ModelError.Unsupported("FBX", "version {doc.version} files (FBX 2010 and older); save as FBX 2011 or later");
    }
    var f = Fbx { doc: mem.take(doc), o: opts.fbx, s: Scene.new() };
    fbxIndex(ref f)?;
    fbxGlobals(ref f);
    fbxNodes(ref f)?;
    if f.o.readAllMaterials && f.o.readMaterials {
        for i in 0..f.objs.len { if f.objs[i].kind == "Material" { fbxMaterial(ref f, i); } }
    }
    fbxResolveUvSets(ref f);
    if f.o.readAnimations { fbxAnimations(ref f); }
    if f.o.convertToMeters {
        let unit = f.s.meta.getFloat("UnitScaleFactor") ?? 1.0;
        if unit != 100.0 { f.s.nodes[0].transform = mat4.scale(vec3(f32(unit / 100.0))) * f.s.nodes[0].transform; }
    }
    ref f.s.meta.set("SourceAsset_Format", MetaValue.Str(f.doc.binary ? "Autodesk FBX (binary)" : "Autodesk FBX (ASCII)"));
    ref f.s.meta.set("SourceAsset_FormatVersion", MetaValue.Int(f.doc.version));
    let hdr = f.doc.child(0, "FBXHeaderExtension");
    if hdr != null {
        let creator = f.doc.childStr(hdr, "Creator");
        if creator != null { ref f.s.meta.set("SourceAsset_Generator", MetaValue.Str(creator)); }
    }
    let creator2 = f.doc.childStr(0, "Creator");
    if creator2 != null && !f.s.meta.has("SourceAsset_Generator") { ref f.s.meta.set("SourceAsset_Generator", MetaValue.Str(creator2)); }
    if f.o.strictMode && f.s.warnings.len > 0 { return ModelError.BadData("FBX", f.s.warnings[0]); }
    mem.take(f.s)
}

fn fbxSeconds(int ticks) : f64 { f64(ticks) / 46186158000.0 }

// ---------------------------------------------------------------- objects and connections

// stripClass drops "Class::" from an object name.
fn stripClass(view str s) : str {
    let at = s.find("::");
    if at == null { return s; }
    s.sub(at + 2, s.len)
}

fn fbxIndex(ref Fbx f) : void ! ModelError {
    let objects = f.doc.child(0, "Objects");
    if objects == null { return ModelError.BadData("FBX", "no Objects section"); }
    for c in f.doc.nodes[objects].children {
        let id = f.doc.intAt(c, 0);
        if id == null { continue; }
        let i = f.objs.len;
        ref f.objs.push(FbxObj {
            node: c,
            id: id,
            kind: f.doc.nodes[c].name,
            sub: f.doc.strAt(c, 2) ?? "",
            name: stripClass(f.doc.strAt(c, 1) ?? ""),
        });
        ref f.byId.set(id, i);
        ref f.up.push(List<int>());
        ref f.down.push(List<int>());
        ref f.nodeName.push("");
        ref f.modelNode.push(-1);
    }
    let cs = f.doc.child(0, "Connections");
    if cs != null {
        for c in f.doc.childrenNamed(cs, "C") {
            let kind = f.doc.strAt(c, 0) ?? "";
            let a = f.doc.intAt(c, 1);
            let b = f.doc.intAt(c, 2);
            if a == null || b == null { continue; }
            let child = f.byId.get(a);
            if child == null { continue; }
            var parent = -1;
            if b != 0 {
                let pp = f.byId.get(b);
                if pp == null { continue; }
                parent = pp;
            }
            let prop = kind == "OP" || kind == "PP" ? (f.doc.strAt(c, 3) ?? "") : "";
            let ci = f.conns.len;
            ref f.conns.push(FbxConn { child: child, parent: parent, prop: prop });
            ref f.up[child].push(ci);
            if parent >= 0 { ref f.down[parent].push(ci); } else { ref f.top.push(ci); }
        }
    }
    let defs = f.doc.child(0, "Definitions");
    if defs != null {
        for ot in f.doc.childrenNamed(defs, "ObjectType") {
            let kind = f.doc.strAt(ot, 0) ?? "";
            let tmpl = f.doc.child(ot, "PropertyTemplate");
            if tmpl == null { continue; }
            let props = f.doc.child(tmpl, "Properties70");
            if props != null && !f.templates.has(kind) { ref f.templates.set(kind, props); }
        }
    }
    // unique node names for the models
    var used = Map<str, int>();
    for i in 0..f.objs.len {
        if f.objs[i].kind != "Model" { continue; }
        var nm = f.objs[i].name;
        if nm == "" { nm = "Model"; }
        let seen = used.get(nm);
        if seen != null {
            var k = seen;
            var cand = "{nm}_{k}";
            while used.has(cand) {
                k += 1;
                cand = "{nm}_{k}";
            }
            ref used.set(nm, k + 1);
            ref used.set(cand, 1);
            nm = cand;
        } else {
            ref used.set(nm, 1);
        }
        f.nodeName[i] = nm;
    }
}

// childrenOf lists the objects of a kind connected below obj ("" any).
fn childrenOf(view Fbx f, int obj, view str kind) : List<int> {
    var out = List<int>();
    for ci in f.down[obj] {
        let c = f.conns[ci].child;
        if kind == "" || f.objs[c].kind == kind { ref out.push(c); }
    }
    out
}

// parentsOf lists the objects of a kind obj is connected below.
fn parentsOf(view Fbx f, int obj, view str kind) : List<int> {
    var out = List<int>();
    for ci in f.up[obj] {
        let p = f.conns[ci].parent;
        if p >= 0 && (kind == "" || f.objs[p].kind == kind) { ref out.push(p); }
    }
    out
}

// ---------------------------------------------------------------- properties

// findP finds property name in a Properties70 record.
fn findP(view FbxDoc d, int props, view str name) : int? {
    if props < 0 { return null; }
    for c in d.nodes[props].children {
        if d.nodes[c].name == "P" && d.nodes[c].props.len > 0 {
            match d.nodes[c].props[0] {
                Str(v) => { if v == name { return c; } },
                _ => { },
            }
        }
    }
    null
}

// pOf finds an object's property, in its Properties70 or its kind's
// template.
fn pOf(view Fbx f, int obj, view str name) : int? {
    let props = f.doc.child(f.objs[obj].node, "Properties70");
    if props != null {
        let hit = findP(f.doc, props, name);
        if hit != null { return hit; }
    }
    let t = f.templates.get(f.objs[obj].kind);
    if t != null { return findP(f.doc, t, name); }
    null
}

// hasOwnP says the object itself (not its template) sets a property.
fn hasOwnP(view Fbx f, int obj, view str name) : bool {
    let props = f.doc.child(f.objs[obj].node, "Properties70");
    if props == null { return false; }
    findP(f.doc, props, name) != null
}

fn pVec3At(view FbxDoc d, int p, vec3 def) : vec3 {
    let x = d.floatAt(p, 4);
    let y = d.floatAt(p, 5);
    let z = d.floatAt(p, 6);
    if x == null { return def; }
    if y == null || z == null { return vec3(f32(x)); }
    vec3(f32(x), f32(y), f32(z))
}

fn pVec3(view Fbx f, int obj, view str name, vec3 def) : vec3 {
    let p = pOf(f, obj, name);
    if p == null { return def; }
    pVec3At(f.doc, p, def)
}

fn pFloat(view Fbx f, int obj, view str name, f64 def) : f64 {
    let p = pOf(f, obj, name);
    if p == null { return def; }
    f.doc.floatAt(p, 4) ?? def
}

fn pInt(view Fbx f, int obj, view str name, int def) : int {
    let p = pOf(f, obj, name);
    if p == null { return def; }
    f.doc.intAt(p, 4) ?? def
}

fn pStr(view Fbx f, int obj, view str name, str def) : str {
    let p = pOf(f, obj, name);
    if p == null { return def; }
    f.doc.strAt(p, 4) ?? def
}

// pMeta is a P record's value as metadata.
fn pMeta(view FbxDoc d, int p) : MetaValue? {
    let n = d.nodes[p].props.len;
    if n <= 4 { return null; }
    let ty = d.strAt(p, 1) ?? "";
    if n >= 7 {
        let v = pVec3At(d, p, vec3(0));
        return MetaValue.Vec3(v);
    }
    let s = d.strAt(p, 4);
    if s != null { return MetaValue.Str(s); }
    if ty == "bool" || ty == "Bool" { return MetaValue.Bool((d.intAt(p, 4) ?? 0) != 0); }
    if ty == "int" || ty == "Integer" || ty == "enum" || ty == "KTime" || ty == "ULongLong" || ty == "Short" {
        let iv = d.intAt(p, 4);
        if iv != null { return MetaValue.Int(iv); }
    }
    let fv = d.floatAt(p, 4);
    if fv != null { return MetaValue.Float(fv); }
    null
}

// ---------------------------------------------------------------- global settings

fn fbxGlobals(ref Fbx f) {
    let gs = f.doc.child(0, "GlobalSettings");
    if gs == null { return; }
    let props = f.doc.child(gs, "Properties70");
    if props == null { return; }
    for c in f.doc.nodes[props].children {
        if f.doc.nodes[c].name != "P" { continue; }
        let key = f.doc.strAt(c, 0);
        if key == null { continue; }
        let v = pMeta(f.doc, c);
        if v != null { ref f.s.meta.set(key, v); }
    }
    let mode = f.s.meta.getInt("TimeMode") ?? 0;
    f.fps = fbxFrameRate(mode);
    if mode == 14 { f.fps = f.s.meta.getFloat("CustomFrameRate") ?? 30.0; }
    if f.fps <= 0.0 { f.fps = 30.0; }
    ref f.s.meta.set("FrameRate", MetaValue.Float(f.fps));
}

// fbxFrameRate is the frames per second of an FBX time mode.
fn fbxFrameRate(int mode) : f64 {
    if mode == 1 { return 120.0; }
    if mode == 2 { return 100.0; }
    if mode == 3 { return 60.0; }
    if mode == 4 { return 50.0; }
    if mode == 5 { return 48.0; }
    if mode == 8 || mode == 9 { return 29.97; }
    if mode == 10 { return 25.0; }
    if mode == 11 { return 24.0; }
    if mode == 12 { return 1000.0; }
    if mode == 13 { return 23.976; }
    if mode == 15 { return 96.0; }
    if mode == 16 { return 72.0; }
    if mode == 17 { return 59.94; }
    if mode == 18 { return 119.88; }
    30.0
}

// ---------------------------------------------------------------- nodes

fn fbxXform(view Fbx f, int model) : FbxXform {
    let ord = pInt(f, model, "RotationOrder", 0);
    FbxXform {
        t: pVec3(f, model, "Lcl Translation", vec3(0)),
        r: pVec3(f, model, "Lcl Rotation", vec3(0)),
        s: pVec3(f, model, "Lcl Scaling", vec3(1)),
        rotOffset: pVec3(f, model, "RotationOffset", vec3(0)),
        rotPivot: pVec3(f, model, "RotationPivot", vec3(0)),
        preRot: pVec3(f, model, "PreRotation", vec3(0)),
        postRot: pVec3(f, model, "PostRotation", vec3(0)),
        scaleOffset: pVec3(f, model, "ScalingOffset", vec3(0)),
        scalePivot: pVec3(f, model, "ScalingPivot", vec3(0)),
        order: match ord {
            1 => RotationOrder.Xzy,
            2 => RotationOrder.Yzx,
            3 => RotationOrder.Yxz,
            4 => RotationOrder.Zxy,
            5 => RotationOrder.Zyx,
            6 => RotationOrder.SphericXyz,
            _ => RotationOrder.Xyz,
        },
    }
}

// fbxLocal is FBX's node transform:
// T * Roff * Rp * Rpre * R * Rpost^-1 * Rp^-1 * Soff * Sp * S * Sp^-1.
fn fbxLocal(view FbxXform x, vec3 t, vec3 r, vec3 s) : mat4 {
    var m = mat4.translate(t + x.rotOffset + x.rotPivot);
    if x.preRot != vec3(0) { m = m * eulerMatrix(x.preRot, RotationOrder.Xyz); }
    m = m * eulerMatrix(r, x.order);
    if x.postRot != vec3(0) { m = m * inverse(eulerMatrix(x.postRot, RotationOrder.Xyz)); }
    m = m * mat4.translate(x.scaleOffset + x.scalePivot - x.rotPivot);
    m = m * mat4.scale(s);
    if x.scalePivot != vec3(0) { m = m * mat4.translate(-x.scalePivot); }
    m
}

// fbxGeometric is a model's geometric transform, applied to its
// geometry only.
fn fbxGeometric(view Fbx f, int model) : mat4 {
    let t = pVec3(f, model, "GeometricTranslation", vec3(0));
    let r = pVec3(f, model, "GeometricRotation", vec3(0));
    let s = pVec3(f, model, "GeometricScaling", vec3(1));
    mat4.translate(t) * eulerMatrix(r, RotationOrder.Xyz) * mat4.scale(s)
}

fn fbxNodes(ref Fbx f) : void ! ModelError {
    // models under the root, or under something that is not a model
    for i in 0..f.objs.len {
        if f.objs[i].kind != "Model" { continue; }
        if parentsOf(f, i, "Model").len > 0 { continue; }
        fbxAddModel(ref f, i, 0)?;
    }
}

fn fbxAddModel(ref Fbx f, int model, int parent) : void ! ModelError {
    if f.modelNode[model] >= 0 { return; }     // a cycle, or reached twice
    let x = fbxXform(f, model);
    let local = fbxLocal(x, x.t, x.r, x.s);
    let ni = ref f.s.addNode(f.nodeName[model], parent, local);
    f.modelNode[model] = ni;
    // user properties become metadata
    let props = f.doc.child(f.objs[model].node, "Properties70");
    if props != null {
        for c in f.doc.nodes[props].children {
            if f.doc.nodes[c].name != "P" { continue; }
            let flags = f.doc.strAt(c, 3) ?? "";
            if !flags.contains("U") { continue; }
            let key = f.doc.strAt(c, 0);
            let v = pMeta(f.doc, c);
            if key != null && v != null { ref f.s.nodes[ni].meta.set(key, v); }
        }
    }
    ref f.s.nodes[ni].meta.set("IsNull", MetaValue.Bool(f.objs[model].sub == "Null"));
    for a in childrenOf(f, model, "NodeAttribute") {
        let sub = f.objs[a].sub;
        if sub == "Camera" && f.o.readCameras { fbxCamera(ref f, a, f.nodeName[model]); }
        if sub == "Light" && f.o.readLights { fbxLight(ref f, a, f.nodeName[model]); }
    }
    for g in childrenOf(f, model, "Geometry") {
        let ms = fbxGeometry(ref f, g, model)?;
        for mi in ms { ref f.s.nodes[ni].meshes.push(mi); }
    }
    for c in childrenOf(f, model, "Model") { fbxAddModel(ref f, c, ni)?; }
}

// ---------------------------------------------------------------- cameras and lights

fn fbxCamera(ref Fbx f, int a, view str name) {
    var c = Camera { name: name, position: vec3(0), lookAt: vec3(1, 0, 0), up: vec3(0, 1, 0) };
    let aw = pFloat(f, a, "AspectWidth", 0.0);
    let ah = pFloat(f, a, "AspectHeight", 0.0);
    if aw > 0.0 && ah > 0.0 { c.aspect = f32(aw / ah); }
    var fov = -1.0f64;
    if hasOwnP(f, a, "FieldOfView") {
        fov = pFloat(f, a, "FieldOfView", 40.0);
    } else {
        let focal = pFloat(f, a, "FocalLength", 0.0);
        let film = pFloat(f, a, "FilmWidth", 0.0);
        if focal > 0.0 && film > 0.0 {
            fov = f64(2.0 * atan2(f32(film * 25.4 * 0.5), f32(focal)).degrees());
        } else {
            fov = pFloat(f, a, "FieldOfView", 40.0);
        }
    }
    c.horizontalFov = f32(fov) * 0.5 * 0.017453292;
    c.near = f32(pFloat(f, a, "NearPlane", 0.1));
    c.far = f32(pFloat(f, a, "FarPlane", 1000.0));
    if pInt(f, a, "CameraProjectionType", 0) == 1 { c.orthographicWidth = f32(pFloat(f, a, "OrthoZoom", 1.0)); }
    ref f.s.cameras.push(c);
}

fn fbxLight(ref Fbx f, int a, view str name) {
    var l = Light { name: name, position: vec3(0), direction: vec3(0, -1, 0), up: vec3(0, 0, -1) };
    l.kind = match pInt(f, a, "LightType", 0) {
        1 => LightType.Directional,
        2 => LightType.Spot,
        3 => LightType.Area,
        _ => LightType.Point,
    };
    let color = pVec3(f, a, "Color", vec3(1));
    let intensity = f32(pFloat(f, a, "Intensity", 100.0) / 100.0);
    l.diffuse = color * intensity;
    l.specular = color * intensity;
    match pInt(f, a, "DecayType", 2) {
        0 => { l.attenuationConstant = 1.0; },
        1 => {
            l.attenuationConstant = 0.0;
            l.attenuationLinear = 1.0;
        },
        _ => {
            l.attenuationConstant = 0.0;
            l.attenuationQuadratic = 1.0;
        },
    }
    if l.kind == LightType.Directional {
        l.attenuationConstant = 1.0;
        l.attenuationLinear = 0.0;
        l.attenuationQuadratic = 0.0;
    }
    l.innerCone = f32(pFloat(f, a, "InnerAngle", 0.0)) * 0.017453292;
    l.outerCone = f32(pFloat(f, a, "OuterAngle", 45.0)) * 0.017453292;
    if l.kind == LightType.Area {
        let w = f32(pFloat(f, a, "AreaLightWidth", 1.0));
        let h = f32(pFloat(f, a, "AreaLightHeight", 1.0));
        l.size = vec2(w, h);
    }
    ref f.s.lights.push(l);
}

// ---------------------------------------------------------------- geometry

// FbxLayer is one layer element of a mesh: values for polygon vertices,
// control points or polygons.
struct FbxLayer {
    str name = "";
    str mapping = "";
    bool indexed = false;
    List<f64> data = List<f64>();
    List<int> index = List<int>();
    int width = 3;
}

fn fbxLayer(view FbxDoc d, int el, view str dataName, view str indexName, int width) : FbxLayer {
    var l = FbxLayer { width: width };
    l.name = d.childStr(el, "Name") ?? "";
    l.mapping = d.childStr(el, "MappingInformationType") ?? "ByPolygonVertex";
    let rt = d.childStr(el, "ReferenceInformationType") ?? "Direct";
    l.indexed = rt == "IndexToDirect" || rt == "Index";
    l.data = d.childFloats(el, dataName);
    if l.indexed { l.index = d.childInts(el, indexName); }
    l
}

// slot is the value index a polygon vertex reads, or -1.
fn layerSlot(view FbxLayer l, int pv, int poly, int cp) : int {
    var i = pv;
    if l.mapping == "ByVertice" || l.mapping == "ByVertex" || l.mapping == "ByControlPoint" { i = cp; }
    else if l.mapping == "ByPolygon" { i = poly; }
    else if l.mapping == "AllSame" { i = 0; }
    if l.indexed {
        if i < 0 || i >= l.index.len { return -1; }
        i = l.index[i];
    }
    if i < 0 || (i + 1) * l.width > l.data.len { return -1; }
    i
}

fn layerVec3(view FbxLayer l, int pv, int poly, int cp) : vec3 {
    let i = layerSlot(l, pv, poly, cp);
    if i < 0 { return vec3(0); }
    let o = i * l.width;
    vec3(f32(l.data[o]), f32(l.data[o + 1]), f32(l.data[o + 2]))
}

fn layerVec4(view FbxLayer l, int pv, int poly, int cp) : vec4 {
    let i = layerSlot(l, pv, poly, cp);
    if i < 0 { return vec4(1); }
    let o = i * l.width;
    vec4(f32(l.data[o]), f32(l.data[o + 1]), f32(l.data[o + 2]), l.width > 3 ? f32(l.data[o + 3]) : 1.0)
}

fn layerVec2(view FbxLayer l, int pv, int poly, int cp) : vec3 {
    let i = layerSlot(l, pv, poly, cp);
    if i < 0 { return vec3(0); }
    let o = i * l.width;
    vec3(f32(l.data[o]), f32(l.data[o + 1]), 0.0)
}

// fbxGeometry converts a geometry as drawn by a model, giving the scene
// meshes (one per material).
fn fbxGeometry(ref Fbx f, int g, int model) : List<int> ! ModelError {
    let sub = f.objs[g].sub;
    if sub != "Mesh" && sub != "Line" { return List<int>(); }
    let geo = fbxGeometric(f, model);
    let mats = childrenOf(f, model, "Material");
    var key = "{g}/";
    for m in mats { key = "{key}{m},"; }
    if !isIdentity(geo) { key = "{key}/{model}"; }
    let cached = f.meshCache.get(key);
    if cached != null { return cached; }
    var out = List<int>();
    if sub == "Line" { out = fbxLine(ref f, g, model, geo); } else { out = fbxMesh(ref f, g, model, geo, mats)?; }
    ref f.meshCache.set(key, out);
    out
}

// fbxMaterialSlot is the scene material for a model's material slot.
fn fbxMaterialSlot(ref Fbx f, view List<int> mats, int slot) : int {
    if f.o.readMaterials && slot >= 0 && slot < mats.len { return fbxMaterial(ref f, mats[slot]); }
    if f.defaultMat < 0 {
        f.defaultMat = f.s.materials.len;
        ref f.s.materials.push(defaultMaterial());
    }
    f.defaultMat
}

fn fbxLine(ref Fbx f, int g, int model, view mat4 geo) : List<int> {
    let node = f.objs[g].node;
    let pts = f.doc.childFloats(node, "Points");
    let idx = f.doc.childInts(node, "PointsIndex");
    var m = Mesh { name: f.nodeName[model] };
    var run = List<u32>();
    for raw in idx {
        let end = raw < 0;
        let c = end ? -raw - 1 : raw;
        if c * 3 + 2 < pts.len {
            ref run.push(u32(m.positions.len));
            ref m.positions.push(transformPoint(geo, vec3(f32(pts[3 * c]), f32(pts[3 * c + 1]), f32(pts[3 * c + 2]))));
        }
        if end {
            if run.len == 1 {
                ref m.indices.push(run[0]);
                ref m.faceSizes.push(1);
            }
            for k in 0..run.len - 1 {
                ref m.indices.push(run[k]);
                ref m.indices.push(run[k + 1]);
                ref m.faceSizes.push(2);
            }
            ref run.clear();
        }
    }
    var out = List<int>();
    if m.faceSizes.len == 0 { return out; }
    let mats = childrenOf(f, model, "Material");
    m.material = fbxMaterialSlot(ref f, mats, 0);
    ref out.push(f.s.meshes.len);
    ref f.s.meshes.push(m);
    out
}

fn fbxMesh(ref Fbx f, int g, int model, view mat4 geo, view List<int> mats) : List<int> ! ModelError {
    let node = f.objs[g].node;
    let raw = f.doc.childFloats(node, "Vertices");
    let pvi = f.doc.childInts(node, "PolygonVertexIndex");
    let ncp = raw.len / 3;
    if raw.len % 3 != 0 { ref f.s.warnings.push("FBX: geometry {f.objs[g].name} has {raw.len} vertex values, not a multiple of 3"); }
    // polygons: corner -> control point, polygon starts
    var cps = List<int>.withCapacity(pvi.len);
    var polyStart = List<int>();
    var startNext = true;
    for v in pvi {
        if startNext {
            ref polyStart.push(cps.len);
            startNext = false;
        }
        let c = v < 0 ? -v - 1 : v;
        if c >= ncp { return ModelError.BadData("FBX", "geometry {f.objs[g].name} uses control point {c} of {ncp}"); }
        ref cps.push(c);
        if v < 0 { startNext = true; }
    }
    if !startNext && cps.len > 0 { ref f.s.warnings.push("FBX: geometry {f.objs[g].name} ends inside a polygon"); }
    ref polyStart.push(cps.len);
    let npoly = polyStart.len - 1;
    // layers
    var normals = List<FbxLayer>();
    var tangents = List<FbxLayer>();
    var binormals = List<FbxLayer>();
    var uvs = List<FbxLayer>();
    var colors = List<FbxLayer>();
    var matLayer = -1;
    for c in f.doc.nodes[node].children {
        let nm = f.doc.nodes[c].name;
        if nm == "LayerElementNormal" && normals.len == 0 { ref normals.push(fbxLayer(f.doc, c, "Normals", "NormalsIndex", 3)); }
        else if nm == "LayerElementTangent" && tangents.len == 0 { ref tangents.push(fbxLayer(f.doc, c, "Tangents", "TangentsIndex", 3)); }
        else if nm == "LayerElementBinormal" && binormals.len == 0 { ref binormals.push(fbxLayer(f.doc, c, "Binormals", "BinormalsIndex", 3)); }
        else if nm == "LayerElementUV" && (f.o.readAllGeometryLayers || uvs.len == 0) && uvs.len < MAX_UV_SETS { ref uvs.push(fbxLayer(f.doc, c, "UV", "UVIndex", 2)); }
        else if nm == "LayerElementColor" && (f.o.readAllGeometryLayers || colors.len == 0) && colors.len < MAX_COLOR_SETS { ref colors.push(fbxLayer(f.doc, c, "Colors", "ColorIndex", 4)); }
        else if nm == "LayerElementMaterial" && matLayer < 0 { matLayer = c; }
    }
    // material slot of each polygon
    var polyMat = List<int>.withCapacity(npoly);
    let matIdx = matLayer >= 0 ? f.doc.childInts(matLayer, "Materials") : List<int>();
    let matMap = matLayer >= 0 ? (f.doc.childStr(matLayer, "MappingInformationType") ?? "AllSame") : "AllSame";
    for p in 0..npoly {
        var slot = 0;
        if matIdx.len > 0 { slot = matMap == "AllSame" ? matIdx[0] : (p < matIdx.len ? matIdx[p] : 0); }
        ref polyMat.push(slot);
    }
    var slots = List<int>();
    for s in polyMat { if !slots.contains(s) { ref slots.push(s); } }
    ref slots.sort();
    let gm = geo;
    let nrmM = normalMatrix(geo);
    var out = List<int>();
    for slot in slots {
        var m = Mesh { name: f.nodeName[model] };
        m.material = fbxMaterialSlot(ref f, mats, slot);
        // the output vertices of each control point, chained
        var first = List<int>.withCapacity(ncp);
        for i in 0..ncp { ref first.push(-1); }
        var next = List<int>();
        var cpOf = List<int>();
        for k in 0..uvs.len {
            ref m.uvs.push(List<vec3>());
            ref m.uvComponents.push(2);
            ref m.uvNames.push(uvs[k].name);
        }
        for k in 0..colors.len { ref m.colors.push(List<vec4>()); }
        for p in 0..npoly {
            if polyMat[p] != slot { continue; }
            let a = polyStart[p];
            let b = polyStart[p + 1];
            if b - a == 0 { continue; }
            for pv in a..b {
                let cp = cps[pv];
                let v = m.positions.len;
                ref m.positions.push(transformPoint(gm, vec3(f32(raw[3 * cp]), f32(raw[3 * cp + 1]), f32(raw[3 * cp + 2]))));
                if normals.len > 0 { ref m.normals.push(transformVector(nrmM, layerVec3(normals[0], pv, p, cp)).normalized); }
                if tangents.len > 0 && binormals.len > 0 {
                    ref m.tangents.push(transformVector(gm, layerVec3(tangents[0], pv, p, cp)).normalized);
                    ref m.bitangents.push(transformVector(gm, layerVec3(binormals[0], pv, p, cp)).normalized);
                }
                for k in 0..uvs.len { ref m.uvs[k].push(layerVec2(uvs[k], pv, p, cp)); }
                for k in 0..colors.len { ref m.colors[k].push(layerVec4(colors[k], pv, p, cp)); }
                ref m.indices.push(u32(v));
                ref next.push(first[cp]);
                ref cpOf.push(cp);
                first[cp] = v;
            }
            ref m.faceSizes.push(u32(b - a));
        }
        if determinant3(geo) < 0.0 { reverseFaces(ref m); }
        if f.o.readWeights { fbxSkin(ref f, g, ref m, first, next); }
        if f.o.readBlendShapes { fbxBlendShapes(ref f, g, ref m, first, next, geo, f.s.meshes.len); }
        ref out.push(f.s.meshes.len);
        ref f.s.meshes.push(m);
    }
    out
}

// fbxSkin adds the bones of a geometry's skins to a mesh made from it.
fn fbxSkin(ref Fbx f, int g, ref Mesh m, view List<int> first, view List<int> next) {
    for skin in childrenOf(f, g, "Deformer") {
        if f.objs[skin].sub != "Skin" { continue; }
        for cl in childrenOf(f, skin, "Deformer") {
            if f.objs[cl].sub != "Cluster" { continue; }
            let links = childrenOf(f, cl, "Model");
            if links.len == 0 { continue; }
            let node = f.objs[cl].node;
            let idx = f.doc.childInts(node, "Indexes");
            let wts = f.doc.childFloats(node, "Weights");
            let tr = fbxMatrix(f.doc.childFloats(node, "Transform"));
            let tl = fbxMatrix(f.doc.childFloats(node, "TransformLink"));
            var b = Bone { name: f.nodeName[links[0]], offset: inverse(tl) * tr };
            for k in 0..idx.len {
                let cp = idx[k];
                if cp < 0 || cp >= first.len || k >= wts.len { continue; }
                var v = first[cp];
                while v >= 0 {
                    ref b.weights.push(Weight { vertex: u32(v), weight: f32(wts[k]) });
                    v = next[v];
                }
            }
            if b.weights.len == 0 && f.o.removeEmptyBones { continue; }
            ref m.bones.push(b);
        }
    }
}

// fbxMatrix reads 16 numbers, column by column; anything else is the
// identity.
fn fbxMatrix(view List<f64> v) : mat4 {
    var m = mat4.identity();
    if v.len < 16 { return m; }
    for i in 0..16 { m.m[i] = f32(v[i]); }
    m
}

// fbxBlendShapes adds the shapes of a geometry's blend shape channels to
// a mesh made from it, as whole replacement positions and normals.
fn fbxBlendShapes(ref Fbx f, int g, ref Mesh m, view List<int> first, view List<int> next, view mat4 geo, int meshIndex) {
    let nrmM = normalMatrix(geo);
    for bs in childrenOf(f, g, "Deformer") {
        if f.objs[bs].sub != "BlendShape" { continue; }
        for ch in childrenOf(f, bs, "Deformer") {
            if f.objs[ch].sub != "BlendShapeChannel" { continue; }
            let chNode = f.objs[ch].node;
            let pct = f.doc.childFloat(chNode, "DeformPercent") ?? pFloat(f, ch, "DeformPercent", 0.0);
            var k = 0;
            for shape in childrenOf(f, ch, "Geometry") {
                if f.objs[shape].sub != "Shape" { continue; }
                let sn = f.objs[shape].node;
                let idx = f.doc.childInts(sn, "Indexes");
                let dv = f.doc.childFloats(sn, "Vertices");
                let dn = f.doc.childFloats(sn, "Normals");
                var t = MorphTarget { name: f.objs[shape].name == "" ? f.objs[ch].name : f.objs[shape].name };
                t.weight = k == 0 ? f32(pct / 100.0) : 0.0;
                t.positions = m.positions.clone();
                if m.normals.len > 0 { t.normals = m.normals.clone(); }
                var touched = false;
                for j in 0..idx.len {
                    let cp = idx[j];
                    if cp < 0 || cp >= first.len || 3 * j + 2 >= dv.len { continue; }
                    let d = transformVector(geo, vec3(f32(dv[3 * j]), f32(dv[3 * j + 1]), f32(dv[3 * j + 2])));
                    var dnv = vec3(0);
                    if 3 * j + 2 < dn.len { dnv = transformVector(nrmM, vec3(f32(dn[3 * j]), f32(dn[3 * j + 1]), f32(dn[3 * j + 2]))); }
                    var v = first[cp];
                    while v >= 0 {
                        t.positions[v] = t.positions[v] + d;
                        if t.normals.len > 0 {
                            let nn = t.normals[v] + dnv;
                            t.normals[v] = nn.length > 0.0 ? nn.normalized : t.normals[v];
                        }
                        touched = true;
                        v = next[v];
                    }
                }
                if !touched { continue; }
                ref f.morphs.push(FbxMorphRef { channel: ch, mesh: meshIndex, target: m.morphTargets.len });
                ref m.morphTargets.push(t);
                m.morphMethod = MorphMethod.Relative;
                k += 1;
            }
        }
    }
}

// ---------------------------------------------------------------- materials and textures

fn fbxMaterial(ref Fbx f, int obj) : int {
    let have = f.materials.get(obj);
    if have != null { return have; }
    let node = f.objs[obj].node;
    var m = Material { name: f.objs[obj].name };
    let sm = (f.doc.childStr(node, "ShadingModel") ?? pStr(f, obj, "ShadingModel", "phong")).toLower();
    m.shading = sm == "lambert" ? ShadingModel.Gouraud : ShadingModel.Phong;
    m.diffuse = fbxColor(f, obj, "DiffuseColor", "DiffuseFactor", "Diffuse", vec3(0.8));
    m.ambient = fbxColor(f, obj, "AmbientColor", "AmbientFactor", "Ambient", vec3(0));
    m.emissive = fbxColor(f, obj, "EmissiveColor", "EmissiveFactor", "Emissive", vec3(0));
    m.specular = fbxColor(f, obj, "SpecularColor", "", "Specular", vec3(0));
    m.reflective = fbxColor(f, obj, "ReflectionColor", "", "Reflection", vec3(0));
    m.transparent = pVec3(f, obj, "TransparentColor", vec3(0));
    m.transparencyFactor = f32(pFloat(f, obj, "TransparencyFactor", 0.0));
    if hasOwnP(f, obj, "Opacity") {
        m.opacity = f32(pFloat(f, obj, "Opacity", 1.0));
    } else if hasOwnP(f, obj, "TransparencyFactor") {
        let tc = m.transparent;
        m.opacity = (1.0 - (tc.x + tc.y + tc.z) / 3.0 * m.transparencyFactor).clampTo(0.0, 1.0);
    }
    m.shininess = f32(pOf(f, obj, "ShininessExponent") != null ? pFloat(f, obj, "ShininessExponent", 20.0) : pFloat(f, obj, "Shininess", 20.0));
    m.shininessStrength = f32(pFloat(f, obj, "SpecularFactor", 1.0));
    m.reflectivity = f32(pFloat(f, obj, "ReflectionFactor", 0.0));
    m.bumpScaling = f32(pFloat(f, obj, "BumpFactor", 1.0));
    m.baseColor = vec4(m.diffuse, m.opacity);
    // physically based properties from Maya (Stingray, Standard Surface) and 3ds Max
    var pbr = false;
    for name in ["Maya|base_color", "Maya|baseColor", "3dsMax|Parameters|base_color"] {
        if hasOwnP(f, obj, name) {
            let c = pVec3(f, obj, name, vec3(1));
            m.baseColor = vec4(c, m.opacity);
            pbr = true;
        }
    }
    for name in ["Maya|metalness", "Maya|metallic", "3dsMax|Parameters|metalness"] {
        if hasOwnP(f, obj, name) {
            m.metallic = f32(pFloat(f, obj, name, 0.0));
            pbr = true;
        }
    }
    for name in ["Maya|specular_roughness", "Maya|roughness", "3dsMax|Parameters|roughness"] {
        if hasOwnP(f, obj, name) {
            m.roughness = f32(pFloat(f, obj, name, 1.0));
            pbr = true;
        }
    }
    if hasOwnP(f, obj, "Maya|emission_color") { m.emissive = pVec3(f, obj, "Maya|emission_color", m.emissive); }
    if hasOwnP(f, obj, "Maya|coat") { m.clearcoat = f32(pFloat(f, obj, "Maya|coat", 0.0)); }
    if hasOwnP(f, obj, "Maya|coat_roughness") { m.clearcoatRoughness = f32(pFloat(f, obj, "Maya|coat_roughness", 0.0)); }
    if hasOwnP(f, obj, "Maya|transmission") { m.transmission = f32(pFloat(f, obj, "Maya|transmission", 0.0)); }
    if hasOwnP(f, obj, "Maya|sheen_color") { m.sheenColor = pVec3(f, obj, "Maya|sheen_color", vec3(0)); }
    if hasOwnP(f, obj, "Maya|sheen_roughness") { m.sheenRoughness = f32(pFloat(f, obj, "Maya|sheen_roughness", 0.0)); }
    if pbr { m.shading = ShadingModel.PbrMetallicRoughness; }
    // every property, as the file has it
    let props = f.doc.child(node, "Properties70");
    if props != null {
        for c in f.doc.nodes[props].children {
            if f.doc.nodes[c].name != "P" { continue; }
            let key = f.doc.strAt(c, 0);
            let v = pMeta(f.doc, c);
            if key != null && v != null { ref m.extra.set(key, v); }
        }
    }
    let idx = f.s.materials.len;
    ref f.s.materials.push(m);
    ref f.materials.set(obj, idx);
    if f.o.readTextures {
        let below = f.down[obj].clone();
        for ci in below {
            let c = f.conns[ci].child;
            let prop = f.conns[ci].prop;
            let kind = fbxTextureType(prop);
            if f.objs[c].kind == "Texture" {
                fbxAddTexture(ref f, idx, c, kind);
            } else if f.objs[c].kind == "LayeredTexture" {
                var layer = 0;
                for t in childrenOf(f, c, "Texture") {
                    fbxAddTexture(ref f, idx, t, kind);
                    if layer > 0 {
                        let n = f.s.materials[idx].textures.len;
                        f.s.materials[idx].textures[n - 1].op = TextureOp.Add;
                    }
                    layer += 1;
                }
            }
        }
    }
    idx
}

// fbxColor is a colour property times its factor (if any), or an older
// property of another name.
fn fbxColor(view Fbx f, int obj, view str name, view str factor, view str old, vec3 def) : vec3 {
    var c = def;
    if pOf(f, obj, name) != null { c = pVec3(f, obj, name, def); }
    else if pOf(f, obj, old) != null { c = pVec3(f, obj, old, def); }
    if factor != "" && pOf(f, obj, factor) != null { c = c * f32(pFloat(f, obj, factor, 1.0)); }
    c
}

fn fbxTextureType(view str prop) : TextureType {
    if prop == "DiffuseColor" || prop == "Diffuse" || prop == "Maya|TEX_color_map" || prop == "DiffuseFactor" { return TextureType.Diffuse; }
    if prop == "AmbientColor" || prop == "Ambient" || prop == "AmbientFactor" { return TextureType.Ambient; }
    if prop == "EmissiveColor" || prop == "Emissive" || prop == "EmissiveFactor" { return TextureType.Emissive; }
    if prop == "SpecularColor" || prop == "SpecularFactor" || prop == "Specular" { return TextureType.Specular; }
    if prop == "ShininessExponent" || prop == "Shininess" { return TextureType.Shininess; }
    if prop == "TransparentColor" || prop == "TransparencyFactor" || prop == "Opacity" { return TextureType.Opacity; }
    if prop == "ReflectionColor" || prop == "ReflectionFactor" { return TextureType.Reflection; }
    if prop == "DisplacementColor" || prop == "VectorDisplacementColor" || prop == "DisplacementFactor" { return TextureType.Displacement; }
    if prop == "NormalMap" || prop == "Maya|TEX_normal_map" || prop == "3dsMax|maps|normal_map" || prop == "Maya|normalCamera" { return TextureType.Normals; }
    if prop == "Bump" || prop == "BumpFactor" || prop == "3dsMax|maps|bump_map" { return TextureType.Height; }
    if prop == "Maya|base_color" || prop == "Maya|baseColor" || prop == "Maya|TEX_base_color_map" || prop == "3dsMax|maps|base_color_map" { return TextureType.BaseColor; }
    if prop == "Maya|metalness" || prop == "Maya|metallic" || prop == "Maya|TEX_metallic_map" || prop == "3dsMax|maps|metalness_map" { return TextureType.Metalness; }
    if prop == "Maya|specular_roughness" || prop == "Maya|roughness" || prop == "Maya|TEX_roughness_map" || prop == "3dsMax|maps|roughness_map" { return TextureType.DiffuseRoughness; }
    if prop == "Maya|TEX_ao_map" || prop == "3dsMax|maps|ao_map" { return TextureType.AmbientOcclusion; }
    if prop == "Maya|emission_color" || prop == "Maya|TEX_emissive_map" || prop == "3dsMax|maps|emission_map" { return TextureType.EmissionColor; }
    if prop == "Maya|sheen_color" { return TextureType.Sheen; }
    if prop == "Maya|coat" || prop == "Maya|coat_color" { return TextureType.Clearcoat; }
    if prop == "Maya|transmission" { return TextureType.Transmission; }
    TextureType.Unknown
}

fn fbxAddTexture(ref Fbx f, int mat, int tex, TextureType kind) {
    let node = f.objs[tex].node;
    var path = f.doc.childStr(node, "RelativeFilename") ?? "";
    if path == "" { path = f.doc.childStr(node, "FileName") ?? ""; }
    if path == "" { path = f.doc.childStr(node, "Filename") ?? ""; }
    var t = TextureRef { kind: kind, path: path };
    // uv transform
    let tr = pVec3(f, tex, "Translation", vec3(0));
    let sc = pVec3(f, tex, "Scaling", vec3(1));
    let rot = pVec3(f, tex, "Rotation", vec3(0));
    t.transform = UvTransform { translation: vec2(tr.x, tr.y), scaling: vec2(sc.x, sc.y), rotation: rot.z * 0.017453292 };
    let mt = f.doc.childFloats(node, "ModelUVTranslation");
    if mt.len >= 2 { t.transform.translation = vec2(f32(mt[0]), f32(mt[1])); }
    let ms = f.doc.childFloats(node, "ModelUVScaling");
    if ms.len >= 2 { t.transform.scaling = vec2(f32(ms[0]), f32(ms[1])); }
    t.wrapU = pInt(f, tex, "WrapModeU", 0) == 1 ? MapMode.Clamp : MapMode.Wrap;
    t.wrapV = pInt(f, tex, "WrapModeV", 0) == 1 ? MapMode.Clamp : MapMode.Wrap;
    // embedded image
    for v in childrenOf(f, tex, "Video") {
        let e = fbxVideo(ref f, v);
        if e >= 0 {
            t.path = "*{e}";
            break;
        }
    }
    let uvName = pStr(f, tex, "UVSet", "");
    let ti = f.s.materials[mat].textures.len;
    ref f.s.materials[mat].textures.push(t);
    if uvName != "" && uvName != "default" { ref f.texUv.push((mat, ti, uvName)); }
}

// fbxVideo embeds a Video's content, giving its scene texture, or -1.
fn fbxVideo(ref Fbx f, int v) : int {
    let have = f.videos.get(v);
    if have != null { return have; }
    let node = f.objs[v].node;
    let content = f.doc.child(node, "Content");
    if content == null { return -1; }
    var bytes = f.doc.rawAt(content, 0) ?? List<u8>();
    if bytes.len == 0 {
        // ASCII files hold base64 text, possibly in several strings
        var text = "";
        for k in 0..f.doc.nodes[content].props.len { text = text.concat(f.doc.strAt(content, k) ?? ""); }
        if text != "" {
            match base64.decode(text) {
                Ok(b) => { bytes = b; },
                Err(e) => { ref f.s.warnings.push("FBX: embedded texture {f.objs[v].name} is not base64"); },
            }
        }
    }
    if bytes.len == 0 { return -1; }
    var name = f.doc.childStr(node, "RelativeFilename") ?? "";
    if name == "" { name = f.doc.childStr(node, "Filename") ?? f.objs[v].name; }
    let idx = f.s.textures.len;
    ref f.s.textures.push(Texture { filename: name, formatHint: extension(name), width: bytes.len, height: 0, data: bytes });
    ref f.videos.set(v, idx);
    idx
}

// fbxResolveUvSets points textures that name a uv set at its index in
// the meshes using their material.
fn fbxResolveUvSets(ref Fbx f) {
    for i in 0..f.texUv.len {
        let mat = f.texUv[i].0;
        let ti = f.texUv[i].1;
        let want = f.texUv[i].2;
        var set = -1;
        for mi in 0..f.s.meshes.len {
            if f.s.meshes[mi].material != mat { continue; }
            for k in 0..f.s.meshes[mi].uvNames.len {
                if f.s.meshes[mi].uvNames[k] == want { set = k; }
            }
            break;
        }
        if set >= 0 { f.s.materials[mat].textures[ti].uvSet = set; }
    }
}

// ---------------------------------------------------------------- animation

// fbxCurve reads an AnimationCurve's keys.
fn fbxCurve(view Fbx f, int obj) : FbxCurve {
    let node = f.objs[obj].node;
    var c = FbxCurve {};
    c.times = f.doc.childInts(node, "KeyTime");
    let vals = f.doc.childFloats(node, "KeyValueFloat");
    for v in vals { ref c.values.push(f32(v)); }
    let flags = f.doc.childInts(node, "KeyAttrFlags");
    let refs = f.doc.childInts(node, "KeyAttrRefCount");
    // each flag word applies to refs[i] keys in turn
    var k = 0;
    for i in 0..flags.len {
        let count = i < refs.len ? refs[i] : c.times.len;
        let isStep = (flags[i] & 2) != 0;
        for _ in 0..count {
            if k >= c.times.len { break; }
            ref c.step.push(isStep);
            k += 1;
        }
    }
    while c.step.len < c.times.len { ref c.step.push(false); }
    let n = c.times.len < c.values.len ? c.times.len : c.values.len;
    ref c.times.truncate(n);
    ref c.values.truncate(n);
    ref c.step.truncate(n);
    c
}

// curveAt is a curve's value at a time (ticks).
fn curveAt(view FbxCurve c, int t) : f32 {
    let n = c.times.len;
    if t <= c.times[0] { return c.values[0]; }
    if t >= c.times[n - 1] { return c.values[n - 1]; }
    var lo = 0;
    var hi = n - 1;
    while hi - lo > 1 {
        let mid = (lo + hi) / 2;
        if c.times[mid] <= t { lo = mid; } else { hi = mid; }
    }
    if c.step[lo] { return c.values[lo]; }
    let span = f64(c.times[hi] - c.times[lo]);
    let a = span > 0.0 ? f32(f64(t - c.times[lo]) / span) : 0.0;
    c.values[lo] + (c.values[hi] - c.values[lo]) * a
}

// FbxChannel is a model's animated transform: three curves (or none)
// for each of translation, rotation and scaling.
struct FbxChannel {
    int model;
    List<FbxCurve> curves = List<FbxCurve>();   // 9: tx ty tz rx ry rz sx sy sz
    List<bool> has = List<bool>();
}

fn fbxAnimations(ref Fbx f) {
    for stack in 0..f.objs.len {
        if f.objs[stack].kind != "AnimationStack" { continue; }
        let layers = childrenOf(f, stack, "AnimationLayer");
        if layers.len == 0 { continue; }
        if layers.len > 1 { ref f.s.warnings.push("FBX: animation {f.objs[stack].name} has {layers.len} layers; they are combined, later ones winning"); }
        var anim = Animation { name: f.objs[stack].name, ticksPerSecond: f.fps };
        var chans = List<FbxChannel>();
        var morphKeys = List<(str, f64, int, f64)>();   // node, time, target, weight
        for layer in layers {
            for cn in childrenOf(f, layer, "AnimationCurveNode") {
                for ci in f.up[cn] {
                    let target = f.conns[ci].parent;
                    if target < 0 { continue; }
                    let prop = f.conns[ci].prop;
                    if f.objs[target].kind == "Model" {
                        var comp = -1;
                        if prop == "Lcl Translation" { comp = 0; }
                        else if prop == "Lcl Rotation" { comp = 3; }
                        else if prop == "Lcl Scaling" { comp = 6; }
                        if comp < 0 { continue; }
                        var ch = -1;
                        for k in 0..chans.len { if chans[k].model == target { ch = k; } }
                        if ch < 0 {
                            ch = chans.len;
                            var nc = FbxChannel { model: target };
                            for k in 0..9 {
                                ref nc.curves.push(FbxCurve {});
                                ref nc.has.push(false);
                            }
                            ref chans.push(nc);
                        }
                        for cc in f.down[cn] {
                            let curve = f.conns[cc].child;
                            if f.objs[curve].kind != "AnimationCurve" { continue; }
                            let axis = f.conns[cc].prop;
                            var a = -1;
                            if axis == "d|X" { a = 0; } else if axis == "d|Y" { a = 1; } else if axis == "d|Z" { a = 2; }
                            if a < 0 { continue; }
                            let cv = fbxCurve(f, curve);
                            if cv.times.len == 0 { continue; }
                            chans[ch].curves[comp + a] = cv;
                            chans[ch].has[comp + a] = true;
                        }
                    } else if f.objs[target].sub == "BlendShapeChannel" && prop == "DeformPercent" {
                        for cc in f.down[cn] {
                            let curve = f.conns[cc].child;
                            if f.objs[curve].kind != "AnimationCurve" { continue; }
                            let cv = fbxCurve(f, curve);
                            for r in f.morphs {
                                if r.channel != target { continue; }
                                let nodeName = fbxMeshNodeName(f, r.mesh);
                                if nodeName == "" { continue; }
                                for k in 0..cv.times.len {
                                    ref morphKeys.push((nodeName, fbxSeconds(cv.times[k]) * f.fps, r.target, f64(cv.values[k]) / 100.0));
                                }
                            }
                        }
                    }
                }
            }
        }
        var maxTime = 0.0f64;
        for ch in chans {
            let ni = f.modelNode[ch.model];
            if ni < 0 { continue; }
            let na = fbxSample(f, ch);
            if na.positions.len == 0 { continue; }
            let last = na.positions[na.positions.len - 1].time;
            if last > maxTime { maxTime = last; }
            ref anim.channels.push(na);
        }
        // morph keys, grouped by node, then time
        var names = List<str>();
        for e in morphKeys { if !names.contains(e.0) { ref names.push(e.0); } }
        for nmName in names {
            var mine = List<(f64, int, f64)>();
            for e in morphKeys { if e.0 == nmName { ref mine.push((e.1, e.2, e.3)); } }
            ref mine.sortByInPlace((a, b) => a.0 < b.0);
            var ma = MorphAnim { mesh: nmName };
            var i = 0;
            while i < mine.len {
                let t = mine[i].0;
                var key = MorphKey { time: t };
                while i < mine.len && mine[i].0 == t {
                    ref key.targets.push(mine[i].1);
                    ref key.weights.push(mine[i].2);
                    i += 1;
                }
                if t > maxTime { maxTime = t; }
                ref ma.keys.push(key);
            }
            ref anim.morphChannels.push(ma);
        }
        if anim.channels.len == 0 && anim.morphChannels.len == 0 { continue; }
        let stop = pInt(f, stack, "LocalStop", 0);
        let stopFrames = fbxSeconds(stop) * f.fps;
        anim.duration = stopFrames > maxTime ? stopFrames : maxTime;
        ref f.s.animations.push(anim);
    }
}

// fbxMeshNodeName is the name of the node drawing a mesh.
fn fbxMeshNodeName(view Fbx f, int mesh) : str {
    for n in f.s.nodes {
        if n.meshes.contains(mesh) { return n.name; }
    }
    ""
}

// fbxSample samples a model's animated transform at every key time of
// its curves, through the full FBX transform, as translation, rotation
// and scaling keys.
fn fbxSample(view Fbx f, view FbxChannel ch) : NodeAnim {
    let x = fbxXform(f, ch.model);
    var na = NodeAnim { node: f.nodeName[ch.model] };
    var times = List<int>();
    var allSame = true;
    for k in 0..9 {
        if !ch.has[k] { continue; }
        for t in ch.curves[k].times { ref times.push(t); }
        let stat = k < 3 ? x.t : (k < 6 ? x.r : x.s);
        let sv = k % 3 == 0 ? stat.x : (k % 3 == 1 ? stat.y : stat.z);
        for v in ch.curves[k].values { if v != sv { allSame = false; } }
    }
    if times.len == 0 { return na; }
    if allSame && f.o.optimizeEmptyAnimationCurves { return na; }
    ref times.sort();
    var uniq = List<int>();
    for t in times { if uniq.len == 0 || uniq[uniq.len - 1] != t { ref uniq.push(t); } }
    var prev = quat.identity();
    for ti in 0..uniq.len {
        let t = uniq[ti];
        var vals = List<f32>();
        var anyStep = false;
        for k in 0..9 {
            let stat = k < 3 ? x.t : (k < 6 ? x.r : x.s);
            let sv = k % 3 == 0 ? stat.x : (k % 3 == 1 ? stat.y : stat.z);
            if ch.has[k] {
                ref vals.push(curveAt(ch.curves[k], t));
                if curveStepAt(ch.curves[k], t) { anyStep = true; }
            } else {
                ref vals.push(sv);
            }
        }
        let m = fbxLocal(x, vec3(vals[0], vals[1], vals[2]), vec3(vals[3], vals[4], vals[5]), vec3(vals[6], vals[7], vals[8]));
        let d = decompose(m);
        var q = d.1;
        if ti > 0 && prev.x * q.x + prev.y * q.y + prev.z * q.z + prev.w * q.w < 0.0 { q = quat.new(-q.x, -q.y, -q.z, -q.w); }
        prev = q;
        let time = fbxSeconds(t) * f.fps;
        let interp = anyStep ? Interpolation.Step : Interpolation.Linear;
        ref na.positions.push(VecKey { time: time, value: d.0, interp: interp });
        ref na.rotations.push(QuatKey { time: time, value: q, interp: anyStep ? Interpolation.Step : Interpolation.SphericalLinear });
        ref na.scalings.push(VecKey { time: time, value: d.2, interp: interp });
    }
    na
}

// curveStepAt says the key at or before t holds its value (constant
// interpolation).
fn curveStepAt(view FbxCurve c, int t) : bool {
    var k = -1;
    for i in 0..c.times.len {
        if c.times[i] <= t { k = i; } else { break; }
    }
    k >= 0 && k < c.times.len - 1 && c.step[k]
}
