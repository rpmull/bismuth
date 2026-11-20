// The post-processing steps that work on one mesh at a time.

// ---------------------------------------------------------------- triangulate

// triangulate splits every polygon into triangles by ear clipping in the
// polygon's best-fit plane, so concave polygons come out right; points
// and lines are kept.
fn triangulate(ref Scene s) {
    for m in ref s.meshes {
        if (m.primitives & PRIM_POLYGON) == 0 { continue; }
        triangulateMesh(ref m);
    }
}

fn triangulateMesh(ref Mesh m) {
    var idx = List<u32>.withCapacity(m.indices.len * 2);
    var sizes = List<u32>.withCapacity(m.faceSizes.len * 2);
    var o = 0;
    for fsz in m.faceSizes {
        let n = int(fsz);
        if n <= 3 {
            for k in 0..n { ref idx.push(m.indices[o + k]); }
            ref sizes.push(fsz);
        } else if n == 4 {
            // a quad: split along the diagonal that stays inside
            let a = m.positions[int(m.indices[o])];
            let b = m.positions[int(m.indices[o + 1])];
            let c = m.positions[int(m.indices[o + 2])];
            let d = m.positions[int(m.indices[o + 3])];
            let nrm = faceNormal(m, o, 4);
            // corner k is reflex when its turn disagrees with the normal
            var start = 0;
            if (b - a).cross(d - a).dot(nrm) < 0.0 { start = 0; }
            else if (c - b).cross(a - b).dot(nrm) < 0.0 { start = 1; }
            else if (d - c).cross(b - c).dot(nrm) < 0.0 { start = 2; }
            else if (a - d).cross(c - d).dot(nrm) < 0.0 { start = 3; }
            else if (a - c).lengthSq() > (b - d).lengthSq() { start = 1; }
            let i0 = m.indices[o + start];
            let i1 = m.indices[o + (start + 1) % 4];
            let i2 = m.indices[o + (start + 2) % 4];
            let i3 = m.indices[o + (start + 3) % 4];
            ref idx.push(i0); ref idx.push(i1); ref idx.push(i2);
            ref idx.push(i0); ref idx.push(i2); ref idx.push(i3);
            ref sizes.push(3);
            ref sizes.push(3);
        } else {
            let tris = earClip(m, o, n);
            for k in 0..tris.len / 3 {
                ref idx.push(m.indices[o + tris[3 * k]]);
                ref idx.push(m.indices[o + tris[3 * k + 1]]);
                ref idx.push(m.indices[o + tris[3 * k + 2]]);
                ref sizes.push(3);
            }
        }
        o += n;
    }
    m.indices = idx;
    m.faceSizes = sizes;
    ref m.updatePrimitives();
}

// earClip triangulates a face's corners (indices into the face, three
// per triangle, in the face's winding).
fn earClip(view Mesh m, int start, int n) : List<int> {
    let nrm = faceNormal(m, start, n);
    // project onto the plane: drop the normal's largest axis
    let ax = nrm.x.abs();
    let ay = nrm.y.abs();
    let az = nrm.z.abs();
    var pts = List<vec2>.withCapacity(n);
    for k in 0..n {
        let p = m.positions[int(m.indices[start + k])];
        if az >= ax && az >= ay { ref pts.push(vec2(p.x, p.y)); }
        else if ax >= ay { ref pts.push(vec2(p.y, p.z)); }
        else { ref pts.push(vec2(p.z, p.x)); }
    }
    var area = 0.0;
    for k in 0..n {
        let a = pts[k];
        let b = pts[(k + 1) % n];
        area += a.x * b.y - b.x * a.y;
    }
    let sign = area >= 0.0 ? 1.0 : -1.0;
    var ring = List<int>.withCapacity(n);
    for k in 0..n { ref ring.push(k); }
    var out = List<int>.withCapacity(3 * (n - 2));
    var guard = 0;
    var i = 0;
    while ring.len > 3 {
        let r = ring.len;
        let ip = ring[(i + r - 1) % r];
        let ic = ring[i % r];
        let iN = ring[(i + 1) % r];
        let a = pts[ip];
        let b = pts[ic];
        let c = pts[iN];
        let turn = ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) * sign;
        var ear = turn > 0.0;
        if ear {
            for k in 0..r {
                let q = ring[k];
                if q == ip || q == ic || q == iN { continue; }
                if inTriangle(pts[q], a, b, c, sign) {
                    ear = false;
                    break;
                }
            }
        }
        if ear {
            ref out.push(ip);
            ref out.push(ic);
            ref out.push(iN);
            ref ring.remove(i % r);
            guard = 0;
            if i >= ring.len { i = 0; }
        } else {
            i = (i + 1) % r;
            guard += 1;
            if guard > r {
                // no ear (self-intersecting or degenerate): fan the rest
                for k in 1..ring.len - 1 {
                    ref out.push(ring[0]);
                    ref out.push(ring[k]);
                    ref out.push(ring[k + 1]);
                }
                return out;
            }
        }
    }
    ref out.push(ring[0]);
    ref out.push(ring[1]);
    ref out.push(ring[2]);
    out
}

