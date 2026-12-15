// verify: structural checks of IR functions (a port of
// compiler/ir/verify.go). Each returns the first problem found, or "".

import util;
import mir.ir;

fn verifyFunc(view ir.Func f) : str {
    if f.linkage == ir.LINK_IMPORT { return ""; }
    let name = f.name;
    if f.blocks.len() == 0 { return "{name}: no blocks"; }
    var inFunc = util.bools(f.numBlocks(), false);
    for b in f.blocks { inFunc[b] = true; }
    var defined = util.bools(f.numValues(), false);
    let entry = f.blocks[0];
    for b in f.blocks {
        var seenNonPhi = false;
        for v in f.bValues[b] {
            if f.vBlock[v] != b { return "{name}: v{v} in b{b} has Block b{f.vBlock[v]}"; }
            if defined[v] { return "{name}: v{v} appears twice"; }
            defined[v] = true;
            let op = f.vOp[v];
            if op == ir.OP_PHI {
                if seenNonPhi { return "{name}: phi v{v} after non-phi in b{b}"; }
                if f.vArgs[v].len() != f.bPreds[b].len() {
                    return "{name}: phi v{v} has {f.vArgs[v].len()} args, b{b} has {f.bPreds[b].len()} preds";
                }
            } else {
                seenNonPhi = true;
            }
            if op == ir.OP_ALLOCA && b != entry { return "{name}: alloca v{v} outside the entry block"; }
            if op == ir.OP_PARAM && b != entry { return "{name}: param v{v} outside the entry block"; }
            let e = checkTypes(f, v);
            if e != "" { return "{name}: v{v}: {e}"; }
        }
        let k = f.bKind[b];
        let ns = f.bSuccs[b].len();
        let nc = f.bControls[b].len();
        if k == ir.BLOCK_PLAIN {
            if ns != 1 { return "{name}: plain b{b} has {ns} succs"; }
        } else if k == ir.BLOCK_IF {
            if ns != 2 || nc != 1 || f.vType[f.bControls[b][0]] != ir.I1 { return "{name}: malformed if b{b}"; }
        } else if k == ir.BLOCK_RET {
            if ns != 0 { return "{name}: ret b{b} has succs"; }
            if (f.ret == ir.VOID && nc != 0) || (f.ret != ir.VOID && (nc != 1 || f.vType[f.bControls[b][0]] != f.ret)) {
                return "{name}: ret b{b} does not match return type {ir.typeName(f.ret)}";
            }
        } else if k == ir.BLOCK_UNREACHABLE {
            if ns != 0 { return "{name}: unreachable b{b} has succs"; }
        } else if k == ir.BLOCK_SWITCH {
            if ns != f.bSwitchVals[b].len() + 1 || nc != 1 { return "{name}: malformed switch b{b}"; }
        }
        for s in f.bSuccs[b] {
            if !inFunc[s] { return "{name}: b{b} -> b{s} not in function"; }
            if !hasBlock(f.bPreds[s], b) { return "{name}: b{b} -> b{s} missing pred link"; }
        }
        for p in f.bPreds[b] {
            if !hasBlock(f.bSuccs[p], b) { return "{name}: b{b} pred b{p} missing succ link"; }
        }
    }
    for b in f.blocks {
        for v in f.bValues[b] {
            for a in f.vArgs[v] {
                if !defined[a] { return "{name}: v{v} uses v{a} which is not in the function"; }
            }
        }
        for c in f.bControls[b] {
            if !defined[c] { return "{name}: b{b} control v{c} not in the function"; }
        }
    }
    ""
}

fn hasBlock(view List<int> bs, int b) : bool {
    for x in bs {
        if x == b { return true; }
    }
    false
}

fn argT(view ir.Func f, int v, int i, int t) : str {
    let op = ir.opName(f.vOp[v]);
    if i >= f.vArgs[v].len() { return "{op} missing arg {i}"; }
    let at = f.vType[f.vArgs[v][i]];
    if at != t { return "{op} arg {i} is {ir.typeName(at)}, want {ir.typeName(t)}"; }
    ""
}

