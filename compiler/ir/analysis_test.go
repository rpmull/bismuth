package ir

import (
	"math/rand"
	"testing"
)

// diamond with a loop:
//
//	b0 -> b1, b2; b1 -> b3; b2 -> b3; b3 -> b4; b4 -> b4 (self), b5; b5 ret
const cfgSrc = `func @f(i1) void {
b0:
  v0:i1 = Param [0]
  If v0 -> b1 b2
b1: <- b0
  Plain -> b3
b2: <- b0
  Plain -> b3
b3: <- b1 b2
  Plain -> b4
b4: <- b3 b6
  If v0 -> b6 b5
b6: <- b4
  Plain -> b4
b5: <- b4
  Ret
}`

func blk(f *Func, id int) *Block {
	for _, b := range f.Blocks {
		if b.ID == id {
			return b
		}
	}
	return nil
}

func TestDominators(t *testing.T) {
	f := MustParse(cfgSrc).Funcs[0]
	d := f.Dominators()
	want := map[int]int{1: 0, 2: 0, 3: 0, 4: 3, 6: 4, 5: 4}
	for b, i := range want {
		if got := d.Idom(blk(f, b)); got == nil || got.ID != i {
			t.Errorf("idom(b%d) = %v, want b%d", b, got, i)
		}
	}
	if d.Idom(f.Entry()) != nil {
		t.Error("entry has an idom")
	}
	if !d.Dominates(blk(f, 3), blk(f, 5)) || d.Dominates(blk(f, 1), blk(f, 3)) || !d.Dominates(blk(f, 4), blk(f, 4)) {
		t.Error("Dominates wrong")
	}
	df := d.Frontiers()
	ids := func(bs []*Block) map[int]bool {
		m := map[int]bool{}
		for _, b := range bs {
			m[b.ID] = true
		}
		return m
	}
	if fr := ids(df[1]); len(fr) != 1 || !fr[3] {
		t.Errorf("DF(b1) = %v", fr)
	}
	if fr := ids(df[6]); len(fr) != 1 || !fr[4] {
		t.Errorf("DF(b6) = %v", fr)
	}
	if fr := ids(df[4]); len(fr) != 1 || !fr[4] {
		t.Errorf("DF(b4) = %v", fr)
	}
	pd := f.PostDominators()
	if got := pd.Idom(blk(f, 0)); got == nil || got.ID != 3 {
		t.Errorf("ipdom(b0) = %v", got)
	}
	if got := pd.Idom(blk(f, 6)); got == nil || got.ID != 4 {
		t.Errorf("ipdom(b6) = %v", got)
	}
}

func TestLoopsAndOrders(t *testing.T) {
	f := MustParse(cfgSrc).Funcs[0]
	d := f.Dominators()
	lf := f.Loops(d)
	if len(lf.Loops) != 1 {
		t.Fatalf("loops: %d", len(lf.Loops))
	}
	l := lf.Loops[0]
	if l.Header.ID != 4 || len(l.Blocks) != 2 || !l.Contains(blk(f, 6)) || l.Contains(blk(f, 5)) {
		t.Fatalf("bad loop %v", l.Blocks)
	}
	if ph := l.Preheader(); ph == nil || ph.ID != 3 {
		t.Errorf("preheader = %v", ph)
	}
	if ex := l.ExitBlocks(); len(ex) != 1 || ex[0].ID != 5 {
		t.Errorf("exits = %v", ex)
	}
	if lf.Depth(blk(f, 6)) != 1 || lf.Depth(blk(f, 2)) != 0 {
		t.Error("depth wrong")
	}
	rpo := f.RPO()
	pos := map[*Block]int{}
	for i, b := range rpo {
		pos[b] = i
	}
	for _, b := range rpo {
		for _, s := range b.Succs {
			// every forward (non-back) edge goes forward in RPO
			if !d.Dominates(s, b) && pos[s] <= pos[b] {
				t.Errorf("RPO: b%d before b%d", s.ID, b.ID)
			}
		}
	}
}

