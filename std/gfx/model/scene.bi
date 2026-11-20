// model: 3D scenes read from FBX, OBJ and STL files, with the
// post-processing steps an engine needs before drawing them, and OBJ and
// STL writers. It covers what Assimp does for these formats:
//
//     import std.gfx.model;
//
//     let scene = model.load("ship.fbx", model.Options {
//         steps: model.Steps.realtimeQuality(),      // triangulate, normals, tangents, ...
//     })?;
//     for m in scene.meshes {
//         print("{m.name}: {m.vertexCount()} vertices, {m.faceCount()} faces, material {scene.materials[m.material].name}");
//     }
//     let world = scene.globalTransform(scene.findNode("wheel") ?? 0);
//
// A Scene is the file's node hierarchy (nodes[0] is the root) and flat
// lists of the meshes, materials, embedded textures, animations, cameras
// and lights the nodes refer to by index, as Assimp's aiScene is. Meshes
// hold positions, normals, tangents and bitangents, up to 8 colour and 8
// texture coordinate sets, faces of any size, bones with their weights,
// and morph targets.

import std.io.fs;
import std.collision;
import std.gfx.image;

// MAX_COLOR_SETS and MAX_UV_SETS bound a mesh's vertex colour and
// texture coordinate sets, as in Assimp.
const MAX_COLOR_SETS = 8;
const MAX_UV_SETS = 8;

// The kinds of primitive a mesh's faces hold, as bits of Mesh.primitives.
const PRIM_POINT = 1;
const PRIM_LINE = 2;
const PRIM_TRIANGLE = 4;
const PRIM_POLYGON = 8;

// ---------------------------------------------------------------- metadata

// MetaValue is one value of a node's, material's or scene's metadata.
enum MetaValue {
    Bool(bool v),
    Int(int v),
    Float(f64 v),
    Str(str v),
    Vec3(vec3 v),
    Vec4(vec4 v),
}

impl MetaValue {
    fn asInt(view self) : int? {
        match self {
            Int(v) => v,
            Bool(v) => v ? 1 : 0,
            Float(v) => int(v),
            _ => null,
        }
    }

    fn asFloat(view self) : f64? {
        match self {
            Int(v) => f64(v),
            Float(v) => v,
            _ => null,
        }
    }

    fn asStr(view self) : str? {
        match self {
            Str(v) => v,
            _ => null,
        }
    }

    fn asBool(view self) : bool? {
        match self {
            Bool(v) => v,
            Int(v) => v != 0,
            _ => null,
        }
    }

    fn asVec3(view self) : vec3? {
        match self {
            Vec3(v) => v,
            Vec4(v) => v.xyz,
            _ => null,
        }
    }
}

// Metadata is a list of keys and values in the order they were set.
struct Metadata {
    List<str> keys = List<str>();
    List<MetaValue> values = List<MetaValue>();
}

impl Metadata {
    fn len(view self) : int { self.keys.len }
    fn isEmpty(view self) : bool { self.keys.len == 0 }

    fn indexOf(view self, view str key) : int? {
        for i in 0..self.keys.len {
            if self.keys[i] == key { return i; }
        }
        null
    }

    fn get(view self, view str key) : MetaValue? {
        let i = self.indexOf(key);
        if i == null { return null; }
        self.values[i]
    }

    fn has(view self, view str key) : bool { self.indexOf(key) != null }

    // set replaces the value of key, or adds it at the end.
    fn set(ref self, str key, MetaValue v) {
        let i = self.indexOf(key);
        if i != null {
            self.values[i] = v;
            return;
        }
        ref self.keys.push(key);
        ref self.values.push(v);
    }

    fn getInt(view self, view str key) : int? {
        let v = self.get(key);
        if v == null { return null; }
        v.asInt()
    }

    fn getFloat(view self, view str key) : f64? {
        let v = self.get(key);
        if v == null { return null; }
        v.asFloat()
    }

    fn getStr(view self, view str key) : str? {
        let v = self.get(key);
        if v == null { return null; }
        v.asStr()
    }

    fn getBool(view self, view str key) : bool? {
        let v = self.get(key);
        if v == null { return null; }
        v.asBool()
    }
}

// ---------------------------------------------------------------- meshes

