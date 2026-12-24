// arm64_call: calls, parameters and returns under AAPCS64 (a port of
// compiler/backend/arm64_call.go).
//
// Scalars: integers and pointers in X0..X7, floats in V0..V7, the rest in
// 8-byte stack slots (Linux). C structs by value (ir.Sig's argument info,
// which the IR gives as the struct's address):
//
//   - a homogeneous floating-point aggregate (one to four f32 or f64
//     members of one type) goes in consecutive V registers, one member
//     each; if they don't all fit, no further float argument uses a
//     register and the struct is copied to the stack;
//   - any other struct of up to 16 bytes goes in one or two consecutive X
//     registers (starting at an even one when it is 16-byte aligned), else
//     it is copied to the stack and no further integer argument uses a
//     register;
//   - a larger one is copied by the caller and passed as the copy's
//     address, like a pointer argument.
//
// Results: an HFA comes back in V0..V3, other structs of up to 16 bytes in
// X0 and X1, and larger ones are written to the address the caller passes
// in X8.
//
// Apple arm64 (macOS) differs for C calls, and only those (Bismuth's own
// functions call each other as on Linux):
//
//   - variadic arguments all go on the stack, in 8-byte slots, whatever
//     their type; only the fixed ones use registers;
//   - scalars on the stack take their natural size and alignment (an i8
//     one byte); there are no 8-byte slots.

import util;
import mir.ir;
import mbe.mir;
import mbe.isel;
import mbe.isel_call;
import mbe.arm64_mir as am;
import mbe.arm64_isel as ai;

// argument location kinds
const IN_REG = 0;   // a scalar, or a by-reference struct's address, in reg
const ON_STACK = 1; // the same in an 8-byte slot of the stack argument area
const IN_GPRS = 2;  // a struct of up to 16 bytes in n X registers from reg
const IN_FPRS = 3;  // an HFA, one member per V register from reg
const COPIED = 4;   // a struct copied into the stack argument area at off

// AInfo is one argument's C ABI information (Go's ir.ArgInfo).
struct AInfo {
    int class;
    int size;
    int align;
    int hfaN;
    int hfaElem;
    List<int> hfaOff;
}

fn scalarInfo() : AInfo { AInfo { class: ir.ARG_SCALAR, size: 0, align: 0, hfaN: 0, hfaElem: ir.VOID, hfaOff: List<int>() } }

// infosOf returns the argument infos of s from parameter index from on
// (empty when s has none).
fn infosOf(view ir.Sig s, int from) : List<AInfo> {
    var out = List<AInfo>();
    var i = from;
    while i < s.aiClass.len() {
        var offs = List<int>();
        var k = 0;
        while k < 4 {
            ref offs.push(s.aiHfaOff[4 * i + k]);
            k += 1;
        }
        ref out.push(AInfo { class: s.aiClass[i], size: s.aiSize[i], align: s.aiAlign[i], hfaN: s.aiHfaN[i], hfaElem: s.aiHfaElem[i], hfaOff: offs });
        i += 1;
    }
    out
}

struct ArgLoc {
    int kind;
    int reg;
    int n;
    int off;
    bool byRef;  // a struct over 16 bytes (not an HFA), passed as the address of a copy
    int stSize;  // the bytes an ON_STACK scalar takes at off
    AInfo info;
}

fn newLoc(AInfo info) : ArgLoc { ArgLoc { kind: IN_REG, reg: 0, n: 0, off: 0, byRef: false, stSize: 8, info: info } }

struct Classified {
    List<ArgLoc> locs;
    int stackSize;
}

struct Counters {
    int ngrn;
    int nsrn;
    int nsaa;
    bool apple;  // Apple's C calling convention (packed stack arguments)
}

fn onStack(ref Counters k, int size, int align0) : int {
    var align = align0;
    if align < 8 { align = 8; }
    k.nsaa = (k.nsaa + align - 1) & -align;
    let off = k.nsaa;
    k.nsaa += (size + 7) & -8;
    off
}

