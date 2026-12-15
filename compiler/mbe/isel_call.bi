// isel_call: calls, parameters, returns, memory operations and phi
// elimination (a port of compiler/backend/isel_call.go).

import util;
import mir.ir;
import mx86.x86;
import mx86.insts;
import mbe.mir;
import mbe.isel;
import mbe.slots;
import mbe.win64;
import mbe.arm64_call;

// argument location kinds
const A_REG = 0;
const A_STACK = 1;
const A_STRUCTREGS = 2;
const A_STRUCTMEM = 3;

struct ArgLoc {
    int kind;
    int reg;
    int reg0;
    int reg1;
    int cls0;
    int cls1;
    int n;
    int off;
    int size;
}

fn argLoc(int kind) : ArgLoc { ArgLoc { kind: kind, reg: mir.NOREG, reg0: 0, reg1: 0, cls0: 0, cls1: 0, n: 0, off: 0, size: 0 } }

fn locReg(view ArgLoc l, int j) : int { if j == 0 { l.reg0 } else { l.reg1 } }
fn locCls(view ArgLoc l, int j) : int { if j == 0 { l.cls0 } else { l.cls1 } }

struct Classified {
    List<ArgLoc> locs;
    int stackSize;
    int nxmm;
}

fn sigClass(view ir.Sig s, int j) : int { if j == 0 { s.retC0 } else { s.retC1 } }

// classify assigns SysV locations to arguments of the given types. The
// signature gives C ABI struct information per fixed parameter.
fn classify(view List<int> types, view ir.Sig info, bool cabi) : Classified {
    var locs = List<ArgLoc>();
    var stackSize = 0;
    var ni = 0;
    var nf = 0;
    var i = 0;
    while i < types.len() {
        let t = types[i];
        var class = ir.ARG_SCALAR;
        var isize = 0;
        var c0 = 0;
        var c1 = 0;
        if cabi && i < info.aiClass.len() {
            class = info.aiClass[i];
            isize = info.aiSize[i];
            c0 = info.aiC0[i];
            c1 = info.aiC1[i];
        }
        i += 1;
        if class == ir.ARG_SCALAR {
            if ir.isFloat(t) {
                if nf < 8 {
                    var l = argLoc(A_REG);
                    l.reg = mir.xmmReg(nf);
                    ref locs.push(l);
                    nf += 1;
                    continue;
                }
            } else if ni < 6 {
                var l = argLoc(A_REG);
                l.reg = mir.intArgReg(ni);
                ref locs.push(l);
                ni += 1;
                continue;
            }
            var l = argLoc(A_STACK);
            l.off = stackSize;
            ref locs.push(l);
            stackSize += 8;
        } else if class == ir.ARG_STRUCTREGS {
            var n = 1;
            if isize > 8 { n = 2; }
            var needI = 0;
            var needF = 0;
            var j = 0;
            while j < n {
                let c = if j == 0 { c0 } else { c1 };
                if c == ir.CLASS_SSE { needF += 1; } else { needI += 1; }
                j += 1;
            }
            if ni + needI <= 6 && nf + needF <= 8 {
                var l = argLoc(A_STRUCTREGS);
                l.n = n;
                l.size = isize;
                j = 0;
                while j < n {
                    let c = if j == 0 { c0 } else { c1 };
                    var r = 0;
                    var cl = mir.CLS_GPR;
                    if c == ir.CLASS_SSE {
                        r = mir.xmmReg(nf);
                        cl = mir.CLS_XMM;
                        nf += 1;
                    } else {
                        r = mir.intArgReg(ni);
                        ni += 1;
                    }
                    if j == 0 {
                        l.reg0 = r;
                        l.cls0 = cl;
                    } else {
                        l.reg1 = r;
                        l.cls1 = cl;
                    }
                    j += 1;
                }
                ref locs.push(l);
                continue;
            }
            var l = argLoc(A_STRUCTMEM);
            l.off = stackSize;
            l.size = isize;
            ref locs.push(l);
            stackSize += (isize + 7) & -8;
        } else {
            var l = argLoc(A_STRUCTMEM);
            l.off = stackSize;
            l.size = isize;
            ref locs.push(l);
            stackSize += (isize + 7) & -8;
        }
    }
    Classified { locs: mem.take(locs), stackSize: (stackSize + 15) & -16, nxmm: nf }
}

