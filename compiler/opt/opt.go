// Package opt is Bismuth's IR optimizer.
//
// Optimize(m, level) runs a pipeline selected by level:
//
//	0: nothing
//	1: per function, twice: simplifycfg, SROA, mem2reg, instcombine, SCCP,
//	   GVN (CSE + load forwarding + pure calls), instcombine, DSE,
//	   simplifycfg, DCE; then likely-hints, const placement, block layout.
//	2: globalopt; the level-1 cleanup on every function; bottom-up inlining
//	   (cost model, InlineHint/NoInline, no recursion into an SCC, panic
//	   paths nearly free) with cleanup of each caller; then per function,
//	   iterated to a fixed point (max 2 rounds): simplifycfg (incl. jump
//	   threading), SROA, mem2reg, instcombine, SCCP, devirtualization (+
//	   inlining of the new direct calls), GVN, instcombine, DSE, call-slot
//	   (sret copy) elision, simplifycfg, switch formation, loop-simplify,
//	   LICM, GVN, BCE, simplifycfg, full unrolling (+SCCP, simplifycfg),
//	   loop rotation, LICM, scalar promotion, strength reduction,
//	   instcombine, GVN, if-conversion, simplifycfg, DCE; global DCE;
//	   tail-recursion elimination (incl. accumulators), recursive
//	   self-inlining (depth 2) and one more round; likely hints, const
//	   placement, block layout.
//	s: (Ctx.Size, bic -Os) as 2 with small inlining budgets (callees of
//	   about 6 instructions, 12 with InlineHint; single-caller functions as
//	   at 2), full unrolling only up to 4 iterations and 16 instructions,
//	   and no recursive self-inlining.
//	3: as 2 with a much larger inlining budget, two inline rounds, a larger
//	   full-unrolling budget, recursive self-inlining depth 4 and up to 3
//	   rounds of the main pipeline.
//
// Level 2 fully unrolls loops with a constant trip count of at most 8 when
// the unrolled body stays under ~64 instructions (level 3: 16 / 320).
//
// Type-based alias analysis is opt-in (Ctx.TypeBasedAlias, see there):
//
//	opt.OptimizeWith(&opt.Ctx{M: m, TypeBasedAlias: true, Punning: pun}, level)
//
// Every pass keeps the IR valid (ir.Func.Verify) and preserves the
// semantics defined by the IR interpreter (ir.Interpreter); the test suite
// checks this with unit tests, real frontend programs and differential
// fuzzing. Individual passes are exported (see Passes / RunPass).
//
// Output invariants the backend may rely on: no Copy values, no
// unreachable blocks, Block.Likely set only on If blocks, constants placed
// right before their first use in each using block (or at the end of the
// predecessor for phi uses), blocks ordered entry-first in a fallthrough
// friendly order with cold blocks last. Undef values may appear as
// operands (any register/value will do).
package opt