// Weight is how much one vertex follows a bone.
struct Weight {
    u32 vertex;
    f32 weight;
}

// Bone is one bone that deforms a mesh: offset takes the mesh's vertices
// (in the space of the node holding the mesh) into the bone's space at
// bind time. node is the scene node of the bone and armature the node of
// the skeleton's root, both -1 until known (populateArmatureData).
struct Bone {
    str name;
    mat4 offset = mat4.identity();
    List<Weight> weights = List<Weight>();
    int node = -1;
    int armature = -1;
}

// MorphMethod says how morph targets combine with the base mesh.
enum MorphMethod {
    Unknown,
    VertexBlend,     // interpolate between the base and the targets
    Normalized,      // weights sum to one, the base takes the rest
    Relative,        // base + sum of weight * (target - base)
}

// MorphTarget is one blend shape: whole replacement attributes (not
// deltas), each empty or one per vertex of its mesh, and its default
// weight.
struct MorphTarget {
    str name = "";
    f32 weight = 0.0;
    List<vec3> positions = List<vec3>();
    List<vec3> normals = List<vec3>();
    List<vec3> tangents = List<vec3>();
    List<vec3> bitangents = List<vec3>();
    List<List<vec4>> colors = List<List<vec4>>();
    List<List<vec3>> uvs = List<List<vec3>>();
}

// Mesh is a list of vertices and the faces between them, with one
// material. Every vertex attribute list is empty or has one entry per
// vertex. Faces are written back to back in indices, faceSizes[i] of them
// for face i: 1 for a point, 2 for a line, 3 for a triangle, more for a
// polygon. A mesh straight from a loader has one vertex per face corner
// (Assimp's "verbose" form); joinIdenticalVertices shares them.
struct Mesh {
    str name = "";
    int primitives = 0;               // PRIM_* bits of the faces present
    List<vec3> positions = List<vec3>();
    List<vec3> normals = List<vec3>();
    List<vec3> tangents = List<vec3>();
    List<vec3> bitangents = List<vec3>();
    List<List<vec4>> colors = List<List<vec4>>();   // up to MAX_COLOR_SETS sets
    List<List<vec3>> uvs = List<List<vec3>>();      // up to MAX_UV_SETS sets
    List<int> uvComponents = List<int>();           // per uv set: 1, 2 or 3 used components
    List<str> uvNames = List<str>();                // per uv set, "" when unnamed
    List<u32> indices = List<u32>();
    List<u32> faceSizes = List<u32>();
    int material = 0;
    List<Bone> bones = List<Bone>();
    List<MorphTarget> morphTargets = List<MorphTarget>();
    MorphMethod morphMethod = MorphMethod.Unknown;
    collision.Aabb3 bounds = collision.Aabb3 { min: vec3(0), max: vec3(0) };
}

impl Mesh {
    fn vertexCount(view self) : int { self.positions.len }
    fn faceCount(view self) : int { self.faceSizes.len }
    fn hasNormals(view self) : bool { self.normals.len > 0 && self.normals.len == self.positions.len }
    fn hasTangents(view self) : bool { self.tangents.len > 0 && self.tangents.len == self.positions.len }
    fn hasBones(view self) : bool { self.bones.len > 0 }
    fn uvSetCount(view self) : int { self.uvs.len }
    fn colorSetCount(view self) : int { self.colors.len }

    // isTriangles says every face is a triangle, so indices can go
    // straight to a GPU index buffer.
    fn isTriangles(view self) : bool { self.primitives == PRIM_TRIANGLE }

    // triangleCount counts the triangles the faces make once
    // triangulated.
    fn triangleCount(view self) : int {
        var n = 0;
        for s in self.faceSizes { if s >= 3 { n += int(s) - 2; } }
        n
    }

    // faceStarts is the offset of each face in indices.
    fn faceStarts(view self) : List<u32> {
        var out = List<u32>.withCapacity(self.faceSizes.len);
        var o = u32(0);
        for s in self.faceSizes {
            ref out.push(o);
            o += s;
        }
        out
    }

    // addFace appends a face over existing vertices.
    fn addFace(ref self, view List<u32> corners) {
        for c in corners { ref self.indices.push(c); }
        ref self.faceSizes.push(u32(corners.len));
        self.primitives = self.primitives | primOf(corners.len);
    }

