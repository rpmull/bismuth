package backend

import (
	"errors"
	"fmt"
	"math/rand"
	"os"
	"strconv"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Random program differential testing: random functions with mixed-width
// arithmetic, conversions, selects, diamonds with phis, bounded loops,
// memory traffic and calls are compiled and executed, and their output is
// compared with the IR interpreter (the reference semantics). Programs the
// interpreter reports as undefined are skipped.

type gen struct {
	r     *rand.Rand
	f     *ir.Func
	b     *ir.Block
	pools map[ir.Type][]*ir.Value
	mem   *ir.Value // alloca of 64 bytes
	depth int
	n     int
}

var genInts = []ir.Type{ir.I8, ir.I16, ir.I32, ir.I64}

func (g *gen) pick(t ir.Type) *ir.Value {
	p := g.pools[t]
	if len(p) == 0 || g.r.Intn(8) == 0 {
		switch t {
		case ir.F32, ir.F64:
			return cf(g.b, t, []float64{0, 1, -2.5, 0.125, 1e6, -3e-3}[g.r.Intn(6)])
		case ir.I1:
			return ci(g.b, t, int64(g.r.Intn(2)))
		}
		return ci(g.b, t, []int64{0, 1, -1, 2, 3, 7, 100, -128, 255, 1 << 20, 0x12345678, -0x7fffffff}[g.r.Intn(12)])
	}
	// prefer recent values
	i := len(p) - 1 - g.r.Intn(min(len(p), 6))
	if g.r.Intn(3) == 0 {
		i = g.r.Intn(len(p))
	}
	return p[i]
}

func (g *gen) add(v *ir.Value) *ir.Value {
	g.pools[v.Type] = append(g.pools[v.Type], v)
	g.n++
	return v
}

func (g *gen) randInt() ir.Type { return genInts[g.r.Intn(len(genInts))] }

func (g *gen) inst() {
	b := g.b
	switch k := g.r.Intn(20); {
	case k < 6: // int binop
		t := g.randInt()
		x, y := g.pick(t), g.pick(t)
		ops := []ir.Op{ir.OpAdd, ir.OpSub, ir.OpMul, ir.OpAnd, ir.OpOr, ir.OpXor, ir.OpShl, ir.OpLShr, ir.OpAShr, ir.OpUDiv, ir.OpURem, ir.OpSDiv, ir.OpSRem}
		o := ops[g.r.Intn(len(ops))]
		switch o {
		case ir.OpUDiv, ir.OpURem:
			y = op(b, ir.OpOr, t, y, ci(b, t, 1))
		case ir.OpSDiv, ir.OpSRem:
			y = op(b, ir.OpAdd, t, op(b, ir.OpAnd, t, y, ci(b, t, 63)), ci(b, t, 1))
		}
		g.add(op(b, o, t, x, y))
	case k < 7:
		t := g.randInt()
		g.add(op(b, []ir.Op{ir.OpNeg, ir.OpNot}[g.r.Intn(2)], t, g.pick(t)))
	case k < 9: // compare + select
		t := g.randInt()
		c := icmp(b, intPreds[g.r.Intn(len(intPreds))], g.pick(t), g.pick(t))
		if g.r.Intn(4) == 0 {
			g.add(c)
		}
		rt := g.randInt()
		g.add(op(b, ir.OpSelect, rt, c, g.pick(rt), g.pick(rt)))
	case k < 11: // int conversions
		from, to := g.randInt(), g.randInt()
		switch {
		case from.Size() < to.Size():
			g.add(op(b, []ir.Op{ir.OpSExt, ir.OpZExt}[g.r.Intn(2)], to, g.pick(from)))
		case from.Size() > to.Size():
			g.add(op(b, ir.OpTrunc, to, g.pick(from)))
		default:
			if c := g.pools[ir.I1]; len(c) > 0 {
				g.add(op(b, ir.OpZExt, to, c[g.r.Intn(len(c))]))
			}
		}
	case k < 13: // float ops
		ft := []ir.Type{ir.F32, ir.F64}[g.r.Intn(2)]
		if g.r.Intn(3) == 0 {
			it := g.randInt()
			cv := []ir.Op{ir.OpSIToFP, ir.OpUIToFP}[g.r.Intn(2)]
			g.add(op(b, cv, ft, g.pick(it)))
			return
		}
		x, y := g.pick(ft), g.pick(ft)
		switch g.r.Intn(9) {
		case 0, 1:
			g.add(op(b, ir.OpFAdd, ft, x, y))
		case 2:
			g.add(op(b, ir.OpFSub, ft, x, y))
		case 3:
			g.add(op(b, ir.OpFMul, ft, x, y))
		case 4:
			g.add(op(b, ir.OpFDiv, ft, x, y))
		case 5:
			g.add(op(b, []ir.Op{ir.OpFMin, ir.OpFMax}[g.r.Intn(2)], ft, x, y))
		case 6:
			g.add(op(b, ir.OpFSqrt, ft, op(b, ir.OpFAbs, ft, x)))
		case 7:
			g.add(op(b, ir.OpFNeg, ft, x))
		case 8:
			other := ir.F64
			if ft == ir.F64 {
				other = ir.F32
				g.add(op(b, ir.OpFPTrunc, other, x))
			} else {
				g.add(op(b, ir.OpFPExt, other, x))
			}
		}
	case k < 14: // float -> int via clamping (defined conversion)
		ft := []ir.Type{ir.F32, ir.F64}[g.r.Intn(2)]
		x := g.pick(ft)
		cl := op(b, ir.OpFMax, ft, op(b, ir.OpFMin, ft, x, cf(b, ft, 1e9)), cf(b, ft, -1e9))
		g.add(op(b, ir.OpFPToSI, ir.I64, cl))
		if g.r.Intn(2) == 0 {
			c := fcmp(b, []ir.Pred{ir.PredFLT, ir.PredFEQ, ir.PredFNE, ir.PredFGE, ir.PredFUNO}[g.r.Intn(5)], x, g.pick(ft))
			g.add(op(b, ir.OpSelect, ir.I64, c, g.pick(ir.I64), g.pick(ir.I64)))
		}
	case k < 16: // memory
		t := g.randInt()
		idx := op(b, ir.OpShl, ir.I64, op(b, ir.OpAnd, ir.I64, g.pick(ir.I64), ci(b, ir.I64, 7)), ci(b, ir.I64, 3))
		p := op(b, ir.OpPtrAdd, ir.Ptr, g.mem, idx)
		if g.r.Intn(2) == 0 {
			op(b, ir.OpStore, ir.Void, p, g.pick(t))
		} else {
			g.add(op(b, ir.OpLoad, t, p))
		}
		if g.r.Intn(6) == 0 {
			op(b, ir.OpMemmove, ir.Void, op(b, ir.OpPtrAdd, ir.Ptr, g.mem, ci(b, ir.I64, int64(g.r.Intn(8)))), g.mem, ci(b, ir.I64, int64(g.r.Intn(40))))
		}
	case k < 17: // call
		g.add(call(b, "helper", &ir.Sig{Params: []ir.Type{ir.I64, ir.F64, ir.I32}, Ret: ir.I64}, g.pick(ir.I64), g.pick(ir.F64), g.pick(ir.I32)))
	default: // control flow
		if g.depth < 3 {
			if g.r.Intn(2) == 0 {
				g.diamond()
			} else {
				g.loop()
			}
		}
	}
}

func (g *gen) snapshot() map[ir.Type][]*ir.Value {
	s := map[ir.Type][]*ir.Value{}
	for t, p := range g.pools {
		s[t] = append([]*ir.Value{}, p...)
	}
	return s
}

func (g *gen) region(n int) {
	for i := 0; i < n; i++ {
		g.inst()
	}
}

func (g *gen) diamond() {
	g.depth++
	defer func() { g.depth-- }()
	f := g.f
	saved := g.snapshot()
	c := icmp(g.b, intPreds[g.r.Intn(len(intPreds))], g.pick(ir.I64), g.pick(ir.I64))
	th, el, join := f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockPlain)
	br(g.b, c, th, el)
	types := []ir.Type{ir.I64, ir.I32, ir.F64, ir.I8}
	var tv, ev []*ir.Value
	g.b = th
	g.region(1 + g.r.Intn(4))
	for _, t := range types {
		tv = append(tv, g.pick(t))
	}
	thEnd := g.b
	g.pools = saved
	saved = g.snapshot()
	g.b = el
	if g.r.Intn(3) > 0 {
		g.region(1 + g.r.Intn(4))
	}
	for _, t := range types {
		ev = append(ev, g.pick(t))
	}
	elEnd := g.b
	g.pools = saved
	jump(thEnd, join)
	jump(elEnd, join)
	g.b = join
	for i, t := range types {
		g.add(phi(join, t, tv[i], ev[i]))
	}
}

