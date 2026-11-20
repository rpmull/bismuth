// Post-processing: the steps of Assimp's aiPostProcessSteps, run by
// load() in Assimp's order or on their own with process().
//
//     var scene = model.load("level.obj")?;
//     model.process(ref scene, model.Steps { triangulate: true, genSmoothNormals: true, smoothAngle: 60.0 })?;
//
// Each step is also a function of its own (model.triangulate(ref scene),
// model.joinIdenticalVertices(ref scene), ...).

import std.io.fs;

// Components picks what removeComponent strips, as Assimp's aiComponent.
struct Components {
    bool normals = false;
    bool tangents = false;            // tangents and bitangents
    bool colors = false;              // every colour set
    bool uvs = false;                 // every uv set
    bool boneWeights = false;
    bool animations = false;
    bool textures = false;            // embedded textures and texture references
    bool lights = false;
    bool cameras = false;
    bool meshes = false;
    bool materials = false;           // every material replaced by the default one
}

// Steps picks the post-processing steps and their settings. The field
// names follow Assimp's aiProcess_* flags; the presets match
// aiProcessPreset_TargetRealtime_* and aiProcess_ConvertToLeftHanded.
struct Steps {
    bool calcTangentSpace = false;        // tangents and bitangents from uv set uvSetForTangents
    bool joinIdenticalVertices = false;   // share vertices with equal attributes, index the faces
    bool makeLeftHanded = false;          // mirror z: right-handed to left-handed coordinates
    bool triangulate = false;             // polygons to triangles (ear clipping)
    bool removeComponent = false;         // strip what `remove` says
    bool genNormals = false;              // flat normals where a mesh has none
    bool genSmoothNormals = false;        // smooth normals (up to smoothAngle) where a mesh has none
    bool splitLargeMeshes = false;        // at most splitVertexLimit vertices and splitTriangleLimit faces
    bool preTransformVertices = false;    // bake the node transforms, one node, meshes merged by material
    bool limitBoneWeights = false;        // at most maxWeights bones per vertex
    bool validateDataStructure = false;   // check indices and sizes; an error if broken
    bool improveCacheLocality = false;    // reorder triangles for the post-transform vertex cache
    bool removeRedundantMaterials = false;  // merge equal materials, drop unused ones
    bool fixInfacingNormals = false;      // flip normals that point inwards
    bool populateArmatureData = false;    // bone.node and bone.armature
    bool sortByPrimitiveType = false;     // one kind of primitive per mesh; drop sortRemove kinds
    bool findDegenerates = false;         // faces with repeated corners become lines or points (or go)
    bool findInvalidData = false;         // drop NaN or constant normals, uvs; duplicate keys
    bool genUvCoords = false;             // sphere, cylinder, box and plane mappings to uv sets
    bool transformUvCoords = false;       // bake texture uv transforms into the uv sets
    bool findInstances = false;           // meshes with equal data become one
    bool optimizeMeshes = false;          // merge a node's meshes that share a material
    bool optimizeGraph = false;           // collapse nodes nothing refers to
    bool flipUvs = false;                 // v = 1 - v
    bool flipWindingOrder = false;        // clockwise faces
    bool splitByBoneCount = false;        // at most maxBones bones per mesh
    bool debone = false;                  // unskin meshes whose parts follow one bone
    bool globalScale = false;             // scale the scene by `scale`
    bool embedTextures = false;           // read referenced texture files into scene.textures
    bool forceGenNormals = false;         // genNormals/genSmoothNormals replace existing normals
    bool dropNormals = false;             // remove normals (then genNormals makes flat ones)
    bool genBoundingBoxes = false;        // mesh bounds (always kept up to date here)

    // settings, as Assimp's AI_CONFIG_PP_*
    f32 smoothAngle = 175.0;              // degrees: genSmoothNormals averages faces closer than this
    f32 tangentSmoothAngle = 45.0;        // degrees: calcTangentSpace averages tangents closer than this
    int uvSetForTangents = 0;
    int maxWeights = 4;
    int splitVertexLimit = 1000000;
    int splitTriangleLimit = 1000000;
    int cacheSize = 12;
    int maxBones = 60;
    Components remove = Components {};
    int sortRemove = 0;                   // PRIM_* bits sortByPrimitiveType drops
    bool degeneratesRemove = false;
    bool degeneratesCheckArea = false;    // also triangles of (nearly) no area
    f32 invalidDataAccuracy = 0.0;        // findInvalidData: keys and values within this are equal
    List<str> keepMaterials = List<str>();   // removeRedundantMaterials leaves these alone
    List<str> keepNodes = List<str>();       // optimizeGraph keeps these nodes
    f32 scale = 1.0;                      // globalScale
    f32 deboneThreshold = 1.0;
    bool deboneAllOrNone = false;
    bool preTransformNormalize = false;   // preTransformVertices also fits the scene in -1..1
    str textureDir = "";                  // where embedTextures looks; load() sets the model's directory
}

