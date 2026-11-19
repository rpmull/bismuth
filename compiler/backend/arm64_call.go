package backend

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Calls, parameters and returns (AAPCS64).
//
// Scalars: integers and pointers in X0..X7, floats in V0..V7, the rest in
// 8-byte stack slots (Linux). C structs by value (ir.ArgInfo, which the IR
// gives as the struct's address):
//
//   - a homogeneous floating-point aggregate (ir.HFA: one to four f32 or
//     f64 members of one type) goes in consecutive V registers, one member
//     each, whatever its size; if they don't all fit, no further float
//     argument uses a register and the struct is copied to the stack;
//   - any other struct of up to 16 bytes goes in one or two consecutive X
//     registers (starting at an even one when it is 16-byte aligned), else
//     it is copied to the stack and no further integer argument uses a
//     register;
//   - a larger one is copied by the caller and passed as the copy's
//     address, like a pointer argument.
//
// Results: an HFA comes back in V0..V3 (whether the IR returns it through
// a RetStruct buffer or a RetMem pointer), other structs of up to 16 bytes
// in X0 and X1, and larger ones are written to the address the caller
// passes in X8.

type a64LocKind uint8

const (
	a64InReg   a64LocKind = iota // a scalar, or a by-reference struct's address, in reg
	a64OnStack                   // the same in an 8-byte slot of the stack argument area
	a64InGPRs                    // a struct of up to 16 bytes in n X registers from reg
	a64InFPRs                    // an HFA, one member per V register from reg
	a64Copied                    // a struct copied into the stack argument area at off
)

type a64ArgLoc struct {
	kind  a64LocKind
	reg   vreg
	n     int
	off   int64
	byRef bool // a struct over 16 bytes (not an HFA), passed as the address of a copy
	info  ir.ArgInfo
}

// a64Classify assigns argument locations. infos (nil for all scalars)
// describes C struct arguments when cabi is set.
func a64Classify(types []ir.Type, infos []ir.ArgInfo, cabi bool) (locs []a64ArgLoc, stackSize int64) {
	ngrn, nsrn := 0, 0
	var nsaa int64
	onStack := func(size, align int64) int64 {
		if align < 8 {
			align = 8
		}
		nsaa = (nsaa + align - 1) &^ (align - 1)
		off := nsaa
		nsaa += (size + 7) &^ 7
		return off
	}
	scalar := func(fp bool, l a64ArgLoc) a64ArgLoc {
		switch {
		case fp && nsrn < 8:
			l.kind, l.reg = a64InReg, a64V(nsrn)
			nsrn++
		case !fp && ngrn < 8:
			l.kind, l.reg = a64InReg, a64X(ngrn)
			ngrn++
		default:
			l.kind, l.off = a64OnStack, onStack(8, 8)
		}
		return l
	}
	for i, t := range types {
		var info ir.ArgInfo
		if cabi && i < len(infos) {
			info = infos[i]
		}
		if info.Class == ir.ArgScalar {
			locs = append(locs, scalar(t.IsFloat(), a64ArgLoc{}))
			continue
		}
		l := a64ArgLoc{info: info}
		switch h := info.HFA; {
		case h.N > 0:
			if nsrn+int(h.N) <= 8 {
				l.kind, l.reg, l.n = a64InFPRs, a64V(nsrn), int(h.N)
				nsrn += int(h.N)
			} else {
				nsrn = 8
				l.kind, l.off = a64Copied, onStack(info.Size, info.Align)
			}
		case info.Size > 16:
			l.byRef = true
			l = scalar(false, l)
		default:
			n := int((info.Size + 7) / 8)
			if info.Align >= 16 {
				ngrn = (ngrn + 1) &^ 1
			}
			if ngrn+n <= 8 {
				l.kind, l.reg, l.n = a64InGPRs, a64X(ngrn), n
				ngrn += n
			} else {
				ngrn = 8
				l.kind, l.off = a64Copied, onStack(info.Size, info.Align)
			}
		}
		locs = append(locs, l)
	}
	return locs, (nsaa + 15) &^ 15
}

// a64Chunks calls f for the pieces of 8, 4, 2 and 1 bytes that cover n
// bytes, in increasing offsets.
func a64Chunks(n int64, f func(off, size int64)) {
	for off := int64(0); off < n; {
		size := int64(8)
		for size > n-off {
			size /= 2
		}
		f(off, size)
		off += size
	}
}