fn inTriangle(vec2 p, vec2 a, vec2 b, vec2 c, f32 sign) : bool {
    let d1 = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) * sign;
    let d2 = ((c.x - b.x) * (p.y - b.y) - (c.y - b.y) * (p.x - b.x)) * sign;
    let d3 = ((a.x - c.x) * (p.y - c.y) - (a.y - c.y) * (p.x - c.x)) * sign;
    d1 >= 0.0 && d2 >= 0.0 && d3 >= 0.0
}

// ---------------------------------------------------------------- normals

// genNormals gives meshes without normals (all of them when force) flat
// normals: each face's corners get its normal.
fn genNormals(ref Scene s, bool force = false) {
    for m in ref s.meshes {
        if m.hasNormals() && !force { continue; }
        if (m.primitives & (PRIM_TRIANGLE | PRIM_POLYGON)) == 0 { continue; }
        if !isVerbose(m) { makeVerbose(ref m); }
        var normals = List<vec3>.withCapacity(m.positions.len);
        for i in 0..m.positions.len { ref normals.push(vec3(0)); }
        var o = 0;
        for fsz in m.faceSizes {
            let n = int(fsz);
            let fnrm = faceNormal(m, o, n);
            for k in 0..n { normals[int(m.indices[o + k])] = fnrm; }
            o += n;
        }
        m.normals = normals;
    }
}

// genSmoothNormals gives meshes without normals (all of them when force)
// normals averaged over the faces around each position whose normals are
// within maxAngle degrees of the vertex's own face.
fn genSmoothNormals(ref Scene s, f32 maxAngle = 175.0, bool force = false) {
    for m in ref s.meshes {
        if m.hasNormals() && !force { continue; }
        if (m.primitives & (PRIM_TRIANGLE | PRIM_POLYGON)) == 0 { continue; }
        if !isVerbose(m) { makeVerbose(ref m); }
        let nv = m.positions.len;
        var faceN = List<vec3>.withCapacity(nv);
        for i in 0..nv { ref faceN.push(vec3(0)); }
        var o = 0;
        for fsz in m.faceSizes {
            let n = int(fsz);
            let fnrm = faceNormal(m, o, n);
            for k in 0..n { faceN[int(m.indices[o + k])] = fnrm; }
            o += n;
        }
        let groups = positionGroups(m);
        let limit = cos(maxAngle.clampTo(0.0, 175.0).deg);
        let smoothAll = maxAngle >= 175.0;
        var normals = List<vec3>.withCapacity(nv);
        for i in 0..nv { ref normals.push(vec3(0)); }
        for g in groups.0 {
            // g: the start of a run in groups.1 of vertices at one position
            let st = groups.1[g];
            let en = groups.1[g + 1];
            if smoothAll {
                var sum = vec3(0);
                for k in st..en { sum = sum + faceN[groups.2[k]]; }
                let l = sum.length;
                let r = l > 0.0 ? sum / l : vec3(0);
                for k in st..en { normals[groups.2[k]] = r; }
            } else {
                for k in st..en {
                    let v = groups.2[k];
                    let own = faceN[v];
                    var sum = vec3(0);
                    for j in st..en {
                        let w = faceN[groups.2[j]];
                        if own.dot(w) >= limit { sum = sum + w; }
                    }
                    let l = sum.length;
                    normals[v] = l > 0.0 ? sum / l : own;
                }
            }
        }
        m.normals = normals;
    }
}

