// win64: the Microsoft x64 calling convention (a port of
// compiler/backend/win64.go), used on Windows for calls to C (sig.cabi)
// and for functions C calls (f.abi == ABI_C: main and `export c fn`s).
// Calls between Bismuth functions keep the SysV convention on every OS.
//
// Arguments take positional slots: slot i < 4 goes in RCX, RDX, R8, R9 or
// XMM0-3 by its type (a variadic float goes in both), the rest on the stack
// above a 32-byte home area the caller always reserves. Structs of 1, 2, 4
// or 8 bytes travel as integers; others as a pointer to a copy the caller
// makes. Struct results of 1, 2, 4 or 8 bytes come back in RAX; others are
// written through a hidden pointer passed in the first slot. RDI, RSI and
// XMM6-15 are callee-saved, beyond SysV's set.

import util;
import mir.ir;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import mbe.mir;
import mbe.isel;
import mbe.isel_call;

fn winIntArgReg(int i) : int {
    let rs = [mir.R_RCX, mir.R_RDX, mir.R_R8, mir.R_R9];
    rs[i]
}

// WIN_HOME is the home (shadow) area for the four register arguments.
const WIN_HOME = 32;

// UEFI uses the Microsoft x64 convention too (UEFI spec 2.3.4.2).
fn isWin64(view isel.FB fb) : bool { fb.os == "windows" || fb.os == "uefi" || fb.os == "osmium" }

// winRegSize reports whether a struct of n bytes is passed and returned as
// an integer in a register.
fn winRegSize(int n) : bool { n == 1 || n == 2 || n == 4 || n == 8 }

fn lowerCallWin64(ref isel.FB fb, view ir.Func f, int v) {
    let sig = f.sigs[f.vSig[v]];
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
    var bufReg = mir.NOREG;
    if retBuf >= 0 { bufReg = isel.reg(ref fb, f, retBuf); }
    let hiddenRet = sig.retStruct && !winRegSize(sig.retSize);

    // 1. Evaluate arguments into slots: the value (NOREG for a constant
    // in sImm), whether it is a float, its size, whether variadic.
    var sVal = List<int>();
    var sImm = List<int>();
    var sFloat = List<bool>();
    var sFsz = List<int>();
    var sVar = List<bool>();
    if hiddenRet {
        ref sVal.push(bufReg);
        ref sImm.push(-1);
        ref sFloat.push(false);
        ref sFsz.push(0);
        ref sVar.push(false);
    }
    let nfixed = sig.params.len();
    var i = 0;
    while i < args.len() {
        let a = args[i];
        var class = ir.ARG_SCALAR;
        var isize = 0;
        if i < sig.aiClass.len() {
            class = sig.aiClass[i];
            isize = sig.aiSize[i];
        }
        if class != ir.ARG_SCALAR {
            // a is a pointer to the struct
            let p = isel.reg(ref fb, f, a);
            let r = ref fb.mf.newVreg(mir.CLS_GPR);
            if winRegSize(isize) {
                isel_call.loadBytes(ref fb, r, mir.memBase(p, 0), isize);
            } else {
                let slot = ref fb.mf.newSlot(isize, 16);
                isel_call.copyMem(ref fb, mir.slotOp(slot, 0), mir.memBase(p, 0), isize, false);
                isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(r), mir.slotOp(slot, 0));
            }
            ref sVal.push(r);
            ref sImm.push(-1);
            ref sFloat.push(false);
            ref sFsz.push(0);
            ref sVar.push(false);
            i += 1;
            continue;
        }
        let t = f.vType[a];
        let fl = ir.isFloat(t);
        ref sFloat.push(fl);
        ref sVar.push(i >= nfixed);
        ref sFsz.push(if fl { ir.size(t) } else { 0 });
        if f.vOp[a] == ir.OP_CONST || f.vOp[a] == ir.OP_UNDEF {
            ref sVal.push(mir.NOREG);
            ref sImm.push(a);
        } else if !fl && ir.size(t) < 4 {
            ref sVal.push(isel.extend32(ref fb, f, a, t != ir.I1));
            ref sImm.push(-1);
        } else {
            ref sVal.push(isel.reg(ref fb, f, a));
            ref sImm.push(-1);
        }
        i += 1;
    }
    var calleeReg = mir.NOREG;
    var direct = "";
    if callee >= 0 {
        if f.vOp[callee] == ir.OP_FUNCADDR { direct = f.vSym[callee]; } else { calleeReg = isel.reg(ref fb, f, callee); }
    } else {
        direct = f.vSym[v];
    }

    // 2. Stack arguments, above the home area.
    i = 4;
    while i < sVal.len() {
        var src = sVal[i];
        if src == mir.NOREG { src = isel.constReg(ref fb, f, sImm[i]); }
        var sz = 8;
        if sFloat[i] { sz = sFsz[i]; }
        isel.emit2(ref fb, mir.M_MOV, sz, mir.frameOp(mir.F_OUTARG, 8 * i), mir.regOp(src));
        i += 1;
    }

    // 3. Register arguments.
    var uses = List<int>();
    i = 0;
    while i < sVal.len() && i < 4 {
        var dst = 0;
        if sFloat[i] { dst = mir.xmmReg(i); } else { dst = winIntArgReg(i); }
        if sVal[i] == mir.NOREG { isel.constInto(ref fb, f, dst, sImm[i]); } else { isel.copy(ref fb, dst, sVal[i]); }
        ref uses.push(dst);
        if sFloat[i] && sVar[i] {
            // a variadic callee reads floats from the integer register
            isel.emit2(ref fb, mir.M_MOV, 8, mir.regOp(winIntArgReg(i)), mir.regOp(dst));
            ref uses.push(winIntArgReg(i));
        }
        i += 1;
    }

    // 4. Call.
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
    var stackSize = WIN_HOME;
    if sVal.len() > 4 { stackSize += 8 * (sVal.len() - 4); }
    stackSize = (stackSize + 15) & -16;
    if stackSize > fb.mf.outArg { fb.mf.outArg = stackSize; }

    // 5. Results.
    if f.vType[v] != ir.VOID && fb.nuses[v] > 0 {
        let d = isel.def(ref fb, f, v);
        if ir.isFloat(f.vType[v]) { isel.copy(ref fb, d, mir.R_XMM0); } else { isel.copy(ref fb, d, mir.R_RAX); }
    }
    if sig.retStruct && !hiddenRet {
        let t = ref fb.mf.newVreg(mir.CLS_GPR);
        isel.copy(ref fb, t, mir.R_RAX);
        isel_call.storeBytes(ref fb, mir.memBase(bufReg, 0), t, sig.retSize);
    }
}