impl Steps {
    // realtimeFast is aiProcessPreset_TargetRealtime_Fast.
    fn realtimeFast() : Steps {
        Steps {
            calcTangentSpace: true, genNormals: true, joinIdenticalVertices: true, triangulate: true,
            genUvCoords: true, sortByPrimitiveType: true,
        }
    }

    // realtimeQuality is aiProcessPreset_TargetRealtime_Quality.
    fn realtimeQuality() : Steps {
        Steps {
            calcTangentSpace: true, genSmoothNormals: true, joinIdenticalVertices: true,
            improveCacheLocality: true, limitBoneWeights: true, removeRedundantMaterials: true,
            splitLargeMeshes: true, triangulate: true, genUvCoords: true, sortByPrimitiveType: true,
            findDegenerates: true, findInvalidData: true,
        }
    }

    // realtimeMaxQuality is aiProcessPreset_TargetRealtime_MaxQuality.
    fn realtimeMaxQuality() : Steps {
        var s = Steps.realtimeQuality();
        s.findInstances = true;
        s.validateDataStructure = true;
        s.optimizeMeshes = true;
        s
    }

    // convertToLeftHanded is aiProcess_ConvertToLeftHanded, for Direct3D.
    fn convertToLeftHanded() : Steps { Steps { makeLeftHanded: true, flipUvs: true, flipWindingOrder: true } }
}

// process runs steps over a scene, in Assimp's order.
fn process(ref Scene s, view Steps st) : void ! ModelError {
    if st.validateDataStructure { validateDataStructure(ref s)?; }
    if st.makeLeftHanded { makeLeftHanded(ref s); }
    if st.flipUvs { flipUvs(ref s); }
    if st.flipWindingOrder { flipWindingOrder(ref s); }
    if st.removeComponent { removeComponent(ref s, st.remove); }
    if st.removeRedundantMaterials { removeRedundantMaterials(ref s, st.keepMaterials); }
    if st.embedTextures { embedTextures(ref s, st.textureDir); }
    if st.findInstances { findInstances(ref s); }
    if st.optimizeGraph { optimizeGraph(ref s, st.keepNodes); }
    if st.optimizeMeshes { optimizeMeshes(ref s); }
    if st.findDegenerates { findDegenerates(ref s, st.degeneratesRemove, st.degeneratesCheckArea); }
    if st.genUvCoords { genUvCoords(ref s); }
    if st.transformUvCoords { transformUvCoords(ref s); }
    if st.globalScale { globalScale(ref s, st.scale); }
    if st.preTransformVertices { preTransformVertices(ref s, st.preTransformNormalize); }
    if st.triangulate { triangulate(ref s); }
    if st.sortByPrimitiveType { sortByPrimitiveType(ref s, st.sortRemove); }
    if st.findInvalidData { findInvalidData(ref s, st.invalidDataAccuracy); }
    if st.optimizeMeshes { optimizeMeshes(ref s); }
    if st.fixInfacingNormals { fixInfacingNormals(ref s); }
    if st.splitByBoneCount { splitByBoneCount(ref s, st.maxBones); }
    if st.splitLargeMeshes { splitLargeMeshesByFaces(ref s, st.splitTriangleLimit); }
    if st.dropNormals { for m in ref s.meshes { ref m.normals.clear(); } }
    if st.genNormals { genNormals(ref s, st.forceGenNormals); }
    if st.genSmoothNormals { genSmoothNormals(ref s, st.smoothAngle, st.forceGenNormals); }
    if st.calcTangentSpace { calcTangentSpace(ref s, st.uvSetForTangents, st.tangentSmoothAngle); }
    if st.joinIdenticalVertices { joinIdenticalVertices(ref s); }
    if st.splitLargeMeshes { splitLargeMeshesByVertices(ref s, st.splitVertexLimit); }
    if st.debone { debone(ref s, st.deboneThreshold, st.deboneAllOrNone); }
    if st.limitBoneWeights { limitBoneWeights(ref s, st.maxWeights); }
    if st.improveCacheLocality { improveCacheLocality(ref s, st.cacheSize); }
    if st.populateArmatureData { populateArmatureData(ref s); }
    for m in ref s.meshes {
        ref m.updatePrimitives();
        ref m.computeBounds();
    }
    s.incomplete = s.meshes.len == 0;
}

// ---------------------------------------------------------------- rebuilding meshes