// positionGroups sorts a mesh's vertices into runs at equal positions:
// (run numbers, run starts with a final end, vertices in run order).
fn positionGroups(view Mesh m) : (List<int>, List<int>, List<int>) {
    let nv = m.positions.len;
    var heads = Map<u64, int>();
    var next = List<int>.withCapacity(nv);
    for i in 0..nv { ref next.push(-1); }
    var tails = List<int>();
    var runOf = List<int>();
    // group by exact position: a hash, then a chain per distinct position
    var firstOfRun = List<int>();
    for i in 0..nv {
        let p = m.positions[i];
        let h = hashVec3(1469598103934665603, p);
        var r = heads.get(h) ?? -1;
        // follow runs sharing the hash until one has this position
        while r >= 0 && m.positions[firstOfRun[r]] != p { r = runOf[r]; }
        if r < 0 {
            let nr = firstOfRun.len;
            ref firstOfRun.push(i);
            ref tails.push(i);
            ref runOf.push(heads.get(h) ?? -1);
            ref heads.set(h, nr);
        } else {
            next[tails[r]] = i;
            tails[r] = i;
        }
    }
    var runs = List<int>();
    var starts = List<int>();
    var verts = List<int>.withCapacity(nv);
    for r in 0..firstOfRun.len {
        ref runs.push(r);
        ref starts.push(verts.len);
        var v = firstOfRun[r];
        while v >= 0 {
            ref verts.push(v);
            v = next[v];
        }
    }
    ref starts.push(verts.len);
    (runs, starts, verts)
}

// fixInfacingNormals flips the normals of meshes whose normals point
// into the mesh (the box around position + normal is smaller than the
// box around the positions), and turns their faces around.
fn fixInfacingNormals(ref Scene s) {
    for m in ref s.meshes {
        if !m.hasNormals() || m.positions.len == 0 { continue; }
        var lo0 = m.positions[0];
        var hi0 = lo0;
        var lo1 = m.positions[0] + m.normals[0];
        var hi1 = lo1;
        for i in 0..m.positions.len {
            let p = m.positions[i];
            let q = p + m.normals[i];
            lo0 = lo0.min(p);
            hi0 = hi0.max(p);
            lo1 = lo1.min(q);
            hi1 = hi1.max(q);
        }
        let d0 = hi0 - lo0;
        let d1 = hi1 - lo1;
        // flat meshes say nothing
        if d0.x < 0.0001 || d0.y < 0.0001 || d0.z < 0.0001 { continue; }
        if d1.x * d1.y * d1.z < d0.x * d0.y * d0.z {
            for n in ref m.normals { n = -n; }
            reverseFaces(ref m);
        }
    }
}

// ---------------------------------------------------------------- tangents