import (
	"fmt"
	"os"
	"runtime/debug"
	"sort"
	"time"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Ctx carries module-level information shared by passes.
type Ctx struct {
	M     *ir.Module
	Level int
	// Size optimizes for code size (-Os): the level-2 pipeline with small
	// inlining budgets, no recursive self-inlining and almost no unrolling.
	Size bool
	// Verify runs Func.Verify after every pass and panics on failure
	// (tests turn this on).
	Verify bool
	// Trace, if set, receives the name of each pass that changed a function.
	Trace func(pass string, f *ir.Func)
	// TypeBasedAlias enables type-class alias analysis: a plain typed load
	// and store whose IR types are in different classes (pointer / integer
	// / float) and whose addresses are not provably the same object are
	// assumed not to alias. This is only sound if the frontend guarantees
	// that no memory (heap, globals or stack slots) is ever read with a
	// type class different from the one it was last stored with, except
	// through Memcpy/Memmove/Memset or inside functions listed in Punning.
	TypeBasedAlias bool
	// Punning names functions that reinterpret memory across type classes
	// (mem.cast, byte views, packed/byte-swapped access through pointers).
	// The optimizer adds functions it inlines punning code into, and
	// functions where its own transformations write memory with untyped
	// integer chunks.
	Punning map[string]bool

	funcs map[string]*ir.Func
	attrs map[string]*FuncAttrs
	nocap map[string][]bool // per defined function: parameter k is nocapture
	// sccSize: the number of functions in each call-graph cycle, by the
	// index the inliner gives the cycle
	sccSize map[int]int

	// the pass running and the function it runs on, for a panic's report
	curPass string
	curFunc *ir.Func
}

// FuncAttrs are inferred function properties.
type FuncAttrs struct {
	NoWrite   bool // never writes memory visible to the caller
	NoRead    bool // never reads memory visible to the caller
	NoIO      bool // no external side effects (I/O, process exit, unknown externs)
	NoReturn  bool // never returns
	Terminate bool // always returns (no loops, no recursion, no unknown calls)
}

// NewCtx creates a context for m.
func NewCtx(m *ir.Module, level int) *Ctx {
	c := &Ctx{M: m, Level: level}
	c.Refresh()
	return c
}

// Refresh recomputes the function table (after functions were added or
// removed).
func (c *Ctx) Refresh() {
	c.funcs = map[string]*ir.Func{}
	if c.M == nil {
		return
	}
	for _, f := range c.M.Funcs {
		c.funcs[f.Name] = f
	}
}

// Func looks up a function by name.
func (c *Ctx) Func(name string) *ir.Func {
	if c == nil {
		return nil
	}
	return c.funcs[name]
}

// Removable reports whether a call to name can be deleted when unused,
// merged with an identical call or speculated: no writes, no I/O, and it
// always returns.
func (c *Ctx) Removable(name string) bool {
	a := c.Attrs(name)
	return a != nil && a.NoWrite && a.NoIO && a.Terminate && !a.NoReturn
}

// Attrs returns inferred attributes of a callee (nil if unknown).
func (c *Ctx) Attrs(name string) *FuncAttrs {
	if c == nil || c.attrs == nil {
		return nil
	}
	return c.attrs[name]
}

// IsNoReturn reports whether the named function never returns.
func (c *Ctx) IsNoReturn(name string) bool {
	if f := c.Func(name); f != nil && f.NoReturn {
		return true
	}
	if a := c.Attrs(name); a != nil && a.NoReturn {
		return true
	}
	return false
}

// markPunning records that f may reinterpret memory across type classes.
func (c *Ctx) markPunning(f *ir.Func) {
	if c == nil || !c.TypeBasedAlias {
		return
	}
	if c.Punning == nil {
		c.Punning = map[string]bool{}
	}
	c.Punning[f.Name] = true
}

// sroa runs SROA and records punning it introduces.
func (c *Ctx) sroa(f *ir.Func) bool {
	pun := false
	ch := sroa(f, &pun, c != nil && c.TypeBasedAlias && !c.Punning[f.Name])
	if pun {
		c.markPunning(f)
	}
	return ch
}

// FuncPass is a function-level pass. It reports whether it changed f.
type FuncPass func(c *Ctx, f *ir.Func) bool

// Passes lists the function passes by name (for tests and tools).
var Passes = map[string]FuncPass{
	"copyelim":     func(c *Ctx, f *ir.Func) bool { return CopyElim(f) },
	"dce":          func(c *Ctx, f *ir.Func) bool { return DCE(f) },
	"simplifycfg":  SimplifyCFG,
	"mem2reg":      func(c *Ctx, f *ir.Func) bool { return Mem2Reg(f) },
	"sroa":         func(c *Ctx, f *ir.Func) bool { return c.sroa(f) },
	"sccp":         func(c *Ctx, f *ir.Func) bool { return SCCP(f) },
	"instcombine":  InstCombine,
	"gvn":          GVN,
	"dse":          DSE,
	"licm":         LICM,
	"bce":          BCE,
	"rotate":       LoopRotate,
	"unroll":       Unroll,
	"tailrec":      TailRec,
	"callslot":     CallSlot,
	"promote":      Promote,
	"devirt":       Devirt,
	"likely":       LikelyHints,
	"placeconsts":  func(c *Ctx, f *ir.Func) bool { return PlaceConsts(f) },
	"ifconvert":    IfConvert,
	"loopsimplify": func(c *Ctx, f *ir.Func) bool { return LoopSimplify(f) },
	"strength":     StrengthReduce,
	"switchform":   FormSwitches,
	"layout":       Layout,
	"deadloops":    DeleteDeadLoops,
	"indvars":      IndVarExits,
}

// RunPass runs the named function pass over every defined function of m.
func RunPass(m *ir.Module, name string) (bool, error) {
	p, ok := Passes[name]
	if !ok {
		switch name {
		case "inline":
			c := NewCtx(m, 2)
			return Inline(c), m.Verify()
		case "globaldce":
			return GlobalDCE(NewCtx(m, 2)), m.Verify()
		}
		return false, fmt.Errorf("unknown pass %q", name)
	}
	c := NewCtx(m, 2)
	c.ComputeAttrs()
	changed := false
	for _, f := range m.Funcs {
		if f.Linkage == ir.LinkImport || len(f.Blocks) == 0 {
			continue
		}
		if p(c, f) {
			changed = true
		}
		if err := f.Verify(); err != nil {
			return changed, fmt.Errorf("after %s: %v", name, err)
		}
	}
	return changed, nil
}

func defined(f *ir.Func) bool { return f.Linkage != ir.LinkImport && len(f.Blocks) > 0 }

// run applies a pass and handles verification / tracing.
func (c *Ctx) run(name string, p FuncPass, f *ir.Func) bool {
	if passTimes != nil {
		start := time.Now()
		defer func() { passTimes[name] += time.Since(start) }()
	}
	c.curPass, c.curFunc = name, f
	ch := p(c, f)
	c.curPass, c.curFunc = "", nil
	if c.Trace != nil {
		if !ch {
			name += "(unchanged)"
		}
		c.Trace(name, f)
	}
	if c.Verify {
		if err := f.Verify(); err != nil {
			panic(fmt.Sprintf("opt: invalid IR after %s: %v\n%s", name, err, f))
		}
	}
	return ch
}

// passTimes, with BIC_PASSTIME set in the environment, collects the time
// each function pass takes over a whole optimization, for finding what
// makes compiles slow; it is printed to stderr at the end.
var passTimes map[string]time.Duration

// timed runs a module pass, adding its time to passTimes.
func (c *Ctx) timed(name string, f func()) {
	c.curPass, c.curFunc = name, nil
	defer func() { c.curPass = "" }()
	if passTimes == nil {
		f()
		return
	}
	start := time.Now()
	f()
	passTimes[name] += time.Since(start)
}

func reportPassTimes(total time.Duration) {
	var names []string
	for n := range passTimes {
		names = append(names, n)
	}
	sort.Slice(names, func(i, j int) bool { return passTimes[names[i]] > passTimes[names[j]] })
	fmt.Fprintf(os.Stderr, "optimize: %v\n", total.Round(time.Microsecond))
	for _, n := range names {
		fmt.Fprintf(os.Stderr, "  %-14s %v\n", n, passTimes[n].Round(time.Microsecond))
	}
	passTimes = nil
}

// Optimize optimizes the module in place.
func Optimize(m *ir.Module, level int) error {
	return OptimizeWith(&Ctx{M: m, Level: level}, level)
}

// OptimizeWith is Optimize with a caller-provided context (for Verify/Trace).
func OptimizeWith(c *Ctx, level int) (err error) {
	if level <= 0 {
		return nil
	}
	c.Level = level
	c.Refresh()
	if os.Getenv("BIC_PASSTIME") != "" {
		passTimes = map[string]time.Duration{}
		start := time.Now()
		defer func() { reportPassTimes(time.Since(start)) }()
	}
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("%v%s\n%s", r, c.panicWhere(), debug.Stack()) // DEBUG: stack
		}
	}()
	m := c.M
	for _, f := range m.Funcs {
		if defined(f) {
			f.ComputeUses()
		}
	}
	forAll := func(fn func(f *ir.Func)) {
		for _, f := range m.Funcs {
			if defined(f) {
				fn(f)
			}
		}
	}
	if level == 1 {
		c.ComputeAttrs()
		forAll(func(f *ir.Func) {
			for i := 0; i < 2; i++ {
				c.cleanup(f, false)
			}
			c.run("likely", LikelyHints, f)
			c.run("placeconsts", func(c *Ctx, f *ir.Func) bool { return PlaceConsts(f) }, f)
			c.run("layout", Layout, f)
		})
		return m.Verify()
	}

	// early per-function cleanup so the inliner sees realistic sizes
	GlobalOpt(c)
	c.ComputeAttrs()
	forAll(func(f *ir.Func) { c.cleanup(f, false) })

	rounds := 1
	if level >= 3 {
		rounds = 2
	}
	for r := 0; r < rounds; r++ {
		c.ComputeAttrs()
		c.timed("inline", func() { Inline(c) })
		c.traceModule("inline")
		c.Refresh()
		c.ComputeAttrs()
		forAll(func(f *ir.Func) { c.mainPipeline(f) })
		GlobalDCE(c)
		c.traceModule("globaldce")
		c.Refresh()
	}
	// clone functions that take a known lambda (recursive sorts, large
	// higher-order helpers) and inline the lambda into the clone
	if !c.Size && SpecializeClosures(c) {
		c.traceModule("specialize")
		c.ComputeAttrs()
		c.timed("inline", func() { Inline(c) })
		c.traceModule("inline")
		c.Refresh()
	}
	c.ComputeAttrs()
	forAll(func(f *ir.Func) {
		c.run("tailrec", TailRec, f)
		if !c.Size {
			c.run("recinline", RecursiveInline, f)
		}
		c.mainPipeline(f)
		c.run("likely", LikelyHints, f)
		c.run("placeconsts", func(c *Ctx, f *ir.Func) bool { return PlaceConsts(f) }, f)
		c.run("layout", Layout, f)
	})
	GlobalDCE(c)
	return m.Verify()
}

