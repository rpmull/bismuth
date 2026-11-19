package backend

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/ir"
	"git.philab.io/ryan/bismuth/compiler/x86"
)

type argKind uint8

const (
	aReg argKind = iota
	aStack
	aStructRegs
	aStructMem
)

type argLoc struct {
	kind argKind
	reg  vreg    // aReg
	regs [2]vreg // aStructRegs
	cls  [2]regClass
	n    int   // number of eightbytes (aStructRegs)
	off  int64 // aStack / aStructMem: offset in the stack argument area
	size int64 // struct size
}

// classify assigns SysV locations to arguments of the given types.
// infos (may be nil) gives C ABI struct information per fixed parameter.
func classify(types []ir.Type, infos []ir.ArgInfo, cabi bool) (locs []argLoc, stackSize int64, nxmm int) {
	ni, nf := 0, 0
	for i, t := range types {
		info := ir.ArgInfo{Class: ir.ArgScalar}
		if cabi && i < len(infos) {
			info = infos[i]
		}
		switch info.Class {
		case ir.ArgScalar:
			if t.IsFloat() {
				if nf < 8 {
					locs = append(locs, argLoc{kind: aReg, reg: xmmReg(nf)})
					nf++
					continue
				}
			} else if ni < 6 {
				locs = append(locs, argLoc{kind: aReg, reg: intArgRegs[ni]})
				ni++
				continue
			}
			locs = append(locs, argLoc{kind: aStack, off: stackSize})
			stackSize += 8
		case ir.ArgStructRegs:
			n := 1
			if info.Size > 8 {
				n = 2
			}
			needI, needF := 0, 0
			for j := 0; j < n; j++ {
				if info.Classes[j] == ir.ClassSSE {
					needF++
				} else {
					needI++
				}
			}
			if ni+needI <= 6 && nf+needF <= 8 {
				l := argLoc{kind: aStructRegs, n: n, size: info.Size}
				for j := 0; j < n; j++ {
					if info.Classes[j] == ir.ClassSSE {
						l.regs[j] = xmmReg(nf)
						l.cls[j] = clsXMM
						nf++
					} else {
						l.regs[j] = intArgRegs[ni]
						l.cls[j] = clsGPR
						ni++
					}
				}
				locs = append(locs, l)
				continue
			}
			locs = append(locs, argLoc{kind: aStructMem, off: stackSize, size: info.Size})
			stackSize += (info.Size + 7) &^ 7
		case ir.ArgStructMem:
			locs = append(locs, argLoc{kind: aStructMem, off: stackSize, size: info.Size})
			stackSize += (info.Size + 7) &^ 7
		}
	}
	return locs, (stackSize + 15) &^ 15, nf
}

// eightbyteSize returns the number of bytes of eightbyte j of a struct.
func eightbyteSize(size int64, j int) int64 {
	n := size - int64(8*j)
	if n > 8 {
		n = 8
	}
	return n
}

// loadBytes loads n (1..8) bytes from m into GPR dst (zero-extended).
func (fb *fnBuilder) loadBytes(dst vreg, m opnd, n int64) {
	switch n {
	case 1:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(dst), b: m})
	case 2:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 2, a: regOp(dst), b: m})
	case 4:
		fb.emit(&inst{op: mMov, sz: 4, a: regOp(dst), b: m})
	case 8:
		fb.emit(&inst{op: mMov, sz: 8, a: regOp(dst), b: m})
	case 3:
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 2, a: regOp(dst), b: m})
		t := fb.mf.newVreg(clsGPR)
		fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(t), b: m.withDisp(2)})
		fb.shiftImm(x86.SHL, 4, t, 16)
		fb.alu(x86.OR, 4, dst, regOp(t))
	default: // 5, 6, 7
		fb.emit(&inst{op: mMov, sz: 4, a: regOp(dst), b: m})
		t := fb.mf.newVreg(clsGPR)
		fb.loadBytes(t, m.withDisp(4), n-4)
		fb.shiftImm(x86.SHL, 8, t, 32)
		fb.alu(x86.OR, 8, dst, regOp(t))
	}
}