fn nArgs(view ir.Func f, int v, int k) : str {
    let n = f.vArgs[v].len();
    if n != k { return "{ir.opName(f.vOp[v])} has {n} args, want {k}"; }
    ""
}

fn first(view str a, view str b) : str { if a != "" { a } else { b } }

fn checkTypes(view ir.Func f, int v) : str {
    let op = f.vOp[v];
    let t = f.vType[v];
    let vop = op >= ir.OP_VBUILD && op <= ir.OP_VSHUFFLE;
    if ir.isVec(t) || anyVecArg(f, v) || vop {
        let e = checkVec(f, v);
        if e != "" || vop || ir.isIntVec(t) || op == ir.OP_VOP || op == ir.OP_BITCAST { return e; }
    }
    if op == ir.OP_STACKALLOC {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        if t != ir.PTR { return "StackAlloc of {ir.typeName(t)}, want ptr"; }
        if f.vType[f.vArgs[v][0]] != ir.I64 { return "StackAlloc of {ir.typeName(f.vType[f.vArgs[v][0]])} bytes, want i64"; }
        return "";
    }
    if op == ir.OP_CPUID {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        if t != ir.I32 { return "CPUID of {ir.typeName(t)}, want i32"; }
        if f.vAuxInt[v] < 0 || f.vAuxInt[v] > 4 { return "CPUID register {f.vAuxInt[v]}"; }
        return first(argT(f, v, 0, ir.I32), argT(f, v, 1, ir.I32));
    }
    if op >= ir.OP_ADD && op <= ir.OP_XOR && op != ir.OP_SHL && op != ir.OP_LSHR && op != ir.OP_ASHR {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if !ir.isInt(t) { return "{ir.opName(op)} on {ir.typeName(t)}"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        return argT(f, v, 1, t);
    }
    if op == ir.OP_CLZ || op == ir.OP_CTZ || op == ir.OP_BSWAP {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        if t != ir.I32 && t != ir.I64 { return "{ir.opName(op)} on {ir.typeName(t)}"; }
        return argT(f, v, 0, t);
    }
    if op == ir.OP_UMULH {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if t != ir.I64 { return "UMulH on {ir.typeName(t)}, want i64"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        return argT(f, v, 1, t);
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        return argT(f, v, 0, t);
    }
    if op == ir.OP_NEG || op == ir.OP_NOT || op == ir.OP_FNEG || op == ir.OP_FSQRT || op == ir.OP_FABS {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        return argT(f, v, 0, t);
    }
    if op == ir.OP_FADD || op == ir.OP_FSUB || op == ir.OP_FMUL || op == ir.OP_FDIV || op == ir.OP_FMIN || op == ir.OP_FMAX {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if !ir.isFP(t) { return "{ir.opName(op)} on {ir.typeName(t)}"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        return argT(f, v, 1, t);
    }
    if op == ir.OP_ICMP || op == ir.OP_FCMP {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        if t != ir.I1 { return "compare must produce i1"; }
        let a0 = f.vType[f.vArgs[v][0]];
        let a1 = f.vType[f.vArgs[v][1]];
        if a0 != a1 { return "compare of {ir.typeName(a0)} and {ir.typeName(a1)}"; }
        return "";
    }
    if op == ir.OP_SELECT {
        let e = nArgs(f, v, 3);
        if e != "" { return e; }
        return first(argT(f, v, 0, ir.I1), first(argT(f, v, 1, t), argT(f, v, 2, t)));
    }
    if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        return argT(f, v, 0, ir.PTR);
    }
    if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        return argT(f, v, 0, ir.PTR);
    }
    if op == ir.OP_PTRADD {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        return first(argT(f, v, 0, ir.PTR), argT(f, v, 1, ir.I64));
    }
    if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
        let e = nArgs(f, v, 3);
        if e != "" { return e; }
        return first(argT(f, v, 0, ir.PTR), first(argT(f, v, 1, ir.PTR), argT(f, v, 2, ir.I64)));
    }
    if op == ir.OP_MEMSET {
        let e = nArgs(f, v, 3);
        if e != "" { return e; }
        return first(argT(f, v, 0, ir.PTR), first(argT(f, v, 1, ir.I8), argT(f, v, 2, ir.I64)));
    }
    if op == ir.OP_CALL || op == ir.OP_CALLIND {
        let si = f.vSig[v];
        if si < 0 { return "call without signature"; }
        var off = 0;
        let na = f.vArgs[v].len();
        if op == ir.OP_CALLIND {
            if na == 0 || f.vType[f.vArgs[v][0]] != ir.PTR { return "callind needs a ptr callee"; }
            off = 1;
        }
        let np = f.sigs[si].params.len();
        let extra = if f.sigs[si].retStruct { 1 } else { 0 };
        let have = na - off;
        if f.sigs[si].variadic {
            if have < np + extra { return "too few args for variadic call"; }
        } else if have != np + extra {
            return "call has {have} args, signature wants {np + extra}";
        }
        var i = 0;
        while i < np {
            let at = f.vType[f.vArgs[v][off + i]];
            let want = f.sigs[si].params[i];
            if at != want { return "call arg {i} is {ir.typeName(at)}, want {ir.typeName(want)}"; }
            i += 1;
        }
        if t != f.sigs[si].ret { return "call result {ir.typeName(t)} != signature {ir.typeName(f.sigs[si].ret)}"; }
        return "";
    }
    if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
        let e = nArgs(f, v, 2);
        if e != "" { return e; }
        return first(argT(f, v, 0, ir.PTR), argT(f, v, 1, t));
    }
    if op == ir.OP_ATOMICCAS {
        let e = nArgs(f, v, 3);
        if e != "" { return e; }
        return argT(f, v, 0, ir.PTR);
    }
    if op == ir.OP_SEXT || op == ir.OP_ZEXT {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        let at = f.vType[f.vArgs[v][0]];
        if ir.size(at) > ir.size(t) && at != ir.I1 {
            return "{ir.opName(op)} from {ir.typeName(at)} to {ir.typeName(t)}";
        }
        return "";
    }
    if op == ir.OP_TRUNC {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        let at = f.vType[f.vArgs[v][0]];
        if ir.size(at) < ir.size(t) { return "trunc from {ir.typeName(at)} to {ir.typeName(t)}"; }
    }
    ""
}

