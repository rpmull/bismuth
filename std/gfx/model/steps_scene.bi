// The post-processing steps that work across the scene: coordinate
// systems, materials, instancing, the node graph and splitting meshes.

import std.io.fs;

// ---------------------------------------------------------------- handedness

// mirrorZ is S * m * S for S = scale(1, 1, -1).
fn mirrorZ(view mat4 m) : mat4 {
    var r = m;
    r.m[8] = -r.m[8];
    r.m[9] = -r.m[9];
    r.m[11] = -r.m[11];
    r.m[2] = -r.m[2];
    r.m[6] = -r.m[6];
    r.m[14] = -r.m[14];
    r
}

fn flipZ(vec3 v) : vec3 { vec3(v.x, v.y, -v.z) }

// makeLeftHanded mirrors the scene along z, turning right-handed
// coordinates (OpenGL's) into left-handed ones (Direct3D's). Use it with
// flipWindingOrder to keep faces front facing (Steps.convertToLeftHanded).
fn makeLeftHanded(ref Scene s) {
    for m in ref s.meshes {
        for p in ref m.positions { p = flipZ(p); }
        for n in ref m.normals { n = flipZ(n); }
        for t in ref m.tangents { t = flipZ(t); }
        for b in ref m.bitangents { b = flipZ(b); }
        for t in ref m.morphTargets {
            for p in ref t.positions { p = flipZ(p); }
            for n in ref t.normals { n = flipZ(n); }
            for v in ref t.tangents { v = flipZ(v); }
            for v in ref t.bitangents { v = flipZ(v); }
        }
        for b in ref m.bones { b.offset = mirrorZ(b.offset); }
        ref m.computeBounds();
    }
    for n in ref s.nodes { n.transform = mirrorZ(n.transform); }
    for a in ref s.animations {
        for ch in ref a.channels {
            for k in ref ch.positions { k.value = flipZ(k.value); }
            for k in ref ch.rotations { k.value = quat.new(-k.value.x, -k.value.y, k.value.z, k.value.w); }
        }
    }
    for c in ref s.cameras {
        c.position = flipZ(c.position);
        c.lookAt = flipZ(c.lookAt);
        c.up = flipZ(c.up);
    }
    for l in ref s.lights {
        l.position = flipZ(l.position);
        l.direction = flipZ(l.direction);
        l.up = flipZ(l.up);
    }
}

// ---------------------------------------------------------------- components

// removeComponent strips the parts of the scene `what` names.
fn removeComponent(ref Scene s, view Components what) {
    for m in ref s.meshes {
        if what.normals { ref m.normals.clear(); }
        if what.tangents {
            ref m.tangents.clear();
            ref m.bitangents.clear();
        }
        if what.colors { ref m.colors.clear(); }
        if what.uvs {
            ref m.uvs.clear();
            ref m.uvComponents.clear();
            ref m.uvNames.clear();
        }
        if what.boneWeights { ref m.bones.clear(); }
        for t in ref m.morphTargets {
            if what.normals { ref t.normals.clear(); }
            if what.tangents {
                ref t.tangents.clear();
                ref t.bitangents.clear();
            }
            if what.colors { ref t.colors.clear(); }
            if what.uvs { ref t.uvs.clear(); }
        }
    }
    if what.animations { ref s.animations.clear(); }
    if what.textures {
        ref s.textures.clear();
        for mat in ref s.materials { ref mat.textures.clear(); }
    }
    if what.lights { ref s.lights.clear(); }
    if what.cameras { ref s.cameras.clear(); }
    if what.meshes {
        ref s.meshes.clear();
        for n in ref s.nodes { ref n.meshes.clear(); }
    }
    if what.materials {
        ref s.materials.clear();
        ref s.materials.push(defaultMaterial());
        for m in ref s.meshes { m.material = 0; }
    }
}

// ---------------------------------------------------------------- materials

// removeRedundantMaterials merges materials that are equal in everything
// but their name, and drops materials no mesh uses. Materials named in
// keep are left alone.
fn removeRedundantMaterials(ref Scene s, view List<str> keep) {
    let n = s.materials.len;
    var used = List<bool>();
    for i in 0..n { ref used.push(false); }
    for m in s.meshes { if m.material >= 0 && m.material < n { used[m.material] = true; } }
    var target = List<int>();         // old index -> kept old index
    for i in 0..n {
        var t = i;
        let kept = keep.contains(s.materials[i].name);
        if !kept {
            for j in 0..i {
                if target[j] == j && !keep.contains(s.materials[j].name) && sameMaterial(s.materials[i], s.materials[j]) {
                    t = j;
                    break;
                }
            }
        }
        ref target.push(t);
    }
    // a merged material is used if any of its copies is
    for i in 0..n { if used[i] { used[target[i]] = true; } }
    var newIndex = List<int>();
    var mats = List<Material>();
    for i in 0..n {
        if target[i] == i && (used[i] || keep.contains(s.materials[i].name)) {
            ref newIndex.push(mats.len);
            ref mats.push(s.materials[i]);
        } else {
            ref newIndex.push(-1);
        }
    }
    let removed = n - mats.len;
    for m in ref s.meshes {
        if m.material >= 0 && m.material < n { m.material = newIndex[target[m.material]]; }
        if m.material < 0 { m.material = 0; }
    }
    if mats.len == 0 { ref mats.push(defaultMaterial()); }
    s.materials = mats;
    if removed > 0 { ref s.warnings.push("removeRedundantMaterials: {removed} materials removed"); }
}