// a64LoadBytes loads the n (1..8) bytes at m into the low bytes of a new
// register without reading past them.
func (fb *fnBuilder) a64LoadBytes(m opnd, n int64) vreg {
	r := noReg
	a64Chunks(n, func(off, size int64) {
		t := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: maLoad, sz: uint8(size), a: regOp(t), b: m.withDisp(off)})
		if r == noReg {
			r = t
			return
		}
		s := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: maALU, sub: a64Lsl, sz: 8, a: regOp(s), b: regOp(t), c: immOp(8 * off)})
		o := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: maALU, sub: a64Orr, sz: 8, a: regOp(o), b: regOp(r), c: regOp(s)})
		r = o
	})
	return r
}

// a64StoreBytes stores the low n (1..8) bytes of r at m.
func (fb *fnBuilder) a64StoreBytes(m opnd, r vreg, n int64) {
	a64Chunks(n, func(off, size int64) {
		src := r
		if off > 0 {
			src = fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maALU, sub: a64Lsr, sz: 8, a: regOp(src), b: regOp(r), c: immOp(8 * off)})
		}
		fb.emit(&inst{op: maStore, sz: uint8(size), a: m.withDisp(off), b: regOp(src)})
	})
}

// a64CopyBytes copies n bytes from src to dst, all loads first.
func (fb *fnBuilder) a64CopyBytes(dst, src opnd, n int64) {
	type piece struct {
		off, size int64
		r         vreg
	}
	var ps []piece
	a64Chunks(n, func(off, size int64) {
		r := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: maLoad, sz: uint8(size), a: regOp(r), b: src.withDisp(off)})
		ps = append(ps, piece{off, size, r})
	})
	for _, p := range ps {
		fb.emit(&inst{op: maStore, sz: uint8(p.size), a: dst.withDisp(p.off), b: regOp(p.r)})
	}
}

// a64HFASize is the size of the memory an HFA result occupies: the
// struct's size when the signature gives it, else up to its last member.
func a64HFASize(sig *ir.Sig) int64 {
	h := sig.RetHFA
	n := int64(h.Off[h.N-1]) + h.Elem.Size()
	if sig.RetSize > n {
		n = sig.RetSize
	}
	return n
}

// a64SlotAlign is the alignment of a local copy of a struct argument.
func a64SlotAlign(info ir.ArgInfo) int64 {
	if info.Align > 8 {
		return info.Align
	}
	return 8
}