// calcTangentSpace gives meshes with normals and uv set `uvSet` tangents
// and bitangents, averaged where corners meet at a position with normals
// and tangents within maxAngle degrees.
fn calcTangentSpace(ref Scene s, int uvSet = 0, f32 maxAngle = 45.0) {
    var warn = "";
    for m in ref s.meshes {
        if (m.primitives & (PRIM_TRIANGLE | PRIM_POLYGON)) == 0 { continue; }
        if !m.hasNormals() {
            if warn == "" { warn = "calcTangentSpace: mesh {m.name} has no normals; generate them first"; }
            continue;
        }
        if uvSet >= m.uvs.len {
            if warn == "" { warn = "calcTangentSpace: mesh {m.name} has no uv set {uvSet}"; }
            continue;
        }
        if !isVerbose(m) { makeVerbose(ref m); }
        let nv = m.positions.len;
        var tan = List<vec3>.withCapacity(nv);
        var bit = List<vec3>.withCapacity(nv);
        for i in 0..nv {
            ref tan.push(vec3(0));
            ref bit.push(vec3(0));
        }
        var o = 0;
        for fsz in m.faceSizes {
            let n = int(fsz);
            if n < 3 {
                o += n;
                continue;
            }
            let i0 = int(m.indices[o]);
            let i1 = int(m.indices[o + 1]);
            let i2 = int(m.indices[o + 2]);
            let p0 = m.positions[i0];
            let e1 = m.positions[i1] - p0;
            let e2 = m.positions[i2] - p0;
            let t0 = m.uvs[uvSet][i0];
            let d1 = m.uvs[uvSet][i1] - t0;
            let d2 = m.uvs[uvSet][i2] - t0;
            var det = d1.x * d2.y - d2.x * d1.y;
            if det.abs() < 0.0000001 { det = 1.0; }
            let r = 1.0 / det;
            let ft = (e1 * d2.y - e2 * d1.y) * r;
            let fb = (e2 * d1.x - e1 * d2.x) * r;
            for k in 0..n {
                let v = int(m.indices[o + k]);
                let nrm = m.normals[v];
                // Gram-Schmidt against the vertex normal
                var t = ft - nrm * nrm.dot(ft);
                var b = fb - nrm * nrm.dot(fb) - t * t.dot(fb) / (t.lengthSq() > 0.0 ? t.lengthSq() : 1.0);
                t = t.length > 0.0 ? t.normalized : anyPerpendicular(nrm);
                b = b.length > 0.0 ? b.normalized : nrm.cross(t);
                tan[v] = t;
                bit[v] = b;
            }
            o += n;
        }
        // average along shared positions
        let limit = cos(maxAngle.clampTo(0.0, 180.0).deg);
        let groups = positionGroups(m);
        var outT = tan.clone();
        var outB = bit.clone();
        for g in groups.0 {
            let st = groups.1[g];
            let en = groups.1[g + 1];
            if en - st < 2 { continue; }
            for k in st..en {
                let v = groups.2[k];
                var st2 = vec3(0);
                var sb = vec3(0);
                for j in st..en {
                    let w = groups.2[j];
                    if m.normals[v].dot(m.normals[w]) < 0.9999 { continue; }
                    if tan[v].dot(tan[w]) < limit || bit[v].dot(bit[w]) < limit { continue; }
                    st2 = st2 + tan[w];
                    sb = sb + bit[w];
                }
                if st2.length > 0.0 { outT[v] = st2.normalized; }
                if sb.length > 0.0 { outB[v] = sb.normalized; }
            }
        }
        m.tangents = outT;
        m.bitangents = outB;
    }
    if warn != "" { ref s.warnings.push(warn); }
}

fn anyPerpendicular(vec3 n) : vec3 {
    let a = n.x.abs() < 0.9 ? vec3(1, 0, 0) : vec3(0, 1, 0);
    a.cross(n).normalized
}

// ---------------------------------------------------------------- join vertices

// joinIdenticalVertices makes vertices equal in every attribute (bone
// weights and morph targets included) one, so faces share them.
fn joinIdenticalVertices(ref Scene s) {
    for m in ref s.meshes { joinMesh(ref m); }
}

fn joinMesh(ref Mesh m) {
    let nv = m.positions.len;
    if nv == 0 { return; }
    // a hash of each vertex's bone weights, order independent
    var wh = List<u64>.withCapacity(nv);
    for i in 0..nv { ref wh.push(0); }
    for bi in 0..m.bones.len {
        for w in m.bones[bi].weights {
            let v = int(w.vertex);
            if v < nv { wh[v] = wh[v] + mixHash(mixHash(1469598103934665603, u64(bi + 1)), bitsOf(w.weight)) * 31; }
        }
    }
    var heads = Map<u64, int>();
    var chain = List<int>();        // per kept vertex: the next kept vertex with the same hash
    var order = List<int>();        // kept vertices, by old index
    var remap = List<u32>.withCapacity(nv);
    for i in 0..nv {
        let h = vertexHash(m, i, wh[i]);
        var k = heads.get(h) ?? -1;
        var found = -1;
        while k >= 0 {
            if wh[order[k]] == wh[i] && sameVertex(m, order[k], i) {
                found = k;
                break;
            }
            k = chain[k];
        }
        if found >= 0 {
            ref remap.push(u32(found));
        } else {
            let nk = order.len;
            ref order.push(i);
            ref chain.push(heads.get(h) ?? -1);
            ref heads.set(h, nk);
            ref remap.push(u32(nk));
        }
    }
    if order.len == nv { return; }
    var out = Mesh { name: m.name, material: m.material, primitives: m.primitives, bounds: m.bounds };
    // weights of joined vertices are identical, so bones keep the first copy's
    copyVertices(m, order, ref out);
    out.indices = List<u32>.withCapacity(m.indices.len);
    for i in m.indices { ref out.indices.push(remap[int(i)]); }
    out.faceSizes = m.faceSizes.clone();
    m = out;
}