fn sameMaterial(view Material a, view Material b) : bool {
    if a.diffuse != b.diffuse || a.ambient != b.ambient || a.specular != b.specular || a.emissive != b.emissive { return false; }
    if a.transparent != b.transparent || a.reflective != b.reflective { return false; }
    if a.opacity != b.opacity || a.transparencyFactor != b.transparencyFactor || a.shininess != b.shininess || a.shininessStrength != b.shininessStrength { return false; }
    if a.refraction != b.refraction || a.reflectivity != b.reflectivity || a.bumpScaling != b.bumpScaling || a.emissiveIntensity != b.emissiveIntensity { return false; }
    if a.twoSided != b.twoSided || a.wireframe != b.wireframe || a.shading != b.shading || a.blend != b.blend || a.illumination != b.illumination { return false; }
    if a.baseColor != b.baseColor || a.metallic != b.metallic || a.roughness != b.roughness || a.sheenColor != b.sheenColor || a.sheenRoughness != b.sheenRoughness { return false; }
    if a.clearcoat != b.clearcoat || a.clearcoatRoughness != b.clearcoatRoughness || a.transmission != b.transmission || a.anisotropy != b.anisotropy || a.anisotropyRotation != b.anisotropyRotation { return false; }
    if a.textures.len != b.textures.len { return false; }
    for i in 0..a.textures.len {
        let x = a.textures[i];
        let y = b.textures[i];
        if x.kind != y.kind || x.path != y.path || x.uvSet != y.uvSet || x.mapping != y.mapping || x.blend != y.blend || x.op != y.op { return false; }
        if x.wrapU != y.wrapU || x.wrapV != y.wrapV || x.strength != y.strength || x.mappingAxis != y.mappingAxis { return false; }
        if x.transform.translation != y.transform.translation || x.transform.scaling != y.transform.scaling || x.transform.rotation != y.transform.rotation { return false; }
    }
    if a.extra.len() != b.extra.len() { return false; }
    for i in 0..a.extra.len() {
        if a.extra.keys[i] != b.extra.keys[i] || "{a.extra.values[i]}" != "{b.extra.values[i]}" { return false; }
    }
    true
}

// embedTextures reads the files materials refer to (from dir, as written
// or by their base name) into scene.textures and points the references at
// them ("*N").
fn embedTextures(ref Scene s, view str dir) {
    var loaded = Map<str, int>();
    for mi in 0..s.materials.len {
        for ti in 0..s.materials[mi].textures.len {
            let path = s.materials[mi].textures[ti].path;
            if path == "" || path.startsWith("*") { continue; }
            let have = s.embeddedTexture(path);
            if have != null {
                s.materials[mi].textures[ti].path = "*{have}";
                continue;
            }
            let prev = loaded.get(path);
            if prev != null {
                s.materials[mi].textures[ti].path = "*{prev}";
                continue;
            }
            var bytes = fs.read("{dir}{path}");
            if bytes.isErr() { bytes = fs.read("{dir}{baseName(path)}"); }
            if bytes.isErr() { bytes = fs.read(path); }
            match bytes {
                Ok(b) => {
                    let idx = s.textures.len;
                    ref s.textures.push(Texture { filename: path, formatHint: extension(path), width: b.len, height: 0, data: b });
                    ref loaded.set(path, idx);
                    s.materials[mi].textures[ti].path = "*{idx}";
                },
                Err(e) => { ref s.warnings.push("embedTextures: {path} could not be read: {e}"); },
            }
        }
    }
}

// ---------------------------------------------------------------- instances

// findInstances makes meshes with equal data one mesh drawn by several
// nodes. Skinned meshes are left alone.
fn findInstances(ref Scene s) {
    let n = s.meshes.len;
    if n < 2 { return; }
    var hashes = List<u64>();
    for m in s.meshes { ref hashes.push(meshHash(m)); }
    var target = List<int>();
    for i in 0..n {
        var t = i;
        if s.meshes[i].bones.len == 0 {
            for j in 0..i {
                if target[j] == j && hashes[j] == hashes[i] && s.meshes[j].bones.len == 0 && sameMesh(s.meshes[i], s.meshes[j]) {
                    t = j;
                    break;
                }
            }
        }
        ref target.push(t);
    }
    var removed = 0;
    for nd in ref s.nodes {
        for mi in ref nd.meshes { if mi >= 0 && mi < n { mi = target[mi]; } }
    }
    for i in 0..n { if target[i] != i { removed += 1; } }
    if removed == 0 { return; }
    removeUnusedMeshes(ref s);
    ref s.warnings.push("findInstances: {removed} meshes were instances of others");
}

fn meshHash(view Mesh m) : u64 {
    var h = mixHash(1469598103934665603, u64(m.positions.len));
    h = mixHash(h, u64(m.indices.len));
    h = mixHash(h, u64(m.material));
    let step = m.positions.len > 64 ? m.positions.len / 64 : 1;
    var i = 0;
    while i < m.positions.len {
        h = hashVec3(h, m.positions[i]);
        i += step;
    }
    h
}

