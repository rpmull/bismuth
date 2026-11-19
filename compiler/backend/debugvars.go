package backend

// Variable locations for debug information.
//
// Lowering records each source variable (ir.Func.Vars) and, as mem2reg
// promotes it, the SSA values it is assigned (ir.Func.DbgVals). After
// instruction selection, trackVars finds the virtual register of each such
// value and the instructions that define it. The register allocator then
// says where each register lives: a physical register, or a spill slot of
// its own. From that a forward dataflow over the final machine code gives,
// at each instruction, which value each variable holds and whether its
// home still has it (a register is lost when another instruction writes
// it). The emitter walks the same instructions, opening and closing
// location ranges where that changes. Variables that stay in a stack slot
// are found there for the whole function.

import (
	"git.philab.io/ryan/bismuth/compiler/dbg"
	"git.philab.io/ryan/bismuth/compiler/ir"
)

type trVar struct {
	dv   *ir.DbgVar
	slot int // the variable's own stack slot, or -1
}

type trVal struct {
	v     int32 // variable index
	val   *ir.Value
	r     vreg // its register (noReg for a constant)
	konst bool
	// home, after allocation
	ok   bool
	loc  dbg.Loc
	preg vreg // physical register holding it, or noReg (stack slot, constant)
}

// varTracker follows the variables of one function.
type varTracker struct {
	vars []trVar
	vals []trVal
	// before allocation: the values whose definition an instruction
	// completes, and each block's instructions
	defAfter map[*inst][]int32
	preOrder map[*mblock][]*inst
	phiAt    map[*mblock][]int32
	initial  []int32 // per variable: a constant value in effect from the start, or -1
	// allocation results (filled by the register allocator)
	colors []int32
	spill  map[vreg]int
	// after allocation
	mf      *mfunc
	before  map[*inst][]int32
	atEnd   map[*mblock][]int32
	blockIn map[*mblock][]int32
	// emission
	cur    []int32 // per variable: the value it holds (index into vals) or -1
	open   []openRange
	ranges [][]varRange
	mark   func() int
	here   int // label at the current position, or -1
	prev   *inst
}

type openRange struct {
	on    bool
	start int
	val   int32
}

type varRange struct {
	start, end int // labels
	val        int32
}

// trackVars prepares variable tracking for fb's function (nil when it has
// no variables). It runs after instruction selection, before allocation.
func (fb *fnBuilder) trackVars() *varTracker {
	f := fb.f
	if len(f.Vars) == 0 {
		return nil
	}
	live := map[*ir.Value]bool{}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			live[v] = true
		}
	}
	t := &varTracker{defAfter: map[*inst][]int32{}, preOrder: map[*mblock][]*inst{}, phiAt: map[*mblock][]int32{},
		spill: map[vreg]int{}}
	for _, dv := range f.Vars {
		tv := trVar{dv: dv, slot: -1}
		if dv.Slot != nil && live[dv.Slot] && dv.Slot.ID < len(fb.allocas) && fb.allocas[dv.Slot.ID] >= 0 {
			tv.slot = fb.allocas[dv.Slot.ID]
		}
		t.vars = append(t.vars, tv)
		t.initial = append(t.initial, -1)
	}
	byReg := map[vreg][]int32{}
	for _, d := range f.DbgVals {
		v := d.V
		// a constant is known even where the optimizer folded it away
		if v == nil || !live[v] && v.Op != ir.OpConst || int(d.Var) >= len(t.vars) || v.Op == ir.OpUndef {
			continue
		}
		i := int32(len(t.vals))
		switch {
		case v.Op == ir.OpConst:
			t.vals = append(t.vals, trVal{v: d.Var, val: v, r: noReg, konst: true})
			if t.initial[d.Var] < 0 {
				t.initial[d.Var] = i
			}
		case v.ID < len(fb.vregOf) && fb.vregOf[v.ID] != noReg:
			r := fb.vregOf[v.ID]
			t.vals = append(t.vals, trVal{v: d.Var, val: v, r: r})
			byReg[r] = append(byReg[r], i)
			if v.Op == ir.OpPhi && v.Block != nil && fb.mblk[v.Block.ID] != nil {
				mb := fb.mblk[v.Block.ID]
				t.phiAt[mb] = append(t.phiAt[mb], i)
			}
		}
	}
	for _, b := range fb.mf.blocks {
		t.preOrder[b] = append([]*inst(nil), b.insts...)
		for _, in := range b.insts {
			in.visitRegs(func(r *vreg, role int) {
				if role&roleDef != 0 {
					t.defAfter[in] = append(t.defAfter[in], byReg[*r]...)
				}
			})
		}
	}
	return t
}

