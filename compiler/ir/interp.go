package ir

import (
	"bytes"
	"errors"
	"fmt"
	"math"
	"strconv"
	"strings"
)

// Interpreter executes IR directly over a simulated byte-addressable
// memory. It is the semantic oracle for optimizer tests: it detects
// undefined behaviour (out-of-bounds or use-after-free accesses, branching
// on undef, division by zero, reaching Unreachable, ...) and reports it as
// a *Trap error.
//
// Addresses are (object id << 32) | offset; object 0 is the null object.
// Every global, alloca, heap block and function gets its own object, so any
// access outside an object's bounds is detected.
//
// Undef tracking: values derived from OpUndef, from uninitialised memory or
// from undefined conversions carry an "undef" mark (like LLVM poison). The
// mark propagates through pure ops and memory; it becomes an error only when
// it is observed (branch, address, divisor, extern call argument).
type Interpreter struct {
	M        *Module
	MaxSteps int64 // 0 = default (50M)
	MaxDepth int   // 0 = default (20000)
	Steps    int64 // values + terminators executed (for the step limit)
	// Ops counts executed operations other than Const/Phi/Copy, plus
	// terminators: a rough dynamic instruction count.
	Ops int64
	// Profile, if non-nil, accumulates executed values per function.
	Profile map[string]int64
	Stdout  bytes.Buffer
	Stderr  bytes.Buffer
	// Externs overrides or adds imported functions (by name).
	Externs map[string]Extern

	objs    []*memObj
	symAddr map[string]uint64
	funcs   map[string]*Func
	depth   int
}

// Extern implements an imported function. types are the IR types of the
// actual arguments (useful for variadic calls).
type Extern func(it *Interpreter, args []uint64, types []Type) (uint64, error)

type objKind uint8

const (
	objNull objKind = iota
	objGlobal
	objStack
	objHeap
	objFunc
)

type memObj struct {
	data []byte
	def  []bool
	kind objKind
	name string
	ro   bool
	dead bool
	fn   *Func
}

// Trap is an execution error (undefined behaviour, abort, panic, limits).
type Trap struct {
	Kind string // "ub", "abort", "panic", "steps", "depth", "extern"
	Msg  string
}

func (t *Trap) Error() string { return t.Kind + ": " + t.Msg }

// ExitError is returned when the program calls exit(code).
type ExitError struct{ Code int }

func (e *ExitError) Error() string { return fmt.Sprintf("exit(%d)", e.Code) }

// ErrUndefResult is returned by Module.Interp when the result is undef.
var ErrUndefResult = errors.New("result is undef")

func ub(format string, args ...any) error {
	return &Trap{Kind: "ub", Msg: fmt.Sprintf(format, args...)}
}

// NewInterpreter prepares memory (globals with relocations, function
// addresses) for m.
func NewInterpreter(m *Module) *Interpreter {
	it := &Interpreter{M: m, symAddr: map[string]uint64{}, funcs: map[string]*Func{}}
	it.objs = append(it.objs, &memObj{kind: objNull, dead: true})
	for _, f := range m.Funcs {
		it.funcs[f.Name] = f
		id := it.newObj(1, objFunc, f.Name)
		it.objs[id].fn = f
		it.objs[id].ro = true
		it.symAddr[f.Name] = uint64(id) << 32
	}
	for _, g := range m.Globals {
		size := g.Size
		if int64(len(g.Data)) > size {
			size = int64(len(g.Data))
		}
		if g.Linkage == LinkImport && size < 8 {
			size = 8
		}
		id := it.newObj(size, objGlobal, g.Name)
		o := it.objs[id]
		copy(o.data, g.Data)
		for i := range o.def {
			o.def[i] = true
		}
		o.ro = g.ReadOnly
		it.symAddr[g.Name] = uint64(id) << 32
	}
	for _, g := range m.Globals {
		o := it.objs[it.symAddr[g.Name]>>32]
		for _, r := range g.Relocs {
			a, ok := it.symAddr[r.Sym]
			if !ok || r.Off < 0 || r.Off+8 > int64(len(o.data)) {
				continue
			}
			putLE(o.data[r.Off:], 8, a+uint64(r.Addend))
		}
	}
	return it
}

func (it *Interpreter) newObj(size int64, kind objKind, name string) uint32 {
	if size < 0 {
		size = 0
	}
	o := &memObj{data: make([]byte, size), def: make([]bool, size), kind: kind, name: name}
	it.objs = append(it.objs, o)
	return uint32(len(it.objs) - 1)
}