// eightbyteSize returns the number of bytes of eightbyte j of a struct.
fn eightbyteSize(int size, int j) : int {
    var n = size - 8 * j;
    if n > 8 { n = 8; }
    n
}

fn movIns(int sz, view mir.Opnd a, view mir.Opnd b) : mir.Inst { mir.mk(mir.M_MOV, sz, a, b) }

// loadBytes loads n (1..8) bytes from m into GPR dst (zero-extended).
fn loadBytes(ref isel.FB fb, int dst, view mir.Opnd m, int n) {
    if n == 1 {
        isel.emit(ref fb, isel.movzx(1, mir.regOp(dst), m));
    } else if n == 2 {
        isel.emit(ref fb, isel.movzx(2, mir.regOp(dst), m));
    } else if n == 4 {
        isel.emit(ref fb, movIns(4, mir.regOp(dst), m));
    } else if n == 8 {
        isel.emit(ref fb, movIns(8, mir.regOp(dst), m));
    } else if n == 3 {
        isel.emit(ref fb, isel.movzx(2, mir.regOp(dst), m));
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        isel.emit(ref fb, isel.movzx(1, mir.regOp(t), mir.withDisp(m, 2)));
        isel.shiftImm(ref fb, insts.SHL, 4, t, 16);
        isel.alu(ref fb, insts.OR, 4, dst, mir.regOp(t));
    } else {
        // 5, 6, 7
        isel.emit(ref fb, movIns(4, mir.regOp(dst), m));
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        loadBytes(ref fb, t, mir.withDisp(m, 4), n - 4);
        isel.shiftImm(ref fb, insts.SHL, 8, t, 32);
        isel.alu(ref fb, insts.OR, 8, dst, mir.regOp(t));
    }
}

// storeBytes stores the low n (1..8) bytes of GPR src to m.
fn storeBytes(ref isel.FB fb, view mir.Opnd m, int src, int n) {
    if n == 1 || n == 2 || n == 4 || n == 8 {
        isel.emit(ref fb, movIns(n, m, mir.regOp(src)));
    } else if n == 3 {
        isel.emit(ref fb, movIns(2, m, mir.regOp(src)));
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        isel.copy(ref fb, t, src);
        isel.shiftImm(ref fb, insts.SHR, 4, t, 16);
        isel.emit(ref fb, movIns(1, mir.withDisp(m, 2), mir.regOp(t)));
    } else {
        isel.emit(ref fb, movIns(4, m, mir.regOp(src)));
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        isel.copy(ref fb, t, src);
        isel.shiftImm(ref fb, insts.SHR, 8, t, 32);
        storeBytes(ref fb, mir.withDisp(m, 4), t, n - 4);
    }
}

// loadEightbyte loads eightbyte j of the struct at m into a fresh register of class c.
fn loadEightbyte(ref isel.FB fb, view mir.Opnd m, int size, int j, int c) : int {
    let n = eightbyteSize(size, j);
    let mm = mir.withDisp(m, 8 * j);
    let r = ref fb.mf.newVreg(c);
    if c == mir.CLS_XMM {
        var sz = 8;
        if n <= 4 { sz = 4; }
        isel.emit(ref fb, movIns(sz, mir.regOp(r), mm));
        return r;
    }
    loadBytes(ref fb, r, mm, n);
    r
}