    // addTriangle appends a triangle over existing vertices.
    fn addTriangle(ref self, u32 a, u32 b, u32 c) {
        ref self.indices.push(a);
        ref self.indices.push(b);
        ref self.indices.push(c);
        ref self.faceSizes.push(3);
        self.primitives = self.primitives | PRIM_TRIANGLE;
    }

    // updatePrimitives recomputes primitives from the faces.
    fn updatePrimitives(ref self) {
        var p = 0;
        for s in self.faceSizes { p = p | primOf(int(s)); }
        self.primitives = p;
    }

    // computeBounds recomputes bounds from the positions.
    fn computeBounds(ref self) {
        if self.positions.len == 0 {
            self.bounds = collision.Aabb3 { min: vec3(0), max: vec3(0) };
            return;
        }
        var lo = self.positions[0];
        var hi = lo;
        for p in self.positions {
            lo = lo.min(p);
            hi = hi.max(p);
        }
        self.bounds = collision.Aabb3 { min: lo, max: hi };
    }

    // bone finds a bone by name.
    fn bone(view self, view str name) : int? {
        for i in 0..self.bones.len { if self.bones[i].name == name { return i; } }
        null
    }

    // triangles lists the mesh as triangles (fans over larger faces),
    // three indices each, skipping points and lines.
    fn triangles(view self) : List<u32> {
        var out = List<u32>.withCapacity(self.indices.len);
        var o = 0;
        for s in self.faceSizes {
            let n = int(s);
            if n >= 3 {
                for k in 1..n - 1 {
                    ref out.push(self.indices[o]);
                    ref out.push(self.indices[o + k]);
                    ref out.push(self.indices[o + k + 1]);
                }
            }
            o += n;
        }
        out
    }
}

fn primOf(int n) : int {
    if n == 1 { return PRIM_POINT; }
    if n == 2 { return PRIM_LINE; }
    if n == 3 { return PRIM_TRIANGLE; }
    n > 3 ? PRIM_POLYGON : 0
}

// ---------------------------------------------------------------- materials

// ShadingModel is how a material is lit.
enum ShadingModel {
    Flat,
    Gouraud,
    Phong,
    Blinn,
    Toon,
    OrenNayar,
    Minnaert,
    CookTorrance,
    NoShading,       // unlit
    Fresnel,
    PbrMetallicRoughness,
    PbrSpecularGlossiness,
}

// BlendMode is how a translucent material blends with what is behind it.
enum BlendMode { Default, Additive }

// TextureType is what a texture feeds, as Assimp's aiTextureType.
enum TextureType {
    None,
    Diffuse,
    Specular,
    Ambient,
    Emissive,
    Height,
    Normals,
    Shininess,
    Opacity,
    Displacement,
    Lightmap,
    Reflection,
    BaseColor,
    NormalCamera,
    EmissionColor,
    Metalness,
    DiffuseRoughness,
    AmbientOcclusion,
    Sheen,
    Clearcoat,
    Transmission,
    Unknown,
}

// TextureMapping is how a texture is projected onto a mesh: through a
// uv set, or a projection that genUvCoords turns into one.
enum TextureMapping { Uv, Sphere, Cylinder, Box, Plane, Other }

// MapMode is what a texture does outside 0..1.
enum MapMode { Wrap, Clamp, Mirror, Decal }

// TextureOp combines a texture with the layer below it.
enum TextureOp { Multiply, Add, Subtract, Divide, SmoothAdd, SignedAdd }

// UvTransform moves, scales and rotates (counter-clockwise, about
// (0.5, 0.5)) the uv coordinates a texture is read with.
struct UvTransform {
    vec2 translation = vec2(0);
    vec2 scaling = vec2(1);
    f32 rotation = 0.0;
}

impl UvTransform {
    fn isIdentity(view self) : bool {
        self.translation.x == 0.0 && self.translation.y == 0.0 && self.scaling.x == 1.0 && self.scaling.y == 1.0 && self.rotation == 0.0
    }