func putLE(b []byte, n int, x uint64) {
	for i := 0; i < n; i++ {
		b[i] = byte(x >> (8 * i))
	}
}

func getLE(b []byte, n int) uint64 {
	var x uint64
	for i := 0; i < n; i++ {
		x |= uint64(b[i]) << (8 * i)
	}
	return x
}

// SymAddr returns the simulated address of a global or function.
func (it *Interpreter) SymAddr(name string) (uint64, bool) {
	a, ok := it.symAddr[name]
	return a, ok
}

// Alloc allocates a zeroed heap block (for tests) and returns its address.
func (it *Interpreter) Alloc(size int64) uint64 {
	id := it.newObj(size, objHeap, "alloc")
	o := it.objs[id]
	for i := range o.def {
		o.def[i] = true
	}
	return uint64(id) << 32
}

func (it *Interpreter) span(addr uint64, n int64, write bool) (*memObj, int64, error) {
	id := addr >> 32
	off := int64(addr & 0xffffffff)
	if id == 0 || id >= uint64(len(it.objs)) {
		return nil, 0, ub("invalid address %#x", addr)
	}
	o := it.objs[id]
	if o.dead {
		return nil, 0, ub("access to freed/dead object %s at %#x", o.name, addr)
	}
	if o.kind == objFunc {
		return nil, 0, ub("data access to function %s", o.name)
	}
	if n < 0 || off+n > int64(len(o.data)) {
		return nil, 0, ub("out-of-bounds access [%d,%d) of %s (size %d)", off, off+n, o.name, len(o.data))
	}
	if write && o.ro {
		return nil, 0, ub("write to read-only %s", o.name)
	}
	return o, off, nil
}

// Write stores raw bytes into simulated memory.
func (it *Interpreter) Write(addr uint64, b []byte) error {
	o, off, err := it.span(addr, int64(len(b)), false)
	if err != nil {
		return err
	}
	copy(o.data[off:], b)
	for i := range b {
		o.def[off+int64(i)] = true
	}
	return nil
}

// Read loads raw bytes from simulated memory.
func (it *Interpreter) Read(addr uint64, n int64) ([]byte, error) {
	o, off, err := it.span(addr, n, false)
	if err != nil {
		return nil, err
	}
	return append([]byte(nil), o.data[off:off+n]...), nil
}

// WriteInt stores an n-byte little-endian integer.
func (it *Interpreter) WriteInt(addr uint64, n int, x uint64) error {
	var b [8]byte
	putLE(b[:], n, x)
	return it.Write(addr, b[:n])
}

// ReadInt loads an n-byte little-endian integer.
func (it *Interpreter) ReadInt(addr uint64, n int) (uint64, error) {
	b, err := it.Read(addr, int64(n))
	if err != nil {
		return 0, err
	}
	return getLE(b, n), nil
}

// umask marks the undefined bytes of a value (bit i = byte i).
type umask uint8

// fullMask is the mask of a completely undefined value of type t.
func fullMask(t Type) umask {
	n := t.Size()
	if n >= 8 {
		return 0xff
	}
	return umask(1)<<uint(n) - 1
}

func (it *Interpreter) load(addr uint64, t Type) (uint64, umask, error) {
	n := t.Size()
	o, off, err := it.span(addr, n, false)
	if err != nil {
		return 0, 0, err
	}
	var und umask
	for i := int64(0); i < n; i++ {
		if !o.def[off+i] {
			und |= 1 << uint(i)
		}
	}
	x := getLE(o.data[off:], int(n))
	if t == I1 && x > 1 {
		und = 1
		x &= 1
	}
	return x, und, nil
}

func (it *Interpreter) store(addr uint64, t Type, x uint64, und umask) error {
	n := t.Size()
	o, off, err := it.span(addr, n, true)
	if err != nil {
		return err
	}
	putLE(o.data[off:], int(n), x)
	for i := int64(0); i < n; i++ {
		o.def[off+i] = und&(1<<uint(i)) == 0
	}
	return nil
}

func (it *Interpreter) copyMem(dst, src uint64, n int64, move bool) error {
	if n == 0 {
		return nil
	}
	so, soff, err := it.span(src, n, false)
	if err != nil {
		return err
	}
	do, doff, err := it.span(dst, n, true)
	if err != nil {
		return err
	}
	if !move && so == do && soff < doff+n && doff < soff+n && soff != doff {
		return ub("overlapping memcpy")
	}
	data := append([]byte(nil), so.data[soff:soff+n]...)
	def := append([]bool(nil), so.def[soff:soff+n]...)
	copy(do.data[doff:], data)
	copy(do.def[doff:], def)
	return nil
}