// panicWhere names the pass and function that were running, for the
// error a recovered panic becomes.
func (c *Ctx) panicWhere() string {
	switch {
	case c.curPass != "" && c.curFunc != nil:
		return fmt.Sprintf(" (in %s on %s)", c.curPass, c.curFunc.Name)
	case c.curPass != "":
		return fmt.Sprintf(" (in %s)", c.curPass)
	}
	return ""
}

func (c *Ctx) traceModule(name string) {
	if c.Trace != nil {
		c.Trace(name, nil)
	}
}

// cleanup is the cheap scalar pipeline.
func (c *Ctx) cleanup(f *ir.Func, full bool) {
	c.run("simplifycfg", SimplifyCFG, f)
	c.run("sroa", func(c *Ctx, f *ir.Func) bool { return c.sroa(f) }, f)
	c.run("mem2reg", func(c *Ctx, f *ir.Func) bool { return Mem2Reg(f) }, f)
	c.run("instcombine", InstCombine, f)
	c.run("sccp", func(c *Ctx, f *ir.Func) bool { return SCCP(f) }, f)
	c.run("gvn", GVN, f)
	c.run("instcombine", InstCombine, f)
	c.run("dse", DSE, f)
	c.run("simplifycfg", SimplifyCFG, f)
	c.run("dce", func(c *Ctx, f *ir.Func) bool { return DCE(f) }, f)
}