fn sameMesh(view Mesh a, view Mesh b) : bool {
    if a.material != b.material || a.positions.len != b.positions.len || a.indices.len != b.indices.len || a.faceSizes.len != b.faceSizes.len { return false; }
    if a.normals.len != b.normals.len || a.tangents.len != b.tangents.len || a.uvs.len != b.uvs.len || a.colors.len != b.colors.len { return false; }
    if a.morphTargets.len != b.morphTargets.len || a.morphTargets.len > 0 { return false; }
    for i in 0..a.positions.len { if a.positions[i] != b.positions[i] { return false; } }
    for i in 0..a.normals.len { if a.normals[i] != b.normals[i] { return false; } }
    for i in 0..a.tangents.len { if a.tangents[i] != b.tangents[i] || a.bitangents[i] != b.bitangents[i] { return false; } }
    for k in 0..a.uvs.len {
        if a.uvs[k].len != b.uvs[k].len { return false; }
        for i in 0..a.uvs[k].len { if a.uvs[k][i] != b.uvs[k][i] { return false; } }
    }
    for k in 0..a.colors.len {
        if a.colors[k].len != b.colors[k].len { return false; }
        for i in 0..a.colors[k].len { if a.colors[k][i] != b.colors[k][i] { return false; } }
    }
    for i in 0..a.indices.len { if a.indices[i] != b.indices[i] { return false; } }
    for i in 0..a.faceSizes.len { if a.faceSizes[i] != b.faceSizes[i] { return false; } }
    true
}

// ---------------------------------------------------------------- the node graph

// lockedNodes marks nodes that must stay where they are: the root, those
// named in keep, and those animations, bones, cameras and lights refer to
// by name, and nodes drawing skinned meshes.
fn lockedNodes(view Scene s, view List<str> keep) : List<bool> {
    var names = Map<str, bool>();
    for k in keep { ref names.set(k, true); }
    for a in s.animations {
        for ch in a.channels { ref names.set(ch.node, true); }
        for mc in a.morphChannels { ref names.set(mc.mesh, true); }
    }
    for m in s.meshes { for b in m.bones { ref names.set(b.name, true); } }
    for c in s.cameras { ref names.set(c.name, true); }
    for l in s.lights { ref names.set(l.name, true); }
    var locked = List<bool>();
    for i in 0..s.nodes.len {
        var lk = i == 0 || names.has(s.nodes[i].name);
        for mi in s.nodes[i].meshes {
            if mi >= 0 && mi < s.meshes.len && (s.meshes[mi].bones.len > 0 || s.meshes[mi].morphTargets.len > 0) { lk = true; }
        }
        ref locked.push(lk);
    }
    locked
}

// optimizeGraph folds nodes nothing refers to into their parents: their
// meshes are transformed into the parent's space and their children move
// up. Nodes in keep, animated nodes, bones, cameras, lights and nodes with
// skinned meshes stay.
fn optimizeGraph(ref Scene s, view List<str> keep) {
    let locked = lockedNodes(s, keep);
    var users = meshUsers(s);
    var alive = List<bool>();
    for i in 0..s.nodes.len { ref alive.push(true); }
    // children before parents, so whole chains fold
    var order = s.depthFirst();
    ref order.reverse();
    for ni in order {
        if locked[ni] || s.nodes[ni].parent < 0 { continue; }
        let p = s.nodes[ni].parent;
        let t = s.nodes[ni].transform;
        // meshes: transform into the parent's space (a copy if shared)
        var moved = List<int>();
        for mi in s.nodes[ni].meshes {
            if isIdentity(t) {
                ref moved.push(mi);
            } else if users[mi] <= 1 {
                transformMesh(ref s.meshes[mi], t);
                ref moved.push(mi);
            } else {
                var copy = s.meshes[mi];
                transformMesh(ref copy, t);
                users[mi] -= 1;
                ref moved.push(s.meshes.len);
                ref s.meshes.push(copy);
                ref users.push(1);
            }
        }
        for mi in moved { ref s.nodes[p].meshes.push(mi); }
        // children: re-parent with this node's transform folded in
        for c in s.nodes[ni].children.clone() {
            s.nodes[c].transform = t * s.nodes[c].transform;
            s.nodes[c].parent = p;
            ref s.nodes[p].children.push(c);
        }
        let me = ni;
        var kept = List<int>();
        for c in s.nodes[p].children { if c != me { ref kept.push(c); } }
        s.nodes[p].children = kept;
        ref s.nodes[ni].children.clear();
        ref s.nodes[ni].meshes.clear();
        alive[ni] = false;
    }
    compactNodes(ref s, alive);
}

// compactNodes drops nodes not alive and renumbers the rest.
fn compactNodes(ref Scene s, view List<bool> alive) {
    var newIndex = List<int>();
    var nodes = List<Node>();
    for i in 0..s.nodes.len {
        if alive[i] {
            ref newIndex.push(nodes.len);
            ref nodes.push(mem.take(s.nodes[i]));
        } else {
            ref newIndex.push(-1);
        }
    }
    for n in ref nodes {
        if n.parent >= 0 { n.parent = newIndex[n.parent]; }
        var ch = List<int>();
        for c in n.children { if newIndex[c] >= 0 { ref ch.push(newIndex[c]); } }
        n.children = ch;
    }
    s.nodes = nodes;
    for m in ref s.meshes {
        for b in ref m.bones {
            if b.node >= 0 { b.node = newIndex[b.node]; }
            if b.armature >= 0 { b.armature = newIndex[b.armature]; }
        }
    }
}