// a64LowerCall lowers a call under AAPCS64.
//
// A C variadic call (sig.Variadic) needs nothing special under AAPCS64 on
// Linux: the arguments after the fixed ones take registers and stack slots
// exactly as fixed ones would. Apple's arm64 ABI differs (every variadic
// argument goes on the stack, in 8-byte slots), and there is no Mach-O
// arm64 target yet, so that is refused here rather than miscompiled.
func (fb *fnBuilder) a64LowerCall(v *ir.Value) error {
	sig := v.Sig
	if sig.Variadic && fb.ms.opts.OS == "darwin" {
		return a64Unsupported("C variadic call on Apple arm64 (variadic arguments go on the stack there)")
	}
	args := v.Args
	var callee *ir.Value
	if v.Op == ir.OpCallInd {
		callee = args[0]
		args = args[1:]
	}
	cabi := sig.CABI
	infos := sig.ArgInfo
	var retMem, retBuf *ir.Value
	if sig.RetMem && cabi {
		if len(args) == 0 {
			return fmt.Errorf("retmem call without result pointer")
		}
		retMem, args = args[0], args[1:]
		if len(infos) > 0 {
			infos = infos[1:]
		}
	}
	if sig.RetStruct && cabi {
		if len(args) == 0 {
			return fmt.Errorf("retstruct call without buffer argument")
		}
		retBuf, args = args[len(args)-1], args[:len(args)-1]
	}
	types := make([]ir.Type, len(args))
	for i, a := range args {
		types[i] = a.Type
	}
	locs, stackSize := a64Classify(types, infos, cabi)

	// 1. Scalar arguments.
	vals := make([]vreg, len(args))
	for i, a := range args {
		l := locs[i]
		switch {
		case l.info.Class != ir.ArgScalar:
			continue
		case l.kind == a64InReg && (a.Op == ir.OpConst || a.Op == ir.OpUndef):
			vals[i] = noReg // materialized in its register below
		case cabi && !a.Type.IsFloat() && a.Type.Size() < 4:
			// Apple's ABI has callers extend small integers to 32 bits;
			// AAPCS64 leaves it to the callee, so this suits both.
			vals[i] = fb.a64Extend(a, a.Type != ir.I1)
		default:
			vals[i] = fb.reg(a)
		}
	}
	var calleeReg vreg = noReg
	direct := v.Sym
	if callee != nil {
		direct = ""
		if callee.Op == ir.OpFuncAddr {
			direct = callee.Sym
		} else {
			calleeReg = fb.reg(callee)
		}
	}
	hfaRet := sig.RetHFA.N > 0 && (retMem != nil || retBuf != nil)
	var rm vreg = noReg
	if retMem != nil && !hfaRet {
		rm = fb.reg(retMem)
	}

	// 2. Struct arguments: loaded into registers, copied to the stack
	// argument area, or copied to a local whose address is passed.
	type move struct{ dst, src vreg }
	var moves []move
	for i, a := range args {
		l := locs[i]
		if l.info.Class == ir.ArgScalar {
			continue
		}
		src := fb.a64Addr(a)
		size := l.info.Size
		switch {
		case l.byRef:
			slot := fb.mf.newSlot(size, a64SlotAlign(l.info))
			fb.a64CopyBytes(slotOp(slot, 0), src, size)
			r := fb.mf.newVreg(clsGPR)
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(r), b: slotOp(slot, 0)})
			vals[i] = r
		case l.kind == a64Copied:
			fb.a64CopyBytes(frameOp(fOutArg, l.off), src, size)
		case l.kind == a64InGPRs:
			for j := 0; j < l.n; j++ {
				r := fb.a64LoadBytes(src.withDisp(int64(8*j)), min(8, size-int64(8*j)))
				moves = append(moves, move{l.reg + vreg(j), r})
			}
		case l.kind == a64InFPRs:
			h := l.info.HFA
			for j := 0; j < l.n; j++ {
				r := fb.newReg(h.Elem)
				fb.emit(&inst{op: maLoad, sz: uint8(h.Elem.Size()), a: regOp(r), b: src.withDisp(int64(h.Off[j]))})
				moves = append(moves, move{l.reg + vreg(j), r})
			}
		}
	}

	// 3. Stack arguments.
	for i, a := range args {
		l := locs[i]
		if l.kind != a64OnStack {
			continue
		}
		r := vals[i]
		if r == noReg {
			r = fb.reg(a)
		}
		sz := uint8(8)
		if !l.byRef && a.Type.IsFloat() {
			sz = uint8(a.Type.Size())
		}
		fb.emit(&inst{op: maStore, sz: sz, a: frameOp(fOutArg, l.off), b: regOp(r)})
	}

	// 4. Argument registers.
	var uses []vreg
	for i, a := range args {
		l := locs[i]
		if l.kind != a64InReg {
			continue
		}
		if vals[i] == noReg {
			fb.a64ConstInto(l.reg, a)
		} else {
			fb.copy(l.reg, vals[i])
		}
		uses = append(uses, l.reg)
	}
	for _, m := range moves {
		fb.copy(m.dst, m.src)
		uses = append(uses, m.dst)
	}
	if rm != noReg {
		fb.copy(a64X(8), rm)
		uses = append(uses, a64X(8))
	}

	// 5. The call.
	call := &inst{op: mCall, uses: uses, defs: append([]vreg{}, a64CallClobbers...)}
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
	if stackSize > fb.mf.outArg {
		fb.mf.outArg = stackSize
	}

	// 6. Results.
	if v.Type != ir.Void && fb.nuses[v.ID] > 0 {
		if v.Type.IsFloat() {
			fb.copy(fb.def(v), a64V(0))
		} else {
			fb.copy(fb.def(v), a64X(0))
		}
	}
	out := retBuf
	if out == nil {
		out = retMem
	}
	switch {
	case hfaRet:
		h := sig.RetHFA
		rs := make([]vreg, h.N)
		for j := range rs {
			rs[j] = fb.newReg(h.Elem)
			fb.copy(rs[j], a64V(j))
		}
		m := fb.a64Addr(out)
		for j, r := range rs {
			fb.emit(&inst{op: maStore, sz: uint8(h.Elem.Size()), a: m.withDisp(int64(h.Off[j])), b: regOp(r)})
		}
	case retBuf != nil:
		n := int((sig.RetSize + 7) / 8)
		rs := make([]vreg, n)
		for j := range rs {
			rs[j] = fb.mf.newVreg(clsGPR)
			fb.copy(rs[j], a64X(j))
		}
		m := fb.a64Addr(retBuf)
		for j, r := range rs {
			fb.a64StoreBytes(m.withDisp(int64(8*j)), r, min(8, sig.RetSize-int64(8*j)))
		}
	}
	return nil
}