func (it *Interpreter) setMem(dst uint64, c byte, cund bool, n int64) error {
	if n == 0 {
		return nil
	}
	o, off, err := it.span(dst, n, true)
	if err != nil {
		return err
	}
	for i := int64(0); i < n; i++ {
		o.data[off+i] = c
		o.def[off+i] = !cund
	}
	return nil
}

// CString reads a NUL-terminated string.
func (it *Interpreter) CString(addr uint64) (string, error) {
	var sb strings.Builder
	for {
		o, off, err := it.span(addr, 1, false)
		if err != nil {
			return "", err
		}
		if !o.def[off] {
			return "", ub("reading undefined byte in string")
		}
		c := o.data[off]
		if c == 0 {
			return sb.String(), nil
		}
		sb.WriteByte(c)
		addr++
	}
}

// Interp runs function fn with the given canonical-bit arguments and
// returns its result, everything written to stdout, and any error.
func (m *Module) Interp(fn string, args ...uint64) (uint64, string, error) {
	it := NewInterpreter(m)
	r, und, err := it.Call(fn, args...)
	if err == nil && und {
		err = ErrUndefResult
	}
	return r, it.Stdout.String(), err
}

// Call runs a function. und reports that (some byte of) the result is
// undef.
func (it *Interpreter) Call(fn string, args ...uint64) (r uint64, und bool, err error) {
	f := it.funcs[fn]
	if f == nil {
		return 0, false, fmt.Errorf("no function %s", fn)
	}
	types := append([]Type(nil), f.Params...)
	for len(types) < len(args) {
		types = append(types, I64)
	}
	for i := range args {
		if i < len(types) {
			args[i] = Mask(types[i], args[i])
		}
	}
	r, m, err := it.call(f, args, make([]umask, len(args)), types, nil)
	return r, m != 0, err
}

// CallPtr calls the function at simulated address fp (from FuncAddr or a
// relocation); externs use it to run callbacks.
func (it *Interpreter) CallPtr(fp uint64, args ...uint64) (uint64, error) {
	id := fp >> 32
	if fp&0xffffffff != 0 || id == 0 || id >= uint64(len(it.objs)) || it.objs[id].kind != objFunc {
		return 0, ub("call to non-function %#x", fp)
	}
	f := it.objs[id].fn
	types := append([]Type(nil), f.Params...)
	for len(types) < len(args) {
		types = append(types, I64)
	}
	r, m, err := it.call(f, args, make([]umask, len(args)), types, nil)
	if err == nil && m != 0 {
		err = ErrUndefResult
	}
	return r, err
}

func (it *Interpreter) call(f *Func, args []uint64, aund []umask, types []Type, callSig *Sig) (uint64, umask, error) {
	if f.Linkage == LinkImport || len(f.Blocks) == 0 {
		for i, u := range aund {
			if u != 0 {
				return 0, 0, ub("undef argument %d to extern %s", i, f.Name)
			}
		}
		if e, ok := it.Externs[f.Name]; ok {
			r, err := e(it, args, types)
			return Mask(f.Ret, r), 0, err
		}
		if e, ok := builtinExterns[f.Name]; ok {
			r, err := e(it, args, types)
			return Mask(f.Ret, r), 0, err
		}
		if f.NoReturn {
			return 0, 0, &Trap{Kind: "panic", Msg: f.Name}
		}
		return 0, 0, &Trap{Kind: "extern", Msg: "unknown extern " + f.Name}
	}
	maxDepth := it.MaxDepth
	if maxDepth == 0 {
		maxDepth = 20000
	}
	if it.depth >= maxDepth {
		return 0, 0, &Trap{Kind: "depth", Msg: "call depth exceeded"}
	}
	it.depth++
	defer func() { it.depth-- }()
	// by-value struct arguments (C ABI) are copied
	var temps []uint32
	if f.Sig != nil {
		for i, ai := range f.Sig.ArgInfo {
			if i < len(args) && (ai.Class == ArgStructMem || ai.Class == ArgStructRegs) {
				id := it.newObj(ai.Size, objStack, f.Name+".byval")
				temps = append(temps, id)
				if err := it.copyMem(uint64(id)<<32, args[i], ai.Size, true); err != nil {
					return 0, 0, err
				}
				args[i] = uint64(id) << 32
			}
		}
	}
	r, und, err := it.run(f, args, aund)
	for _, id := range temps {
		it.objs[id].dead = true
	}
	return r, und, err
}