// sameFormat says two meshes have the same vertex attributes.
fn sameFormat(view Mesh a, view Mesh b) : bool {
    if (a.normals.len > 0) != (b.normals.len > 0) { return false; }
    if (a.tangents.len > 0) != (b.tangents.len > 0) { return false; }
    if a.uvs.len != b.uvs.len || a.colors.len != b.colors.len { return false; }
    for k in 0..a.uvComponents.len { if k < b.uvComponents.len && a.uvComponents[k] != b.uvComponents[k] { return false; } }
    true
}

// appendMesh adds b's vertices and faces to a.
fn appendMesh(ref Mesh a, view Mesh b) {
    let base = u32(a.positions.len);
    for p in b.positions { ref a.positions.push(p); }
    for n in b.normals { ref a.normals.push(n); }
    for t in b.tangents { ref a.tangents.push(t); }
    for t in b.bitangents { ref a.bitangents.push(t); }
    for k in 0..a.uvs.len { for uv in b.uvs[k] { ref a.uvs[k].push(uv); } }
    for k in 0..a.colors.len { for c in b.colors[k] { ref a.colors[k].push(c); } }
    for i in b.indices { ref a.indices.push(base + i); }
    for f in b.faceSizes { ref a.faceSizes.push(f); }
    for bb in b.bones {
        var nb = bb;
        ref nb.weights.clear();
        for w in bb.weights { ref nb.weights.push(Weight { vertex: base + w.vertex, weight: w.weight }); }
        let have = a.bone(bb.name);
        if have != null {
            for w in nb.weights { ref a.bones[have].weights.push(w); }
        } else {
            ref a.bones.push(nb);
        }
    }
    a.primitives = a.primitives | b.primitives;
}

// optimizeMeshes merges the meshes each node draws that share a material
// and vertex format, to cut draw calls. Meshes other nodes also draw,
// and meshes with morph targets, are left alone.
fn optimizeMeshes(ref Scene s) {
    var users = meshUsers(s);
    var any = false;
    for ni in 0..s.nodes.len {
        let ms = s.nodes[ni].meshes.clone();
        if ms.len < 2 { continue; }
        var kept = List<int>();
        var merged = List<bool>();
        for mi in ms { ref merged.push(false); }
        for a in 0..ms.len {
            if merged[a] { continue; }
            let ma = ms[a];
            ref kept.push(ma);
            if users[ma] != 1 || s.meshes[ma].morphTargets.len > 0 { continue; }
            for b in a + 1..ms.len {
                let mb = ms[b];
                if merged[b] || mb == ma || users[mb] != 1 || s.meshes[mb].morphTargets.len > 0 { continue; }
                if s.meshes[mb].material != s.meshes[ma].material || !sameFormat(s.meshes[ma], s.meshes[mb]) { continue; }
                if (s.meshes[ma].bones.len > 0) != (s.meshes[mb].bones.len > 0) { continue; }
                let other = mem.take(s.meshes[mb]);
                appendMesh(ref s.meshes[ma], other);
                merged[b] = true;
                users[mb] = 0;
                any = true;
            }
        }
        s.nodes[ni].meshes = kept;
    }
    if any { removeUnusedMeshes(ref s); }
}

// ---------------------------------------------------------------- uv steps

// genUvCoords turns textures mapped by projection (sphere, cylinder,
// box, plane) into uv sets on the meshes using them.
fn genUvCoords(ref Scene s) {
    for mi in 0..s.materials.len {
        for ti in 0..s.materials[mi].textures.len {
            let t = s.materials[mi].textures[ti];
            if t.mapping == TextureMapping.Uv || t.mapping == TextureMapping.Other { continue; }
            var set = -1;
            for m in ref s.meshes {
                if m.material != mi || m.uvs.len >= MAX_UV_SETS { continue; }
                var uv = List<vec3>.withCapacity(m.positions.len);
                let c = m.bounds.center();
                let ext = m.bounds.max - m.bounds.min;
                let axis = t.mappingAxis.lengthSq() > 0.0 ? t.mappingAxis.normalized : vec3(0, 0, 1);
                for i in 0..m.positions.len {
                    let p = m.positions[i] - c;
                    ref uv.push(projectUv(t.mapping, p, axis, ext, m.normals.len > i ? m.normals[i] : vec3(0)));
                }
                ref m.uvs.push(uv);
                ref m.uvComponents.push(2);
                ref m.uvNames.push("");
                set = m.uvs.len - 1;
            }
            if set >= 0 {
                s.materials[mi].textures[ti].mapping = TextureMapping.Uv;
                s.materials[mi].textures[ti].uvSet = set;
            }
        }
    }
}