// storeBytes stores the low n (1..8) bytes of GPR src to m.
func (fb *fnBuilder) storeBytes(m opnd, src vreg, n int64) {
	switch n {
	case 1, 2, 4, 8:
		fb.emit(&inst{op: mMov, sz: uint8(n), a: m, b: regOp(src)})
	case 3:
		fb.emit(&inst{op: mMov, sz: 2, a: m, b: regOp(src)})
		t := fb.mf.newVreg(clsGPR)
		fb.copy(t, src)
		fb.shiftImm(x86.SHR, 4, t, 16)
		fb.emit(&inst{op: mMov, sz: 1, a: m.withDisp(2), b: regOp(t)})
	default:
		fb.emit(&inst{op: mMov, sz: 4, a: m, b: regOp(src)})
		t := fb.mf.newVreg(clsGPR)
		fb.copy(t, src)
		fb.shiftImm(x86.SHR, 8, t, 32)
		fb.storeBytes(m.withDisp(4), t, n-4)
	}
}

// loadEightbyte loads eightbyte j of the struct at m into a fresh register of class c.
func (fb *fnBuilder) loadEightbyte(m opnd, size int64, j int, c regClass) vreg {
	n := eightbyteSize(size, j)
	mm := m.withDisp(int64(8 * j))
	r := fb.mf.newVreg(c)
	if c == clsXMM {
		sz := uint8(8)
		if n <= 4 {
			sz = 4
		}
		fb.emit(&inst{op: mMov, sz: sz, a: regOp(r), b: mm})
		return r
	}
	fb.loadBytes(r, mm, n)
	return r
}

// storeEightbyte stores eightbyte j from register r (class c) to the struct at m.
func (fb *fnBuilder) storeEightbyte(m opnd, size int64, j int, r vreg, c regClass) {
	n := eightbyteSize(size, j)
	mm := m.withDisp(int64(8 * j))
	if c == clsXMM {
		sz := uint8(8)
		if n <= 4 {
			sz = 4
		}
		fb.emit(&inst{op: mMov, sz: sz, a: mm, b: regOp(r)})
		return
	}
	fb.storeBytes(mm, r, n)
}

// copyMem copies n bytes from src to dst (both memory operands) through
// temporaries. If move is set, all loads happen before any store.
func (fb *fnBuilder) copyMem(dst, src opnd, n int64, move bool) {
	type chunk struct {
		off, size int64
		r         vreg
	}
	var chunks []chunk
	for off := int64(0); off < n; {
		rem := n - off
		var sz int64
		switch {
		case rem >= 16:
			sz = 16
		case rem >= 8:
			sz = 8
		case rem >= 4:
			sz = 4
		case rem >= 2:
			sz = 2
		default:
			sz = 1
		}
		chunks = append(chunks, chunk{off: off, size: sz})
		off += sz
	}
	ld := func(c *chunk) {
		if c.size == 16 {
			c.r = fb.mf.newVreg(clsXMM)
			fb.emit(&inst{op: mMov, sz: 16, a: regOp(c.r), b: src.withDisp(c.off)})
			return
		}
		c.r = fb.mf.newVreg(clsGPR)
		fb.loadBytes(c.r, src.withDisp(c.off), c.size)
	}
	st := func(c *chunk) {
		fb.emit(&inst{op: mMov, sz: uint8(c.size), a: dst.withDisp(c.off), b: regOp(c.r)})
	}
	if move {
		for i := range chunks {
			ld(&chunks[i])
		}
		for i := range chunks {
			st(&chunks[i])
		}
		return
	}
	for i := range chunks {
		ld(&chunks[i])
		st(&chunks[i])
	}
}

const inlineMemLimit = 128

