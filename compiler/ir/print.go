package ir

import (
	"fmt"
	"strconv"
	"strings"
)

// Text format (also accepted by Parse):
//
//	global @name size=16 align=8 [ro] [import lib="libc.so.6"] data="\x01\x02" reloc=8:@sym+0
//	import func @puts(ptr) i32 cabi [lib="libc.so.6"] [variadic]
//	func @name(i64, ptr) i64 [export] [cabi] [noreturn] {
//	b0:
//	  v0:i64 = Param [0]
//	  v1:i64 = Const [42]
//	  v2:f64 = Const [1.5]
//	  v3:i1 = ICmp [slt] v0 v1
//	  v4:ptr = Alloca [16, 8]
//	  Store v4 v1
//	  v5:i64 = Call @foo (i64) i64 v1
//	  If v3 -> b1 b2
//	b1: <- b0
//	  v6:i64 = Phi v1 v5
//	  Ret v6
//	}
//
// Values with Type void print without "vN:t =" only when unused; to keep
// IDs stable they always print as "vN:void = ...".

func (m *Module) String() string {
	var b strings.Builder
	if m.Entry != "" {
		fmt.Fprintf(&b, "entry @%s\n", m.Entry)
	}
	for _, l := range m.Libs {
		fmt.Fprintf(&b, "lib %q\n", l)
	}
	for _, g := range m.Globals {
		b.WriteString(g.String())
		b.WriteByte('\n')
	}
	for _, f := range m.Funcs {
		b.WriteString(f.String())
		b.WriteByte('\n')
	}
	return b.String()
}

func (g *Global) String() string {
	var b strings.Builder
	fmt.Fprintf(&b, "global @%s size=%d align=%d", g.Name, g.Size, g.Align)
	if g.ReadOnly {
		b.WriteString(" ro")
	}
	if g.Linkage == LinkImport {
		fmt.Fprintf(&b, " import lib=%q", g.Lib)
	}
	if g.Data != nil {
		fmt.Fprintf(&b, " data=%s", strconv.Quote(string(g.Data)))
	}
	for _, r := range g.Relocs {
		fmt.Fprintf(&b, " reloc=%d:@%s+%d", r.Off, r.Sym, r.Addend)
	}
	return b.String()
}

func sigSuffix(s *Sig) string {
	var parts []string
	if s.CABI {
		parts = append(parts, "cabi")
	}
	if s.Variadic {
		parts = append(parts, "variadic")
	}
	if s.RetStruct {
		parts = append(parts, fmt.Sprintf("retstruct=%d:%d%d", s.RetSize, s.RetClasses[0], s.RetClasses[1]))
	}
	if s.RetMem && s.RetSize > 0 {
		parts = append(parts, fmt.Sprintf("retmem=%d", s.RetSize))
	} else if s.RetMem {
		parts = append(parts, "retmem")
	}
	if s.RetHFA.N > 0 {
		parts = append(parts, "rethfa="+s.RetHFA.String())
	}
	for i, a := range s.ArgInfo {
		switch a.Class {
		case ArgStructRegs:
			parts = append(parts, fmt.Sprintf("arg%d=regs:%d:%d%d", i, a.Size, a.Classes[0], a.Classes[1]))
		case ArgStructMem:
			parts = append(parts, fmt.Sprintf("arg%d=mem:%d", i, a.Size))
		}
		if a.Class != ArgScalar && a.Align > 0 {
			parts = append(parts, fmt.Sprintf("align%d=%d", i, a.Align))
		}
		if a.Class != ArgScalar && a.HFA.N > 0 {
			parts = append(parts, fmt.Sprintf("hfa%d=%s", i, a.HFA))
		}
	}
	if len(parts) == 0 {
		return ""
	}
	return " " + strings.Join(parts, " ")
}

// String formats an HFA as count x element type ("3xf32"), followed by
// the member offsets when they are not contiguous ("2xf32@0.8").
func (h HFA) String() string {
	r := fmt.Sprintf("%dx%s", h.N, h.Elem)
	if !h.Contiguous() {
		for i := 0; i < int(h.N); i++ {
			sep := "."
			if i == 0 {
				sep = "@"
			}
			r += fmt.Sprintf("%s%d", sep, h.Off[i])
		}
	}
	return r
}