// allocated records the register allocator's final colors.
func (t *varTracker) allocated(colors []int32) {
	t.colors = append([]int32(nil), colors...)
}

// resolve computes the homes of the values once registers are assigned,
// moves each definition event onto the next instruction that survived
// allocation, and runs the dataflow.
func (t *varTracker) resolve(mf *mfunc) {
	t.mf = mf
	sp := int(mf.sp)
	for i := range t.vals {
		tv := &t.vals[i]
		tv.preg = noReg
		size := int64(8)
		if dt := t.vars[tv.v].dv.Type; dt != nil && dt.Size > 0 && dt.Size <= 8 {
			size = dt.Size
		}
		switch {
		case tv.konst:
			tv.ok = !t.vars[tv.v].dv.Ref
			tv.loc = dbg.Loc{Kind: dbg.LocConst, Const: int64(ir.ConstBits(tv.val)), Size: size}
		default:
			if slot, ok := t.spill[tv.r]; ok {
				tv.ok = true
				tv.loc = dbg.Loc{Kind: dbg.LocMem, Reg: sp, Off: mf.slots[slot].off}
				if t.vars[tv.v].dv.Ref {
					tv.loc.Kind = dbg.LocDeref
				}
			} else if int(tv.r) < len(t.colors) && t.colors[tv.r] >= 0 {
				tv.ok = true
				tv.preg = vreg(t.colors[tv.r])
				tv.loc = dbg.Loc{Kind: dbg.LocReg, Reg: int(tv.preg)}
				if t.vars[tv.v].dv.Ref {
					tv.loc = dbg.Loc{Kind: dbg.LocMem, Reg: int(tv.preg)}
				}
			}
		}
	}
	// definition events: before the next surviving instruction
	t.before = map[*inst][]int32{}
	t.atEnd = map[*mblock][]int32{}
	for _, b := range mf.blocks {
		kept := map[*inst]bool{}
		for _, in := range b.insts {
			kept[in] = true
		}
		var pending []int32
		for _, in := range t.preOrder[b] {
			if kept[in] {
				if len(pending) > 0 {
					t.before[in] = pending
				}
				pending = nil
			}
			pending = append(pending, t.defAfter[in]...)
		}
		t.atEnd[b] = pending
	}
	t.preOrder, t.defAfter = nil, nil
	// dataflow: the value each variable holds at block entry
	n := len(t.vars)
	const top = -2
	t.blockIn = map[*mblock][]int32{}
	out := map[*mblock][]int32{}
	for _, b := range mf.blocks {
		in := make([]int32, n)
		for i := range in {
			in[i] = top
		}
		t.blockIn[b] = in
	}
	copy(t.blockIn[mf.blocks[0]], t.initial)
	for changed, rounds := true, 0; changed && rounds < 50; rounds++ {
		changed = false
		for bi, b := range mf.blocks {
			in := t.blockIn[b]
			if bi > 0 {
				for v := 0; v < n; v++ {
					m := int32(top)
					for _, p := range b.preds {
						o := out[p]
						if o == nil || o[v] == top {
							continue
						}
						switch {
						case m == top:
							m = o[v]
						case m != o[v]:
							m = -1
						}
					}
					in[v] = m
				}
				for _, i := range t.phiAt[b] {
					if t.vals[i].ok {
						in[t.vals[i].v] = i
					}
				}
			}
			st := append([]int32(nil), in...)
			for _, x := range b.insts {
				t.apply(st, t.before[x])
				t.kill(st, x)
			}
			t.apply(st, t.atEnd[b])
			b.term.visitRegs(func(r *vreg, role int) {
				if role&roleDef != 0 {
					t.killReg(st, *r)
				}
			})
			if o := out[b]; o == nil || !eqState(o, st) {
				out[b] = st
				changed = true
			}
		}
	}
	t.cur = make([]int32, n)
	for i := range t.cur {
		t.cur[i] = -1
	}
	t.open = make([]openRange, n)
	t.ranges = make([][]varRange, n)
}