    fn apply(view self, vec2 uv) : vec2 {
        var p = uv;
        if self.rotation != 0.0 {
            let c = cos(self.rotation.rad);
            let s = sin(self.rotation.rad);
            let d = p - vec2(0.5);
            p = vec2(d.x * c - d.y * s, d.x * s + d.y * c) + vec2(0.5);
        }
        p * self.scaling + self.translation
    }
}

// TextureRef is one texture of a material: a file path (relative to the
// model file, as written in it) or "*N" for scene.textures[N].
struct TextureRef {
    TextureType kind;
    str path;
    int uvSet = 0;
    TextureMapping mapping = TextureMapping.Uv;
    vec3 mappingAxis = vec3(0, 0, 1);
    f32 blend = 1.0;
    TextureOp op = TextureOp.Multiply;
    MapMode wrapU = MapMode.Wrap;
    MapMode wrapV = MapMode.Wrap;
    UvTransform transform = UvTransform {};
    f32 strength = 1.0;           // bump or normal map scale
}

impl TextureRef {
    // embedded is the index of the scene texture a "*N" path names.
    fn embedded(view self) : int? {
        if !self.path.startsWith("*") { return null; }
        match self.path.sub(1, self.path.len).parseInt() {
            Ok(n) => n,
            Err(e) => null,
        }
    }
}

// Material is a surface's colours, factors and textures. Values a file
// does not set keep these defaults; others it carried that have no field
// here are in extra, under the name the file used.
struct Material {
    str name = "";
    vec3 diffuse = vec3(1);
    vec3 ambient = vec3(0);
    vec3 specular = vec3(0);
    vec3 emissive = vec3(0);
    vec3 transparent = vec3(0);
    vec3 reflective = vec3(0);
    f32 opacity = 1.0;
    f32 transparencyFactor = 0.0;
    f32 shininess = 0.0;
    f32 shininessStrength = 1.0;
    f32 refraction = 1.0;          // index of refraction
    f32 reflectivity = 0.0;
    f32 bumpScaling = 1.0;
    f32 emissiveIntensity = 1.0;
    bool twoSided = false;
    bool wireframe = false;
    ShadingModel shading = ShadingModel.Gouraud;
    BlendMode blend = BlendMode.Default;
    int illumination = -1;         // OBJ's illum model, -1 when unset
    // physically based
    vec4 baseColor = vec4(1);
    f32 metallic = 0.0;
    f32 roughness = 1.0;
    vec3 sheenColor = vec3(0);
    f32 sheenRoughness = 0.0;
    f32 clearcoat = 0.0;
    f32 clearcoatRoughness = 0.0;
    f32 transmission = 0.0;
    f32 anisotropy = 0.0;
    f32 anisotropyRotation = 0.0;
    List<TextureRef> textures = List<TextureRef>();
    Metadata extra = Metadata {};
}

impl Material {
    // texture is the i-th texture of a kind.
    fn texture(view self, TextureType kind, int i = 0) : TextureRef? {
        var k = 0;
        for t in self.textures {
            if t.kind == kind {
                if k == i { return t; }
                k += 1;
            }
        }
        null
    }

    fn textureCount(view self, TextureType kind) : int {
        var k = 0;
        for t in self.textures { if t.kind == kind { k += 1; } }
        k
    }

    fn isTranslucent(view self) : bool { self.opacity < 1.0 || self.texture(TextureType.Opacity) != null }
}

// Texture is a texture stored in the model file. Compressed textures
// (height 0) hold a file's bytes, width of them, in data, and formatHint
// is its extension ("png", "jpg", ...). Others are width x height texels
// of four bytes, RGBA, and formatHint is "rgba8888".
struct Texture {
    str filename = "";
    str formatHint = "";
    int width = 0;
    int height = 0;
    List<u8> data = List<u8>();
}

impl Texture {
    fn isCompressed(view self) : bool { self.height == 0 }

    // decode decodes the texture: raw texels, or a PNG file.
    fn decode(view self) : image.Image ! image.PngError {
        if !self.isCompressed() { return image.Image.fromRgba(self.width, self.height, self.data); }
        image.Image.decodePng(self.data)
    }
}

// ---------------------------------------------------------------- nodes, cameras, lights