func TestNestedLoops(t *testing.T) {
	src := `func @f(i1) void {
b0:
  v0:i1 = Param [0]
  Plain -> b1
b1: <- b0 b3
  Plain -> b2
b2: <- b1 b2
  If v0 -> b2 b3
b3: <- b2
  If v0 -> b1 b4
b4: <- b3
  Ret
}`
	f := MustParse(src).Funcs[0]
	lf := f.Loops(f.Dominators())
	if len(lf.Loops) != 2 {
		t.Fatalf("loops: %d", len(lf.Loops))
	}
	inner, outer := lf.Loops[0], lf.Loops[1]
	if inner.Header.ID != 2 || outer.Header.ID != 1 || inner.Parent != outer || inner.Depth != 2 || outer.Depth != 1 {
		t.Fatalf("nesting wrong: inner b%d depth %d, outer b%d", inner.Header.ID, inner.Depth, outer.Header.ID)
	}
}

func TestSplitCriticalEdgesAndUsers(t *testing.T) {
	src := `func @f(i1, i64) i64 {
b0:
  v0:i1 = Param [0]
  v1:i64 = Param [1]
  If v0 -> b1 b2
b1: <- b0
  If v0 -> b2 b3
b2: <- b0 b1
  v2:i64 = Phi v1 v1
  Ret v2
b3: <- b1
  Ret v1
}`
	m := MustParse(src)
	f := m.Funcs[0]
	before, _, _ := m.Interp("f", 1, 5)
	n := f.SplitCriticalEdges()
	if n != 2 {
		t.Fatalf("split %d edges, want 2 (b0->b2, b1->b2)", n)
	}
	if err := f.Verify(); err != nil {
		t.Fatal(err)
	}
	after, _, _ := m.Interp("f", 1, 5)
	if before != after {
		t.Fatal("semantics changed")
	}
	u := f.Users()
	if len(u.ValueUsers(f.ParamValues[1])) != 2 || len(u.ControlUsers(f.ParamValues[1])) != 1 || len(u.ControlUsers(f.ParamValues[0])) != 2 {
		t.Fatalf("users wrong: %d %d", len(u.ValueUsers(f.ParamValues[1])), len(u.ControlUsers(f.ParamValues[0])))
	}
}

// Random CFGs: check dominators against the definition (b dominates c iff
// c is unreachable when b is removed).
func TestDominatorsRandom(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	for iter := 0; iter < 300; iter++ {
		m := &Module{}
		f := m.NewFunc("f", []Type{I1}, Void)
		n := r.Intn(12) + 2
		bs := []*Block{f.Entry()}
		for i := 1; i < n; i++ {
			bs = append(bs, f.NewBlock(BlockPlain))
		}
		for _, b := range bs {
			switch r.Intn(3) {
			case 0:
				b.Kind = BlockRet
			case 1:
				b.Kind = BlockPlain
				b.AddEdge(bs[r.Intn(n)])
			default:
				b.Kind = BlockIf
				b.SetControl(f.ParamValues[0])
				b.AddEdge(bs[r.Intn(n)])
				b.AddEdge(bs[r.Intn(n)])
			}
		}
		d := f.Dominators()
		reach := func(skip *Block) map[*Block]bool {
			seen := map[*Block]bool{}
			if skip == f.Entry() {
				return seen
			}
			st := []*Block{f.Entry()}
			seen[f.Entry()] = true
			for len(st) > 0 {
				x := st[len(st)-1]
				st = st[:len(st)-1]
				for _, s := range x.Succs {
					if s != skip && !seen[s] {
						seen[s] = true
						st = append(st, s)
					}
				}
			}
			return seen
		}
		all := reach(nil)
		for _, a := range bs {
			without := reach(a)
			for _, c := range bs {
				if !all[a] || !all[c] {
					continue
				}
				want := a == c || !without[c]
				if d.Dominates(a, c) != want {
					t.Fatalf("iter %d: Dominates(b%d, b%d) = %v, want %v\n%s", iter, a.ID, c.ID, !want, want, f)
				}
			}
		}
	}
}