func (fb *fnBuilder) genMem(v *ir.Value) error {
	size := v.Args[2]
	if size.Op == ir.OpConst && size.AuxInt >= 0 && size.AuxInt <= inlineMemLimit {
		n := size.AuxInt
		if n == 0 {
			return nil
		}
		dst := fb.addr(v.Args[0])
		switch v.Op {
		case ir.OpMemcpy, ir.OpMemmove:
			src := fb.addr(v.Args[1])
			fb.copyMem(dst, src, n, v.Op == ir.OpMemmove)
		case ir.OpMemset:
			b := v.Args[1]
			var pat vreg
			zero := false
			if b.Op == ir.OpConst || b.Op == ir.OpUndef {
				x := uint64(0)
				if b.Op == ir.OpConst {
					x = uint64(b.AuxInt) & 0xff
				}
				zero = x == 0
				pat = fb.mf.newVreg(clsGPR)
				fb.movImm(pat, ir.I64, int64(x*0x0101010101010101))
			} else {
				r := fb.reg(b)
				pat = fb.mf.newVreg(clsGPR)
				fb.emit(&inst{op: mMovzx, sz: 4, sz2: 1, a: regOp(pat), b: regOp(r)})
				k := fb.mf.newVreg(clsGPR)
				fb.movImm(k, ir.I64, 0x0101010101010101)
				fb.emit(&inst{op: mImul2, sz: 8, a: regOp(pat), b: regOp(k)})
			}
			var z vreg = noReg
			off := int64(0)
			for off < n {
				rem := n - off
				switch {
				case rem >= 16 && zero:
					if z == noReg {
						z = fb.mf.newVreg(clsXMM)
						fb.emit(&inst{op: mZero, sz: 8, a: regOp(z)})
					}
					fb.emit(&inst{op: mMov, sz: 16, a: dst.withDisp(off), b: regOp(z)})
					off += 16
				case rem >= 8:
					fb.emit(&inst{op: mMov, sz: 8, a: dst.withDisp(off), b: regOp(pat)})
					off += 8
				case rem >= 4:
					fb.emit(&inst{op: mMov, sz: 4, a: dst.withDisp(off), b: regOp(pat)})
					off += 4
				case rem >= 2:
					fb.emit(&inst{op: mMov, sz: 2, a: dst.withDisp(off), b: regOp(pat)})
					off += 2
				default:
					fb.emit(&inst{op: mMov, sz: 1, a: dst.withDisp(off), b: regOp(pat)})
					off++
				}
			}
		}
		return nil
	}
	// library call
	name := map[ir.Op]string{ir.OpMemcpy: "memcpy", ir.OpMemmove: "memmove", ir.OpMemset: "memset"}[v.Op]
	r0 := fb.reg(v.Args[0])
	var r1 vreg
	if v.Op == ir.OpMemset {
		if c := v.Args[1]; c.Op == ir.OpConst || c.Op == ir.OpUndef {
			r1 = fb.mf.newVreg(clsGPR)
			fb.movImm(r1, ir.I32, int64(uint8(c.AuxInt)))
		} else {
			r1 = fb.extend32(v.Args[1], false)
		}
	} else {
		r1 = fb.reg(v.Args[1])
	}
	r2 := fb.reg(v.Args[2])
	regs := []vreg{rRDI, rRSI, rRDX}
	if fb.win64() {
		regs = winIntArgRegs[:3]
		if fb.mf.outArg < winHome {
			fb.mf.outArg = winHome
		}
	}
	fb.copy(regs[0], r0)
	fb.copy(regs[1], r1)
	fb.copy(regs[2], r2)
	fb.emit(&inst{op: mCall, callSym: name, callGOT: true, uses: append([]vreg{}, regs...), defs: append([]vreg{}, callerSaved...)})
	fb.mf.hasCall = true
	return nil
}