// storeEightbyte stores eightbyte j from register r (class c) to the struct at m.
fn storeEightbyte(ref isel.FB fb, view mir.Opnd m, int size, int j, int r, int c) {
    let n = eightbyteSize(size, j);
    let mm = mir.withDisp(m, 8 * j);
    if c == mir.CLS_XMM {
        var sz = 8;
        if n <= 4 { sz = 4; }
        isel.emit(ref fb, movIns(sz, mm, mir.regOp(r)));
        return;
    }
    storeBytes(ref fb, mm, r, n);
}

fn copyLd(ref isel.FB fb, view mir.Opnd src, int off, int size) : int {
    if size == 16 {
        let r = ref fb.mf.newVreg(mir.CLS_XMM);
        isel.emit(ref fb, movIns(16, mir.regOp(r), mir.withDisp(src, off)));
        return r;
    }
    let r = ref fb.mf.newVreg(mir.CLS_GPR);
    loadBytes(ref fb, r, mir.withDisp(src, off), size);
    r
}

// A copy of at most SMALL_COPY bytes moves 8 bytes at a time through
// general registers, a longer one 16 at a time through xmm registers. A
// small struct is usually copied just after it was written field by
// field (a result slot the callee filled, a literal), and a 16-byte load
// from memory that two 8-byte stores have just written cannot be forwarded
// from the store buffer: it waits a dozen cycles for them to retire. An
// 8-byte load is forwarded from an 8-byte store, and from a 16-byte one.
const SMALL_COPY = 32;

// copyMem copies n bytes from src to dst (both memory operands) through
// temporaries. If move is set, all loads happen before any store.
fn copyMem(ref isel.FB fb, view mir.Opnd dst, view mir.Opnd src, int n, bool move) {
    var offs = List<int>();
    var sizes = List<int>();
    var off = 0;
    while off < n {
        let rem = n - off;
        var sz = 1;
        if rem >= 16 && n > SMALL_COPY { sz = 16; } else if rem >= 8 { sz = 8; } else if rem >= 4 { sz = 4; } else if rem >= 2 { sz = 2; }
        ref offs.push(off);
        ref sizes.push(sz);
        off += sz;
    }
    if move {
        var regs = List<int>();
        var i = 0;
        while i < offs.len() {
            ref regs.push(copyLd(ref fb, src, offs[i], sizes[i]));
            i += 1;
        }
        i = 0;
        while i < offs.len() {
            isel.emit(ref fb, movIns(sizes[i], mir.withDisp(dst, offs[i]), mir.regOp(regs[i])));
            i += 1;
        }
        return;
    }
    var i = 0;
    while i < offs.len() {
        let r = copyLd(ref fb, src, offs[i], sizes[i]);
        isel.emit(ref fb, movIns(sizes[i], mir.withDisp(dst, offs[i]), mir.regOp(r)));
        i += 1;
    }
}

const INLINE_MEM_LIMIT = 128;