// copyVertices fills out's vertex attributes with m's vertices in order
// (an old index may come more than once).
fn copyVertices(view Mesh m, view List<int> order, ref Mesh out) {
    let n = order.len;
    out.positions = List<vec3>.withCapacity(n);
    for v in order { ref out.positions.push(m.positions[v]); }
    out.normals = pickVec3(m.normals, order);
    out.tangents = pickVec3(m.tangents, order);
    out.bitangents = pickVec3(m.bitangents, order);
    out.colors = List<List<vec4>>();
    for set in m.colors { ref out.colors.push(pickVec4(set, order)); }
    out.uvs = List<List<vec3>>();
    for set in m.uvs { ref out.uvs.push(pickVec3(set, order)); }
    out.uvComponents = m.uvComponents.clone();
    out.uvNames = m.uvNames.clone();
    out.morphTargets = List<MorphTarget>();
    for t in m.morphTargets {
        var nt = MorphTarget { name: t.name, weight: t.weight };
        nt.positions = pickVec3(t.positions, order);
        nt.normals = pickVec3(t.normals, order);
        nt.tangents = pickVec3(t.tangents, order);
        nt.bitangents = pickVec3(t.bitangents, order);
        for set in t.colors { ref nt.colors.push(pickVec4(set, order)); }
        for set in t.uvs { ref nt.uvs.push(pickVec3(set, order)); }
        ref out.morphTargets.push(nt);
    }
    out.morphMethod = m.morphMethod;
    out.bones = remapBones(m.bones, order, m.positions.len);
}

fn pickVec3(view List<vec3> src, view List<int> order) : List<vec3> {
    if src.len == 0 { return List<vec3>(); }
    var out = List<vec3>.withCapacity(order.len);
    for v in order { ref out.push(v < src.len ? src[v] : vec3(0)); }
    out
}

fn pickVec4(view List<vec4> src, view List<int> order) : List<vec4> {
    if src.len == 0 { return List<vec4>(); }
    var out = List<vec4>.withCapacity(order.len);
    for v in order { ref out.push(v < src.len ? src[v] : vec4(0)); }
    out
}

// remapBones gives bones whose weights follow vertices to their new
// places (order[new] = old); bones left with no weights are dropped.
fn remapBones(view List<Bone> bones, view List<int> order, int oldCount) : List<Bone> {
    var out = List<Bone>();
    if bones.len == 0 { return out; }
    // the new copies of each old vertex, chained
    var first = List<int>.withCapacity(oldCount);
    for i in 0..oldCount { ref first.push(-1); }
    var next = List<int>.withCapacity(order.len);
    for i in 0..order.len { ref next.push(-1); }
    for k in 0..order.len {
        let j = order.len - 1 - k;
        let v = order[j];
        next[j] = first[v];
        first[v] = j;
    }
    for b in bones {
        var nb = Bone { name: b.name, offset: b.offset, node: b.node, armature: b.armature };
        for w in b.weights {
            let v = int(w.vertex);
            if v >= oldCount { continue; }
            var j = first[v];
            while j >= 0 {
                ref nb.weights.push(Weight { vertex: u32(j), weight: w.weight });
                j = next[j];
            }
        }
        if nb.weights.len > 0 { ref out.push(nb); }
    }
    out
}

// subMesh is the given faces of m with only the vertices they use.
fn subMesh(view Mesh m, view List<int> faces, view List<u32> starts) : Mesh {
    var out = Mesh { name: m.name, material: m.material };
    var remap = List<int>.withCapacity(m.positions.len);
    for i in 0..m.positions.len { ref remap.push(-1); }
    var order = List<int>();
    for f in faces {
        let st = int(starts[f]);
        let sz = int(m.faceSizes[f]);
        for k in 0..sz {
            let v = int(m.indices[st + k]);
            if remap[v] < 0 {
                remap[v] = order.len;
                ref order.push(v);
            }
            ref out.indices.push(u32(remap[v]));
        }
        ref out.faceSizes.push(u32(sz));
    }
    copyVertices(m, order, ref out);
    ref out.updatePrimitives();
    ref out.computeBounds();
    out
}

// makeVerbose gives every face corner a vertex of its own.
fn makeVerbose(ref Mesh m) {
    var order = List<int>.withCapacity(m.indices.len);
    for i in m.indices { ref order.push(int(i)); }
    var out = Mesh { name: m.name, material: m.material, primitives: m.primitives, bounds: m.bounds };
    copyVertices(m, order, ref out);
    for i in 0..order.len { ref out.indices.push(u32(i)); }
    out.faceSizes = m.faceSizes.clone();
    m = out;
}

