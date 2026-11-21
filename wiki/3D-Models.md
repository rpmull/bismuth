# 3D models

`std.gfx.model` reads FBX, OBJ and STL files into one scene structure,
runs the post-processing steps an engine needs before drawing them, and
writes OBJ and STL. It covers what [Assimp](https://github.com/assimp/assimp)
does for these formats, in Bismuth, with no C library.

| Format | Reads | Writes |
|---|---|---|
| FBX 7.1 to 7.7 (FBX 2011 and later), binary and ASCII | nodes and transforms (pivots, pre/post rotation, any rotation order), meshes split by material, normals, tangents, every uv and colour layer, skins, blend shapes, materials (Lambert, Phong, Maya and 3ds Max PBR), textures (embedded too), cameras, lights, animations | |
| Wavefront OBJ with MTL | objects and groups, polygons, polylines, points, vertex colours, materials with the PBR extension and map options | `save(scene, "x.obj")`, `encodeObj` |
| STL, ASCII and binary | every solid, facet normals, VisCAM, SolidView and Materialise colours | `save(scene, "x.stl")`, `encodeStl`, `encodeStlAscii` |

## A tour

```bismuth
import std.gfx.model;

fn main() : void ! model.ModelError {
    // triangles with smooth normals, tangents and shared vertices, in a
    // vertex-cache friendly order: Assimp's aiProcessPreset_TargetRealtime_Quality
    let scene = model.load("assets/robot.fbx", model.Options { steps: model.Steps.realtimeQuality() })?;
    print("{scene.meshes.len} meshes, {scene.materials.len} materials, {scene.animations.len} animations");
    for w in scene.warnings { eprint(w); }

    // draw every mesh instance with its node's transform
    for ni in scene.depthFirst() {
        let world = scene.globalTransform(ni);
        for mi in scene.nodes[ni].meshes {
            let m = scene.meshes[mi];
            let mat = scene.materials[m.material];
            let albedo = mat.texture(model.TextureType.Diffuse);     // TextureRef?
            // upload m.positions, m.normals, m.uvs[0] and m.indices (three per triangle)
        }
    }

    // pose a skinned mesh at 1.5 s into the first animation
    if scene.animations.len > 0 {
        let anim = scene.animations[0];
        let pose = scene.pose(0, 1.5 * anim.ticksPerSecond);   // every node's matrix
        // for a mesh drawn at node n: scene.skin(mesh, n, pose) gives one matrix per bone
    }

    model.save(scene, "robot.obj")?;        // robot.obj and robot.mtl
}
```

## Loading, saving and errors

`model.load(path, opts)` reads a file; `model.loadBytes(bytes, opts)`
reads one already in memory. The format comes from `Options.format`
(`Auto`, `Fbx`, `Obj`, `Stl`), or is worked out from the file's
extension and bytes;
`model.canLoad(path)` and `model.formats()` say what is read.
`model.save(scene, path, format = ExportFormat.Auto)` writes by extension
(`.obj` with a `.mtl` beside it, or binary `.stl`) or as `Obj`, `Stl` or
`StlAscii`; `encodeObj(scene, mtlName)`, `encodeStl(scene)` and
`encodeStlAscii(scene)` give the text or bytes instead. Every mesh
instance is written with its node's global transform.

A file that can't be read is a `ModelError`: `UnknownFormat`,
`Syntax(format, line, msg)`, `BadData(format, msg)`,
`Unsupported(format, what)`, `Invalid(msg)` (from
`validateDataStructure`) or an `fs.IoError`; `e.message()` is one line.

## The scene

A `Scene` is Assimp's `aiScene` as plain Bismuth data. `nodes[0]` is the
root; each `Node` has a `transform` relative to its parent, `children`
and the `meshes` drawn there, all by index. `meshes`, `materials`,
`textures` (embedded ones), `animations`, `cameras` and `lights` are
flat lists; cameras, lights, bones and animation channels name their
node. `scene.meta` keeps what the file said about itself
(`SourceAsset_Format`, and for FBX `UpAxis`, `UnitScaleFactor`,
`FrameRate`, ...), and `scene.warnings` lists what was skipped or fixed.
`findNode(name)`, `findMaterial`, `findAnimation`, `depthFirst()`,
`globalTransform(node)` and `bounds()` answer the usual questions.

A `Mesh` holds `positions` and, each empty or one per vertex, `normals`,
`tangents`, `bitangents`, up to eight `colors` sets and eight `uvs` sets.
Faces are written back to back in `indices`, `faceSizes[i]` corners for
face `i`, and `primitives` says which kinds are present (`PRIM_POINT`,
`PRIM_LINE`, `PRIM_TRIANGLE`, `PRIM_POLYGON`). After `triangulate`,
`m.isTriangles()` is true and `indices` goes straight into an index
buffer. `bones` carry an `offset` matrix and `weights`; `morphTargets`
carry whole replacement positions and normals.

A `Material` has the classic colours (`diffuse`, `specular`, `ambient`,
`emissive`, ...) and factors, the physically based ones (`baseColor`,
`metallic`, `roughness`, sheen, clearcoat, transmission, anisotropy),
and `textures`: each a `TextureRef` with its `kind` (Assimp's texture
types), `path` (a file, or `"*N"` for `scene.textures[N]`), `uvSet`,
wrap modes and `transform`. Everything else the file said is in `extra`.

## Post-processing

`Options.steps` runs steps right after loading; `model.process(ref
scene, steps)` runs them later, and each step is also a function of its
own:

```bismuth
var scene = model.load("level.obj")?;
model.process(ref scene, model.Steps {
    triangulate: true,
    genSmoothNormals: true,
    smoothAngle: 60.0,              // degrees: sharper edges stay hard
    joinIdenticalVertices: true,
    optimizeMeshes: true,           // fewer draw calls
})?;
model.flipUvs(ref scene);           // one step on its own
```

The steps are Assimp's, with the same names and settings: `triangulate`,
`genNormals`, `genSmoothNormals`, `calcTangentSpace`,
`joinIdenticalVertices`, `makeLeftHanded`, `flipUvs`, `flipWindingOrder`,
`preTransformVertices`, `optimizeGraph`, `optimizeMeshes`,
`findInstances`, `removeRedundantMaterials`, `removeComponent`,
`sortByPrimitiveType`, `findDegenerates`, `findInvalidData`,
`splitLargeMeshes`, `splitByBoneCount`, `limitBoneWeights`, `debone`,
`populateArmatureData`, `improveCacheLocality`, `genUvCoords`,
`transformUvCoords`, `fixInfacingNormals`, `globalScale`,
`embedTextures`, `forceGenNormals`, `dropNormals`, `genBoundingBoxes`
and `validateDataStructure`. The presets are `Steps.realtimeFast()`,
`realtimeQuality()`, `realtimeMaxQuality()` and
`convertToLeftHanded()` (for Direct3D). The
[standard library reference](../docs/stdlib.md#model) has the table of
what each does.

## Importer settings

`Options.fbx` holds Assimp's `AI_CONFIG_IMPORT_FBX_*` settings: read every
geometry layer or only the first, materials (and unused ones),
textures, cameras, lights, animations, skins and blend shapes; drop
animation curves that never change and bones without weights; strict
mode (warnings become errors); and `convertToMeters`, which scales the
scene by the file's `UnitScaleFactor`. `Options.obj` can skip the
material libraries or flip v while reading, and `Options.stl` can drop
facet normals.

## Not yet

- glTF 2.0 (the format engines are moving to) is planned next, on
  `std.encoding.json`.
- Other Assimp formats (Collada, 3DS, PLY, Blender, ...) are not read.
- FBX files from before FBX 2011 (version 7.1) are refused, as Assimp
  refuses them; re-export them from a current tool.
- Embedded textures decode with `Texture.decode()` when they are raw
  texels or PNG; other image formats come as their file's bytes.