// Node is a place in the hierarchy: its transform relative to its parent,
// the meshes drawn there and its children.
struct Node {
    str name = "";
    mat4 transform = mat4.identity();
    int parent = -1;
    List<int> children = List<int>();
    List<int> meshes = List<int>();
    Metadata meta = Metadata {};
}

// Camera looks down -z from position in the space of the node with its
// name, unless lookAt and up say otherwise.
struct Camera {
    str name = "";
    vec3 position = vec3(0);
    vec3 up = vec3(0, 1, 0);
    vec3 lookAt = vec3(0, 0, -1);
    f32 horizontalFov = 0.7853982;    // half the horizontal field of view, in radians
    f32 near = 0.1;
    f32 far = 1000.0;
    f32 aspect = 0.0;                 // 0 when unknown
    f32 orthographicWidth = 0.0;      // half the width; 0 for a perspective camera
}

impl Camera {
    // viewMatrix is the camera's view matrix in its node's space.
    fn viewMatrix(view self) : mat4 { lookAtMatrix(self.position, self.position + self.lookAt, self.up) }
}

enum LightType { Undefined, Directional, Point, Spot, Ambient, Area }

// Light lights the scene from the node with its name. Point and spot
// lights fade as 1 / (constant + linear d + quadratic d^2).
struct Light {
    str name = "";
    LightType kind = LightType.Point;
    vec3 position = vec3(0);
    vec3 direction = vec3(0, 0, -1);
    vec3 up = vec3(0, 1, 0);
    f32 attenuationConstant = 1.0;
    f32 attenuationLinear = 0.0;
    f32 attenuationQuadratic = 0.0;
    vec3 diffuse = vec3(1);
    vec3 specular = vec3(1);
    vec3 ambient = vec3(0);
    f32 innerCone = 6.2831855;        // radians
    f32 outerCone = 6.2831855;
    vec2 size = vec2(0);              // area lights
}

// ---------------------------------------------------------------- animation

// Interpolation is how a key leads to the next.
enum Interpolation { Step, Linear, SphericalLinear, CubicSpline }

// AnimBehaviour is what a channel does before its first and after its
// last key.
enum AnimBehaviour { Default, Constant, Linear, Repeat }

struct VecKey {
    f64 time;
    vec3 value;
    Interpolation interp = Interpolation.Linear;
}

struct QuatKey {
    f64 time;
    quat value;
    Interpolation interp = Interpolation.Linear;
}

// NodeAnim moves one node: keys of its translation, rotation and scale,
// which replace its transform while the animation plays.
struct NodeAnim {
    str node;
    List<VecKey> positions = List<VecKey>();
    List<QuatKey> rotations = List<QuatKey>();
    List<VecKey> scalings = List<VecKey>();
    AnimBehaviour preState = AnimBehaviour.Default;
    AnimBehaviour postState = AnimBehaviour.Default;
}

// MorphKey sets the weights of some of a mesh's morph targets.
struct MorphKey {
    f64 time;
    List<int> targets = List<int>();
    List<f64> weights = List<f64>();
}

// MorphAnim animates the morph target weights of the meshes of the node
// called mesh.
struct MorphAnim {
    str mesh;
    List<MorphKey> keys = List<MorphKey>();
}

// Animation is a named clip: duration in ticks, ticksPerSecond of them (0
// when the file did not say), and channels.
struct Animation {
    str name = "";
    f64 duration = 0.0;
    f64 ticksPerSecond = 0.0;
    List<NodeAnim> channels = List<NodeAnim>();
    List<MorphAnim> morphChannels = List<MorphAnim>();
}

impl NodeAnim {
    // sample is the channel's transform at time t (ticks), interpolating
    // between keys (slerp for rotations); def fills components with no keys.
    fn sample(view self, f64 t, view mat4 def) : mat4 {
        let d = decompose(def);
        let p = sampleVec(self.positions, t, d.0);
        let r = sampleQuat(self.rotations, t, d.1);
        let s = sampleVec(self.scalings, t, d.2);
        compose(p, r, s)
    }
}

