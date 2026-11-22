// summary.bi: the numbers worth knowing about a scene, gathered into one
// plain struct. Reading a Scene in, a Summary out: no printing, no files.

import std.gfx.model;

struct MeshInfo {
    str name;
    str material;
    int vertices;
    int faces;
    int triangles;
    bool triangulated;
    bool normals;
    int uvSets;
    int bones;
}

struct Summary {
    str file;
    str format;
    int nodes;
    int materials;
    int textures;
    int animations;
    int vertices;
    int faces;
    int triangles;
    vec3 min;
    vec3 max;
    List<MeshInfo> meshes;
}

fn summarize(str file, view model.Scene s) : Summary {
    var List<MeshInfo> meshes = [];
    var triangles = 0;
    for m in s.meshes {
        let material = m.material < s.materials.len ? s.materials[m.material].name : "?";
        ref meshes.push(MeshInfo {
            name: m.name,
            material: material,
            vertices: m.vertexCount(),
            faces: m.faceCount(),
            triangles: m.triangleCount(),
            triangulated: m.isTriangles(),
            normals: m.hasNormals(),
            uvSets: m.uvSetCount(),
            bones: m.bones.len,
        });
        triangles += m.triangleCount();
    }
    let box = s.bounds();
    Summary {
        file: file,
        format: s.meta.getStr("SourceAsset_Format") ?? "unknown",
        nodes: s.nodes.len,
        materials: s.materials.len,
        textures: s.textures.len,
        animations: s.animations.len,
        vertices: s.vertexCount(),
        faces: s.faceCount(),
        triangles: triangles,
        min: box.min,
        max: box.max,
        meshes: meshes,
    }
}