fn vertexHash(view Mesh m, int i, u64 weights) : u64 {
    var h = hashVec3(1469598103934665603, m.positions[i]);
    if m.normals.len > i { h = hashVec3(h, m.normals[i]); }
    if m.tangents.len > i { h = hashVec3(h, m.tangents[i]); }
    if m.bitangents.len > i { h = hashVec3(h, m.bitangents[i]); }
    for set in m.uvs { if set.len > i { h = hashVec3(h, set[i]); } }
    for set in m.colors { if set.len > i { h = hashVec4(h, set[i]); } }
    mixHash(h, weights)
}

fn sameVertex(view Mesh m, int a, int b) : bool {
    if m.positions[a] != m.positions[b] { return false; }
    if m.normals.len > 0 && m.normals[a] != m.normals[b] { return false; }
    if m.tangents.len > 0 && m.tangents[a] != m.tangents[b] { return false; }
    if m.bitangents.len > 0 && m.bitangents[a] != m.bitangents[b] { return false; }
    for set in m.uvs { if set[a] != set[b] { return false; } }
    for set in m.colors { if set[a] != set[b] { return false; } }
    for t in m.morphTargets {
        if t.positions.len > 0 && t.positions[a] != t.positions[b] { return false; }
        if t.normals.len > 0 && t.normals[a] != t.normals[b] { return false; }
        if t.tangents.len > 0 && t.tangents[a] != t.tangents[b] { return false; }
        for set in t.uvs { if set[a] != set[b] { return false; } }
        for set in t.colors { if set[a] != set[b] { return false; } }
    }
    true
}

// ---------------------------------------------------------------- degenerates

// findDegenerates drops repeated corners (equal positions) from faces,
// so a triangle with two equal corners becomes a line and so on. With
// remove the shrunk faces go instead; checkArea also counts triangles
// with almost no area as degenerate.
fn findDegenerates(ref Scene s, bool remove = false, bool checkArea = false) {
    for m in ref s.meshes {
        var idx = List<u32>.withCapacity(m.indices.len);
        var sizes = List<u32>.withCapacity(m.faceSizes.len);
        var o = 0;
        var changed = false;
        for fsz in m.faceSizes {
            let n = int(fsz);
            var corners = List<u32>();
            for k in 0..n {
                let v = m.indices[o + k];
                var dup = false;
                for c in corners {
                    if m.positions[int(c)] == m.positions[int(v)] {
                        dup = true;
                        break;
                    }
                }
                if !dup { ref corners.push(v); }
            }
            var degenerate = corners.len < n;
            if !degenerate && checkArea && n == 3 {
                let a = m.positions[int(corners[0])];
                let b = m.positions[int(corners[1])];
                let c = m.positions[int(corners[2])];
                let area = (b - a).cross(c - a).length;
                let scale = (b - a).lengthSq().max((c - a).lengthSq()).max((c - b).lengthSq());
                if area <= scale * 0.000001 { degenerate = true; }
            }
            o += n;
            if degenerate {
                changed = true;
                if remove { continue; }
                if corners.len == 3 && n == 3 {
                    // zero area only: keep it as a line of its longest edge
                    ref corners.remove(1);
                }
            }
            for c in corners { ref idx.push(c); }
            ref sizes.push(u32(corners.len));
        }
        if !changed { continue; }
        m.indices = idx;
        m.faceSizes = sizes;
        ref m.updatePrimitives();
        if remove { compactVertices(ref m); }
    }
    // meshes left with no faces go
    var parts = List<List<Mesh>>();
    var any = false;
    for i in 0..s.meshes.len {
        var l = List<Mesh>();
        if s.meshes[i].faceSizes.len > 0 { ref l.push(mem.take(s.meshes[i])); } else { any = true; }
        ref parts.push(l);
    }
    if any { ref s.warnings.push("findDegenerates: meshes with only degenerate faces were removed"); }
    replaceMeshes(ref s, ref parts);
}

// compactVertices drops vertices no face uses.
fn compactVertices(ref Mesh m) {
    var all = List<int>();
    for i in 0..m.faceSizes.len { ref all.push(i); }
    let starts = m.faceStarts();
    m = subMesh(m, all, starts);
}

// ---------------------------------------------------------------- invalid data