fn sampleVec(view List<VecKey> keys, f64 t, vec3 def) : vec3 {
    if keys.len == 0 { return def; }
    if t <= keys[0].time || keys.len == 1 { return keys[0].value; }
    let n = keys.len;
    if t >= keys[n - 1].time { return keys[n - 1].value; }
    var lo = 0;
    var hi = n - 1;
    while hi - lo > 1 {
        let mid = (lo + hi) / 2;
        if keys[mid].time <= t { lo = mid; } else { hi = mid; }
    }
    let a = keys[lo];
    let b = keys[hi];
    if a.interp == Interpolation.Step { return a.value; }
    let span = b.time - a.time;
    let f = span > 0.0 ? f32((t - a.time) / span) : 0.0;
    a.value.lerp(b.value, f)
}

fn sampleQuat(view List<QuatKey> keys, f64 t, quat def) : quat {
    if keys.len == 0 { return def; }
    if t <= keys[0].time || keys.len == 1 { return keys[0].value; }
    let n = keys.len;
    if t >= keys[n - 1].time { return keys[n - 1].value; }
    var lo = 0;
    var hi = n - 1;
    while hi - lo > 1 {
        let mid = (lo + hi) / 2;
        if keys[mid].time <= t { lo = mid; } else { hi = mid; }
    }
    let a = keys[lo];
    let b = keys[hi];
    if a.interp == Interpolation.Step { return a.value; }
    let span = b.time - a.time;
    let f = span > 0.0 ? f32((t - a.time) / span) : 0.0;
    slerp(a.value, b.value, f)
}

// ---------------------------------------------------------------- the scene

// Scene is everything a file held. nodes[0] is the root.
struct Scene {
    List<Node> nodes = List<Node>();
    List<Mesh> meshes = List<Mesh>();
    List<Material> materials = List<Material>();
    List<Texture> textures = List<Texture>();
    List<Animation> animations = List<Animation>();
    List<Camera> cameras = List<Camera>();
    List<Light> lights = List<Light>();
    Metadata meta = Metadata {};   // "SourceAsset_Format", "UnitScaleFactor", "UpAxis", ...
    List<str> warnings = List<str>();
    bool incomplete = false;       // no meshes (only a skeleton or animations)
    bool validated = false;        // validateDataStructure passed
}

impl Scene {
    // new makes a scene with a root node.
    fn new(str rootName = "RootNode") : Scene {
        var s = Scene {};
        ref s.nodes.push(Node { name: rootName });
        s
    }

    // addNode adds a child of parent and returns its index.
    fn addNode(ref self, str name, int parent, mat4 transform = mat4.identity()) : int {
        let i = self.nodes.len;
        ref self.nodes.push(Node { name: name, transform: transform, parent: parent });
        if parent >= 0 { ref self.nodes[parent].children.push(i); }
        i
    }

    // findNode finds the first node, depth first from the root, with a
    // name.
    fn findNode(view self, view str name) : int? {
        if self.nodes.len == 0 { return null; }
        var stack = List<int>();
        ref stack.push(0);
        while stack.len > 0 {
            let i = (ref stack.pop()) ?? 0;
            if self.nodes[i].name == name { return i; }
            let ch = self.nodes[i].children.len;
            for k in 0..ch { ref stack.push(self.nodes[i].children[ch - 1 - k]); }
        }
        null
    }

    // globalTransform is a node's transform relative to the root's parent
    // (the product of its ancestors' transforms and its own).
    fn globalTransform(view self, int node) : mat4 {
        var m = self.nodes[node].transform;
        var p = self.nodes[node].parent;
        while p >= 0 {
            m = self.nodes[p].transform * m;
            p = self.nodes[p].parent;
        }
        m
    }

    // depthFirst lists node indices parents before children.
    fn depthFirst(view self) : List<int> {
        var out = List<int>.withCapacity(self.nodes.len);
        if self.nodes.len == 0 { return out; }
        var stack = List<int>();
        ref stack.push(0);
        while stack.len > 0 {
            let i = (ref stack.pop()) ?? 0;
            ref out.push(i);
            let ch = self.nodes[i].children.len;
            for k in 0..ch { ref stack.push(self.nodes[i].children[ch - 1 - k]); }
        }
        out
    }

    fn hasMeshes(view self) : bool { self.meshes.len > 0 }
    fn hasAnimations(view self) : bool { self.animations.len > 0 }