fn anyVecArg(view ir.Func f, int v) : bool {
    for a in f.vArgs[v] {
        if ir.isVec(f.vType[a]) { return true; }
    }
    false
}

// checkVec checks a value that has a vector type or a vector argument:
// vectors are arithmetic (FAdd..FMax, FNeg, FSqrt, FAbs on float lanes;
// Add, Sub, And, Or, Xor and shifts by a scalar on integer lanes), loads
// and stores, phis, copies, selects and undefs, built by VBuild and
// VSplat, read by VExtract and shuffled by VShuffle; they are never
// constants, parameters, call arguments or results, compared, converted
// (but by the 64-bit VOps, from64 and to64) or used atomically.
fn checkVec(view ir.Func f, int v) : str {
    let op = f.vOp[v];
    let t = f.vType[v];
    let name = ir.opName(op);
    if op == ir.OP_VBUILD || op == ir.OP_VSPLAT {
        if !ir.isVec(t) { return "{name} of {ir.typeName(t)}"; }
        let n = if op == ir.OP_VBUILD { ir.lanes(t) } else { 1 };
        let e = nArgs(f, v, n);
        if e != "" { return e; }
        var i = 0;
        while i < n {
            let e2 = argT(f, v, i, ir.elemType(t));
            if e2 != "" { return e2; }
            i += 1;
        }
        return "";
    }
    if op == ir.OP_VEXTRACT {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        let at = f.vType[f.vArgs[v][0]];
        if !ir.isVec(at) || t != ir.elemType(at) { return "VExtract of {ir.typeName(t)} from {ir.typeName(at)}"; }
        if f.vAuxInt[v] < 0 || f.vAuxInt[v] >= ir.lanes(at) { return "VExtract lane {f.vAuxInt[v]} of {ir.typeName(at)}"; }
        return "";
    }
    if op == ir.OP_VSHUFFLE {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if !ir.isIntVec(t) { return "VShuffle of {ir.typeName(t)}"; }
        if !ir.shuffleMaskOf(t, f.vAuxInt[v]) { return "VShuffle mask {f.vAuxInt[v]} of {ir.typeName(t)}"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        return argT(f, v, 1, t);
    }
    if op == ir.OP_VOP {
        let k = f.vAuxInt[v];
        let n = ir.vopArgs(k);
        let e = nArgs(f, v, n);
        if e != "" { return e; }
        var i = 0;
        while i < n {
            let want = ir.vopTypes(k, t, i);
            if want == ir.VOID { return "{name} {ir.vopName(k)} of {ir.typeName(t)}"; }
            let at = f.vType[f.vArgs[v][i]];
            if want == ir.I64 {
                if !ir.isInt(at) { return "{name} {ir.vopName(k)} by {ir.typeName(at)}"; }
            } else {
                let e2 = argT(f, v, i, want);
                if e2 != "" { return e2; }
            }
            i += 1;
        }
        if (ir.vopByteShift(k) || k == ir.VOP_ALIGNR) && ir.vopByteCount(f, v) < 0 { return "{name} {ir.vopName(k)} by a variable"; }
        return "";
    }
    if op == ir.OP_ADD || op == ir.OP_SUB || op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if !ir.isIntVec(t) { return "{name} on {ir.typeName(t)}"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        return argT(f, v, 1, t);
    }
    if op == ir.OP_SHL || op == ir.OP_LSHR || op == ir.OP_ASHR {
        var e = nArgs(f, v, 2);
        if e != "" { return e; }
        if !ir.isIntVec(t) { return "{name} on {ir.typeName(t)}"; }
        e = argT(f, v, 0, t);
        if e != "" { return e; }
        if !ir.isInt(f.vType[f.vArgs[v][1]]) { return "{name} of {ir.typeName(t)} by {ir.typeName(f.vType[f.vArgs[v][1]])}"; }
        return "";
    }
    if op == ir.OP_BITCAST {
        let e = nArgs(f, v, 1);
        if e != "" { return e; }
        let at = f.vType[f.vArgs[v][0]];
        if (at == ir.F32X4 && t == ir.I32X4) || (at == ir.I32X4 && t == ir.F32X4) { return ""; }
        return "bitcast from {ir.typeName(at)} to {ir.typeName(t)}";
    }
    if ir.isIntVec(t) && op >= ir.OP_FADD && op <= ir.OP_FMAX { return "{name} on {ir.typeName(t)}"; }
    if (op >= ir.OP_FADD && op <= ir.OP_FMAX) || op == ir.OP_LOAD || op == ir.OP_PHI || op == ir.OP_COPY || op == ir.OP_UNDEF || op == ir.OP_SELECT {
        return "";
    }
    if op == ir.OP_STORE && f.vType[f.vArgs[v][0]] == ir.PTR { return ""; }
    "{name} on a vector"
}

fn verifyModule(view ir.Module m) : str {
    var names = util.StrMap();
    for f in m.funcs {
        if names.get(f.name) >= 0 { return "duplicate function {f.name}"; }
        ref names.put(f.name, 1);
        let e = verifyFunc(f);
        if e != "" { return e; }
    }
    ""
}