// onStackPacked places size bytes at their natural alignment (Apple).
fn onStackPacked(ref Counters k, int size) : int {
    k.nsaa = (k.nsaa + size - 1) & -size;
    let off = k.nsaa;
    k.nsaa += size;
    off
}

// scalarLoc places a scalar of size bytes: in the next register of its
// class, else on the stack. A variadic one (Apple) always goes on the
// stack, in an 8-byte slot.
fn scalarLoc(ref Counters k, bool fp, int size, bool variadic, view ArgLoc l0) : ArgLoc {
    var l = l0;
    if variadic {
        l.kind = ON_STACK;
        l.off = onStack(ref k, 8, 8);
        l.stSize = 8;
    } else if fp && k.nsrn < 8 {
        l.kind = IN_REG;
        l.reg = am.a64V(k.nsrn);
        k.nsrn += 1;
    } else if !fp && k.ngrn < 8 {
        l.kind = IN_REG;
        l.reg = am.a64X(k.ngrn);
        k.ngrn += 1;
    } else if k.apple {
        l.kind = ON_STACK;
        l.off = onStackPacked(ref k, size);
        l.stSize = size;
    } else {
        l.kind = ON_STACK;
        l.off = onStack(ref k, 8, 8);
        l.stSize = if fp { size } else { 8 };
    }
    l
}

// a64Classify assigns argument locations. infos (empty for all scalars)
// describes C struct arguments when cabi is set. apple selects Apple's
// rules for a C call or function, where the arguments from nfixed on (-1
// for none) are variadic.
fn a64Classify(view List<int> types, view List<AInfo> infos, bool cabi, bool apple, int nfixed) : Classified {
    var k = Counters { ngrn: 0, nsrn: 0, nsaa: 0, apple: cabi && apple };
    var locs = List<ArgLoc>();
    var i = 0;
    while i < types.len() {
        let t = types[i];
        var info = scalarInfo();
        if cabi && i < infos.len() { info = infos[i]; }
        if info.class == ir.ARG_SCALAR {
            let variadic = k.apple && nfixed >= 0 && i >= nfixed;
            ref locs.push(scalarLoc(ref k, ir.isFloat(t), ir.size(t), variadic, newLoc(scalarInfo())));
            i += 1;
            continue;
        }
        var l = newLoc(info);
        if info.hfaN > 0 {
            if k.nsrn + info.hfaN <= 8 {
                l.kind = IN_FPRS;
                l.reg = am.a64V(k.nsrn);
                l.n = info.hfaN;
                k.nsrn += info.hfaN;
            } else {
                k.nsrn = 8;
                l.kind = COPIED;
                l.off = onStack(ref k, info.size, info.align);
            }
        } else if info.size > 16 {
            l.byRef = true;
            l = scalarLoc(ref k, false, 8, false, l);
        } else {
            let n = (info.size + 7) / 8;
            if info.align >= 16 { k.ngrn = (k.ngrn + 1) & -2; }
            if k.ngrn + n <= 8 {
                l.kind = IN_GPRS;
                l.reg = am.a64X(k.ngrn);
                l.n = n;
                k.ngrn += n;
            } else {
                k.ngrn = 8;
                l.kind = COPIED;
                l.off = onStack(ref k, info.size, info.align);
            }
        }
        ref locs.push(l);
        i += 1;
    }
    Classified { locs: locs, stackSize: (k.nsaa + 15) & -16 }
}

fn mini(int a, int b) : int { if a < b { a } else { b } }
fn maxi(int a, int b) : int { if a > b { a } else { b } }