// findInvalidData removes vertex attributes that carry nothing (all
// equal) or are broken (NaN or infinite values, zero normals), and keys
// that repeat in animation channels. Values within accuracy are equal.
fn findInvalidData(ref Scene s, f32 accuracy = 0.0) {
    var warns = List<str>();
    for m in ref s.meshes {
        if m.normals.len > 0 && (!finiteAll(m.normals) || m.normals.all(n => n.lengthSq() == 0.0)) {
            ref m.normals.clear();
            ref warns.push("findInvalidData: mesh {m.name} lost invalid normals");
        }
        if m.tangents.len > 0 && (!finiteAll(m.tangents) || !finiteAll(m.bitangents) || allEqual3(m.tangents, accuracy)) {
            ref m.tangents.clear();
            ref m.bitangents.clear();
            ref warns.push("findInvalidData: mesh {m.name} lost invalid tangents");
        }
        var k = 0;
        while k < m.uvs.len {
            if m.uvs[k].len > 1 && (!finiteAll(m.uvs[k]) || allEqual3(m.uvs[k], accuracy)) {
                ref m.uvs.remove(k);
                if k < m.uvComponents.len { ref m.uvComponents.remove(k); }
                if k < m.uvNames.len { ref m.uvNames.remove(k); }
                ref warns.push("findInvalidData: mesh {m.name} lost uv set {k}, which held one value");
            } else {
                k += 1;
            }
        }
    }
    for a in ref s.animations {
        for ch in ref a.channels {
            dedupVecKeys(ref ch.positions, accuracy);
            dedupQuatKeys(ref ch.rotations, accuracy);
            dedupVecKeys(ref ch.scalings, accuracy);
        }
    }
    for w in warns { ref s.warnings.push(w); }
}

fn finiteAll(view List<vec3> vs) : bool {
    for v in vs { if !finite3(v) { return false; } }
    true
}

fn near3(vec3 a, vec3 b, f32 eps) : bool { eps == 0.0 ? a == b : (a - b).abs().max(vec3(0)).length <= eps }

fn allEqual3(view List<vec3> vs, f32 eps) : bool {
    if vs.len < 2 { return false; }
    let f = vs[0];
    for v in vs { if !near3(v, f, eps) { return false; } }
    true
}

// dedupVecKeys collapses a channel whose keys all hold one value to one key.
fn dedupVecKeys(ref List<VecKey> keys, f32 eps) {
    if keys.len < 2 { return; }
    let f = keys[0].value;
    for k in keys { if !near3(k.value, f, eps) { return; } }
    ref keys.truncate(1);
}

fn dedupQuatKeys(ref List<QuatKey> keys, f32 eps) {
    if keys.len < 2 { return; }
    let f = keys[0].value;
    for k in keys {
        let d = (k.value.x - f.x).abs() + (k.value.y - f.y).abs() + (k.value.z - f.z).abs() + (k.value.w - f.w).abs();
        if d > eps { return; }
    }
    ref keys.truncate(1);
}

// ---------------------------------------------------------------- winding and uvs

// flipWindingOrder turns every face around (counter-clockwise to
// clockwise).
fn flipWindingOrder(ref Scene s) {
    for m in ref s.meshes { reverseFaces(ref m); }
}

// flipUvs flips texture coordinates vertically (v = 1 - v), and the uv
// transforms of materials to match.
fn flipUvs(ref Scene s) {
    for m in ref s.meshes {
        for set in ref m.uvs { for uv in ref set { uv.y = 1.0 - uv.y; } }
        for t in ref m.morphTargets { for set in ref t.uvs { for uv in ref set { uv.y = 1.0 - uv.y; } } }
    }
    for mat in ref s.materials {
        for t in ref mat.textures {
            t.transform.translation.y = -t.transform.translation.y;
            t.transform.rotation = -t.transform.rotation;
        }
    }
}

// ---------------------------------------------------------------- bone weights

// limitBoneWeights keeps each vertex's maxWeights strongest bone weights
// and makes them sum to one; bones left with none are dropped.
fn limitBoneWeights(ref Scene s, int maxWeights = 4) {
    for m in ref s.meshes {
        if m.bones.len == 0 { continue; }
        let nv = m.positions.len;
        var per = List<List<(int, f32)>>.withCapacity(nv);
        for i in 0..nv { ref per.push(List<(int, f32)>()); }
        for bi in 0..m.bones.len {
            for w in m.bones[bi].weights {
                if int(w.vertex) < nv { ref per[int(w.vertex)].push((bi, w.weight)); }
            }
        }
        var changed = false;
        for list in ref per {
            if list.len > maxWeights {
                ref list.sortByInPlace((a, b) => a.1 > b.1);
                ref list.truncate(maxWeights);
                changed = true;
            }
            var sum = 0.0;
            for e in list { sum += e.1; }
            if sum > 0.0 && (sum - 1.0).abs() > 0.0001 {
                for e in ref list { e.1 = e.1 / sum; }
                changed = true;
            }
        }
        if !changed { continue; }
        for b in ref m.bones { ref b.weights.clear(); }
        for v in 0..nv {
            for e in per[v] { ref m.bones[e.0].weights.push(Weight { vertex: u32(v), weight: e.1 }); }
        }
        var k = 0;
        while k < m.bones.len {
            if m.bones[k].weights.len == 0 { ref m.bones.remove(k); } else { k += 1; }
        }
    }
}

