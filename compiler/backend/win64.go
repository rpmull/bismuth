package backend

// The Microsoft x64 calling convention, used on Windows for calls to C
// (sig.CABI) and for functions C calls (f.ABI == ir.ABIC: main and
// `export c fn`s such as thread entry points). Calls between Bismuth
// functions keep the SysV convention on every OS, since both sides are ours.
//
// Arguments take positional slots: slot i < 4 goes in RCX, RDX, R8, R9 or
// XMM0-3 by its type (a variadic float goes in both), the rest on the stack
// above a 32-byte home area the caller always reserves. Structs of 1, 2, 4
// or 8 bytes travel as integers; others as a pointer to a copy the caller
// makes. Struct results of 1, 2, 4 or 8 bytes come back in RAX; others are
// written through a hidden pointer passed in the first slot. RDI, RSI and
// XMM6-15 are callee-saved, beyond SysV's set.

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

var winIntArgRegs = []vreg{rRCX, rRDX, rR8, rR9}

// winHome is the home (shadow) area for the four register arguments.
const winHome = 32

func (fb *fnBuilder) win64() bool { return fb.ms.opts.OS == "windows" }

// winRegSize reports whether a struct of n bytes is passed and returned as an
// integer in a register.
func winRegSize(n int64) bool { return n == 1 || n == 2 || n == 4 || n == 8 }

type winArg struct {
	val      vreg      // value, or noReg for a constant in imm
	imm      *ir.Value // constant scalar
	float    bool
	fsz      uint8 // float size
	variadic bool
}

func (fb *fnBuilder) lowerCallWin64(v *ir.Value) error {
	sig := v.Sig
	args := v.Args
	var callee *ir.Value
	if v.Op == ir.OpCallInd {
		callee = args[0]
		args = args[1:]
	}
	var retBuf *ir.Value
	if sig.RetStruct {
		if len(args) == 0 {
			return fmt.Errorf("retstruct call without buffer argument")
		}
		retBuf = args[len(args)-1]
		args = args[:len(args)-1]
	}
	var bufReg vreg = noReg
	if retBuf != nil {
		bufReg = fb.reg(retBuf)
	}
	hiddenRet := sig.RetStruct && !winRegSize(sig.RetSize)

	// 1. Evaluate arguments into slots.
	var slots []winArg
	if hiddenRet {
		slots = append(slots, winArg{val: bufReg})
	}
	nfixed := len(sig.Params)
	for i, a := range args {
		info := ir.ArgInfo{Class: ir.ArgScalar}
		if i < len(sig.ArgInfo) {
			info = sig.ArgInfo[i]
		}
		if info.Class != ir.ArgScalar {
			// a is a pointer to the struct
			p := fb.reg(a)
			r := fb.mf.newVreg(clsGPR)
			if winRegSize(info.Size) {
				fb.loadBytes(r, memBase(p, 0), info.Size)
			} else {
				slot := fb.mf.newSlot(info.Size, 16)
				fb.copyMem(slotOp(slot, 0), memBase(p, 0), info.Size, false)
				fb.emit(&inst{op: mLea, sz: 8, a: regOp(r), b: slotOp(slot, 0)})
			}
			slots = append(slots, winArg{val: r})
			continue
		}
		s := winArg{float: a.Type.IsFloat(), variadic: i >= nfixed}
		if s.float {
			s.fsz = uint8(a.Type.Size())
		}
		switch {
		case a.Op == ir.OpConst || a.Op == ir.OpUndef:
			s.val, s.imm = noReg, a
		case !s.float && a.Type.Size() < 4:
			s.val = fb.extend32(a, a.Type != ir.I1)
		default:
			s.val = fb.reg(a)
		}
		slots = append(slots, s)
	}
	var calleeReg vreg = noReg
	direct := ""
	if callee != nil {
		if callee.Op == ir.OpFuncAddr {
			direct = callee.Sym
		} else {
			calleeReg = fb.reg(callee)
		}
	} else {
		direct = v.Sym
	}

	// 2. Stack arguments, above the home area.
	for i := 4; i < len(slots); i++ {
		s := slots[i]
		src := s.val
		if src == noReg {
			src = fb.constReg(s.imm)
		}
		sz := uint8(8)
		if s.float {
			sz = s.fsz
		}
		fb.emit(&inst{op: mMov, sz: sz, a: frameOp(fOutArg, int64(8*i)), b: regOp(src)})
	}

	// 3. Register arguments.
	var uses []vreg
	for i := 0; i < len(slots) && i < 4; i++ {
		s := slots[i]
		var dst vreg
		if s.float {
			dst = xmmReg(i)
		} else {
			dst = winIntArgRegs[i]
		}
		if s.val == noReg {
			fb.constInto(dst, s.imm)
		} else {
			fb.copy(dst, s.val)
		}
		uses = append(uses, dst)
		if s.float && s.variadic {
			// a variadic callee reads floats from the integer register
			fb.emit(&inst{op: mMov, sz: 8, a: regOp(winIntArgRegs[i]), b: regOp(dst)})
			uses = append(uses, winIntArgRegs[i])
		}
	}

	// 4. Call.
	call := &inst{op: mCall, uses: uses, defs: append([]vreg{}, callerSaved...)}
	switch {
	case direct != "":
		if l, ok := fb.ms.funcLabel[direct]; ok {
			call.callDirect = true
			call.callLabel = l
		} else {
			call.callSym = direct
			call.callGOT = true
		}
	default:
		call.b = regOp(calleeReg)
	}
	fb.emit(call)
	fb.mf.hasCall = true
	stackSize := int64(winHome)
	if len(slots) > 4 {
		stackSize += int64(8 * (len(slots) - 4))
	}
	stackSize = (stackSize + 15) &^ 15
	if stackSize > fb.mf.outArg {
		fb.mf.outArg = stackSize
	}

	// 5. Results.
	if v.Type != ir.Void && fb.nuses[v.ID] > 0 {
		if v.Type.IsFloat() {
			fb.copy(fb.def(v), rXMM0)
		} else {
			fb.copy(fb.def(v), rRAX)
		}
	}
	if sig.RetStruct && !hiddenRet {
		t := fb.mf.newVreg(clsGPR)
		fb.copy(t, rRAX)
		fb.storeBytes(memBase(bufReg, 0), t, sig.RetSize)
	}
	return nil
}