func (it *Interpreter) run(f *Func, args []uint64, aund []umask) (uint64, umask, error) {
	n := f.NumValues()
	vals := make([]uint64, n)
	und := make([]umask, n)
	var allocas []uint32
	defer func() {
		for _, id := range allocas {
			it.objs[id].dead = true
		}
	}()
	maxSteps := it.MaxSteps
	if maxSteps == 0 {
		maxSteps = 50_000_000
	}
	get := func(v *Value) uint64 { return vals[v.ID] }
	b := f.Entry()
	var prev *Block
	prevSucc := 0
	var phiTmp []uint64
	var phiUnd []umask
	var abuf [4]uint64
	for {
		i := 0
		if prev != nil {
			j := prev.EdgePredIndex(prevSucc)
			np := b.NumPhis()
			phiTmp = phiTmp[:0]
			phiUnd = phiUnd[:0]
			for _, v := range b.Values[:np] {
				a := v.Args[j]
				phiTmp = append(phiTmp, vals[a.ID])
				phiUnd = append(phiUnd, und[a.ID])
			}
			for k, v := range b.Values[:np] {
				vals[v.ID] = phiTmp[k]
				und[v.ID] = phiUnd[k]
			}
			i = np
		}
		it.Steps += int64(len(b.Values) - i + 1)
		if it.Steps > maxSteps {
			return 0, 0, &Trap{Kind: "steps", Msg: "step limit exceeded"}
		}
		it.Ops++ // terminator
		if it.Profile != nil {
			it.Profile[f.Name] += int64(len(b.Values) - i + 1)
		}
		for ; i < len(b.Values); i++ {
			v := b.Values[i]
			var r uint64
			var u umask
			if v.Op != OpConst && v.Op != OpCopy {
				it.Ops++
			}
			switch v.Op {
			case OpConst:
				r = ConstBits(v)
			case OpParam:
				if int(v.AuxInt) < len(args) {
					r, u = Mask(v.Type, args[v.AuxInt]), aund[v.AuxInt]&fullMask(v.Type)
				} else {
					u = fullMask(v.Type)
				}
			case OpGlobalAddr, OpFuncAddr:
				a, ok := it.symAddr[v.Sym]
				if !ok {
					return 0, 0, ub("unknown symbol %s", v.Sym)
				}
				r = a
			case OpUndef:
				u = fullMask(v.Type)
			case OpPhi:
				return 0, 0, ub("phi v%d entered without predecessor", v.ID)
			case OpAlloca:
				id := it.newObj(v.AuxInt, objStack, fmt.Sprintf("%s.v%d", f.Name, v.ID))
				allocas = append(allocas, id)
				r = uint64(id) << 32
			case OpLoad, OpAtomicLoad:
				p := v.Args[0]
				if und[p.ID] != 0 {
					return 0, 0, ub("load through undef pointer (v%d)", v.ID)
				}
				var err error
				r, u, err = it.load(get(p), v.Type)
				if err != nil {
					return 0, 0, fmt.Errorf("%s v%d: %w", f.Name, v.ID, err)
				}
			case OpStore, OpAtomicStore:
				p, x := v.Args[0], v.Args[1]
				if und[p.ID] != 0 {
					return 0, 0, ub("store through undef pointer (v%d)", v.ID)
				}
				if err := it.store(get(p), x.Type, get(x), und[x.ID]); err != nil {
					return 0, 0, fmt.Errorf("%s v%d: %w", f.Name, v.ID, err)
				}
			case OpAtomicAdd, OpAtomicXchg:
				p, x := v.Args[0], v.Args[1]
				if und[p.ID] != 0 {
					return 0, 0, ub("atomic through undef pointer")
				}
				old, ou, err := it.load(get(p), v.Type)
				if err != nil {
					return 0, 0, err
				}
				nv, nu := get(x), und[x.ID]
				if v.Op == OpAtomicAdd {
					nv = Mask(v.Type, old+nv)
					if nu != 0 || ou != 0 {
						nu = fullMask(v.Type)
					}
				}
				if err := it.store(get(p), v.Type, nv, nu); err != nil {
					return 0, 0, err
				}
				r, u = old, ou
			case OpAtomicCAS:
				p, e, x := v.Args[0], v.Args[1], v.Args[2]
				if und[p.ID] != 0 || und[e.ID] != 0 {
					return 0, 0, ub("cas with undef operand")
				}
				old, ou, err := it.load(get(p), e.Type)
				if err != nil {
					return 0, 0, err
				}
				if ou != 0 {
					return 0, 0, ub("cas on undefined memory")
				}
				if old == get(e) {
					if err := it.store(get(p), x.Type, get(x), und[x.ID]); err != nil {
						return 0, 0, err
					}
					r = 1
				}
			case OpFence:
			case OpMemcpy, OpMemmove, OpMemset:
				d, s, sz := v.Args[0], v.Args[1], v.Args[2]
				if und[sz.ID] != 0 || und[d.ID] != 0 || (v.Op != OpMemset && und[s.ID] != 0) {
					return 0, 0, ub("%s with undef operand (v%d)", v.Op, v.ID)
				}
				var err error
				if v.Op == OpMemset {
					err = it.setMem(get(d), byte(get(s)), und[s.ID] != 0, int64(get(sz)))
				} else {
					err = it.copyMem(get(d), get(s), int64(get(sz)), v.Op == OpMemmove)
				}
				if err != nil {
					return 0, 0, fmt.Errorf("%s v%d: %w", f.Name, v.ID, err)
				}
			case OpCall, OpCallInd:
				var callee *Func
				cargs := v.Args
				if v.Op == OpCall {
					callee = it.funcs[v.Sym]
					if callee == nil {
						return 0, 0, ub("call to unknown function %s", v.Sym)
					}
				} else {
					fp := v.Args[0]
					if und[fp.ID] != 0 {
						return 0, 0, ub("indirect call through undef")
					}
					a := get(fp)
					id := a >> 32
					if a&0xffffffff != 0 || id >= uint64(len(it.objs)) || it.objs[id].kind != objFunc {
						return 0, 0, ub("indirect call to non-function %#x", a)
					}
					callee = it.objs[id].fn
					cargs = v.Args[1:]
				}
				av := make([]uint64, len(cargs))
				au := make([]umask, len(cargs))
				at := make([]Type, len(cargs))
				for k, a := range cargs {
					av[k], au[k], at[k] = vals[a.ID], und[a.ID], a.Type
				}
				var err error
				r, u, err = it.call(callee, av, au, at, v.Sig)
				if err != nil {
					return 0, 0, err
				}
				r = Mask(v.Type, r)
				u &= fullMask(v.Type)
			case OpCopy:
				r, u = get(v.Args[0]), und[v.Args[0].ID]
			default:
				// pure computation
				na := len(v.Args)
				var a []uint64
				if na <= len(abuf) {
					a = abuf[:na]
				} else {
					a = make([]uint64, na)
				}
				any := false
				for k, x := range v.Args {
					a[k] = vals[x.ID]
					if und[x.ID] != 0 {
						any = true
					}
				}
				switch {
				case !any:
				case v.Op == OpSelect && und[v.Args[0].ID] == 0:
					// only the chosen operand matters
					if a[0]&1 != 0 {
						u = und[v.Args[1].ID]
					} else {
						u = und[v.Args[2].ID]
					}
				case v.Op == OpBitcast:
					u = und[v.Args[0].ID] & fullMask(v.Type)
				case v.Op == OpTrunc:
					// the low bytes only; an i1 is bit 0 of byte 0, so a
					// flag loaded with the padding after it (a widened load
					// of a nullable's has-byte) is defined when that byte is
					u = und[v.Args[0].ID] & fullMask(v.Type)
				case v.Op == OpZExt && v.Args[0].Type != I1:
					u = und[v.Args[0].ID]
				case (v.Op == OpAnd || v.Op == OpOr || v.Op == OpXor) && v.Type != I1:
					// bytewise: byte i of the result depends on byte i only
					u = (und[v.Args[0].ID] | und[v.Args[1].ID]) & fullMask(v.Type)
				case (v.Op == OpShl || v.Op == OpLShr) && v.Type != I1 && und[v.Args[1].ID] == 0 &&
					(a[1]%uint64(v.Type.Bits()))%8 == 0:
					// whole-byte shifts move the undefined bytes along
					k := uint((a[1] % uint64(v.Type.Bits())) / 8)
					if v.Op == OpShl {
						u = (und[v.Args[0].ID] << k) & fullMask(v.Type)
					} else {
						u = und[v.Args[0].ID] >> k
					}
				case v.Op == OpSExt && v.Args[0].Type != I1:
					src := v.Args[0].Type
					if und[v.Args[0].ID]&(1<<uint(src.Size()-1)) != 0 {
						u = fullMask(v.Type)
					} else {
						u = und[v.Args[0].ID]
					}
				default:
					u = fullMask(v.Type)
				}
				at := Void
				if na > 0 {
					at = v.Args[0].Type
				}
				switch v.Op {
				case OpSDiv, OpUDiv, OpSRem, OpURem:
					if und[v.Args[1].ID] != 0 {
						return 0, 0, ub("division by undef (v%d)", v.ID)
					}
				}
				var ok bool
				r, ok = Fold(v.Op, v.Type, at, v.AuxInt, a)
				if !ok {
					switch v.Op {
					case OpSDiv, OpUDiv, OpSRem, OpURem:
						if u == 0 {
							return 0, 0, ub("division by zero or overflow (v%d in %s)", v.ID, f.Name)
						}
					case OpFPToSI, OpFPToUI:
						u = fullMask(v.Type)
					default:
						return 0, 0, ub("cannot evaluate %s", v.LongString())
					}
				}
			}
			vals[v.ID], und[v.ID] = r, u
		}
		switch b.Kind {
		case BlockPlain:
			prev, prevSucc = b, 0
			b = b.Succs[0]
		case BlockIf:
			c := b.Controls[0]
			if und[c.ID] != 0 {
				return 0, 0, ub("branch on undef in %s b%d", f.Name, b.ID)
			}
			prev = b
			if vals[c.ID]&1 != 0 {
				prevSucc = 0
			} else {
				prevSucc = 1
			}
			b = b.Succs[prevSucc]
		case BlockSwitch:
			c := b.Controls[0]
			if und[c.ID] != 0 {
				return 0, 0, ub("switch on undef in %s b%d", f.Name, b.ID)
			}
			x := vals[c.ID]
			k := len(b.SwitchVals)
			for i, sv := range b.SwitchVals {
				if Mask(c.Type, uint64(sv)) == x {
					k = i
					break
				}
			}
			prev, prevSucc = b, k
			b = b.Succs[k]
		case BlockRet:
			if len(b.Controls) == 0 {
				return 0, 0, nil
			}
			c := b.Controls[0]
			return vals[c.ID], und[c.ID], nil
		case BlockUnreachable:
			return 0, 0, ub("reached unreachable in %s b%d", f.Name, b.ID)
		}
	}
}