// a64LoadBytes loads the n (1..8) bytes at m into the low bytes of a new
// register without reading past them.
fn a64LoadBytes(ref isel.FB fb, view mir.Opnd m, int n) : int {
    var rr = mir.NOREG;
    var off = 0;
    while off < n {
        var size = 8;
        while size > n - off { size = size / 2; }
        let t = ai.newGPR(ref fb);
        ai.ins2(ref fb, am.MA_LOAD, 0, size, mir.regOp(t), mir.withDisp(m, off));
        if rr == mir.NOREG {
            rr = t;
        } else {
            let s = ai.newGPR(ref fb);
            ai.aluImm(ref fb, am.A64_LSL, 8, s, t, 8 * off);
            let o = ai.newGPR(ref fb);
            ai.aluReg(ref fb, am.A64_ORR, 8, o, rr, s);
            rr = o;
        }
        off += size;
    }
    rr
}

// a64StoreBytes stores the low n (1..8) bytes of x at m.
fn a64StoreBytes(ref isel.FB fb, view mir.Opnd m, int x, int n) {
    var off = 0;
    while off < n {
        var size = 8;
        while size > n - off { size = size / 2; }
        var src = x;
        if off > 0 {
            src = ai.newGPR(ref fb);
            ai.aluImm(ref fb, am.A64_LSR, 8, src, x, 8 * off);
        }
        ai.ins2(ref fb, am.MA_STORE, 0, size, mir.withDisp(m, off), mir.regOp(src));
        off += size;
    }
}

// a64CopyBytes copies n bytes from src to dst, all loads first.
fn a64CopyBytes(ref isel.FB fb, view mir.Opnd dst, view mir.Opnd src, int n) {
    var offs = List<int>();
    var sizes = List<int>();
    var regs = List<int>();
    var off = 0;
    while off < n {
        var size = 8;
        while size > n - off { size = size / 2; }
        let x = ai.newGPR(ref fb);
        ai.ins2(ref fb, am.MA_LOAD, 0, size, mir.regOp(x), mir.withDisp(src, off));
        ref offs.push(off);
        ref sizes.push(size);
        ref regs.push(x);
        off += size;
    }
    var i = 0;
    while i < offs.len() {
        ai.ins2(ref fb, am.MA_STORE, 0, sizes[i], mir.withDisp(dst, offs[i]), mir.regOp(regs[i]));
        i += 1;
    }
}

// a64HFASize is the size of the memory an HFA result occupies.
fn a64HFASize(view ir.Sig sig) : int {
    let n = sig.retHfaOff[sig.retHfaN - 1] + ir.size(sig.retHfaElem);
    if sig.retSize > n { return sig.retSize; }
    n
}

// a64SlotAlign is the alignment of a local copy of a struct argument.
fn a64SlotAlign(view AInfo info) : int { if info.align > 8 { info.align } else { 8 } }