    fn vertexCount(view self) : int {
        var n = 0;
        for m in self.meshes { n += m.positions.len; }
        n
    }

    fn faceCount(view self) : int {
        var n = 0;
        for m in self.meshes { n += m.faceSizes.len; }
        n
    }

    // bounds is the box around every mesh instance, in root space.
    fn bounds(view self) : collision.Aabb3 {
        var any = false;
        var lo = vec3(0);
        var hi = vec3(0);
        for ni in 0..self.nodes.len {
            if self.nodes[ni].meshes.len == 0 { continue; }
            let g = self.globalTransform(ni);
            for mi in self.nodes[ni].meshes {
                for p in self.meshes[mi].positions {
                    let q = transformPoint(g, p);
                    if !any {
                        lo = q;
                        hi = q;
                        any = true;
                    } else {
                        lo = lo.min(q);
                        hi = hi.max(q);
                    }
                }
            }
        }
        collision.Aabb3 { min: lo, max: hi }
    }

    // findMaterial finds a material by name.
    fn findMaterial(view self, view str name) : int? {
        for i in 0..self.materials.len { if self.materials[i].name == name { return i; } }
        null
    }

    // findAnimation finds an animation by name.
    fn findAnimation(view self, view str name) : int? {
        for i in 0..self.animations.len { if self.animations[i].name == name { return i; } }
        null
    }

    // embeddedTexture is the texture a material's path names: "*N", or
    // an embedded texture whose filename ends the same way.
    fn embeddedTexture(view self, view str path) : int? {
        if path.startsWith("*") {
            match path.sub(1, path.len).parseInt() {
                Ok(n) => { if n >= 0 && n < self.textures.len { return n; } },
                Err(e) => { },
            }
            return null;
        }
        let want = baseName(path);
        for i in 0..self.textures.len {
            if baseName(self.textures[i].filename) == want { return i; }
        }
        null
    }

    // pose is every node's global transform with an animation applied at
    // time t (ticks); nodes it doesn't move keep their transforms.
    fn pose(view self, int animation, f64 t) : List<mat4> {
        var local = List<mat4>.withCapacity(self.nodes.len);
        for n in self.nodes { ref local.push(n.transform); }
        if animation >= 0 && animation < self.animations.len {
            for ch in self.animations[animation].channels {
                let ni = self.findNode(ch.node);
                if ni != null { local[ni] = ch.sample(t, self.nodes[ni].transform); }
            }
        }
        var global = List<mat4>.withCapacity(self.nodes.len);
        for i in 0..self.nodes.len { ref global.push(mat4.identity()); }
        for i in self.depthFirst() {
            let p = self.nodes[i].parent;
            global[i] = p >= 0 ? global[p] * local[i] : local[i];
        }
        global
    }

    // skin is the matrices that move each bone of a mesh drawn at node
    // from bind pose into a pose (from pose()): one per bone, in the
    // mesh's space. A vertex's skinned position is the weighted sum of
    // skin[b] * position over its bones.
    fn skin(view self, int mesh, int node, view List<mat4> pose) : List<mat4> {
        let inv = inverse(pose[node]);
        var out = List<mat4>();
        for b in self.meshes[mesh].bones {
            var bn = b.node;
            if bn < 0 { bn = self.findNode(b.name) ?? -1; }
            ref out.push(bn >= 0 ? inv * pose[bn] * b.offset : mat4.identity());
        }
        out
    }
}

// baseName is the last part of a path, after any / or \.
fn baseName(view str path) : str {
    var cut = 0;
    for i in 0..path.len {
        let c = path.byteAt(i);
        if c == 47 || c == 92 { cut = i + 1; }
    }
    path.sub(cut, path.len)
}

// dirName is a path up to and including its last / or \, or "".
fn dirName(view str path) : str {
    var cut = 0;
    for i in 0..path.len {
        let c = path.byteAt(i);
        if c == 47 || c == 92 { cut = i + 1; }
    }
    path.sub(0, cut)
}

// extension is a path's extension in lower case, without the dot.
fn extension(view str path) : str {
    let b = baseName(path);
    let dot = b.rfind(".");
    if dot == null { return ""; }
    b.sub(dot + 1, b.len).toLower()
}