// ---------------------------------------------------------------------------
// libc subset

var builtinExterns map[string]Extern

func f64arg(x uint64) float64 { return math.Float64frombits(x) }

func init() {
	math1 := func(fn func(float64) float64) Extern {
		return func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return math.Float64bits(fn(f64arg(a[0]))), nil
		}
	}
	math2 := func(fn func(float64, float64) float64) Extern {
		return func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return math.Float64bits(fn(f64arg(a[0]), f64arg(a[1]))), nil
		}
	}
	builtinExterns = map[string]Extern{
		"malloc": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return uint64(it.newObj(int64(a[0]), objHeap, "malloc")) << 32, nil
		},
		"calloc": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return it.Alloc(int64(a[0] * a[1])), nil
		},
		"realloc": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			id := it.newObj(int64(a[1]), objHeap, "realloc")
			if a[0] != 0 {
				o, off, err := it.span(a[0], 0, false)
				if err != nil || off != 0 || o.kind != objHeap {
					return 0, ub("realloc of invalid pointer")
				}
				n := copy(it.objs[id].data, o.data)
				copy(it.objs[id].def, o.def[:n])
				o.dead = true
			}
			return uint64(id) << 32, nil
		},
		"free": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			if a[0] == 0 {
				return 0, nil
			}
			o, off, err := it.span(a[0], 0, false)
			if err != nil || off != 0 || o.kind != objHeap {
				return 0, ub("free of invalid pointer %#x", a[0])
			}
			o.dead = true
			return 0, nil
		},
		"memcpy": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return a[0], it.copyMem(a[0], a[1], int64(a[2]), false)
		},
		"memmove": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return a[0], it.copyMem(a[0], a[1], int64(a[2]), true)
		},
		"memset": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return a[0], it.setMem(a[0], byte(a[1]), false, int64(a[2]))
		},
		"memcmp": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			x, err := it.Read(a[0], int64(a[2]))
			if err != nil {
				return 0, err
			}
			y, err := it.Read(a[1], int64(a[2]))
			if err != nil {
				return 0, err
			}
			return uint64(int64(bytes.Compare(x, y))), nil
		},
		"strlen": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			s, err := it.CString(a[0])
			return uint64(len(s)), err
		},
		"strcmp": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			x, err := it.CString(a[0])
			if err != nil {
				return 0, err
			}
			y, err := it.CString(a[1])
			if err != nil {
				return 0, err
			}
			return uint64(int64(strings.Compare(x, y))), nil
		},
		"write": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			b, err := it.Read(a[1], int64(a[2]))
			if err != nil {
				return 0, err
			}
			switch int32(a[0]) {
			case 1:
				it.Stdout.Write(b)
			case 2:
				it.Stderr.Write(b)
			default:
				return uint64(^uint64(0)), nil
			}
			return a[2], nil
		},
		"puts": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			s, err := it.CString(a[0])
			if err != nil {
				return 0, err
			}
			it.Stdout.WriteString(s)
			it.Stdout.WriteByte('\n')
			return 1, nil
		},
		"putchar": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			it.Stdout.WriteByte(byte(a[0]))
			return a[0] & 0xff, nil
		},
		"printf": func(it *Interpreter, a []uint64, t []Type) (uint64, error) {
			s, err := it.printf(a, t)
			if err != nil {
				return 0, err
			}
			it.Stdout.WriteString(s)
			return uint64(len(s)), nil
		},
		"snprintf": func(it *Interpreter, a []uint64, t []Type) (uint64, error) {
			s, err := it.printf(a[2:], t[2:])
			if err != nil {
				return 0, err
			}
			n := int64(a[1])
			if n > 0 {
				w := s
				if int64(len(w)) >= n {
					w = w[:n-1]
				}
				if err := it.Write(a[0], append([]byte(w), 0)); err != nil {
					return 0, err
				}
			}
			return uint64(len(s)), nil
		},
		"sprintf": func(it *Interpreter, a []uint64, t []Type) (uint64, error) {
			s, err := it.printf(a[1:], t[1:])
			if err != nil {
				return 0, err
			}
			return uint64(len(s)), it.Write(a[0], append([]byte(s), 0))
		},
		"strtod": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			s, err := it.CString(a[0])
			if err != nil {
				return 0, err
			}
			t := strings.TrimLeft(s, " \t\n")
			skip := len(s) - len(t)
			// longest prefix that parses
			n, v := 0, 0.0
			for k := len(t); k > 0; k-- {
				if f, perr := strconv.ParseFloat(t[:k], 64); perr == nil {
					n, v = k+skip, f
					break
				}
			}
			if a[1] != 0 {
				if err := it.WriteInt(a[1], 8, a[0]+uint64(n)); err != nil {
					return 0, err
				}
			}
			return math.Float64bits(v), nil
		},
		"sysconf": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return 4, nil // e.g. _SC_NPROCESSORS_ONLN
		},
		"isatty": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) { return 0, nil },
		"abort": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return 0, &Trap{Kind: "abort", Msg: "abort()"}
		},
		"exit": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return 0, &ExitError{Code: int(int32(a[0]))}
		},
		"_exit": func(it *Interpreter, a []uint64, _ []Type) (uint64, error) {
			return 0, &ExitError{Code: int(int32(a[0]))}
		},
		"sqrt":  math1(math.Sqrt),
		"sin":   math1(math.Sin),
		"cos":   math1(math.Cos),
		"tan":   math1(math.Tan),
		"exp":   math1(math.Exp),
		"log":   math1(math.Log),
		"floor": math1(math.Floor),
		"ceil":  math1(math.Ceil),
		"fabs":  math1(math.Abs),
		"round": math1(math.Round),
		"trunc": math1(math.Trunc),
		"pow":   math2(math.Pow),
		"fmod":  math2(math.Mod),
		"atan2": math2(math.Atan2),
		"asin":  math1(math.Asin),
		"acos":  math1(math.Acos),
		"atan":  math1(math.Atan),
		"log2":  math1(math.Log2),
		"log10": math1(math.Log10),
	}
}