// a64LowerCall lowers a call under AAPCS64.
fn a64LowerCall(ref isel.FB fb, view ir.Func f, int v) {
    let sig = f.sigs[f.vSig[v]];
    let apple = fb.os == "darwin";
    var args = List<int>();
    for a in f.vArgs[v] { ref args.push(a); }
    var callee = -1;
    if f.vOp[v] == ir.OP_CALLIND {
        callee = args[0];
        ref args.remove(0);
    }
    let cabi = sig.cabi;
    var infoFrom = 0;
    var retMem = -1;
    var retBuf = -1;
    if sig.retMem && cabi {
        if args.len() == 0 { panic("backend: {f.name}: retmem call without result pointer"); }
        retMem = args[0];
        ref args.remove(0);
        infoFrom = 1;
    }
    if sig.retStruct && cabi {
        if args.len() == 0 { panic("backend: {f.name}: retstruct call without buffer argument"); }
        retBuf = args[args.len() - 1];
        ref args.pop();
    }
    let infos = infosOf(sig, infoFrom);
    var types = List<int>();
    for a in args { ref types.push(f.vType[a]); }
    var nfixed = -1;
    if sig.variadic {
        nfixed = sig.params.len() - infoFrom;
        if apple && cabi {
            var k = nfixed;
            while k < infos.len() {
                if infos[k].class != ir.ARG_SCALAR {
                    ai.unsupported(ref fb, "a C struct passed as a variadic argument on Apple arm64");
                    return;
                }
                k += 1;
            }
        }
    }
    let cl = a64Classify(types, infos, cabi, apple, nfixed);
    let locs = cl.locs;

    // 1. Scalar arguments.
    var vals = util.ints(args.len(), 0);
    var i = 0;
    while i < args.len() {
        let a = args[i];
        let l = locs[i];
        let at = f.vType[a];
        if l.info.class != ir.ARG_SCALAR {
        } else if l.kind == IN_REG && (f.vOp[a] == ir.OP_CONST || f.vOp[a] == ir.OP_UNDEF) {
            vals[i] = mir.NOREG; // materialized in its register below
        } else if cabi && !ir.isFloat(at) && ir.size(at) < 4 {
            vals[i] = ai.a64Extend(ref fb, f, a, at != ir.I1);
        } else {
            vals[i] = isel.reg(ref fb, f, a);
        }
        i += 1;
    }
    var calleeReg = mir.NOREG;
    var direct = f.vSym[v];
    if callee >= 0 {
        direct = "";
        if f.vOp[callee] == ir.OP_FUNCADDR {
            direct = f.vSym[callee];
        } else {
            calleeReg = isel.reg(ref fb, f, callee);
        }
    }
    let hfaRet = sig.retHfaN > 0 && (retMem >= 0 || retBuf >= 0);
    var rm = mir.NOREG;
    if retMem >= 0 && !hfaRet { rm = isel.reg(ref fb, f, retMem); }

    // 2. Struct arguments: loaded into registers, copied to the stack
    // argument area, or copied to a local whose address is passed.
    var mvDst = List<int>();
    var mvSrc = List<int>();
    i = 0;
    while i < args.len() {
        let l = locs[i];
        if l.info.class == ir.ARG_SCALAR {
            i += 1;
            continue;
        }
        let src = ai.a64Addr(ref fb, f, args[i]);
        let size = l.info.size;
        if l.byRef {
            let slot = ref fb.mf.newSlot(size, a64SlotAlign(l.info));
            a64CopyBytes(ref fb, mir.slotOp(slot, 0), src, size);
            let x = ai.newGPR(ref fb);
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(x), mir.slotOp(slot, 0));
            vals[i] = x;
        } else if l.kind == COPIED {
            a64CopyBytes(ref fb, mir.frameOp(mir.F_OUTARG, l.off), src, size);
        } else if l.kind == IN_GPRS {
            var j = 0;
            while j < l.n {
                let x = a64LoadBytes(ref fb, mir.withDisp(src, 8 * j), mini(8, size - 8 * j));
                ref mvDst.push(l.reg + j);
                ref mvSrc.push(x);
                j += 1;
            }
        } else if l.kind == IN_FPRS {
            var j = 0;
            while j < l.n {
                let x = isel.newReg(ref fb, l.info.hfaElem);
                ai.ins2(ref fb, am.MA_LOAD, 0, ir.size(l.info.hfaElem), mir.regOp(x), mir.withDisp(src, l.info.hfaOff[j]));
                ref mvDst.push(l.reg + j);
                ref mvSrc.push(x);
                j += 1;
            }
        }
        i += 1;
    }

    // 3. Stack arguments.
    i = 0;
    while i < args.len() {
        let l = locs[i];
        if l.kind != ON_STACK {
            i += 1;
            continue;
        }
        var x = vals[i];
        if x == mir.NOREG { x = isel.reg(ref fb, f, args[i]); }
        ai.ins2(ref fb, am.MA_STORE, 0, l.stSize, mir.frameOp(mir.F_OUTARG, l.off), mir.regOp(x));
        i += 1;
    }

    // 4. Argument registers.
    var uses = List<int>();
    i = 0;
    while i < args.len() {
        let l = locs[i];
        if l.kind != IN_REG {
            i += 1;
            continue;
        }
        if vals[i] == mir.NOREG {
            ai.a64ConstInto(ref fb, f, l.reg, args[i]);
        } else {
            isel.copy(ref fb, l.reg, vals[i]);
        }
        ref uses.push(l.reg);
        i += 1;
    }
    i = 0;
    while i < mvDst.len() {
        isel.copy(ref fb, mvDst[i], mvSrc[i]);
        ref uses.push(mvDst[i]);
        i += 1;
    }
    if rm != mir.NOREG {
        isel.copy(ref fb, am.a64X(8), rm);
        ref uses.push(am.a64X(8));
    }

    // 5. The call.
    var call = mir.mk0(mir.M_CALL, 0);
    call.uses = uses;
    call.defs = am.a64CallClobbers();
    if direct != "" {
        let lb = fb.funcLabel.get(direct);
        if lb >= 0 {
            call.callDirect = true;
            call.callLabel = lb;
        } else {
            call.callSym = direct;
            call.callGOT = true;
        }
    } else {
        call.b = mir.regOp(calleeReg);
    }
    isel.emit(ref fb, call);
    fb.mf.hasCall = true;
    if cl.stackSize > fb.mf.outArg { fb.mf.outArg = cl.stackSize; }

    // 6. Results.
    if f.vType[v] != ir.VOID && fb.nuses[v] > 0 {
        let d = isel.def(ref fb, f, v);
        if ir.isFloat(f.vType[v]) {
            isel.copy(ref fb, d, am.a64V(0));
        } else {
            isel.copy(ref fb, d, am.a64X(0));
        }
    }
    var out = retBuf;
    if out < 0 { out = retMem; }
    if hfaRet {
        var rs = List<int>();
        var j = 0;
        while j < sig.retHfaN {
            let x = isel.newReg(ref fb, sig.retHfaElem);
            ref rs.push(x);
            isel.copy(ref fb, x, am.a64V(j));
            j += 1;
        }
        let m = ai.a64Addr(ref fb, f, out);
        j = 0;
        while j < rs.len() {
            ai.ins2(ref fb, am.MA_STORE, 0, ir.size(sig.retHfaElem), mir.withDisp(m, sig.retHfaOff[j]), mir.regOp(rs[j]));
            j += 1;
        }
    } else if retBuf >= 0 {
        let n = (sig.retSize + 7) / 8;
        var rs = List<int>();
        var j = 0;
        while j < n {
            let x = ai.newGPR(ref fb);
            ref rs.push(x);
            isel.copy(ref fb, x, am.a64X(j));
            j += 1;
        }
        let m = ai.a64Addr(ref fb, f, retBuf);
        j = 0;
        while j < rs.len() {
            a64StoreBytes(ref fb, mir.withDisp(m, 8 * j), rs[j], mini(8, sig.retSize - 8 * j));
            j += 1;
        }
    }
}