fn genMem(ref isel.FB fb, view ir.Func f, int v) {
    let size = f.vArgs[v][2];
    let op = f.vOp[v];
    // a copy between allocas that share one slot, at one offset
    if op != ir.OP_MEMSET && slots.sameSlot(f, fb.allocas, fb.plan, f.vArgs[v][0], f.vArgs[v][1]) { return; }
    if f.vOp[size] == ir.OP_CONST && f.vAuxInt[size] >= 0 && f.vAuxInt[size] <= INLINE_MEM_LIMIT {
        let n = f.vAuxInt[size];
        if n == 0 { return; }
        let dst = isel.addr(ref fb, f, f.vArgs[v][0]);
        if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            let src = isel.addr(ref fb, f, f.vArgs[v][1]);
            copyMem(ref fb, dst, src, n, op == ir.OP_MEMMOVE);
        } else {
            let b = f.vArgs[v][1];
            var pat = 0;
            var zero = false;
            if f.vOp[b] == ir.OP_CONST || f.vOp[b] == ir.OP_UNDEF {
                var x = 0;
                if f.vOp[b] == ir.OP_CONST { x = f.vAuxInt[b] & 255; }
                zero = x == 0;
                pat = ref fb.mf.newVreg(mir.CLS_GPR);
                isel.movImm(ref fb, pat, ir.I64, x * 72340172838076673);
            } else {
                let r = isel.reg(ref fb, f, b);
                pat = ref fb.mf.newVreg(mir.CLS_GPR);
                isel.emit(ref fb, isel.movzx(1, mir.regOp(pat), mir.regOp(r)));
                let k = ref fb.mf.newVreg(mir.CLS_GPR);
                isel.movImm(ref fb, k, ir.I64, 72340172838076673);
                isel.emit2(ref fb, mir.M_IMUL2, 8, mir.regOp(pat), mir.regOp(k));
            }
            var z = mir.NOREG;
            var off = 0;
            while off < n {
                let rem = n - off;
                if rem >= 16 && zero {
                    if z == mir.NOREG {
                        z = ref fb.mf.newVreg(mir.CLS_XMM);
                        isel.emit(ref fb, mir.mk1(mir.M_ZERO, 8, mir.regOp(z)));
                    }
                    isel.emit(ref fb, movIns(16, mir.withDisp(dst, off), mir.regOp(z)));
                    off += 16;
                } else if rem >= 8 {
                    isel.emit(ref fb, movIns(8, mir.withDisp(dst, off), mir.regOp(pat)));
                    off += 8;
                } else if rem >= 4 {
                    isel.emit(ref fb, movIns(4, mir.withDisp(dst, off), mir.regOp(pat)));
                    off += 4;
                } else if rem >= 2 {
                    isel.emit(ref fb, movIns(2, mir.withDisp(dst, off), mir.regOp(pat)));
                    off += 2;
                } else {
                    isel.emit(ref fb, movIns(1, mir.withDisp(dst, off), mir.regOp(pat)));
                    off += 1;
                }
            }
        }
        return;
    }
    // library call
    var name = "memset";
    if op == ir.OP_MEMCPY { name = "memcpy"; } else if op == ir.OP_MEMMOVE { name = "memmove"; }
    let r0 = isel.reg(ref fb, f, f.vArgs[v][0]);
    var r1 = 0;
    if op == ir.OP_MEMSET {
        let c = f.vArgs[v][1];
        if f.vOp[c] == ir.OP_CONST || f.vOp[c] == ir.OP_UNDEF {
            r1 = ref fb.mf.newVreg(mir.CLS_GPR);
            isel.movImm(ref fb, r1, ir.I32, f.vAuxInt[c] & 255);
        } else {
            r1 = isel.extend32(ref fb, f, c, false);
        }
    } else {
        r1 = isel.reg(ref fb, f, f.vArgs[v][1]);
    }
    let r2 = isel.reg(ref fb, f, f.vArgs[v][2]);
    var regs = List<int>();
    if win64.isWin64(fb) {
        ref regs.push(mir.R_RCX);
        ref regs.push(mir.R_RDX);
        ref regs.push(mir.R_R8);
        if fb.mf.outArg < win64.WIN_HOME { fb.mf.outArg = win64.WIN_HOME; }
    } else {
        ref regs.push(mir.R_RDI);
        ref regs.push(mir.R_RSI);
        ref regs.push(mir.R_RDX);
    }
    isel.copy(ref fb, regs[0], r0);
    isel.copy(ref fb, regs[1], r1);
    isel.copy(ref fb, regs[2], r2);
    var call = isel.callIns(mir.M_CALL, 0, mir.noOp(), regs, mir.callerSaved());
    call.callSym = name;
    call.callGOT = true;
    isel.emit(ref fb, call);
    fb.mf.hasCall = true;
}