func eqState(a, b []int32) bool {
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func (t *varTracker) apply(st []int32, ev []int32) {
	for _, i := range ev {
		if t.vals[i].ok {
			st[t.vals[i].v] = i
		} else {
			st[t.vals[i].v] = -1
		}
	}
}

// kill drops the values whose register x overwrites.
func (t *varTracker) kill(st []int32, x *inst) {
	x.visitRegs(func(r *vreg, role int) {
		if role&roleDef != 0 {
			t.killReg(st, *r)
		}
	})
}

func (t *varTracker) killReg(st []int32, r vreg) {
	for v, i := range st {
		if i >= 0 && t.vals[i].preg == r {
			st[v] = -1
		}
	}
}

// Emission hooks (all nil-safe on fnDebug).

func (d *fnDebug) block(b *mblock) {
	if d == nil || d.vars == nil {
		return
	}
	t := d.vars
	t.here, t.prev = -1, nil
	in := t.blockIn[b]
	st := make([]int32, len(in))
	for i, v := range in {
		if v < 0 {
			v = -1
		}
		st[i] = v
	}
	t.set(st)
}

func (d *fnDebug) inst(x *inst) {
	if d == nil || d.vars == nil {
		return
	}
	t := d.vars
	t.here = -1
	st := append([]int32(nil), t.cur...)
	if t.prev != nil {
		t.kill(st, t.prev)
	}
	t.apply(st, t.before[x])
	t.set(st)
	t.prev = x
}

func (d *fnDebug) endBlock(b *mblock) {
	if d == nil || d.vars == nil {
		return
	}
	t := d.vars
	t.here = -1
	st := append([]int32(nil), t.cur...)
	if t.prev != nil {
		t.kill(st, t.prev)
	}
	t.apply(st, t.atEnd[b])
	t.set(st)
	t.prev = nil
}

// set moves to state st at the current code position.
func (t *varTracker) set(st []int32) {
	for v, i := range st {
		if t.cur[v] == i {
			continue
		}
		o := &t.open[v]
		if o.on {
			t.ranges[v] = append(t.ranges[v], varRange{o.start, t.label(), o.val})
			o.on = false
		}
		if i >= 0 {
			*o = openRange{on: true, start: t.label(), val: i}
		}
		t.cur[v] = i
	}
}

func (t *varTracker) label() int {
	if t.here < 0 {
		t.here = t.mark()
	}
	return t.here
}

// end closes the ranges still open at the end of the function's code.
func (t *varTracker) end(endLabel int) {
	for v := range t.open {
		if o := &t.open[v]; o.on {
			t.ranges[v] = append(t.ranges[v], varRange{o.start, endLabel, o.val})
			o.on = false
		}
	}
}

// finish returns the variables with their locations over code offsets.
func (t *varTracker) finish(offset func(int) int, file func(int32) int) []dbg.Var {
	var out []dbg.Var
	for v, tv := range t.vars {
		dv := tv.dv
		x := dbg.Var{Name: dv.Name, Type: dv.Type, File: file(dv.Pos.File), Line: int(dv.Pos.Line), Param: dv.Param}
		if tv.slot >= 0 {
			x.Locs = []dbg.Loc{{Kind: dbg.LocMem, Reg: int(t.mf.sp), Off: t.mf.slots[tv.slot].off}}
			out = append(out, x)
			continue
		}
		for _, r := range t.ranges[v] {
			lo, hi := uint64(offset(r.start)), uint64(offset(r.end))
			if hi <= lo {
				continue
			}
			l := t.vals[r.val].loc
			l.Lo, l.Hi = lo, hi
			if n := len(x.Locs); n > 0 && x.Locs[n-1].Hi == lo && sameLoc(x.Locs[n-1], l) {
				x.Locs[n-1].Hi = hi
				continue
			}
			x.Locs = append(x.Locs, l)
		}
		out = append(out, x)
	}
	return out
}

func sameLoc(a, b dbg.Loc) bool {
	return a.Kind == b.Kind && a.Reg == b.Reg && a.Off == b.Off && a.Const == b.Const && a.Size == b.Size
}