fn a64LowerParams(ref isel.FB fb, view ir.Func f) {
    let sig = f.sig;
    let cabi = sig.cabi || f.abi == ir.ABI_C;
    let pv = isel_call.paramVals(f);
    var types = List<int>();
    for t in f.params { ref types.push(t); }
    var infoFrom = 0;
    var first = 0;
    if sig.retMem && cabi {
        first = 1;
        ref types.remove(0);
        infoFrom = 1;
        let x = ai.newGPR(ref fb);
        if sig.retHfaN > 0 {
            // returned in V registers: the body writes a local
            fb.retBufSlot = ref fb.mf.newSlot(a64HFASize(sig), 8);
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(x), mir.slotOp(fb.retBufSlot, 0));
        } else {
            isel.copy(ref fb, x, am.a64X(8));
        }
        fb.retMemArg = x;
        let v0 = pv.get(0);
        if v0 >= 0 { fb.vregOf[v0] = x; }
    }
    let infos = infosOf(sig, infoFrom);
    var bufIdx = -1;
    if sig.retStruct && cabi && f.params.len() == sig.params.len() + 1 {
        bufIdx = types.len() - 1;
        ref types.truncate(bufIdx);
    }
    let cl = a64Classify(types, infos, cabi, fb.os == "darwin", -1);
    var i = 0;
    while i < types.len() {
        let v = pv.get(i + first);
        if v < 0 || fb.nuses[v] == 0 {
            i += 1;
            continue;
        }
        let d = isel.def(ref fb, f, v);
        let l = cl.locs[i];
        if l.kind == IN_REG {
            isel.copy(ref fb, d, l.reg);
        } else if l.kind == ON_STACK {
            ai.ins2(ref fb, am.MA_LOAD, 0, l.stSize, mir.regOp(d), mir.frameOp(mir.F_INARG, l.off));
        } else if l.kind == COPIED {
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(d), mir.frameOp(mir.F_INARG, l.off));
        } else if l.kind == IN_GPRS {
            let slot = ref fb.mf.newSlot(8 * l.n, a64SlotAlign(l.info));
            var j = 0;
            while j < l.n {
                ai.ins2(ref fb, am.MA_STORE, 0, 8, mir.slotOp(slot, 8 * j), mir.regOp(l.reg + j));
                j += 1;
            }
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(d), mir.slotOp(slot, 0));
        } else if l.kind == IN_FPRS {
            let slot = ref fb.mf.newSlot(l.info.size, a64SlotAlign(l.info));
            var j = 0;
            while j < l.n {
                ai.ins2(ref fb, am.MA_STORE, 0, ir.size(l.info.hfaElem), mir.slotOp(slot, l.info.hfaOff[j]), mir.regOp(l.reg + j));
                j += 1;
            }
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(d), mir.slotOp(slot, 0));
        }
        i += 1;
    }
    if bufIdx >= 0 {
        var size = 16;
        if sig.retHfaN > 0 { size = maxi(size, a64HFASize(sig)); }
        fb.retBufSlot = ref fb.mf.newSlot(size, 8);
        let v = pv.get(bufIdx);
        if v >= 0 && fb.nuses[v] > 0 {
            let d = isel.def(ref fb, f, v);
            ai.ins2(ref fb, am.MA_ADDR, 0, 8, mir.regOp(d), mir.slotOp(fb.retBufSlot, 0));
        }
    }
}