// isVerbose says no vertex is used by two face corners.
fn isVerbose(view Mesh m) : bool {
    var seen = List<bool>.withCapacity(m.positions.len);
    for i in 0..m.positions.len { ref seen.push(false); }
    for i in m.indices {
        if seen[int(i)] { return false; }
        seen[int(i)] = true;
    }
    true
}

// replaceMeshes swaps every mesh for a list of meshes (parts[i] replaces
// mesh i, possibly with none or several), fixing the nodes' references.
fn replaceMeshes(ref Scene s, ref List<List<Mesh>> parts) {
    var newIndex = List<List<int>>();
    var meshes = List<Mesh>();
    for i in 0..parts.len {
        var idx = List<int>();
        for k in 0..parts[i].len {
            ref idx.push(meshes.len);
            ref meshes.push(mem.take(parts[i][k]));
        }
        ref newIndex.push(idx);
    }
    for n in ref s.nodes {
        var nm = List<int>();
        for mi in n.meshes {
            if mi >= 0 && mi < newIndex.len {
                for k in newIndex[mi] { ref nm.push(k); }
            }
        }
        n.meshes = nm;
    }
    s.meshes = meshes;
}

// removeUnusedMeshes drops meshes no node draws and renumbers the rest.
fn removeUnusedMeshes(ref Scene s) {
    var used = List<bool>();
    for m in s.meshes { ref used.push(false); }
    for n in s.nodes { for mi in n.meshes { if mi >= 0 && mi < used.len { used[mi] = true; } } }
    var parts = List<List<Mesh>>();
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        if used[i] { ref l.push(mem.take(s.meshes[i])); }
        ref parts.push(l);
    }
    replaceMeshes(ref s, ref parts);
}

// meshUsers counts the nodes drawing each mesh.
fn meshUsers(view Scene s) : List<int> {
    var c = List<int>();
    for m in s.meshes { ref c.push(0); }
    for n in s.nodes { for mi in n.meshes { if mi >= 0 && mi < c.len { c[mi] += 1; } } }
    c
}

// faceNormal is the (Newell) normal of a face, unit length or zero.
fn faceNormal(view Mesh m, int start, int size) : vec3 {
    if size < 3 { return vec3(0); }
    var n = vec3(0);
    for k in 0..size {
        let a = m.positions[int(m.indices[start + k])];
        let b = m.positions[int(m.indices[start + (k + 1) % size])];
        n = n + vec3((a.y - b.y) * (a.z + b.z), (a.z - b.z) * (a.x + b.x), (a.x - b.x) * (a.y + b.y));
    }
    let l = n.length;
    l > 0.0 ? n / l : vec3(0)
}

// bitsOf is the bit pattern of a float for hashing, with -0 as 0.
fn bitsOf(f32 f) : u64 { f == 0.0 ? u64(0) : u64(core.bitcast<u32>(f)) }

fn mixHash(u64 h, u64 v) : u64 { (h ^ v) * 1099511628211 }

fn hashVec3(u64 h, vec3 v) : u64 { mixHash(mixHash(mixHash(h, bitsOf(v.x)), bitsOf(v.y)), bitsOf(v.z)) }
fn hashVec4(u64 h, vec4 v) : u64 { mixHash(hashVec3(h, v.xyz), bitsOf(v.w)) }

// transformMesh moves a mesh's vertices by m (normals by its inverse
// transpose), keeping faces front facing when m mirrors.
fn transformMesh(ref Mesh mesh, view mat4 m) {
    let nm = normalMatrix(m);
    for p in ref mesh.positions { p = transformPoint(m, p); }
    for n in ref mesh.normals { n = transformVector(nm, n).normalized; }
    for t in ref mesh.tangents { t = transformVector(m, t).normalized; }
    for b in ref mesh.bitangents { b = transformVector(m, b).normalized; }
    for t in ref mesh.morphTargets {
        for p in ref t.positions { p = transformPoint(m, p); }
        for n in ref t.normals { n = transformVector(nm, n).normalized; }
        for v in ref t.tangents { v = transformVector(m, v).normalized; }
        for v in ref t.bitangents { v = transformVector(m, v).normalized; }
    }
    if determinant3(m) < 0.0 { reverseFaces(ref mesh); }
    ref mesh.computeBounds();
}

// reverseFaces turns every face of three or more corners around.
fn reverseFaces(ref Mesh m) {
    var o = 0;
    for s in m.faceSizes {
        let n = int(s);
        if n >= 3 {
            for k in 0..n / 2 {
                let a = m.indices[o + k];
                m.indices[o + k] = m.indices[o + n - 1 - k];
                m.indices[o + n - 1 - k] = a;
            }
        }
        o += n;
    }
}