// mainPipeline is the full per-function pipeline (levels 2-3).
func (c *Ctx) mainPipeline(f *ir.Func) {
	iters := 2
	if c.Level >= 3 {
		iters = 3
	}
	for i := 0; i < iters; i++ {
		changed := false
		step := func(name string, p FuncPass) {
			if c.run(name, p, f) {
				changed = true
			}
		}
		step("simplifycfg", SimplifyCFG)
		step("sroa", func(c *Ctx, f *ir.Func) bool { return c.sroa(f) })
		step("mem2reg", func(c *Ctx, f *ir.Func) bool { return Mem2Reg(f) })
		step("instcombine", InstCombine)
		step("sccp", func(c *Ctx, f *ir.Func) bool { return SCCP(f) })
		if c.run("devirt", Devirt, f) {
			changed = true
			if c.InlineInto(f) {
				c.traceModule("inline-devirt")
			}
		}
		step("gvn", GVN)
		step("instcombine", InstCombine)
		step("dse", DSE)
		step("callslot", CallSlot)
		step("simplifycfg", SimplifyCFG)
		step("switchform", FormSwitches)
		// loop optimizations
		step("loopsimplify", func(c *Ctx, f *ir.Func) bool { return LoopSimplify(f) })
		step("licm", LICM)
		step("gvn", GVN)
		step("indvars", IndVarExits)
		step("bce", BCE)
		step("deadloops", DeleteDeadLoops)
		step("simplifycfg", SimplifyCFG)
		if c.run("unroll", Unroll, f) {
			changed = true
			step("sccp", func(c *Ctx, f *ir.Func) bool { return SCCP(f) })
			step("simplifycfg", SimplifyCFG)
		}
		step("rotate", LoopRotate)
		step("licm", LICM)
		step("promote", Promote)
		step("strength", StrengthReduce)
		step("instcombine", InstCombine)
		step("gvn", GVN)
		step("ifconvert", IfConvert)
		step("simplifycfg", SimplifyCFG)
		step("dce", func(c *Ctx, f *ir.Func) bool { return DCE(f) })
		if !changed {
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Basic utilities

// CopyElim rewrites uses of Copy values to their sources and deletes the
// copies.
func CopyElim(f *ir.Func) bool {
	changed := false
	resolve := func(v *ir.Value) *ir.Value {
		w := v
		for n := 0; w.Op == ir.OpCopy && n < 1000; n++ {
			w = w.Args[0]
		}
		return w
	}
	any := false
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op == ir.OpCopy {
				any = true
			}
		}
	}
	if !any {
		return false
	}
	for i, d := range f.DbgVals {
		if d.V.Op == ir.OpCopy {
			f.DbgVals[i].V = resolve(d.V)
		}
	}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for i, a := range v.Args {
				if a.Op == ir.OpCopy {
					// a phi may refer to itself (loop-carried, unchanged)
					if r := resolve(a); r != a && (r != v || v.Op == ir.OpPhi) {
						v.SetArg(i, r)
						changed = true
					}
				}
			}
		}
		for i, ctl := range b.Controls {
			if ctl.Op == ir.OpCopy {
				r := resolve(ctl)
				ctl.Uses--
				r.Uses++
				b.Controls[i] = r
				changed = true
			}
		}
	}
	for _, b := range f.Blocks {
		out := b.Values[:0]
		for _, v := range b.Values {
			if v.Op == ir.OpCopy && v.Uses == 0 {
				v.ResetArgs()
				v.Block = nil
				changed = true
				continue
			}
			out = append(out, v)
		}
		for i := len(out); i < len(b.Values); i++ {
			b.Values[i] = nil
		}
		b.Values = out
	}
	return changed
}