func (g *gen) loop() {
	g.depth++
	defer func() { g.depth-- }()
	f := g.f
	pre := g.b
	saved := g.snapshot()
	trip := int64(1 + g.r.Intn(5))
	h, body, exit := f.NewBlock(ir.BlockIf), f.NewBlock(ir.BlockPlain), f.NewBlock(ir.BlockPlain)
	types := []ir.Type{ir.I64, ir.I32, ir.F64}
	var inits []*ir.Value
	for _, t := range types {
		inits = append(inits, g.pick(t))
	}
	zero := ci(pre, ir.I64, 0)
	jump(pre, h)
	i := phi(h, ir.I64, zero)
	var acc []*ir.Value
	for k, t := range types {
		acc = append(acc, phi(h, t, inits[k]))
	}
	br(h, icmp(h, ir.PredSLT, i, ci(h, ir.I64, trip)), body, exit)
	g.b = body
	g.add(i)
	for _, a := range acc {
		g.add(a)
	}
	g.region(1 + g.r.Intn(5))
	var next []*ir.Value
	for _, t := range types {
		next = append(next, g.pick(t))
	}
	i.AddArg(op(g.b, ir.OpAdd, ir.I64, i, ci(g.b, ir.I64, 1)))
	for k, a := range acc {
		a.AddArg(next[k])
	}
	jump(g.b, h)
	g.pools = saved
	g.b = exit
	for _, a := range acc {
		g.add(a)
	}
}