// projectUv maps a point (relative to the mesh's centre) to uv by a
// projection about axis.
fn projectUv(TextureMapping mapping, vec3 p, vec3 axis, vec3 ext, vec3 nrm) : vec3 {
    // a frame with axis as "up"
    let up = axis;
    let side = anyPerpendicular(up);
    let fwd = up.cross(side);
    let x = p.dot(side);
    let y = p.dot(up);
    let z = p.dot(fwd);
    match mapping {
        Sphere => {
            let d = p.length;
            let u = (atan2(x, z).radians / 6.2831855) + 0.5;
            let v = d > 0.0 ? asin((y / d).clampTo(-1.0, 1.0)).radians / 3.1415927 + 0.5 : 0.5;
            vec3(u, v, 0.0)
        },
        Cylinder => {
            let h = ext.dot(up.abs());
            let u = (atan2(x, z).radians / 6.2831855) + 0.5;
            let v = h > 0.0 ? y / h + 0.5 : 0.5;
            vec3(u, v, 0.0)
        },
        Plane => {
            let ws = ext.dot(side.abs());
            let wf = ext.dot(fwd.abs());
            vec3(ws > 0.0 ? x / ws + 0.5 : 0.5, wf > 0.0 ? z / wf + 0.5 : 0.5, 0.0)
        },
        Box => {
            // project along the normal's major axis
            let a = nrm.abs();
            if a.x >= a.y && a.x >= a.z {
                vec3(ext.z > 0.0 ? p.z / ext.z + 0.5 : 0.5, ext.y > 0.0 ? p.y / ext.y + 0.5 : 0.5, 0.0)
            } else if a.y >= a.z {
                vec3(ext.x > 0.0 ? p.x / ext.x + 0.5 : 0.5, ext.z > 0.0 ? p.z / ext.z + 0.5 : 0.5, 0.0)
            } else {
                vec3(ext.x > 0.0 ? p.x / ext.x + 0.5 : 0.5, ext.y > 0.0 ? p.y / ext.y + 0.5 : 0.5, 0.0)
            }
        },
        _ => vec3(0),
    }
}

// transformUvCoords bakes each texture's uv transform into the uv set it
// reads (a copy of the set when textures with other transforms share
// it), and resets the transforms.
fn transformUvCoords(ref Scene s) {
    for mi in 0..s.materials.len {
        for ti in 0..s.materials[mi].textures.len {
            let t = s.materials[mi].textures[ti];
            if t.transform.isIdentity() || t.mapping != TextureMapping.Uv { continue; }
            // does another texture of the material read the same set untransformed?
            var shared = false;
            for oi in 0..s.materials[mi].textures.len {
                if oi == ti { continue; }
                let o = s.materials[mi].textures[oi];
                if o.uvSet == t.uvSet && o.mapping == TextureMapping.Uv && !(o.transform.translation == t.transform.translation && o.transform.scaling == t.transform.scaling && o.transform.rotation == t.transform.rotation) { shared = true; }
            }
            var newSet = t.uvSet;
            for m in ref s.meshes {
                if m.material != mi || t.uvSet >= m.uvs.len { continue; }
                var target = t.uvSet;
                if shared && m.uvs.len < MAX_UV_SETS {
                    ref m.uvs.push(m.uvs[t.uvSet].clone());
                    ref m.uvComponents.push(t.uvSet < m.uvComponents.len ? m.uvComponents[t.uvSet] : 2);
                    ref m.uvNames.push("");
                    target = m.uvs.len - 1;
                }
                for uv in ref m.uvs[target] {
                    let r = t.transform.apply(uv.xy);
                    uv = vec3(r.x, r.y, uv.z);
                }
                newSet = target;
            }
            s.materials[mi].textures[ti].uvSet = newSet;
            s.materials[mi].textures[ti].transform = UvTransform {};
        }
    }
}

// ---------------------------------------------------------------- scale and pre-transform

// globalScale scales the whole scene by k (the root node's transform).
fn globalScale(ref Scene s, f32 k) {
    if k == 1.0 || s.nodes.len == 0 { return; }
    s.nodes[0].transform = mat4.scale(vec3(k)) * s.nodes[0].transform;
}

// preTransformVertices bakes every node's global transform into a copy
// of each mesh it draws, merges the results by material and vertex
// format, and leaves one root node drawing them all. Bones and
// animations go (they no longer apply); cameras and lights move into root
// space. With normalize the scene is also fitted into -1..1.
fn preTransformVertices(ref Scene s, bool normalize = false) {
    var out = List<Mesh>();
    for ni in s.depthFirst() {
        if s.nodes[ni].meshes.len == 0 { continue; }
        let g = s.globalTransform(ni);
        for mi in s.nodes[ni].meshes {
            var m = s.meshes[mi];
            ref m.bones.clear();
            transformMesh(ref m, g);
            // merge with an earlier mesh of the same material and format
            var into = -1;
            for k in 0..out.len {
                if out[k].material == m.material && sameFormat(out[k], m) && out[k].morphTargets.len == 0 && m.morphTargets.len == 0 && (out[k].primitives == m.primitives) {
                    into = k;
                    break;
                }
            }
            if into >= 0 {
                appendMesh(ref out[into], m);
            } else {
                ref out.push(m);
            }
        }
    }
    for c in ref s.cameras {
        let ni = s.findNode(c.name);
        if ni == null { continue; }
        let g = s.globalTransform(ni);
        c.lookAt = transformVector(g, c.lookAt).normalized;
        c.up = transformVector(g, c.up).normalized;
        c.position = transformPoint(g, c.position);
    }
    for l in ref s.lights {
        let ni = s.findNode(l.name);
        if ni == null { continue; }
        let g = s.globalTransform(ni);
        l.position = transformPoint(g, l.position);
        l.direction = transformVector(g, l.direction).normalized;
        l.up = transformVector(g, l.up).normalized;
    }
    if normalize && out.len > 0 {
        var any = false;
        var lo = vec3(0);
        var hi = vec3(0);
        for m in out {
            for p in m.positions {
                if !any {
                    lo = p;
                    hi = p;
                    any = true;
                } else {
                    lo = lo.min(p);
                    hi = hi.max(p);
                }
            }
        }
        let c = (lo + hi) * 0.5;
        let d = hi - lo;
        let big = d.x.max(d.y).max(d.z);
        if big > 0.0 {
            let fit = mat4.scale(vec3(2.0 / big)) * mat4.translate(-c);
            for m in ref out { transformMesh(ref m, fit); }
        }
    }
    let rootName = s.nodes.len > 0 ? s.nodes[0].name : "RootNode";
    var root = Node { name: rootName };
    for i in 0..out.len { ref root.meshes.push(i); }
    s.nodes = List<Node>();
    ref s.nodes.push(root);
    for m in ref out { ref m.computeBounds(); }
    s.meshes = out;
    ref s.animations.clear();
}