fn lowerCall(ref isel.FB fb, view ir.Func f, int v) {
    let sig = f.sigs[f.vSig[v]];
    if sig.cabi && win64.isWin64(fb) {
        win64.lowerCallWin64(ref fb, f, v);
        return;
    }
    var args = f.vArgs[v];
    var callee = -1;
    if f.vOp[v] == ir.OP_CALLIND {
        callee = args[0];
        ir.removeAt(ref args, 0);
    }
    var retBuf = -1;
    if sig.retStruct {
        if args.len() == 0 { panic("{f.name}: v{v}: retstruct call without buffer argument"); }
        retBuf = args[args.len() - 1];
        ref args.truncate(args.len() - 1);
    }
    var types = List<int>();
    for a in args { ref types.push(f.vType[a]); }
    let cl = classify(types, sig, sig.cabi);
    let cabi = sig.cabi;

    // 1. Evaluate arguments.
    var vals = List<int>();
    var i = 0;
    while i < args.len() {
        let a = args[i];
        let l = cl.locs[i];
        i += 1;
        let isC = f.vOp[a] == ir.OP_CONST || f.vOp[a] == ir.OP_UNDEF;
        if l.kind == A_REG && isC {
            // materialized directly into the register later
            ref vals.push(mir.NOREG);
            continue;
        }
        if l.kind == A_STACK && isC {
            if isel.immOk(f, a, 8) && !ir.isFloat(f.vType[a]) {
                ref vals.push(mir.NOREG);
                continue;
            }
        }
        var r = isel.reg(ref fb, f, a);
        if cabi && l.kind == A_REG && !ir.isFloat(f.vType[a]) && ir.size(f.vType[a]) < 4 {
            // C callers extend small integers to 32 bits.
            r = isel.extend32(ref fb, f, a, f.vType[a] != ir.I1);
        }
        ref vals.push(r);
    }
    var direct = "";
    var calleeReg = mir.NOREG;
    if callee >= 0 {
        if f.vOp[callee] == ir.OP_FUNCADDR { direct = f.vSym[callee]; } else { calleeReg = isel.reg(ref fb, f, callee); }
    } else {
        direct = f.vSym[v];
    }
    var bufReg = mir.NOREG;
    if retBuf >= 0 { bufReg = isel.reg(ref fb, f, retBuf); }
    // 2. Stack arguments.
    i = 0;
    while i < args.len() {
        let a = args[i];
        let l = cl.locs[i];
        if l.kind == A_STACK {
            let m = mir.frameOp(mir.F_OUTARG, l.off);
            if vals[i] == mir.NOREG {
                isel.emit(ref fb, movIns(8, m, mir.immOp(isel.immVal(f, a, 8))));
            } else {
                var sz = 8;
                if ir.isFloat(f.vType[a]) { sz = ir.size(f.vType[a]); }
                isel.emit(ref fb, movIns(sz, m, mir.regOp(vals[i])));
            }
        } else if l.kind == A_STRUCTMEM {
            copyMem(ref fb, mir.frameOp(mir.F_OUTARG, l.off), mir.memBase(vals[i], 0), l.size, false);
        }
        i += 1;
    }
    // 3. Struct eightbytes.
    var mvDst = List<int>();
    var mvSrc = List<int>();
    var mvVal = List<int>();
    var uses = List<int>();
    i = 0;
    while i < args.len() {
        let a = args[i];
        let l = cl.locs[i];
        if l.kind == A_REG {
            ref mvDst.push(l.reg);
            ref mvSrc.push(vals[i]);
            ref mvVal.push(a);
            ref uses.push(l.reg);
        } else if l.kind == A_STRUCTREGS {
            var j = 0;
            while j < l.n {
                let r = loadEightbyte(ref fb, mir.memBase(vals[i], 0), l.size, j, locCls(l, j));
                ref mvDst.push(locReg(l, j));
                ref mvSrc.push(r);
                ref mvVal.push(-1);
                ref uses.push(locReg(l, j));
                j += 1;
            }
        }
        i += 1;
    }
    // 4. Move into argument registers.
    i = 0;
    while i < mvDst.len() {
        if mvSrc[i] == mir.NOREG { isel.constInto(ref fb, f, mvDst[i], mvVal[i]); } else { isel.copy(ref fb, mvDst[i], mvSrc[i]); }
        i += 1;
    }
    if sig.variadic {
        isel.movImm(ref fb, mir.R_RAX, ir.I32, cl.nxmm);
        ref uses.push(mir.R_RAX);
    }
    // 5. Call.
    var call = isel.callIns(mir.M_CALL, 0, mir.noOp(), uses, mir.callerSaved());
    if direct != "" {
        let l = fb.funcLabel.get(direct);
        if l >= 0 {
            call.callDirect = true;
            call.callLabel = l;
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
        if ir.isFloat(f.vType[v]) { isel.copy(ref fb, d, mir.R_XMM0); } else { isel.copy(ref fb, d, mir.R_RAX); }
    }
    if sig.retStruct {
        var n = 1;
        if sig.retSize > 8 { n = 2; }
        var ni = 0;
        var nf = 0;
        var j = 0;
        while j < n {
            var r = 0;
            var c = mir.CLS_GPR;
            if sigClass(sig, j) == ir.CLASS_SSE {
                r = mir.xmmReg(nf);
                nf += 1;
                c = mir.CLS_XMM;
            } else {
                r = if ni == 0 { mir.R_RAX } else { mir.R_RDX };
                ni += 1;
            }
            let t = ref fb.mf.newVreg(c);
            isel.copy(ref fb, t, r);
            storeEightbyte(ref fb, mir.memBase(bufReg, 0), sig.retSize, j, t, c);
            j += 1;
        }
    }
}

// paramVals maps parameter indexes to the entry block's Param values (the
// last one wins, as Go's map does).
fn paramVals(view ir.Func f) : util.IntMap {
    var pv = util.IntMap.new();
    for v in f.bValues[f.entry()] {
        if f.vOp[v] == ir.OP_PARAM && f.vAuxInt[v] >= 0 { ref pv.put(f.vAuxInt[v], v); }
    }
    pv
}

// lowerParams moves incoming arguments into virtual registers (in the
// prologue block).
fn lowerParams(ref isel.FB fb, view ir.Func f) {
    if fb.arm64 {
        arm64_call.a64LowerParams(ref fb, f);
        return;
    }
    let sig = f.sig;
    if win64.isWin64(fb) && (sig.cabi || f.abi == ir.ABI_C) {
        win64.lowerParamsWin64(ref fb, f);
        return;
    }
    let pv = paramVals(f);
    var types = List<int>();
    for t in f.params { ref types.push(t); }
    var bufIdx = -1;
    if sig.retStruct && types.len() == sig.params.len() + 1 {
        bufIdx = types.len() - 1;
        ref types.truncate(bufIdx);
    }
    let cl = classify(types, sig, sig.cabi || f.abi == ir.ABI_C);
    var i = 0;
    while i < types.len() {
        let v = pv.get(i);
        let l = cl.locs[i];
        if i == 0 && sig.retMem {
            let r = ref fb.mf.newVreg(mir.CLS_GPR);
            isel.copy(ref fb, r, l.reg);
            fb.retMemArg = r;
            if v >= 0 { fb.vregOf[v] = r; }
            i += 1;
            continue;
        }
        if v < 0 || fb.nuses[v] == 0 {
            i += 1;
            continue;
        }
        let d = isel.def(ref fb, f, v);
        if l.kind == A_REG {
            isel.copy(ref fb, d, l.reg);
        } else if l.kind == A_STACK {
            var sz = 8;
            if ir.isFloat(f.vType[v]) { sz = ir.size(f.vType[v]); }
            isel.emit(ref fb, movIns(sz, mir.regOp(d), mir.frameOp(mir.F_INARG, l.off)));
        } else if l.kind == A_STRUCTREGS {
            let slot = ref fb.mf.newSlot(16, 8);
            var j = 0;
            while j < l.n {
                isel.emit(ref fb, movIns(8, mir.slotOp(slot, 8 * j), mir.regOp(locReg(l, j))));
                j += 1;
            }
            isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), mir.slotOp(slot, 0));
        } else {
            isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), mir.frameOp(mir.F_INARG, l.off));
        }
        i += 1;
    }
    if bufIdx >= 0 {
        fb.retBufSlot = ref fb.mf.newSlot(16, 8);
        let v = pv.get(bufIdx);
        if v >= 0 && fb.nuses[v] > 0 {
            let d = isel.def(ref fb, f, v);
            isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), mir.slotOp(fb.retBufSlot, 0));
        }
    }
}