func (fb *fnBuilder) lowerCall(v *ir.Value) error {
	sig := v.Sig
	if sig.CABI && fb.win64() {
		return fb.lowerCallWin64(v)
	}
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
	types := make([]ir.Type, len(args))
	for i, a := range args {
		types[i] = a.Type
	}
	locs, stackSize, nxmm := classify(types, sig.ArgInfo, sig.CABI)
	cabi := sig.CABI

	// 1. Evaluate arguments.
	vals := make([]vreg, len(args))
	for i, a := range args {
		l := locs[i]
		if l.kind == aReg && (a.Op == ir.OpConst || a.Op == ir.OpUndef) {
			vals[i] = noReg // materialized directly into the register later
			continue
		}
		if l.kind == aStack && (a.Op == ir.OpConst || a.Op == ir.OpUndef) {
			if _, ok := immOf(a, 8); ok && !a.Type.IsFloat() {
				vals[i] = noReg
				continue
			}
		}
		r := fb.reg(a)
		if cabi && l.kind == aReg && !a.Type.IsFloat() && a.Type.Size() < 4 {
			// C callers extend small integers to 32 bits.
			r = fb.extend32(a, a.Type != ir.I1)
		}
		vals[i] = r
	}
	direct := ""
	var calleeReg vreg = noReg
	if callee != nil {
		if callee.Op == ir.OpFuncAddr {
			direct = callee.Sym
		} else {
			calleeReg = fb.reg(callee)
		}
	} else {
		direct = v.Sym
	}
	var bufReg vreg = noReg
	if retBuf != nil {
		bufReg = fb.reg(retBuf)
	}
	// 2. Stack arguments.
	for i, a := range args {
		l := locs[i]
		switch l.kind {
		case aStack:
			m := frameOp(fOutArg, l.off)
			if vals[i] == noReg {
				x, _ := immOf(a, 8)
				fb.emit(&inst{op: mMov, sz: 8, a: m, b: immOp(x)})
			} else {
				sz := uint8(8)
				if a.Type.IsFloat() {
					sz = uint8(a.Type.Size())
				}
				fb.emit(&inst{op: mMov, sz: sz, a: m, b: regOp(vals[i])})
			}
		case aStructMem:
			fb.copyMem(frameOp(fOutArg, l.off), memBase(vals[i], 0), l.size, false)
		}
	}
	// 3. Struct eightbytes.
	type mv struct {
		dst vreg
		src vreg
		val *ir.Value
	}
	var moves []mv
	var uses []vreg
	for i, a := range args {
		l := locs[i]
		switch l.kind {
		case aReg:
			moves = append(moves, mv{l.reg, vals[i], a})
			uses = append(uses, l.reg)
		case aStructRegs:
			for j := 0; j < l.n; j++ {
				r := fb.loadEightbyte(memBase(vals[i], 0), l.size, j, l.cls[j])
				moves = append(moves, mv{l.regs[j], r, nil})
				uses = append(uses, l.regs[j])
			}
		}
	}
	// 4. Move into argument registers.
	for _, m := range moves {
		if m.src == noReg {
			fb.constInto(m.dst, m.val)
		} else {
			fb.copy(m.dst, m.src)
		}
	}
	if sig.Variadic {
		fb.movImm(rRAX, ir.I32, int64(nxmm))
		uses = append(uses, rRAX)
	}
	// 5. Call.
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
	if stackSize > fb.mf.outArg {
		fb.mf.outArg = stackSize
	}
	// 6. Results.
	if v.Type != ir.Void && fb.nuses[v.ID] > 0 {
		if v.Type.IsFloat() {
			fb.copy(fb.def(v), rXMM0)
		} else {
			fb.copy(fb.def(v), rRAX)
		}
	}
	if sig.RetStruct {
		n := 1
		if sig.RetSize > 8 {
			n = 2
		}
		ni, nf := 0, 0
		gp := []vreg{rRAX, rRDX}
		for j := 0; j < n; j++ {
			var r vreg
			c := clsGPR
			if sig.RetClasses[j] == ir.ClassSSE {
				r = xmmReg(nf)
				nf++
				c = clsXMM
			} else {
				r = gp[ni]
				ni++
			}
			t := fb.mf.newVreg(c)
			fb.copy(t, r)
			fb.storeEightbyte(memBase(bufReg, 0), sig.RetSize, j, t, c)
		}
	}
	return nil
}