// lowerParamsWin64 moves the incoming arguments of a function C calls.
fn lowerParamsWin64(ref isel.FB fb, view ir.Func f) {
    let sig = f.sig;
    let pv = isel_call.paramVals(f);
    var params = List<int>();
    for t in f.params { ref params.push(t); }
    var first = 0;
    if sig.retStruct && params.len() == sig.params.len() + 1 {
        let bufIdx = params.len() - 1;
        ref params.truncate(bufIdx);
        let v = pv.get(bufIdx);
        if winRegSize(sig.retSize) {
            fb.retBufSlot = ref fb.mf.newSlot(8, 8);
            if v >= 0 && fb.nuses[v] > 0 {
                let d = isel.def(ref fb, f, v);
                isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), mir.slotOp(fb.retBufSlot, 0));
            }
        } else {
            let r = ref fb.mf.newVreg(mir.CLS_GPR);
            isel.copy(ref fb, r, mir.R_RCX);
            fb.retMemArg = r;
            if v >= 0 { fb.vregOf[v] = r; }
            first = 1;
        }
    }
    var i = 0;
    while i < params.len() {
        let t = params[i];
        let v = pv.get(i);
        let k = first + i;
        if i == 0 && sig.retMem {
            let r = ref fb.mf.newVreg(mir.CLS_GPR);
            isel.copy(ref fb, r, mir.R_RCX);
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
        let inArg = mir.frameOp(mir.F_INARG, WIN_HOME + 8 * (k - 4));
        if i < sig.aiClass.len() && sig.aiClass[i] != ir.ARG_SCALAR {
            let inReg = winRegSize(sig.aiSize[i]);
            if !inReg && k < 4 {
                // a pointer to the caller's copy
                isel.copy(ref fb, d, winIntArgReg(k));
            } else if !inReg {
                isel.emit2(ref fb, mir.M_MOV, 8, mir.regOp(d), inArg);
            } else if k < 4 {
                // the struct's bytes, stored to a slot of ours
                let slot = ref fb.mf.newSlot(8, 8);
                isel.emit2(ref fb, mir.M_MOV, 8, mir.slotOp(slot, 0), mir.regOp(winIntArgReg(k)));
                isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), mir.slotOp(slot, 0));
            } else {
                // the struct's bytes, in its stack slot
                isel.emit2(ref fb, mir.M_LEA, 8, mir.regOp(d), inArg);
            }
            i += 1;
            continue;
        }
        if k < 4 {
            if ir.isFloat(t) { isel.copy(ref fb, d, mir.xmmReg(k)); } else { isel.copy(ref fb, d, winIntArgReg(k)); }
            i += 1;
            continue;
        }
        var sz = 8;
        if ir.isFloat(t) { sz = ir.size(t); }
        isel.emit2(ref fb, mir.M_MOV, sz, mir.regOp(d), inArg);
        i += 1;
    }
    // C callers expect RDI, RSI and XMM6-15 preserved
    fb.mf.winCallee = true;
}

// winCalleeSavedXMM are the XMM registers a function C calls must preserve.
fn winCalleeSavedXMM() : List<int> {
    var r = List<int>();
    var x = x86.X6;
    while x <= x86.X15 {
        ref r.push(x);
        x += 1;
    }
    r
}

// probeStack touches each page of a frame of n bytes below RSP, top down,
// before the frame is allocated: Windows grows a thread's stack one guard
// page at a time, and a frame that skips a page faults.
fn probeStack(ref asm.Asm a, int n) {
    let page = 4096;
    if n < page { return; }
    if n <= 16 * page {
        var off = page;
        while off <= n {
            ref a.test(8, x86.M(x86.baseDisp(x86.RSP, -off)), x86.R(x86.RSP));
            off += page;
        }
        return;
    }
    // R10 and R11 are free at entry under both conventions
    ref a.mov(8, x86.R(x86.R11), x86.R(x86.RSP));
    ref a.lea(8, x86.R10, x86.baseDisp(x86.RSP, -n));
    let lp = ref a.newLabel();
    ref a.bind(lp);
    ref a.alu(insts.SUB, 8, x86.R(x86.R11), x86.Imm(page));
    ref a.test(8, x86.M(x86.baseDisp(x86.R11, 0)), x86.R(x86.R11));
    ref a.alu(insts.CMP, 8, x86.R(x86.R11), x86.R(x86.R10));
    ref a.jcc(x86.COND_A, lp);
}