fn lowerReturn(ref isel.FB fb, view ir.Func f, int b) {
    let sig = f.sig;
    var uses = List<int>();
    if f.ret != ir.VOID && f.bControls[b].len() > 0 {
        let c = f.bControls[b][0];
        let ct = f.vType[c];
        if ir.isFloat(ct) {
            isel.valueInto(ref fb, f, mir.R_XMM0, c);
            ref uses.push(mir.R_XMM0);
        } else {
            if (sig.cabi || f.abi == ir.ABI_C) && ir.size(ct) < 4 && f.vOp[c] != ir.OP_CONST {
                let r = isel.extend32(ref fb, f, c, ct != ir.I1);
                isel.copy(ref fb, mir.R_RAX, r);
            } else {
                isel.valueInto(ref fb, f, mir.R_RAX, c);
            }
            ref uses.push(mir.R_RAX);
        }
    }
    if fb.retBufSlot >= 0 && win64.isWin64(fb) {
        // a struct of 1, 2, 4 or 8 bytes, in RAX
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        loadBytes(ref fb, t, mir.slotOp(fb.retBufSlot, 0), sig.retSize);
        isel.copy(ref fb, mir.R_RAX, t);
        ref uses.push(mir.R_RAX);
    } else if fb.retBufSlot >= 0 {
        var n = 1;
        if sig.retSize > 8 { n = 2; }
        var ni = 0;
        var nf = 0;
        var j = 0;
        while j < n {
            var r = 0;
            if sigClass(sig, j) == ir.CLASS_SSE {
                r = mir.xmmReg(nf);
                nf += 1;
            } else {
                r = if ni == 0 { mir.R_RAX } else { mir.R_RDX };
                ni += 1;
            }
            isel.emit(ref fb, movIns(8, mir.regOp(r), mir.slotOp(fb.retBufSlot, 8 * j)));
            ref uses.push(r);
            j += 1;
        }
    }
    if fb.retMemArg != mir.NOREG {
        // sig.RetMem, or a Win64 struct result through a hidden pointer
        isel.copy(ref fb, mir.R_RAX, fb.retMemArg);
        ref uses.push(mir.R_RAX);
    }
    var t = mir.newTerm(mir.T_RET);
    t.uses = mem.take(uses);
    fb.mf.bl[fb.cur].term = mem.take(t);
}