fn a64LowerReturn(ref isel.FB fb, view ir.Func f, int b) {
    let sig = f.sig;
    var uses = List<int>();
    if f.ret != ir.VOID && f.bControls[b].len() > 0 {
        let c = f.bControls[b][0];
        let ct = f.vType[c];
        if ir.isFloat(ct) {
            isel.valueInto(ref fb, f, am.a64V(0), c);
            ref uses.push(am.a64V(0));
        } else if (sig.cabi || f.abi == ir.ABI_C) && ir.size(ct) < 4 && f.vOp[c] != ir.OP_CONST {
            let x = ai.a64Extend(ref fb, f, c, ct != ir.I1);
            isel.copy(ref fb, am.a64X(0), x);
            ref uses.push(am.a64X(0));
        } else {
            isel.valueInto(ref fb, f, am.a64X(0), c);
            ref uses.push(am.a64X(0));
        }
    }
    if fb.retBufSlot >= 0 {
        if sig.retHfaN > 0 {
            var j = 0;
            while j < sig.retHfaN {
                ai.ins2(ref fb, am.MA_LOAD, 0, ir.size(sig.retHfaElem), mir.regOp(am.a64V(j)), mir.slotOp(fb.retBufSlot, sig.retHfaOff[j]));
                ref uses.push(am.a64V(j));
                j += 1;
            }
        } else {
            var j = 0;
            while j < (sig.retSize + 7) / 8 {
                ai.ins2(ref fb, am.MA_LOAD, 0, 8, mir.regOp(am.a64X(j)), mir.slotOp(fb.retBufSlot, 8 * j));
                ref uses.push(am.a64X(j));
                j += 1;
            }
        }
    }
    var t = mir.newTerm(mir.T_RET);
    t.uses = uses;
    fb.mf.bl[fb.cur].term = t;
}