func (fb *fnBuilder) a64LowerParams() error {
	f := fb.f
	sig := f.Sig
	if sig == nil {
		sig = &ir.Sig{Params: f.Params, Ret: f.Ret}
	}
	cabi := sig.CABI || f.ABI == ir.ABIC
	paramVals := map[int64]*ir.Value{}
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpParam {
			paramVals[v.AuxInt] = v
		}
	}
	types := append([]ir.Type{}, f.Params...)
	infos := sig.ArgInfo
	first := 0
	if sig.RetMem && cabi {
		first = 1
		types = types[1:]
		if len(infos) > 0 {
			infos = infos[1:]
		}
		r := fb.mf.newVreg(clsGPR)
		if sig.RetHFA.N > 0 {
			// returned in V registers: the body writes a local
			fb.retBufSlot = fb.mf.newSlot(a64HFASize(sig), 8)
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(r), b: slotOp(fb.retBufSlot, 0)})
		} else {
			fb.copy(r, a64X(8))
		}
		fb.retMemArg = r
		if v := paramVals[0]; v != nil {
			fb.vregOf[v.ID] = r
		}
	}
	bufIdx := -1
	if sig.RetStruct && cabi && len(f.Params) == len(sig.Params)+1 {
		bufIdx = len(types) - 1
		types = types[:bufIdx]
	}
	locs, _ := a64Classify(types, infos, cabi)
	for i := range types {
		v := paramVals[int64(i+first)]
		if v == nil || fb.nuses[v.ID] == 0 {
			continue
		}
		d := fb.def(v)
		switch l := locs[i]; l.kind {
		case a64InReg:
			fb.copy(d, l.reg)
		case a64OnStack:
			sz := uint8(8)
			if !l.byRef && v.Type.IsFloat() {
				sz = uint8(v.Type.Size())
			}
			fb.emit(&inst{op: maLoad, sz: sz, a: regOp(d), b: frameOp(fInArg, l.off)})
		case a64Copied:
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(d), b: frameOp(fInArg, l.off)})
		case a64InGPRs:
			slot := fb.mf.newSlot(int64(8*l.n), a64SlotAlign(l.info))
			for j := 0; j < l.n; j++ {
				fb.emit(&inst{op: maStore, sz: 8, a: slotOp(slot, int64(8*j)), b: regOp(l.reg + vreg(j))})
			}
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(d), b: slotOp(slot, 0)})
		case a64InFPRs:
			h := l.info.HFA
			slot := fb.mf.newSlot(l.info.Size, a64SlotAlign(l.info))
			for j := 0; j < l.n; j++ {
				fb.emit(&inst{op: maStore, sz: uint8(h.Elem.Size()), a: slotOp(slot, int64(h.Off[j])), b: regOp(l.reg + vreg(j))})
			}
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(d), b: slotOp(slot, 0)})
		}
	}
	if bufIdx >= 0 {
		size := int64(16)
		if sig.RetHFA.N > 0 {
			size = max(size, a64HFASize(sig))
		}
		fb.retBufSlot = fb.mf.newSlot(size, 8)
		if v := paramVals[int64(bufIdx)]; v != nil && fb.nuses[v.ID] > 0 {
			fb.emit(&inst{op: maAddr, sz: 8, a: regOp(fb.def(v)), b: slotOp(fb.retBufSlot, 0)})
		}
	}
	return nil
}

func (fb *fnBuilder) a64LowerReturn(b *ir.Block) {
	f := fb.f
	sig := f.Sig
	if sig == nil {
		sig = &ir.Sig{Params: f.Params, Ret: f.Ret}
	}
	var uses []vreg
	if f.Ret != ir.Void && len(b.Controls) > 0 {
		c := b.Controls[0]
		switch {
		case c.Type.IsFloat():
			fb.valueInto(a64V(0), c)
			uses = append(uses, a64V(0))
		case (sig.CABI || f.ABI == ir.ABIC) && c.Type.Size() < 4 && c.Op != ir.OpConst:
			fb.copy(a64X(0), fb.a64Extend(c, c.Type != ir.I1))
			uses = append(uses, a64X(0))
		default:
			fb.valueInto(a64X(0), c)
			uses = append(uses, a64X(0))
		}
	}
	if fb.retBufSlot >= 0 {
		if h := sig.RetHFA; h.N > 0 {
			for j := 0; j < int(h.N); j++ {
				fb.emit(&inst{op: maLoad, sz: uint8(h.Elem.Size()), a: regOp(a64V(j)), b: slotOp(fb.retBufSlot, int64(h.Off[j]))})
				uses = append(uses, a64V(j))
			}
		} else {
			for j := 0; j < int((sig.RetSize+7)/8); j++ {
				fb.emit(&inst{op: maLoad, sz: 8, a: regOp(a64X(j)), b: slotOp(fb.retBufSlot, int64(8*j))})
				uses = append(uses, a64X(j))
			}
		}
	}
	fb.cur.term = term{kind: tRet, uses: uses}
}