// ---------------------------------------------------------------------------
// Phi elimination

fn phiCopies(ref isel.FB fb, view ir.Func f) {
    var splitBefore = List<int>();
    var splitBlk = List<int>();
    for b in fb.order {
        var phis = List<int>();
        for v in f.bValues[b] {
            if f.vOp[v] == ir.OP_PHI { ref phis.push(v); }
        }
        if phis.len() == 0 { continue; }
        let mb = fb.mblk[b];
        var reachPreds = 0;
        for p in f.bPreds[b] {
            if fb.reach[p] { reachPreds += 1; }
        }
        var occ = util.IntMap.new();
        var k = 0;
        while k < f.bPreds[b].len() {
            let p = f.bPreds[b][k];
            var nth = occ.get(p);
            if nth < 0 { nth = 0; }
            ref occ.put(p, nth + 1);
            if !fb.reach[p] {
                k += 1;
                continue;
            }
            let mp = fb.mblk[p];
            // edge index j in p.Succs: nth occurrence of b
            var j = -1;
            var s = 0;
            var cnt = 0;
            while s < f.bSuccs[p].len() {
                if f.bSuccs[p][s] == b {
                    if cnt == nth {
                        j = s;
                        break;
                    }
                    cnt += 1;
                }
                s += 1;
            }
            var dsts = List<int>();
            var srcs = List<int>();
            for ph in phis {
                ref dsts.push(isel.def(ref fb, f, ph));
                ref srcs.push(f.vArgs[ph][k]);
            }
            if fb.mf.bl[mp].term.succs.len() == 1 {
                fb.cur = mp;
                parallelCopy(ref fb, f, dsts, srcs);
            } else if reachPreds == 1 {
                let saved = fb.mf.bl[mb].insts;
                fb.mf.bl[mb].insts = List<mir.Inst>();
                fb.cur = mb;
                parallelCopy(ref fb, f, dsts, srcs);
                for ins in saved { ref fb.mf.bl[mb].insts.push(ins); }
            } else {
                let sh = ref fb.mf.newBlockH(0, "split b{p}->b{b}");
                fb.mf.bl[sh].term = mir.jmpTerm(mb);
                fb.mf.bl[mp].term.succs[j] = sh;
                fb.cur = sh;
                parallelCopy(ref fb, f, dsts, srcs);
                ref splitBefore.push(mb);
                ref splitBlk.push(sh);
            }
            k += 1;
        }
    }
    if splitBlk.len() == 0 { return; }
    var nb = List<int>();
    let old = fb.mf.blocks;
    for b in old {
        var i = 0;
        while i < splitBefore.len() {
            if splitBefore[i] == b { ref nb.push(splitBlk[i]); }
            i += 1;
        }
        ref nb.push(b);
    }
    var i = 0;
    while i < nb.len() {
        fb.mf.bl[nb[i]].id = i;
        i += 1;
    }
    fb.mf.blocks = mem.take(nb);
}