// ---------------------------------------------------------------- splitting

// sortByPrimitiveType splits meshes holding several kinds of primitive
// (points, lines, triangles, polygons) into one mesh per kind, and drops
// the kinds in remove (PRIM_* bits).
fn sortByPrimitiveType(ref Scene s, int remove = 0) {
    var parts = List<List<Mesh>>();
    var changed = false;
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        let m = mem.take(s.meshes[i]);
        let prims = m.primitives;
        let single = prims == PRIM_POINT || prims == PRIM_LINE || prims == PRIM_TRIANGLE || prims == PRIM_POLYGON;
        if single && (prims & remove) == 0 {
            ref l.push(m);
        } else {
            changed = true;
            let starts = m.faceStarts();
            for kind in [PRIM_POINT, PRIM_LINE, PRIM_TRIANGLE, PRIM_POLYGON] {
                if (prims & kind) == 0 || (remove & kind) != 0 { continue; }
                var faces = List<int>();
                for f in 0..m.faceSizes.len { if primOf(int(m.faceSizes[f])) == kind { ref faces.push(f); } }
                if faces.len > 0 { ref l.push(subMesh(m, faces, starts)); }
            }
        }
        ref parts.push(l);
    }
    if changed { replaceMeshes(ref s, ref parts); }
}

// splitLargeMeshesByFaces splits meshes with more than limit faces.
fn splitLargeMeshesByFaces(ref Scene s, int limit) {
    if limit <= 0 { return; }
    var parts = List<List<Mesh>>();
    var changed = false;
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        let m = mem.take(s.meshes[i]);
        if m.faceSizes.len <= limit {
            ref l.push(m);
        } else {
            changed = true;
            let starts = m.faceStarts();
            var f = 0;
            var part = 0;
            while f < m.faceSizes.len {
                var faces = List<int>();
                while f < m.faceSizes.len && faces.len < limit {
                    ref faces.push(f);
                    f += 1;
                }
                var sm = subMesh(m, faces, starts);
                sm.name = "{m.name}_{part}";
                part += 1;
                ref l.push(sm);
            }
        }
        ref parts.push(l);
    }
    if changed { replaceMeshes(ref s, ref parts); }
}

// splitLargeMeshesByVertices splits meshes with more than limit
// vertices, keeping faces whole.
fn splitLargeMeshesByVertices(ref Scene s, int limit) {
    if limit <= 0 { return; }
    var parts = List<List<Mesh>>();
    var changed = false;
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        let m = mem.take(s.meshes[i]);
        if m.positions.len <= limit {
            ref l.push(m);
        } else {
            changed = true;
            let starts = m.faceStarts();
            var seen = List<int>();
            for v in 0..m.positions.len { ref seen.push(-1); }
            var f = 0;
            var part = 0;
            while f < m.faceSizes.len {
                var faces = List<int>();
                var count = 0;
                while f < m.faceSizes.len {
                    let st = int(starts[f]);
                    let sz = int(m.faceSizes[f]);
                    var fresh = 0;
                    for k in 0..sz { if seen[int(m.indices[st + k])] != part { fresh += 1; } }
                    if count + fresh > limit && faces.len > 0 { break; }
                    for k in 0..sz { seen[int(m.indices[st + k])] = part; }
                    count += fresh;
                    ref faces.push(f);
                    f += 1;
                }
                var sm = subMesh(m, faces, starts);
                sm.name = "{m.name}_{part}";
                part += 1;
                ref l.push(sm);
            }
        }
        ref parts.push(l);
    }
    if changed { replaceMeshes(ref s, ref parts); }
}