// DCE removes values whose results are unused and that have no side
// effects (including dead phi cycles). Params are kept.
func DCE(f *ir.Func) bool {
	CopyElim(f)
	live := make([]bool, f.NumValues())
	var work []*ir.Value
	mark := func(v *ir.Value) {
		if !live[v.ID] {
			live[v.ID] = true
			work = append(work, v)
		}
	}
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if v.Op.HasSideEffects() || v.Op == ir.OpParam {
				mark(v)
			}
		}
		for _, c := range b.Controls {
			mark(c)
		}
	}
	for len(work) > 0 {
		v := work[len(work)-1]
		work = work[:len(work)-1]
		for _, a := range v.Args {
			mark(a)
		}
	}
	changed := false
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			if !live[v.ID] {
				v.ResetArgs()
				v.Block = nil
				changed = true
			}
		}
	}
	if changed {
		compact(f)
	}
	return changed
}

// CountInstrs counts "real" instructions: values other than Const, Param,
// Copy and Phi, plus non-trivial terminators. Used for size metrics.
func CountInstrs(f *ir.Func) int {
	n := 0
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			switch v.Op {
			case ir.OpConst, ir.OpParam, ir.OpCopy, ir.OpPhi, ir.OpUndef:
				continue
			}
			n++
		}
		if b.Kind != ir.BlockPlain || len(b.Succs) == 1 && b.Succs[0] != nextBlock(f, b) {
			n++
		}
	}
	return n
}

func nextBlock(f *ir.Func, b *ir.Block) *ir.Block {
	for i, x := range f.Blocks {
		if x == b && i+1 < len(f.Blocks) {
			return f.Blocks[i+1]
		}
	}
	return nil
}

// countOps counts values with the given op in f.
func countOps(f *ir.Func, ops ...ir.Op) int {
	n := 0
	for _, b := range f.Blocks {
		for _, v := range b.Values {
			for _, o := range ops {
				if v.Op == o {
					n++
				}
			}
		}
	}
	return n
}

// constOf returns the canonical bits of v if it is a constant.
func constOf(v *ir.Value) (uint64, bool) {
	if v.Op == ir.OpConst {
		return ir.ConstBits(v), true
	}
	return 0, false
}

// insertBefore creates a value right before u in u's block. It computes
// part of what u did, so it takes u's source position.
func insertBefore(u *ir.Value, op ir.Op, t ir.Type, args ...*ir.Value) *ir.Value {
	b := u.Block
	i := u.Index()
	v := b.InsertNew(i, op, t, args...)
	v.Pos = u.Pos
	return v
}

// appendBeforeEnd appends a value at the end of b (before the terminator).
func appendValue(b *ir.Block, op ir.Op, t ir.Type, args ...*ir.Value) *ir.Value {
	return b.NewValue(op, t, args...)
}

// removeValues removes all values with v.Block == nil marks from blocks
// after passes that detach them lazily.
func compact(f *ir.Func) {
	for _, b := range f.Blocks {
		out := b.Values[:0]
		for _, v := range b.Values {
			if v.Block == b {
				out = append(out, v)
			}
		}
		b.Values = out
	}
}

// killValue detaches a value (its args lose a use); it is removed from
// its block by compact.
func killValue(v *ir.Value) {
	v.ResetArgs()
	v.Block = nil
}