// parallelCopy emits dsts[i] = srcs[i] for all i simultaneously.
fn parallelCopy(ref isel.FB fb, view ir.Func f, view List<int> dsts, view List<int> srcs) {
    var mDst = List<int>();
    var mSrc = List<int>();
    var consts = List<int>();
    var i = 0;
    while i < srcs.len() {
        let s = srcs[i];
        if f.vOp[s] == ir.OP_CONST || f.vOp[s] == ir.OP_UNDEF {
            ref consts.push(i);
            i += 1;
            continue;
        }
        let r = isel.reg(ref fb, f, s);
        if r != dsts[i] {
            ref mDst.push(dsts[i]);
            ref mSrc.push(r);
        }
        i += 1;
    }
    while mDst.len() > 0 {
        var progress = false;
        var k = 0;
        while k < mDst.len() {
            let md = mDst[k];
            var blocked = false;
            var j = 0;
            while j < mDst.len() {
                if j != k && mSrc[j] == md {
                    blocked = true;
                    break;
                }
                j += 1;
            }
            if !blocked {
                isel.copy(ref fb, md, mSrc[k]);
                ir.removeAt(ref mDst, k);
                ir.removeAt(ref mSrc, k);
                k -= 1;
                progress = true;
            }
            k += 1;
        }
        if !progress {
            // cycle: save the destination of the first move
            let md = mDst[0];
            let t = ref fb.mf.newLike(md);
            isel.copy(ref fb, t, md);
            var j = 0;
            while j < mSrc.len() {
                if mSrc[j] == md { mSrc[j] = t; }
                j += 1;
            }
        }
    }
    for c in consts { isel.constInto(ref fb, f, dsts[c], srcs[c]); }
}