// splitByBoneCount splits meshes with more than maxBones bones so each
// part needs at most maxBones (for a fixed-size bone palette in a shader).
fn splitByBoneCount(ref Scene s, int maxBones = 60) {
    var parts = List<List<Mesh>>();
    var changed = false;
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        let m = mem.take(s.meshes[i]);
        if m.bones.len <= maxBones {
            ref l.push(m);
        } else {
            changed = true;
            // the bones of each vertex
            var vb = List<List<int>>();
            for v in 0..m.positions.len { ref vb.push(List<int>()); }
            for bi in 0..m.bones.len {
                for w in m.bones[bi].weights { if w.weight > 0.0 && int(w.vertex) < vb.len { ref vb[int(w.vertex)].push(bi); } }
            }
            let starts = m.faceStarts();
            var done = List<bool>();
            for f in 0..m.faceSizes.len { ref done.push(false); }
            var left = m.faceSizes.len;
            var part = 0;
            while left > 0 {
                var inPart = List<bool>();
                for b in 0..m.bones.len { ref inPart.push(false); }
                var count = 0;
                var faces = List<int>();
                for f in 0..m.faceSizes.len {
                    if done[f] { continue; }
                    let st = int(starts[f]);
                    let sz = int(m.faceSizes[f]);
                    var need = List<int>();
                    for k in 0..sz {
                        for b in vb[int(m.indices[st + k])] { if !inPart[b] && !need.contains(b) { ref need.push(b); } }
                    }
                    if count + need.len > maxBones && faces.len > 0 { continue; }
                    for b in need { inPart[b] = true; }
                    count += need.len;
                    ref faces.push(f);
                    done[f] = true;
                    left -= 1;
                }
                var sm = subMesh(m, faces, starts);
                sm.name = "{m.name}_{part}";
                part += 1;
                ref l.push(sm);
            }
        }
        ref parts.push(l);
    }
    if changed { replaceMeshes(ref s, ref parts); }
}

// ---------------------------------------------------------------- bones

// debone takes the parts of skinned meshes that follow a single bone
// fully (weight >= threshold) out of the skin: they become plain meshes
// drawn at the bone's node. With allOrNone a mesh is only deboned when
// all of it can be.
fn debone(ref Scene s, f32 threshold = 1.0, bool allOrNone = false) {
    let count = s.meshes.len;
    for mi in 0..count {
        if s.meshes[mi].bones.len == 0 { continue; }
        let m = s.meshes[mi];
        let nv = m.positions.len;
        // the one bone that owns each vertex, -1 none, -2 several
        var owner = List<int>();
        for v in 0..nv { ref owner.push(-1); }
        for bi in 0..m.bones.len {
            for w in m.bones[bi].weights {
                let v = int(w.vertex);
                if v >= nv || w.weight <= 0.0 { continue; }
                if w.weight >= threshold && owner[v] == -1 { owner[v] = bi; } else { owner[v] = -2; }
            }
        }
        let starts = m.faceStarts();
        var byBone = List<List<int>>();
        for b in 0..m.bones.len { ref byBone.push(List<int>()); }
        var rest = List<int>();
        for f in 0..m.faceSizes.len {
            let st = int(starts[f]);
            let o = owner[int(m.indices[st])];
            var same = o >= 0;
            for k in 1..int(m.faceSizes[f]) { if owner[int(m.indices[st + k])] != o { same = false; } }
            if same { ref byBone[o].push(f); } else { ref rest.push(f); }
        }
        if allOrNone && rest.len > 0 { continue; }
        var anyOut = false;
        for b in 0..m.bones.len {
            if byBone[b].len == 0 { continue; }
            let bn = s.findNode(m.bones[b].name);
            if bn == null { continue; }
            var part = subMesh(m, byBone[b], starts);
            ref part.bones.clear();
            part.name = "{m.name}_{m.bones[b].name}";
            transformMesh(ref part, m.bones[b].offset);
            let ni = s.meshes.len;
            ref s.meshes.push(part);
            ref s.nodes[bn].meshes.push(ni);
            anyOut = true;
        }
        if !anyOut { continue; }
        if rest.len > 0 {
            s.meshes[mi] = subMesh(m, rest, starts);
        } else {
            // nothing left skinned: nodes stop drawing it
            for n in ref s.nodes {
                var keep = List<int>();
                for k in n.meshes { if k != mi { ref keep.push(k); } }
                n.meshes = keep;
            }
        }
    }
    removeUnusedMeshes(ref s);
}

// populateArmatureData fills each bone's node (the node with its name)
// and armature (the parent of the topmost bone above it).
fn populateArmatureData(ref Scene s) {
    var boneNames = Map<str, bool>();
    for m in s.meshes { for b in m.bones { ref boneNames.set(b.name, true); } }
    for mi in 0..s.meshes.len {
        for bi in 0..s.meshes[mi].bones.len {
            let name = s.meshes[mi].bones[bi].name;
            let ni = s.findNode(name);
            if ni == null { continue; }
            var top = ni;
            while s.nodes[top].parent >= 0 && boneNames.has(s.nodes[s.nodes[top].parent].name) { top = s.nodes[top].parent; }
            let arm = s.nodes[top].parent >= 0 ? s.nodes[top].parent : top;
            s.meshes[mi].bones[bi].node = ni;
            s.meshes[mi].bones[bi].armature = arm;
        }
    }
}

// ---------------------------------------------------------------- validation

// validateDataStructure checks that indices are in range and attribute
// lists have the sizes they must. Problems that make the scene unusable
// are an error; others become warnings. A scene that passes is marked
// validated.
fn validateDataStructure(ref Scene s) : void ! ModelError {
    let errs = validationErrors(ref s);
    if errs.len > 0 { return ModelError.Invalid(errs.join("; ")); }
    s.validated = true;
}