// lowerParamsWin64 moves the incoming arguments of a function C calls. A
// struct parameter's IR value is a pointer to it: to a stack copy of the
// register or stack slot holding a struct of 1, 2, 4 or 8 bytes, or the
// pointer to the caller's copy that other sizes arrive as. A small struct
// result (sig.RetStruct) is built in the buffer the last IR parameter
// points to: an 8-byte slot loaded into RAX at return for 1, 2, 4 or 8
// bytes; otherwise the caller's memory, whose address comes in RCX ahead
// of the arguments and goes back in RAX, as for sig.RetMem.
func (fb *fnBuilder) lowerParamsWin64() error {
	f := fb.f
	sig := f.Sig
	if sig == nil {
		sig = &ir.Sig{Params: f.Params, Ret: f.Ret}
	}
	paramVals := map[int64]*ir.Value{}
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpParam {
			paramVals[v.AuxInt] = v
		}
	}
	params := f.Params
	first := 0 // the positional slot of params[0]
	if sig.RetStruct && len(params) == len(sig.Params)+1 {
		bufIdx := len(params) - 1
		params = params[:bufIdx]
		v := paramVals[int64(bufIdx)]
		if winRegSize(sig.RetSize) {
			fb.retBufSlot = fb.mf.newSlot(8, 8)
			if v != nil && fb.nuses[v.ID] > 0 {
				fb.emit(&inst{op: mLea, sz: 8, a: regOp(fb.def(v)), b: slotOp(fb.retBufSlot, 0)})
			}
		} else {
			r := fb.mf.newVreg(clsGPR)
			fb.copy(r, rRCX)
			fb.retMemArg = r
			if v != nil {
				fb.vregOf[v.ID] = r
			}
			first = 1
		}
	}
	for i, t := range params {
		v := paramVals[int64(i)]
		k := first + i
		if i == 0 && sig.RetMem {
			r := fb.mf.newVreg(clsGPR)
			fb.copy(r, rRCX)
			fb.retMemArg = r
			if v != nil {
				fb.vregOf[v.ID] = r
			}
			continue
		}
		if v == nil || fb.nuses[v.ID] == 0 {
			continue
		}
		d := fb.def(v)
		inArg := frameOp(fInArg, int64(winHome+8*(k-4)))
		if i < len(sig.ArgInfo) && sig.ArgInfo[i].Class != ir.ArgScalar {
			inReg := winRegSize(sig.ArgInfo[i].Size)
			switch {
			case !inReg && k < 4: // a pointer to the caller's copy
				fb.copy(d, winIntArgRegs[k])
			case !inReg:
				fb.emit(&inst{op: mMov, sz: 8, a: regOp(d), b: inArg})
			case k < 4: // the struct's bytes, stored to a slot of ours
				slot := fb.mf.newSlot(8, 8)
				fb.emit(&inst{op: mMov, sz: 8, a: slotOp(slot, 0), b: regOp(winIntArgRegs[k])})
				fb.emit(&inst{op: mLea, sz: 8, a: regOp(d), b: slotOp(slot, 0)})
			default: // the struct's bytes, in its stack slot
				fb.emit(&inst{op: mLea, sz: 8, a: regOp(d), b: inArg})
			}
			continue
		}
		if k < 4 {
			if t.IsFloat() {
				fb.copy(d, xmmReg(k))
			} else {
				fb.copy(d, winIntArgRegs[k])
			}
			continue
		}
		sz := uint8(8)
		if t.IsFloat() {
			sz = uint8(t.Size())
		}
		fb.emit(&inst{op: mMov, sz: sz, a: regOp(d), b: inArg})
	}
	// C callers expect RDI, RSI and XMM6-15 preserved
	fb.mf.winCallee = true
	return nil
}

// winCalleeSavedXMM are the XMM registers a function C calls must preserve.
var winCalleeSavedXMM = []x86.Reg{x86.X6, x86.X7, x86.X8, x86.X9, x86.X10, x86.X11, x86.X12, x86.X13, x86.X14, x86.X15}

// probeStack touches each page of a frame of n bytes below RSP, top down,
// before the frame is allocated: Windows grows a thread's stack one guard
// page at a time, and a frame that skips a page faults.
func (e *emitter) probeStack(n int64) {
	const page = 4096
	if n < page {
		return
	}
	a := e.a
	if n <= 16*page {
		for off := int64(page); off <= n; off += page {
			a.Test(8, x86.M(x86.BaseDisp(x86.RSP, int32(-off))), x86.R(x86.RSP))
		}
		return
	}
	// R10 and R11 are free at entry under both conventions
	a.Mov(8, x86.R(x86.R11), x86.R(x86.RSP))
	a.Lea(8, x86.R10, x86.BaseDisp(x86.RSP, int32(-n)))
	loop := a.NewLabel()
	a.Bind(loop)
	a.ALU(x86.SUB, 8, x86.R(x86.R11), x86.Imm(page))
	a.Test(8, x86.M(x86.BaseDisp(x86.R11, 0)), x86.R(x86.R11))
	a.ALU(x86.CMP, 8, x86.R(x86.R11), x86.R(x86.R10))
	a.Jcc(x86.CondA, loop)
}