// ---------------------------------------------------------------- vertex cache

// improveCacheLocality reorders the triangles of triangle meshes for a
// post-transform vertex cache of cacheSize entries (Tipsify, Sander,
// Nehab and Barczak 2007), then the vertices in the order they are first
// used.
fn improveCacheLocality(ref Scene s, int cacheSize = 12) {
    for m in ref s.meshes {
        if m.primitives != PRIM_TRIANGLE || m.faceSizes.len < 2 { continue; }
        tipsify(ref m, cacheSize);
    }
}

fn tipsify(ref Mesh m, int k) {
    let nv = m.positions.len;
    let nt = m.faceSizes.len;
    // triangles around each vertex
    var live = List<int>.withCapacity(nv);
    for i in 0..nv { ref live.push(0); }
    for i in m.indices { live[int(i)] += 1; }
    var offs = List<int>.withCapacity(nv + 1);
    var acc = 0;
    for i in 0..nv {
        ref offs.push(acc);
        acc += live[i];
    }
    ref offs.push(acc);
    var fill = offs.clone();
    var adj = List<int>.withCapacity(acc);
    for i in 0..acc { ref adj.push(0); }
    for t in 0..nt {
        for c in 0..3 {
            let v = int(m.indices[3 * t + c]);
            adj[fill[v]] = t;
            fill[v] += 1;
        }
    }
    var stamp = List<int>.withCapacity(nv);
    for i in 0..nv { ref stamp.push(0); }
    var emitted = List<bool>.withCapacity(nt);
    for i in 0..nt { ref emitted.push(false); }
    var dead = List<int>();
    var out = List<u32>.withCapacity(m.indices.len);
    var time = k + 1;
    var cursor = 1;
    var f = 0;
    while f >= 0 {
        var cand = List<int>();
        for a in offs[f]..offs[f + 1] {
            let t = adj[a];
            if emitted[t] { continue; }
            for c in 0..3 {
                let v = int(m.indices[3 * t + c]);
                ref out.push(u32(v));
                ref dead.push(v);
                ref cand.push(v);
                live[v] -= 1;
                if time - stamp[v] > k {
                    stamp[v] = time;
                    time += 1;
                }
            }
            emitted[t] = true;
        }
        // next fanning vertex: one still in the cache, else a dead end
        var best = -1;
        var bestP = -1;
        for v in cand {
            if live[v] <= 0 { continue; }
            var p = 0;
            if time - stamp[v] + 2 * live[v] <= k { p = time - stamp[v]; }
            if p > bestP {
                bestP = p;
                best = v;
            }
        }
        if best < 0 {
            while dead.len > 0 && best < 0 {
                let d = (ref dead.pop()) ?? 0;
                if live[d] > 0 { best = d; }
            }
            while best < 0 && cursor < nv {
                if live[cursor] > 0 { best = cursor; }
                cursor += 1;
            }
        }
        f = best;
    }
    // vertices in first-use order
    var remap = List<int>.withCapacity(nv);
    for i in 0..nv { ref remap.push(-1); }
    var order = List<int>.withCapacity(nv);
    for i in out {
        if remap[int(i)] < 0 {
            remap[int(i)] = order.len;
            ref order.push(int(i));
        }
    }
    for v in 0..nv {
        if remap[v] < 0 {
            remap[v] = order.len;
            ref order.push(v);
        }
    }
    var res = Mesh { name: m.name, material: m.material, primitives: m.primitives, bounds: m.bounds };
    copyVertices(m, order, ref res);
    for i in out { ref res.indices.push(u32(remap[int(i)])); }
    res.faceSizes = m.faceSizes.clone();
    m = res;
}