fn validationErrors(ref Scene s) : List<str> {
    var errs = List<str>();
    if s.nodes.len == 0 {
        ref errs.push("the scene has no root node");
        return errs;
    }
    if s.nodes[0].parent != -1 { ref errs.push("the root node has a parent"); }
    // every node reached once from the root, parents matching
    var seen = List<int>();
    for i in 0..s.nodes.len { ref seen.push(0); }
    var stack = List<int>();
    ref stack.push(0);
    while stack.len > 0 {
        let i = (ref stack.pop()) ?? 0;
        seen[i] += 1;
        if seen[i] > 1 {
            ref errs.push("node {i} ({s.nodes[i].name}) is reached twice: the hierarchy has a cycle or a shared child");
            break;
        }
        for c in s.nodes[i].children {
            if c < 0 || c >= s.nodes.len {
                ref errs.push("node {i} has child {c}, out of range");
                continue;
            }
            if s.nodes[c].parent != i { ref errs.push("node {c} ({s.nodes[c].name}) has parent {s.nodes[c].parent} but is a child of {i}"); }
            ref stack.push(c);
        }
    }
    for i in 0..s.nodes.len {
        if seen[i] == 0 { ref s.warnings.push("validate: node {i} ({s.nodes[i].name}) is not reachable from the root"); }
        for mi in s.nodes[i].meshes {
            if mi < 0 || mi >= s.meshes.len { ref errs.push("node {i} ({s.nodes[i].name}) draws mesh {mi}, out of range"); }
        }
    }
    var warns = List<str>();
    for mi in 0..s.meshes.len { meshErrors(s.meshes[mi], mi, s.materials.len, ref errs, ref warns); }
    for w in warns { ref s.warnings.push(w); }
    for i in 0..s.materials.len {
        for t in s.materials[i].textures {
            let e = t.embedded();
            if e != null && (e < 0 || e >= s.textures.len) { ref errs.push("material {i} ({s.materials[i].name}) uses embedded texture {e}, out of range"); }
        }
    }
    for a in s.animations {
        if a.duration < 0.0 { ref errs.push("animation {a.name} has a negative duration"); }
        for ch in a.channels {
            if s.findNode(ch.node) == null { ref s.warnings.push("validate: animation {a.name} moves node {ch.node}, which is not in the scene"); }
            for k in 1..ch.positions.len { if ch.positions[k].time < ch.positions[k - 1].time { ref errs.push("animation {a.name}, {ch.node}: position keys out of order"); break; } }
            for k in 1..ch.rotations.len { if ch.rotations[k].time < ch.rotations[k - 1].time { ref errs.push("animation {a.name}, {ch.node}: rotation keys out of order"); break; } }
            for k in 1..ch.scalings.len { if ch.scalings[k].time < ch.scalings[k - 1].time { ref errs.push("animation {a.name}, {ch.node}: scaling keys out of order"); break; } }
        }
    }
    errs
}

// meshErrors checks one mesh for validateDataStructure.
fn meshErrors(view Mesh m, int mi, int materials, ref List<str> errs, ref List<str> warns) {
    let nv = m.positions.len;
    let tag = "mesh {mi} ({m.name})";
    if nv == 0 { ref errs.push("{tag} has no vertices"); }
    if m.faceSizes.len == 0 { ref errs.push("{tag} has no faces"); }
    if m.normals.len != 0 && m.normals.len != nv { ref errs.push("{tag} has {m.normals.len} normals for {nv} vertices"); }
    if m.tangents.len != 0 && m.tangents.len != nv { ref errs.push("{tag} has {m.tangents.len} tangents for {nv} vertices"); }
    if m.bitangents.len != m.tangents.len { ref errs.push("{tag} has {m.bitangents.len} bitangents and {m.tangents.len} tangents"); }
    if m.colors.len > MAX_COLOR_SETS { ref errs.push("{tag} has {m.colors.len} colour sets, more than {MAX_COLOR_SETS}"); }
    if m.uvs.len > MAX_UV_SETS { ref errs.push("{tag} has {m.uvs.len} uv sets, more than {MAX_UV_SETS}"); }
    for set in m.colors { if set.len != nv { ref errs.push("{tag} has a colour set of {set.len} for {nv} vertices"); } }
    for set in m.uvs { if set.len != nv { ref errs.push("{tag} has a uv set of {set.len} for {nv} vertices"); } }
    if m.uvComponents.len != m.uvs.len { ref warns.push("validate: {tag} has {m.uvComponents.len} uv component counts for {m.uvs.len} sets"); }
    var total = 0;
    for f in m.faceSizes {
        if f == 0 { ref errs.push("{tag} has a face with no corners"); }
        total += int(f);
    }
    if total != m.indices.len {
        ref errs.push("{tag} has {m.indices.len} indices but its faces need {total}");
    } else {
        for i in m.indices {
            if int(i) >= nv {
                ref errs.push("{tag} has index {i}, out of range for {nv} vertices");
                break;
            }
        }
    }
    if m.material < 0 || m.material >= materials { ref errs.push("{tag} uses material {m.material}, out of range"); }
    for b in m.bones {
        for w in b.weights {
            if int(w.vertex) >= nv {
                ref errs.push("{tag}: bone {b.name} weighs vertex {w.vertex}, out of range");
                break;
            }
            if !finite(w.weight) || w.weight < 0.0 { ref warns.push("validate: {tag}: bone {b.name} has weight {w.weight}"); }
        }
    }
    for t in m.morphTargets {
        if t.positions.len != 0 && t.positions.len != nv { ref errs.push("{tag}: morph target {t.name} has {t.positions.len} positions for {nv} vertices"); }
        if t.normals.len != 0 && t.normals.len != nv { ref errs.push("{tag}: morph target {t.name} has {t.normals.len} normals for {nv} vertices"); }
    }
}