func sigTypes(s *Sig) string {
	var ps []string
	for _, p := range s.Params {
		ps = append(ps, p.String())
	}
	return fmt.Sprintf("(%s) %s", strings.Join(ps, ", "), s.Ret)
}

func (f *Func) String() string {
	var b strings.Builder
	sig := f.Sig
	if sig == nil {
		sig = &Sig{Params: f.Params, Ret: f.Ret}
	}
	if f.Linkage == LinkImport {
		fmt.Fprintf(&b, "import func @%s%s%s", f.Name, sigTypes(sig), sigSuffix(sig))
		if f.Lib != "" {
			fmt.Fprintf(&b, " lib=%q", f.Lib)
		}
		if f.NoReturn {
			b.WriteString(" noreturn")
		}
		return b.String()
	}
	fmt.Fprintf(&b, "func @%s%s%s", f.Name, sigTypes(sig), sigSuffix(sig))
	if f.Linkage == LinkExport {
		b.WriteString(" export")
	}
	if f.NoReturn {
		b.WriteString(" noreturn")
	}
	if f.InlineHint {
		b.WriteString(" inline")
	}
	if f.NoInline {
		b.WriteString(" noinline")
	}
	b.WriteString(" {\n")
	for _, bl := range f.Blocks {
		b.WriteString(bl.LongString())
	}
	b.WriteString("}")
	return b.String()
}

func (bl *Block) LongString() string {
	var b strings.Builder
	fmt.Fprintf(&b, "b%d:", bl.ID)
	if len(bl.Preds) > 0 {
		b.WriteString(" <-")
		for _, p := range bl.Preds {
			fmt.Fprintf(&b, " b%d", p.ID)
		}
	}
	b.WriteByte('\n')
	for _, v := range bl.Values {
		b.WriteString("  " + v.LongString() + "\n")
	}
	b.WriteString("  " + bl.Kind.String())
	for _, c := range bl.Controls {
		fmt.Fprintf(&b, " v%d", c.ID)
	}
	if bl.Kind == BlockSwitch {
		for _, sv := range bl.SwitchVals {
			fmt.Fprintf(&b, " [%d]", sv)
		}
	}
	if len(bl.Succs) > 0 {
		b.WriteString(" ->")
		for _, s := range bl.Succs {
			fmt.Fprintf(&b, " b%d", s.ID)
		}
	}
	if bl.Likely != 0 {
		fmt.Fprintf(&b, " likely=%d", bl.Likely)
	}
	b.WriteByte('\n')
	return b.String()
}

func (v *Value) LongString() string {
	var b strings.Builder
	fmt.Fprintf(&b, "v%d:%s = %s", v.ID, v.Type, v.Op)
	switch v.Op {
	case OpConst:
		if v.Type.IsFloat() {
			fmt.Fprintf(&b, " [%s]", strconv.FormatFloat(v.AuxFloat, 'g', -1, 64))
		} else {
			fmt.Fprintf(&b, " [%d]", v.AuxInt)
		}
	case OpParam:
		fmt.Fprintf(&b, " [%d]", v.AuxInt)
	case OpICmp, OpFCmp:
		fmt.Fprintf(&b, " [%s]", Pred(v.AuxInt))
	case OpAlloca:
		fmt.Fprintf(&b, " [%d, %d]", v.AuxInt, v.Aux2)
	case OpGlobalAddr, OpFuncAddr:
		fmt.Fprintf(&b, " @%s", v.Sym)
	case OpCall:
		fmt.Fprintf(&b, " @%s %s%s", v.Sym, sigTypes(v.Sig), sigSuffix(v.Sig))
	case OpCallInd:
		fmt.Fprintf(&b, " %s%s", sigTypes(v.Sig), sigSuffix(v.Sig))
	}
	for _, a := range v.Args {
		fmt.Fprintf(&b, " v%d", a.ID)
	}
	if ps := v.Pos.String(); ps != "" {
		fmt.Fprintf(&b, " ; %s", ps)
	}
	return b.String()
}