func genProgram(seed int64) *ir.Module {
	r := rand.New(rand.NewSource(seed))
	m := newMod()
	// helper(x i64, y f64, z i32) i64 = x*3 + fptosi(clamp(y)) - z
	h := m.NewFunc("helper", []ir.Type{ir.I64, ir.F64, ir.I32}, ir.I64)
	{
		b := h.Entry()
		cl := op(b, ir.OpFMax, ir.F64, op(b, ir.OpFMin, ir.F64, h.ParamValues[1], cf(b, ir.F64, 1e6)), cf(b, ir.F64, -1e6))
		x := op(b, ir.OpAdd, ir.I64, op(b, ir.OpMul, ir.I64, h.ParamValues[0], ci(b, ir.I64, 3)), op(b, ir.OpFPToSI, ir.I64, cl))
		ret(b, op(b, ir.OpSub, ir.I64, x, op(b, ir.OpSExt, ir.I64, h.ParamValues[2])))
	}
	params := []ir.Type{ir.I64, ir.I64, ir.I32, ir.F64, ir.I8}
	f := m.NewFunc("f", params, ir.I64)
	g := &gen{r: r, f: f, b: f.Entry(), pools: map[ir.Type][]*ir.Value{}}
	g.mem = alloca(f.Entry(), 64, 8)
	op(g.b, ir.OpMemset, ir.Void, g.mem, ci(g.b, ir.I8, 0), ci(g.b, ir.I64, 64))
	for _, p := range f.ParamValues {
		g.add(p)
	}
	g.region(10 + r.Intn(30))
	// combine a sample of values into the result
	res := ci(g.b, ir.I64, 0)
	for _, t := range append(genInts, ir.I1) {
		for _, v := range g.pools[t] {
			if r.Intn(2) == 0 {
				continue
			}
			x := v
			if t != ir.I64 {
				x = op(g.b, ir.OpZExt, ir.I64, v)
			}
			res = op(g.b, ir.OpAdd, ir.I64, op(g.b, ir.OpMul, ir.I64, res, ci(g.b, ir.I64, 31)), x)
		}
	}
	for _, v := range g.pools[ir.F64] {
		cl := op(g.b, ir.OpFMax, ir.F64, op(g.b, ir.OpFMin, ir.F64, v, cf(g.b, ir.F64, 1e12)), cf(g.b, ir.F64, -1e12))
		res = op(g.b, ir.OpXor, ir.I64, res, op(g.b, ir.OpFPToSI, ir.I64, cl))
	}
	ret(g.b, res)

	_, mb := m.cmain()
	sig := &ir.Sig{Params: params, Ret: ir.I64}
	for k := 0; k < 4; k++ {
		args := []*ir.Value{
			ci(mb, ir.I64, r.Int63()-r.Int63()),
			ci(mb, ir.I64, int64(r.Intn(200)-100)),
			ci(mb, ir.I32, int64(r.Int31())),
			cf(mb, ir.F64, (r.Float64()-0.5)*1000),
			ci(mb, ir.I8, int64(r.Intn(256))),
		}
		m.callPrintf(mb, "%lx\n", call(mb, "f", sig, args...))
	}
	ret(mb, ci(mb, ir.I32, 0))
	return m.Module
}

func TestRandomPrograms(t *testing.T) {
	n := 300
	if testing.Short() {
		n = 60
	}
	if s := os.Getenv("BIC_FUZZ_N"); s != "" {
		n, _ = strconv.Atoi(s)
	}
	ran, skipped := 0, 0
	for seed := int64(1); seed <= int64(n); seed++ {
		m := genProgram(seed)
		if err := m.Verify(); err != nil {
			t.Fatalf("seed %d: generator produced invalid IR: %v", seed, err)
		}
		_, want, err := m.Interp("main", 0, 0)
		if err != nil {
			var trap *ir.Trap
			if errors.As(err, &trap) || errors.Is(err, ir.ErrUndefResult) {
				skipped++
				continue
			}
			t.Fatalf("seed %d: interpreter: %v", seed, err)
		}
		got, code := run(t, m)
		if got != want || code != 0 {
			t.Fatalf("seed %d: got %q (exit %d), want %q\n%s", seed, got, code, want, m.String())
		}
		ran++
	}
	t.Logf("%d random programs matched the interpreter (%d skipped as undefined)", ran, skipped)
	if ran < n/2 {
		t.Fatalf("too many skipped programs: %d", skipped)
	}
	_ = fmt.Sprint
}