// lowerParams moves incoming arguments into virtual registers (in the
// prologue block).
func (fb *fnBuilder) lowerParams() error {
	if fb.ms.arm64 {
		return fb.a64LowerParams()
	}
	f := fb.f
	sig := f.Sig
	if sig == nil {
		sig = &ir.Sig{Params: f.Params, Ret: f.Ret}
	}
	if fb.win64() && (sig.CABI || f.ABI == ir.ABIC) {
		return fb.lowerParamsWin64()
	}
	paramVals := map[int64]*ir.Value{}
	for _, v := range f.Entry().Values {
		if v.Op == ir.OpParam {
			paramVals[v.AuxInt] = v
		}
	}
	types := append([]ir.Type{}, f.Params...)
	bufIdx := -1
	if sig.RetStruct && len(types) == len(sig.Params)+1 {
		bufIdx = len(types) - 1
		types = types[:bufIdx]
	}
	locs, _, _ := classify(types, sig.ArgInfo, sig.CABI || f.ABI == ir.ABIC)
	for i := range types {
		v := paramVals[int64(i)]
		l := locs[i]
		if i == 0 && sig.RetMem {
			r := fb.mf.newVreg(clsGPR)
			fb.copy(r, l.reg)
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
		switch l.kind {
		case aReg:
			fb.copy(d, l.reg)
		case aStack:
			sz := uint8(8)
			if v.Type.IsFloat() {
				sz = uint8(v.Type.Size())
			}
			fb.emit(&inst{op: mMov, sz: sz, a: regOp(d), b: frameOp(fInArg, l.off)})
		case aStructRegs:
			slot := fb.mf.newSlot(16, 8)
			for j := 0; j < l.n; j++ {
				if l.cls[j] == clsXMM {
					fb.emit(&inst{op: mMov, sz: 8, a: slotOp(slot, int64(8*j)), b: regOp(l.regs[j])})
				} else {
					fb.emit(&inst{op: mMov, sz: 8, a: slotOp(slot, int64(8*j)), b: regOp(l.regs[j])})
				}
			}
			fb.emit(&inst{op: mLea, sz: 8, a: regOp(d), b: slotOp(slot, 0)})
		case aStructMem:
			fb.emit(&inst{op: mLea, sz: 8, a: regOp(d), b: frameOp(fInArg, l.off)})
		}
	}
	if bufIdx >= 0 {
		fb.retBufSlot = fb.mf.newSlot(16, 8)
		if v := paramVals[int64(bufIdx)]; v != nil && fb.nuses[v.ID] > 0 {
			fb.emit(&inst{op: mLea, sz: 8, a: regOp(fb.def(v)), b: slotOp(fb.retBufSlot, 0)})
		}
	}
	return nil
}

func (fb *fnBuilder) lowerReturn(b *ir.Block) {
	f := fb.f
	sig := f.Sig
	if sig == nil {
		sig = &ir.Sig{Params: f.Params, Ret: f.Ret}
	}
	var uses []vreg
	if f.Ret != ir.Void && len(b.Controls) > 0 {
		c := b.Controls[0]
		if c.Type.IsFloat() {
			fb.valueInto(rXMM0, c)
			uses = append(uses, rXMM0)
		} else {
			if (sig.CABI || f.ABI == ir.ABIC) && c.Type.Size() < 4 && c.Op != ir.OpConst {
				fb.copy(rRAX, fb.extend32(c, c.Type != ir.I1))
			} else {
				fb.valueInto(rRAX, c)
			}
			uses = append(uses, rRAX)
		}
	}
	if fb.retBufSlot >= 0 && fb.win64() {
		// a struct of 1, 2, 4 or 8 bytes, in RAX
		t := fb.mf.newVreg(clsGPR)
		fb.loadBytes(t, slotOp(fb.retBufSlot, 0), sig.RetSize)
		fb.copy(rRAX, t)
		uses = append(uses, rRAX)
	} else if fb.retBufSlot >= 0 {
		n := 1
		if sig.RetSize > 8 {
			n = 2
		}
		ni, nf := 0, 0
		gp := []vreg{rRAX, rRDX}
		for j := 0; j < n; j++ {
			var r vreg
			if sig.RetClasses[j] == ir.ClassSSE {
				r = xmmReg(nf)
				nf++
			} else {
				r = gp[ni]
				ni++
			}
			fb.emit(&inst{op: mMov, sz: 8, a: regOp(r), b: slotOp(fb.retBufSlot, int64(8*j))})
			uses = append(uses, r)
		}
	}
	if fb.retMemArg != noReg {
		// sig.RetMem, or a Win64 struct result through a hidden pointer
		fb.copy(rRAX, fb.retMemArg)
		uses = append(uses, rRAX)
	}
	fb.cur.term = term{kind: tRet, uses: uses}
}

// ---------------------------------------------------------------------------
// Phi elimination

func (fb *fnBuilder) phiCopies() {
	type split struct {
		before *mblock
		blk    *mblock
	}
	var splits []split
	for _, b := range fb.order {
		var phis []*ir.Value
		for _, v := range b.Values {
			if v.Op == ir.OpPhi {
				phis = append(phis, v)
			}
		}
		if len(phis) == 0 {
			continue
		}
		mb := fb.mblk[b.ID]
		reachPreds := 0
		for _, p := range b.Preds {
			if fb.reach[p.ID] {
				reachPreds++
			}
		}
		occ := map[*ir.Block]int{}
		for k, p := range b.Preds {
			nth := occ[p]
			occ[p]++
			if !fb.reach[p.ID] {
				continue
			}
			mp := fb.mblk[p.ID]
			// edge index j in p.Succs: nth occurrence of b
			j := -1
			for s, cnt := 0, 0; s < len(p.Succs); s++ {
				if p.Succs[s] == b {
					if cnt == nth {
						j = s
						break
					}
					cnt++
				}
			}
			dsts := make([]vreg, len(phis))
			srcs := make([]*ir.Value, len(phis))
			for i, ph := range phis {
				dsts[i] = fb.def(ph)
				srcs[i] = ph.Args[k]
			}
			switch {
			case len(mp.term.succs) == 1:
				fb.cur = mp
				fb.parallelCopy(dsts, srcs)
			case reachPreds == 1:
				saved := mb.insts
				mb.insts = nil
				fb.cur = mb
				fb.parallelCopy(dsts, srcs)
				mb.insts = append(mb.insts, saved...)
			default:
				s := &mblock{name: fmt.Sprintf("split %s->%s", p, b)}
				s.term = term{kind: tJmp, succs: []*mblock{mb}}
				mp.term.succs[j] = s
				fb.cur = s
				fb.parallelCopy(dsts, srcs)
				splits = append(splits, split{mb, s})
			}
		}
	}
	if len(splits) == 0 {
		return
	}
	before := map[*mblock][]*mblock{}
	for _, s := range splits {
		before[s.before] = append(before[s.before], s.blk)
	}
	var nb []*mblock
	for _, b := range fb.mf.blocks {
		nb = append(nb, before[b]...)
		nb = append(nb, b)
	}
	for i, b := range nb {
		b.id = i
	}
	fb.mf.blocks = nb
}

// parallelCopy emits dsts[i] = srcs[i] for all i simultaneously.
func (fb *fnBuilder) parallelCopy(dsts []vreg, srcs []*ir.Value) {
	type move struct{ dst, src vreg }
	var moves []move
	var consts []int
	for i, s := range srcs {
		if s.Op == ir.OpConst || s.Op == ir.OpUndef {
			consts = append(consts, i)
			continue
		}
		r := fb.reg(s)
		if r != dsts[i] {
			moves = append(moves, move{dsts[i], r})
		}
	}
	for len(moves) > 0 {
		progress := false
		for i := 0; i < len(moves); i++ {
			m := moves[i]
			blocked := false
			for j, o := range moves {
				if j != i && o.src == m.dst {
					blocked = true
					break
				}
			}
			if !blocked {
				fb.copy(m.dst, m.src)
				moves = append(moves[:i], moves[i+1:]...)
				i--
				progress = true
			}
		}
		if !progress {
			// cycle: save the destination of the first move
			m := moves[0]
			t := fb.mf.newVreg(fb.mf.classOf(m.dst))
			fb.copy(t, m.dst)
			for j := range moves {
				if moves[j].src == m.dst {
					moves[j].src = t
				}
			}
		}
	}
	for _, i := range consts {
		fb.constInto(dsts[i], srcs[i])
	}
}
