// slayout: resource bindings, vertex layouts and the GPU block layout
// rules (a port of compiler/shader/layout.go).

import mshader.sir;

const METAL_VERTEX_BUFFER_BASE = 16;

// assignBindings numbers the module's resource parameters.
fn assignBindings(view sir.Sh s, ref sir.Module m) {
    let set = if m.stage == sir.FRAGMENT { 1 } else { 0 };
    var nb = 0;
    var nUniform = 0;
    var nTex = 0;
    var nSmp = 0;
    var nRW = 0;
    var nRO = 0;
    var metalBuf = 0;
    var hlslT = 0;
    var hlslU = 0;       // u registers: read-write storage buffers and storage images
    var i = 0;
    while i < m.pKind.len() {
        let k = m.pKind[i];
        let vt = s.vT[m.pVar[i]];
        if k == sir.P_UNIFORM {
            // the slot the builder gave it (@uniform(slot: n), or its place); registers stay in order
            setBinding(ref m, i, sir.BIND_UNIFORM, m.pSlot[i], s.tSize[vt], metalBuf, nUniform);
            nUniform += 1;
            metalBuf += 1;
        } else if k == sir.P_TEXTURE {
            // a texture's size is its variant (ShaderTextureKind)
            setBinding(ref m, i, sir.BIND_TEXTURE, nTex, s.tN[vt], nTex, hlslT);
            nTex += 1;
            hlslT += 1;
        } else if k == sir.P_IMAGE {
            // a storage image counts with the textures (images[k], Metal's
            // texture table); its size is its texel (ShaderTexel)
            setBinding(ref m, i, sir.BIND_STORAGE_IMAGE, nTex, sir.texelKind(s, vt), nTex, hlslU);
            nTex += 1;
            hlslU += 1;
        } else if k == sir.P_SAMPLER {
            setBinding(ref m, i, sir.BIND_SAMPLER, nSmp, 0, nSmp, nSmp);
            nSmp += 1;
        } else if k == sir.P_STORAGE {
            if s.tRO[vt] {
                setBinding(ref m, i, sir.BIND_STORAGE_RO, nRO, s.tStride[vt], metalBuf, hlslT);
                nRO += 1;
                hlslT += 1;
            } else {
                setBinding(ref m, i, sir.BIND_STORAGE, nRW, s.tStride[vt], metalBuf, hlslU);
                nRW += 1;
                hlslU += 1;
            }
            metalBuf += 1;
        } else {
            i += 1;
            continue;
        }
        m.bSet[i] = set;
        m.bBinding[i] = nb;
        m.pSlot[i] = m.bSlot[i];
        nb += 1;
        i += 1;
    }
}

fn setBinding(ref sir.Module m, int i, int kind, int slot, int size, int metal, int hlsl) {
    m.bKind[i] = kind;
    m.bSlot[i] = slot;
    m.bSize[i] = size;
    m.bSet[i] = 0;
    m.bBinding[i] = 0;
    m.bMetal[i] = metal;
    m.bHLSL[i] = hlsl;
}

// VertexLayout: one buffer per vertex parameter, one attribute per field,
// locations numbered across parameters in order.
struct VertexLayout {
    List<int> bufStride;
    List<bool> bufInstance;
    List<int> attrLocation;
    List<int> attrBuffer;
    List<int> attrOffset;
    List<int> attrFormat;
}

fn vertexLayout(view sir.Sh s, view sir.Module m) : VertexLayout {
    var vl = VertexLayout {
        bufStride: List<int>(), bufInstance: List<bool>(), attrLocation: List<int>(), attrBuffer: List<int>(),
        attrOffset: List<int>(), attrFormat: List<int>(),
    };
    var loc = 0;
    for p in m.paramsOf(sir.P_VERTEX) {
        let st = s.vT[m.pVar[p]];
        ref vl.bufStride.push(s.tSize[st]);
        ref vl.bufInstance.push(m.pInstance[p]);
        for f in s.tFields[st] {
            ref vl.attrLocation.push(loc);
            ref vl.attrBuffer.push(m.pSlot[p]);
            ref vl.attrOffset.push(s.fdOffset[f]);
            ref vl.attrFormat.push(s.fdFormat[f]);
            loc += 1;
        }
    }
    vl
}

// formatOf returns the vertex format that reads t from 32-bit components.
fn formatOf(view sir.Sh s, int t) : int {
    let k = s.tKind[t];
    if k == sir.TK_SCALAR {
        let sc = s.tSc[t];
        if sc == sir.FLOAT { return sir.F_FLOAT; }
        if sc == sir.INT { return sir.F_INT; }
        if sc == sir.UINT { return sir.F_UINT; }
        return sir.F_NONE;
    }
    if k == sir.TK_VECTOR {
        let sc = s.tSc[t];
        var base = sir.F_NONE;
        if sc == sir.FLOAT { base = sir.F_FLOAT; } else if sc == sir.INT { base = sir.F_INT; } else if sc == sir.UINT { base = sir.F_UINT; }
        if base == sir.F_NONE { return sir.F_NONE; }
        return base + s.tN[t] - 1;
    }
    sir.F_NONE
}