func cfloat(x float64, verb byte, flags string, width, prec int) string {
	if math.IsInf(x, 0) || math.IsNaN(x) {
		var s string
		switch {
		case math.IsNaN(x):
			s = "nan"
		case x > 0:
			s = "inf"
			if strings.Contains(flags, "+") {
				s = "+inf"
			}
		default:
			s = "-inf"
		}
		if verb >= 'A' && verb <= 'Z' {
			s = strings.ToUpper(s)
		}
		f := strings.ReplaceAll(flags, "0", "")
		return fmt.Sprintf("%"+f+"*s", width, s)
	}
	if prec < 0 {
		prec = 6
	}
	if (verb == 'g' || verb == 'G') && prec == 0 {
		prec = 1
	}
	return fmt.Sprintf("%"+flags+"*.*"+string(verb), width, prec, x)
}

// printf formats a C printf call (a[0] is the format string address).
func (it *Interpreter) printf(a []uint64, t []Type) (string, error) {
	format, err := it.CString(a[0])
	if err != nil {
		return "", err
	}
	ai := 1
	next := func() (uint64, Type, error) {
		if ai >= len(a) {
			return 0, Void, ub("printf: missing argument")
		}
		ai++
		return a[ai-1], t[ai-1], nil
	}
	var out strings.Builder
	for i := 0; i < len(format); i++ {
		c := format[i]
		if c != '%' {
			out.WriteByte(c)
			continue
		}
		i++
		if i >= len(format) {
			break
		}
		if format[i] == '%' {
			out.WriteByte('%')
			continue
		}
		flags := ""
		for i < len(format) && strings.IndexByte("-+ #0", format[i]) >= 0 {
			flags += string(format[i])
			i++
		}
		width, prec := 0, -1
		if i < len(format) && format[i] == '*' {
			w, _, err := next()
			if err != nil {
				return "", err
			}
			width = int(int32(w))
			i++
		}
		for i < len(format) && format[i] >= '0' && format[i] <= '9' {
			width = width*10 + int(format[i]-'0')
			i++
		}
		if i < len(format) && format[i] == '.' {
			i++
			prec = 0
			if i < len(format) && format[i] == '*' {
				p, _, err := next()
				if err != nil {
					return "", err
				}
				prec = int(int32(p))
				i++
			}
			for i < len(format) && format[i] >= '0' && format[i] <= '9' {
				prec = prec*10 + int(format[i]-'0')
				i++
			}
		}
		long := 0
		for i < len(format) && strings.IndexByte("hlLqjzt", format[i]) >= 0 {
			switch format[i] {
			case 'l', 'q', 'j', 'z', 't', 'L':
				long = 2
			case 'h':
				if long == -1 {
					long = -2
				} else {
					long = -1
				}
			}
			i++
		}
		if i >= len(format) {
			break
		}
		verb := format[i]
		precStr := ""
		if prec >= 0 {
			precStr = "." + strconv.Itoa(prec)
		}
		switch verb {
		case 'd', 'i', 'u', 'x', 'X', 'o':
			x, _, err := next()
			if err != nil {
				return "", err
			}
			var s int64
			var u uint64
			switch long {
			case 2:
				s, u = int64(x), x
			case -1:
				s, u = int64(int16(x)), uint64(uint16(x))
			case -2:
				s, u = int64(int8(x)), uint64(uint8(x))
			default:
				s, u = int64(int32(x)), uint64(uint32(x))
			}
			gv := string(verb)
			if verb == 'i' {
				gv = "d"
			}
			if verb == 'u' {
				gv = "d"
			}
			f := "%" + flags + strconv.Itoa(width) + precStr + gv
			if prec >= 0 {
				f = "%" + strings.ReplaceAll(flags, "0", "") + strconv.Itoa(width) + precStr + gv
			}
			if verb == 'd' || verb == 'i' {
				out.WriteString(fmt.Sprintf(f, s))
			} else {
				out.WriteString(fmt.Sprintf(f, u))
			}
		case 'c':
			x, _, err := next()
			if err != nil {
				return "", err
			}
			out.WriteString(fmt.Sprintf("%"+flags+strconv.Itoa(width)+"c", rune(byte(x))))
		case 's':
			x, _, err := next()
			if err != nil {
				return "", err
			}
			var s string
			if x == 0 {
				s = "(null)"
			} else {
				if prec >= 0 {
					b := make([]byte, 0, prec)
					for k := 0; k < prec; k++ {
						ch, err := it.ReadInt(x+uint64(k), 1)
						if err != nil {
							return "", err
						}
						if ch == 0 {
							break
						}
						b = append(b, byte(ch))
					}
					s = string(b)
				} else if s, err = it.CString(x); err != nil {
					return "", err
				}
			}
			out.WriteString(fmt.Sprintf("%"+flags+strconv.Itoa(width)+"s", s))
		case 'p':
			x, _, err := next()
			if err != nil {
				return "", err
			}
			s := "(nil)"
			if x != 0 {
				s = fmt.Sprintf("0x%x", x)
			}
			out.WriteString(fmt.Sprintf("%"+flags+strconv.Itoa(width)+"s", s))
		case 'f', 'F', 'e', 'E', 'g', 'G':
			x, tt, err := next()
			if err != nil {
				return "", err
			}
			fv := math.Float64frombits(x)
			if tt == F32 {
				fv = float64(math.Float32frombits(uint32(x)))
			}
			v := verb
			if v == 'F' {
				v = 'f'
			}
			out.WriteString(cfloat(fv, v, flags, width, prec))
		default:
			out.WriteByte('%')
			out.WriteByte(verb)
		}
	}
	return out.String(), nil
}