// sizeAlignStd returns the size of t in a std140 (uniform) or std430
// (storage) block, and its base alignment in out1.
fn sizeAlignStd(view sir.Sh s, int t, bool std140, ref int align) : int {
    let k = s.tKind[t];
    if k == sir.TK_SCALAR {
        let n = sir.scBits(s.tSc[t]) / 8;
        align = n;
        return n;
    }
    if k == sir.TK_VECTOR {
        let n = s.tN[t];
        if n == 2 {
            align = 8;
            return 8;
        }
        if n == 3 {
            align = 16;
            return 12;
        }
        align = 16;
        return 16;
    }
    if k == sir.TK_MATRIX {
        align = 16;
        return 16 * s.tN[t];
    }
    if k == sir.TK_ARRAY {
        var ea = 0;
        let es = sizeAlignStd(s, s.tElem[t], std140, ref ea);
        var stride = alignUp(es, ea);
        if std140 {
            stride = alignUp(stride, 16);
            ea = alignUp(ea, 16);
        }
        align = ea;
        return stride * s.tN[t];
    }
    if k == sir.TK_STRUCT {
        var a = std140 ? 4 : 1;
        for f in s.tFields[t] {
            var fa = 0;
            sizeAlignStd(s, s.fdType[f], std140, ref fa);
            if fa > a { a = fa; }
        }
        if std140 { a = alignUp(a, 16); }
        align = a;
        return alignUp(s.tSize[t], a);
    }
    align = 4;
    4
}

fn alignUp(int n, int a) : int { (n + a - 1) / a * a }

// checkBlockLayout checks that the CPU layout of struct st is also a
// valid std140 (uniform) or std430 (storage) layout; it returns a message
// for the first field that does not fit, or "".
fn checkBlockLayout(view sir.Sh s, int st, bool uniform) : str {
    let what = if uniform { "a uniform block" } else { "a storage buffer element" };
    for f in s.tFields[st] {
        let ft = s.fdType[f];
        let fname = s.fdName[f];
        let k = s.tKind[ft];
        if k == sir.TK_SCALAR {
            if s.tSc[ft] == sir.BOOL { return "field {fname}: bool has no fixed size on the GPU; use u32 in {what}"; }
            if uniform && sir.scBits(s.tSc[ft]) < 32 {
                return "field {fname}: {s.typeStr(ft)} can't be in {what} (it takes a device feature few have); pack it into a u32, or read it from a storage buffer";
            }
        } else if k == sir.TK_VECTOR {
            if s.tSc[ft] == sir.BOOL { return "field {fname}: bool vectors can't be in {what}"; }
        } else if k == sir.TK_MATRIX {
            if !uniform { return "field {fname}: {what} can't hold a matrix yet"; }
        } else if k == sir.TK_ARRAY {
            if !uniform { return "field {fname}: {what} can't hold an array yet"; }
            let et = s.tElem[ft];
            let ek = s.tKind[et];
            if ek == sir.TK_VECTOR {
                if s.tN[et] != 4 || s.tSc[et] == sir.BOOL {
                    return "field {fname}: arrays in uniform blocks have a 16-byte element stride on the GPU; use an array of vec4 (or ivec4-sized elements) or mat4, not {s.typeStr(ft)}";
                }
            } else if ek != sir.TK_MATRIX {
                return "field {fname}: arrays in uniform blocks have a 16-byte element stride on the GPU; use an array of vec4 or mat4, not {s.typeStr(ft)}";
            }
            if s.tStride[ft] % 16 != 0 { return "field {fname}: array stride {s.tStride[ft]} is not a multiple of 16"; }
        } else if k == sir.TK_STRUCT {
            return "field {fname}: structs inside {what} are not supported yet; put the fields in the block itself";
        } else {
            return "field {fname}: {s.typeStr(ft)} can't be in {what}";
        }
        var a = 0;
        sizeAlignStd(s, ft, uniform, ref a);
        if s.fdOffset[f] % a != 0 {
            return "field {fname} ({s.typeStr(ft)}) is at byte offset {s.fdOffset[f]}, but the GPU aligns it to {a} bytes; add @align({a}) to the field or reorder the fields";
        }
    }
    if !uniform {
        var a = 0;
        sizeAlignStd(s, st, false, ref a);
        if s.tSize[st] % a != 0 {
            return "{s.tName[st]} is {s.tSize[st]} bytes, but the GPU rounds its elements up to a multiple of {a}; add padding (@pad) to make the size a multiple of {a}";
        }
    }
    ""
}
