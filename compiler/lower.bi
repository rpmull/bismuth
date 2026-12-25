// lower: lowering of checked Bismuth to the IR (a port of lower.go). The
// rest is in lexpr (lower_expr.go), lcall (lower_call.go), lstmt
// (lower_stmt.go), lserde (lower_serde.go), lvirt (lower_virtual.go) and
// ldebug (lower_debug.go), as free functions over a ref Lower.
//
// Value model. Every Bismuth type is either a scalar (bool, integers,
// floats, char, plain enums, raw pointers, ranged/distinct of those) held
// in an SSA value, or an aggregate (str, structs, payload enums, nullables,
// tuples, arrays, closures) that lives in memory and is handled through a
// pointer. Every local variable gets an Alloca; the optimizer's mem2reg and
// SROA promote them.
//
// Ownership. An expression result is either owned (a fresh value the
// consumer must store or drop) or borrowed (a pointer to an existing
// place). Owned aggregates live in unregistered temporaries; consuming one
// is a memcpy (a move). Borrowed values are copied (copy glue) when an
// owned value is needed. Drops run at scope exit, on every path,
// interleaved with defers.
//
// State. Go's L.fs (the function being built) is `L.fs`, an Lfn; building
// another function meanwhile pushes it on L.saved. The function itself is
// `L.m.funcs[L.fs.fi]`; the helpers below wrap the IR calls lowering makes.

import util;
import ast;
import types;
import checker;
import ccall;
import mir.ir;
import mir.verify;
import lexpr;
import lcall;
import lstmt;
import lserde;
import lvirt;
import ldebug;
import lunwind;

// frame kinds
const FR_FN = 0;
const FR_SCOPE = 1;
const FR_TEMPS = 2;
const FR_LOOP = 3;
// the by-value arguments of a call being lowered (owned values the callee
// takes over), or the fields, payload or StrBuf of a struct literal,
// variant or interpolated string being built: dropped only by an exit out
// of a later part (a `?` in a later argument, #515, #521)
const FR_ARGS = 4;
// a labelled block: break name leaves it (brk)
const FR_LABEL = 5;

// Lframe is a scope of drops and defers. actions: (ptr, type) drops or
// defer statements (aDefer >= 0); temps: registered temporaries; stubs:
// early-exit edges (block, next) that must run this frame's temp drops.

// a shared library's entry points (genLibraryEntry)
const LIB_INIT = "__bismuth_library_init";
const LIB_FINI = "__bismuth_library_fini";
const LIB_DLLMAIN = "__bismuth_dllmain";

struct Lframe {
    int kind;
    List<int> aPtr;
    List<int> aType;
    List<int> aDefer;
    List<int> tPtr;
    List<int> tType;
    List<int> sB;
    List<int> sNext;
    int brk;
    int cont;
    int startB;
    int startIdx;
    // a labelled loop's or block's name, for break name and continue name
    str label;
}

fn newFrame(int kind) : Lframe {
    Lframe {
        kind: kind, aPtr: List<int>(), aType: List<int>(), aDefer: List<int>(), tPtr: List<int>(), tType: List<int>(),
        sB: List<int>(), sNext: List<int>(), brk: -1, cont: -1, startB: -1, startIdx: 0, label: "",
    }
}

// Lfn is the state of the function being built: the IR function (index
// in m.funcs), the current block (-1 after a terminator), the checker
// context, the result type, the sret and env parameters, the frames, the
// storage of each local (by symbol id) and of each binding's place.
struct Lfn {
    int fi;
    int b;
    int ctx;
    int ret;
    int sret;
    int env;
    List<Lframe> frames;
    util.IntMap locals;
    util.IntMap bind;
    int allocaAt;
    int inst;
    bool isMain;
    int pos;
    List<bool> orphan;
    // tail: the if, match or block being lowered as the function's result,
    // whose value may move a local out (nothing reads the local after)
    int tail;
    // locals moved out (their slot, and the block the move ended in): a
    // drop the move dominates is left out (lstmt.movedBefore), so the
    // slot dies at the move instead of at the end of its scope (#507)
    List<int> movedP;
    List<int> movedB;
    // unwind: calls get the check that unwinds a cancelled task (lunwind):
    // a function whose body is not unsafe; noUnwind > 0 inside unsafe
    // blocks and cleanup code, which get none
    bool unwind;
    int noUnwind;
    // labels (#799): the name the next loop frame takes, and the goto marks
    // of the blocks being lowered (name, node, IR block, the frame index of
    // the block's scope)
    str nextLabel;
    List<str> gtNames;
    List<int> gtNodes;
    List<int> gtBlocks;
    List<int> gtFrames;
    // handle copies lowered as the local they copy (#777): the N_LET
    // nodes (lstmt.markBorrows) and the symbols they bind
    util.IntMap borrowLets;
    util.IntMap borrowSyms;
    // the locals markBorrows rules out and the ones it may use (the
    // function's parameters and lets), for lstmt.lendable
    util.IntMap borrowDisq;
    util.IntMap borrowOwn;
}

fn newLfn(int fnIdx, int b, int allocaAt) : Lfn {
    Lfn {
        fi: fnIdx, b: b, ctx: -1, ret: types.K_VOID, sret: -1, env: -1, frames: List<Lframe>(), locals: util.IntMap.new(), bind: util.IntMap.new(),
        allocaAt: allocaAt, inst: -1, isMain: false, pos: 0, orphan: List<bool>(), tail: -1,
        movedP: List<int>(), movedB: List<int>(), unwind: false, noUnwind: 0,
        nextLabel: "", gtNames: List<str>(), gtNodes: List<int>(), gtBlocks: List<int>(), gtFrames: List<int>(),
        borrowLets: util.IntMap.new(), borrowSyms: util.IntMap.new(), borrowDisq: util.IntMap.new(), borrowOwn: util.IntMap.new(),
    }
}

// lval is an expression's lowered value: a scalar, or a pointer to an
// aggregate (agg), which the consumer owns when owned.
struct Lval {
    int v;
    bool agg;
    bool owned;
}

fn lv(int v, bool agg, bool owned) : Lval { Lval { v: v, agg: agg, owned: owned } }

// sigShape is a Bismuth function's IR signature: [sret] [env] [self]
// params...
struct SigShape {
    List<int> params;
    int ret;
    bool sret;
    bool env;
}

struct Lower {
    checker.Checker c;
    ir.Module m;

    // the vtable symbol of each struct with virtual methods
    util.IntMap vtables;
    List<str> vtNames;

    util.IntMap fnNames;
    List<str> names;
    util.IntMap fnIR;
    List<int> queue;
    int queueHead;
    util.StrMap used;

    util.StrMap glue;
    // queued glue: genGlue(kind, t, fn) or genSerde(dec, rw, t, fn)
    List<bool> gqSerde;
    List<str> gqKind;
    List<int> gqT;
    List<int> gqRw;
    List<bool> gqDec;
    List<int> gqFn;
    int gqHead;
    util.StrMap strLits;
    util.IntMap lamFn;
    util.IntMap thunks;
    util.IntMap cThunks;      // C-convention wrappers core.fnAddr gives C (Win64)
    // the parameters each function instance only borrows (lstmt.borrowMask)
    util.IntMap paramBorrow;

    Lfn fs;
    List<Lfn> saved;
    // the signatures setSig gave the function sigFn, to their indices
    Map<ir.Sig, int> sigIdx = Map<ir.Sig, int>();
    int sigFn = -1;

    List<int> pendingVariadic;

    bool checks;
    // library: a shared library (--library), whose entry runs the runtime's
    // setup when it is loaded instead of a main
    bool library = false;
    // function instances whose bodies are not lowered: the language server
    // lowered them already, on the base its analysis continues (#725), and
    // lowers only for the errors lowering reports
    util.IntMap skipBodies = util.IntMap.new();
    // and every function instance below skipBelow: a base not lowered yet
    int skipBelow = 0;
    // simd: the target lowers integer vectors to SIMD instructions
    // (core.simdNative(); x86-64's SSE2 and AVX2, arm64's NEON)
    bool simd;
    int labelN;
    int curPos;

    // debug information
    bool debug;
    str posFile;
    int posIdx;
    util.IntMap dbgTypes;

    // scratch results for ported functions with several results
    int out1;
    int out2;
    bool outOk;

    // hfaOf's and eightClasses' results and walk state
    int hfaN;
    int hfaElem;
    List<int> hfaOff;
    bool hfaOk;
    bool ecFloat0;
    bool ecFloat1;

    // the unwind checks (lunwind.after): each one's function, block, call,
    // slow block and four values (address, load, zero, compare)
    List<int> ucF = List<int>();
    List<int> ucB = List<int>();
    List<int> ucCall = List<int>();
    List<int> ucSlow = List<int>();
    List<int> ucVals = List<int>();
    // functions marked @unwinds (std's taskUnwind) and @nounwind
    util.StrMap unwindRoots = util.StrMap.new();
    util.StrMap unwindOpaque = util.StrMap.new();
    int unwindEnterFi = -1;
    int unwindLeaveFi = -1;
}

// newLower takes the checker over (c is left empty); callers take it
// back from L.c.
fn newLower(ref checker.Checker c) : Lower {
    var L = Lower {
        c: mem.take(c), m: ir.newModule(), vtables: util.IntMap.new(), vtNames: List<str>(), fnNames: util.IntMap.new(), names: List<str>(),
        fnIR: util.IntMap.new(), queue: List<int>(), queueHead: 0, used: util.StrMap.new(), glue: util.StrMap.new(),
        gqSerde: List<bool>(), gqKind: List<str>(), gqT: List<int>(), gqRw: List<int>(), gqDec: List<bool>(), gqFn: List<int>(), gqHead: 0,
        strLits: util.StrMap.new(), lamFn: util.IntMap.new(), thunks: util.IntMap.new(), cThunks: util.IntMap.new(), paramBorrow: util.IntMap.new(), fs: newLfn(-1, -1, 0), saved: List<Lfn>(),
        pendingVariadic: List<int>(), checks: true, simd: true, labelN: 0, curPos: -1, debug: false, posFile: "", posIdx: 0, dbgTypes: util.IntMap.new(),
        out1: 0, out2: 0, outOk: false, hfaN: 0, hfaElem: 0, hfaOff: List<int>(), hfaOk: true, ecFloat0: true, ecFloat1: true,
    };
    ref L.used.put("main", 1);
    ref L.used.put(LIB_INIT, 1);
    ref L.used.put(LIB_FINI, 1);
    ref L.used.put(LIB_DLLMAIN, 1);
    ref L.used.put("_start", 1);
    L
}

impl Lower {
    // ---------------------------------------------------------------- function state

    // enterFn starts building function fn (saving the current one).
    fn enterFn(ref self, view Lfn fs) {
        ref self.saved.push(self.fs);
        self.fs = fs;
    }

    // leaveFn returns to the function built before enterFn.
    fn leaveFn(ref self) {
        self.fs = self.saved[self.saved.len() - 1];
        ref self.saved.truncate(self.saved.len() - 1);
    }

    fn errorf(ref self, str msg) { ref self.c.errf(-1, msg); }

    // ---------------------------------------------------------------- layout

    // scalarOf is the IR scalar type of t, or -1 for aggregates.
    fn scalarOf(ref self, int t) : int {
        let k = self.c.ty.kind[t];
        if k == types.T_PRIM {
            if t == types.K_BOOL { return ir.I1; }
            if t == types.K_I8 || t == types.K_U8 { return ir.I8; }
            if t == types.K_I16 || t == types.K_U16 { return ir.I16; }
            if t == types.K_I32 || t == types.K_U32 || t == types.K_CHAR { return ir.I32; }
            if t == types.K_I64 || t == types.K_U64 || t == types.K_UINT { return ir.I64; }
            if t == types.K_F32 || t == types.K_UFLOAT { return ir.F32; }
            if t == types.K_F64 { return ir.F64; }
            if t == types.K_VOID || t == types.K_NEVER { return ir.VOID; }
            if t == types.K_NULL { return ir.PTR; }
            return -1;
        }
        if k == types.T_RANGED || k == types.T_DISTINCT { return ref self.scalarOf(self.c.ty.elem[t]); }
        if k == types.T_PTR || k == types.T_CFN { return ir.PTR; }
        if k == types.T_ENUM {
            ref self.c.resolveEnum(t);
            if !self.c.ty.hasPayload(t) { return ir.I32; }
            return -1;
        }
        if k == types.T_CNAMED {
            let ri = self.c.ty.info[t];
            if self.c.ty.rCKind[ri] == "enum" || self.c.ty.elem[t] >= 0 {
                if self.c.ty.elem[t] >= 0 { return ref self.scalarOf(self.c.ty.elem[t]); }
                return ir.I32;
            }
            return -1;
        }
        if k == types.T_RANGE { return ref self.scalarOf(self.c.ty.elem[t]); }
        -1
    }

    fn isAgg(ref self, int t) : bool { ref self.scalarOf(t) < 0 }

    // sizeOf is t's size; its alignment is left in out1.
    fn sizeOf(ref self, int t) : int {
        let k = self.c.ty.kind[t];
        if k == types.T_CNAMED { return ref self.cLayout(t); }
        if k == types.T_STRUCT {
            ref self.c.resolveStruct(t);
            let si = self.c.ty.info[t];
            if self.c.ty.sSize[si] < 0 { ref self.structLayoutWithC(t); }
            self.out1 = self.c.ty.sAlign[si];
            return self.c.ty.sSize[si];
        }
        let s = ref self.c.sizeOf(t);
        if s < 0 {
            // aggregates containing C types
            if k == types.T_NULLABLE {
                let es = ref self.sizeOf(self.c.ty.elem[t]);
                let ea = self.out1;
                self.out1 = ea;
                return types.alignUp(es + 1, ea);
            }
            if k == types.T_ARRAY {
                let es = ref self.sizeOf(self.c.ty.elem[t]);
                return es * self.c.ty.n[t];
            }
            if k == types.T_TUPLE {
                var off = 0;
                var maxA = 1;
                for e in self.c.ty.listOf(t) {
                    let es = ref self.sizeOf(e);
                    let ea = self.out1;
                    off = types.alignUp(off, ea) + es;
                    if ea > maxA { maxA = ea; }
                }
                self.out1 = maxA;
                return types.alignUp(off, maxA);
            }
            self.out1 = 8;
            return 8;
        }
        var a = self.c.lastAlign;
        if a == 0 { a = 1; }
        self.out1 = a;
        s
    }

    fn alignOf(ref self, int t) : int {
        ref self.sizeOf(t);
        self.out1
    }

    // structLayoutWithC lays out a struct with C-typed fields.
    fn structLayoutWithC(ref self, int st) {
        let si = self.c.ty.info[st];
        let base = self.c.ty.sBase[si];
        if base >= 0 && self.c.ty.sSize[self.c.ty.info[base]] < 0 { ref self.structLayoutWithC(base); }
        var off = 0;
        var maxA = 1;
        var first = 0;
        if base >= 0 {
            let bi = self.c.ty.info[base];
            off = self.c.ty.sSize[bi];
            maxA = self.c.ty.sAlign[bi];
            first = self.c.ty.sFields[bi].len();
        } else if self.c.ty.sPoly[si] {
            off = 8;
            maxA = 8;
        }
        var i = first;
        while i < self.c.ty.sFields[si].len() {
            let f = self.c.ty.sFields[si][i];
            i += 1;
            let sz = ref self.sizeOf(self.c.ty.fType[f]);
            var al = self.out1;
            off += self.c.ty.fPadPre[f];
            if self.c.ty.sPacked[si] { al = 1; }
            if self.c.ty.fAlign[f] > 0 { al = self.c.ty.fAlign[f]; }
            off = types.alignUp(off, al);
            self.c.ty.fOffset[f] = off;
            off += sz;
            if al > maxA { maxA = al; }
        }
        off += self.c.ty.sTailPad[si];
        off = ref self.c.placeLive(st, off);
        self.c.ty.sSize[si] = types.alignUp(off, maxA);
        self.c.ty.sAlign[si] = maxA;
    }

    // cLayout lays out a C named type (once) and returns its size; the
    // alignment is left in out1. Field offsets go to fOffset.
    fn cLayout(ref self, int ct) : int {
        let ri = self.c.ty.info[ct];
        let kind = self.c.ty.rCKind[ri];
        if self.c.ty.rLo[ri] > 0 {
            self.out1 = self.c.ty.rHi[ri];
            return self.c.ty.rLo[ri];
        }
        if kind == "enum" || self.c.ty.elem[ct] >= 0 {
            self.out1 = 4;
            return 4;
        }
        if kind == "opaque" {
            ref self.errorf("C type {self.c.typeStr(ct)} is opaque; it can only be used through a pointer");
            self.out1 = 8;
            return 8;
        }
        var off = 0;
        var maxA = 1;
        var maxS = 0;
        var fi = 0;
        while fi < self.c.ty.rFields[ri].len() {
            let f = self.c.ty.rFields[ri][fi];
            fi += 1;
            let sz = ref self.sizeOf(self.c.ty.fType[f]);
            let al = self.out1;
            if kind == "union" {
                self.c.ty.fOffset[f] = 0;
                if sz > maxS { maxS = sz; }
            } else {
                off = types.alignUp(off, al);
                self.c.ty.fOffset[f] = off;
                off += sz;
            }
            if al > maxA { maxA = al; }
        }
        if kind == "union" { off = maxS; }
        let s = types.alignUp(off, maxA);
        self.c.ty.rLo[ri] = s;
        self.c.ty.rHi[ri] = maxA;
        self.out1 = maxA;
        s
    }

    fn fieldOffset(ref self, int owner, int f) : int {
        if self.c.ty.kind[owner] == types.T_CNAMED {
            ref self.cLayout(owner);
            return self.c.ty.fOffset[f];
        }
        if self.c.ty.kind[owner] == types.T_STRUCT { ref self.sizeOf(owner); }
        self.c.ty.fOffset[f]
    }

    // enumPayloadBase: the tag is an i32 at 0, the payload starts here.
    fn enumPayloadBase(ref self, int e) : int {
        var maxA = 4;
        let ei = self.c.ty.info[e];
        var vi = 0;
        while vi < self.c.ty.eVariants[ei].len() {
            let v = self.c.ty.eVariants[ei][vi];
            var fi = 0;
            while fi < self.c.ty.vFields[v].len() {
                let a = ref self.alignOf(self.c.ty.fType[self.c.ty.vFields[v][fi]]);
                if a > maxA { maxA = a; }
                fi += 1;
            }
            vi += 1;
        }
        types.alignUp(4, maxA)
    }

    fn variantFieldOffset(ref self, int v, int idx) : int {
        var off = ref self.enumPayloadBase(self.c.ty.vEnum[v]);
        var i = 0;
        while i < self.c.ty.vFields[v].len() {
            let f = self.c.ty.vFields[v][i];
            let s = ref self.sizeOf(self.c.ty.fType[f]);
            off = types.alignUp(off, self.out1);
            if i == idx { return off; }
            off += s;
            i += 1;
        }
        off
    }

    fn tupleOffset(ref self, int t, int idx) : int {
        var off = 0;
        var i = 0;
        for e in self.c.ty.listOf(t) {
            let s = ref self.sizeOf(e);
            off = types.alignUp(off, self.out1);
            if i == idx { return off; }
            off += s;
            i += 1;
        }
        off
    }

    // ---------------------------------------------------------------- IR building

    // blk is the current block; code after a terminator gets an orphan
    // block (removed later).
    fn blk(ref self) : int {
        if self.fs.b < 0 {
            let b = ref self.m.funcs[self.fs.fi].newBlock(ir.BLOCK_PLAIN);
            self.m.funcs[self.fs.fi].bKind[b] = ir.BLOCK_UNREACHABLE;
            while self.fs.orphan.len() <= b { ref self.fs.orphan.push(false); }
            self.fs.orphan[b] = true;
            self.fs.b = b;
        }
        self.fs.b
    }

    fn isOrphan(view self, int b) : bool { b < self.fs.orphan.len() && self.fs.orphan[b] }

    fn emit(ref self, int op, int t, view List<int> args) : int {
        let b = ref self.blk();
        let v = ref self.m.funcs[self.fs.fi].append(b, op, t, args);
        self.m.funcs[self.fs.fi].vPos[v] = self.fs.pos;
        v
    }

    fn emit0(ref self, int op, int t) : int { ref self.emit(op, t, List<int>()) }

    fn emit1(ref self, int op, int t, int a) : int {
        var as = List<int>();
        ref as.push(a);
        ref self.emit(op, t, as)
    }

    fn emit2(ref self, int op, int t, int a, int b) : int {
        var as = List<int>();
        ref as.push(a);
        ref as.push(b);
        ref self.emit(op, t, as)
    }

    fn emit3(ref self, int op, int t, int a, int b, int c) : int {
        var as = List<int>();
        ref as.push(a);
        ref as.push(b);
        ref as.push(c);
        ref self.emit(op, t, as)
    }

    // value fields of the current function
    fn setAux(ref self, int v, int x) { self.m.funcs[self.fs.fi].vAuxInt[v] = x; }
    fn setAux2(ref self, int v, int x) { self.m.funcs[self.fs.fi].vAux2[v] = x; }
    fn setSym(ref self, int v, str s) { self.m.funcs[self.fs.fi].vSym[v] = s; }
    // setSig gives call v signature s, one the function already has when it
    // can: lowering makes a signature per call, and most calls in a
    // function share a few (#513)
    fn setSig(ref self, int v, view ir.Sig s) {
        let fi = self.fs.fi;
        if fi != self.sigFn {
            ref self.sigIdx.clear();
            self.sigFn = fi;
        }
        let have = self.sigIdx.get(s);
        if have != null {
            self.m.funcs[fi].vSig[v] = have;
            return;
        }
        let i = ref self.m.funcs[fi].addSig(s);
        ref self.sigIdx.set(s, i);
        self.m.funcs[fi].vSig[v] = i;
    }
    fn vtype(view self, int v) : int { self.m.funcs[self.fs.fi].vType[v] }
    fn vop(view self, int v) : int { self.m.funcs[self.fs.fi].vOp[v] }
    fn paramValue(view self, int i) : int { self.m.funcs[self.fs.fi].paramValues[i] }

    fn iconst(ref self, int t, int x) : int {
        let v = ref self.emit0(ir.OP_CONST, t);
        self.m.funcs[self.fs.fi].vAuxInt[v] = ir.normInt(t, x);
        v
    }

    fn fconst(ref self, int t, f64 x) : int {
        let v = ref self.emit0(ir.OP_CONST, t);
        self.m.funcs[self.fs.fi].vAuxFloat[v] = if t == ir.F32 { ir.roundF32(x) } else { x };
        v
    }

    fn i64(ref self, int x) : int { ref self.iconst(ir.I64, x) }

    fn ptrAdd(ref self, int p, int off) : int {
        if off == 0 { return p; }
        let o = ref self.i64(off);
        ref self.emit2(ir.OP_PTRADD, ir.PTR, p, o)
    }

    fn load(ref self, int t, int p) : int { ref self.emit1(ir.OP_LOAD, t, p) }
    fn store(ref self, int p, int v) { ref self.emit2(ir.OP_STORE, ir.VOID, p, v); }

    fn memcpy(ref self, int dst, int src, int n) {
        if n <= 0 || dst == src { return; }
        let nv = ref self.i64(n);
        ref self.emit3(ir.OP_MEMCPY, ir.VOID, dst, src, nv);
    }

    fn memzero(ref self, int dst, int n) {
        if n <= 0 { return; }
        let z = ref self.iconst(ir.I8, 0);
        let nv = ref self.i64(n);
        ref self.emit3(ir.OP_MEMSET, ir.VOID, dst, z, nv);
    }

    fn newBlock(ref self) : int { ref self.m.funcs[self.fs.fi].newBlock(ir.BLOCK_PLAIN) }

    // jump ends the current block with a goto.
    fn jump(ref self, int to) {
        if self.fs.b < 0 { return; }
        let b = self.fs.b;
        self.m.funcs[self.fs.fi].bKind[b] = ir.BLOCK_PLAIN;
        self.m.funcs[self.fs.fi].bPos[b] = self.fs.pos;
        ref self.m.funcs[self.fs.fi].addEdge(b, to);
        self.fs.b = -1;
    }

    fn branch(ref self, int cond, int t, int f) {
        if self.fs.b < 0 { return; }
        let b = self.fs.b;
        self.m.funcs[self.fs.fi].bKind[b] = ir.BLOCK_IF;
        self.m.funcs[self.fs.fi].bPos[b] = self.fs.pos;
        ref self.m.funcs[self.fs.fi].setControl(b, cond);
        ref self.m.funcs[self.fs.fi].addEdge(b, t);
        ref self.m.funcs[self.fs.fi].addEdge(b, f);
        self.fs.b = -1;
    }

    fn setBlock(ref self, int b) { self.fs.b = b; }

    fn unreachable(ref self) {
        if self.fs.b < 0 { return; }
        self.m.funcs[self.fs.fi].bKind[self.fs.b] = ir.BLOCK_UNREACHABLE;
        self.fs.b = -1;
    }

    // endRet ends the current block returning v (-1 for none).
    fn endRet(ref self, int v) {
        let b = self.fs.b;
        self.m.funcs[self.fs.fi].bKind[b] = ir.BLOCK_RET;
        ref self.m.funcs[self.fs.fi].setControl(b, v);
        self.fs.b = -1;
    }

    // alloca creates a stack slot in the entry block.
    fn alloca(ref self, int size, int align) : int {
        let s = if size <= 0 { 1 } else { size };
        let a = if align <= 0 { 1 } else { align };
        let v = ref self.m.funcs[self.fs.fi].newValue0(ir.OP_ALLOCA, ir.PTR);
        self.m.funcs[self.fs.fi].vAuxInt[v] = s;
        self.m.funcs[self.fs.fi].vAux2[v] = a;
        self.m.funcs[self.fs.fi].vPos[v] = self.fs.pos;
        let e = self.m.funcs[self.fs.fi].entry();
        ref self.m.funcs[self.fs.fi].insertAt(e, self.fs.allocaAt, v);
        self.fs.allocaAt += 1;
        v
    }

    fn ensureGlobal(ref self, str name, int size, int align) {
        if self.m.globalIndex(name) < 0 { ref self.m.addGlobal(ir.newGlobal(name, size, align)); }
    }

    fn globalAddr(ref self, str sym) : int {
        let ga = ref self.emit0(ir.OP_GLOBALADDR, ir.PTR);
        ref self.setSym(ga, sym);
        ga
    }

    fn threadedFlag(ref self) : int {
        ref self.ensureGlobal(THREADED_NAME, 8, 8);
        ref self.globalAddr(THREADED_NAME)
    }

    // rcAdd adds d to the reference count at p and returns the old count:
    // a plain add until the program starts a second thread, atomic after.
    fn rcAdd(ref self, int p, int d) : int {
        let tmp = ref self.alloca(8, 8);
        let fl = ref self.threadedFlag();
        let flag = ref self.load(ir.I64, fl);
        let at = ref self.newBlock();
        let pl = ref self.newBlock();
        let join = ref self.newBlock();
        let z = ref self.i64(0);
        let c = ref lstmt.icmp(ref self, ir.PRED_NE, flag, z);
        ref self.branch(c, at, pl);
        ref self.setBlock(at);
        let dv = ref self.i64(d);
        let add = ref self.emit2(ir.OP_ATOMICADD, ir.I64, p, dv);
        ref self.store(tmp, add);
        ref self.jump(join);
        ref self.setBlock(pl);
        let old = ref self.load(ir.I64, p);
        let dv2 = ref self.i64(d);
        let sum = ref self.emit2(ir.OP_ADD, ir.I64, old, dv2);
        ref self.store(p, sum);
        ref self.store(tmp, old);
        ref self.jump(join);
        ref self.setBlock(join);
        ref self.load(ir.I64, tmp)
    }

    // markThreadedIfExported sets the threaded flag at program start when
    // the program exports C-callable functions.
    fn markThreadedIfExported(ref self) {
        // one processor: the runtime's own exported functions add no thread
        if self.c.targetOS() == "esp" { return; }
        let mi = self.m.funcIndex("main");
        if mi < 0 || self.m.funcs[mi].blocks.len() == 0 { return; }
        var exported = false;
        var i = 0;
        while i < self.m.funcs.len() {
            if i != mi && self.m.funcs[i].linkage == ir.LINK_EXPORT { exported = true; }
            i += 1;
        }
        if !exported { return; }
        ref self.ensureGlobal(THREADED_NAME, 8, 8);
        let e = self.m.funcs[mi].entry();
        var k = 0;
        while k < self.m.funcs[mi].bValues[e].len() {
            let op = self.m.funcs[mi].vOp[self.m.funcs[mi].bValues[e][k]];
            if op != ir.OP_PARAM && op != ir.OP_ALLOCA { break; }
            k += 1;
        }
        let ga = ref self.m.funcs[mi].newValue0(ir.OP_GLOBALADDR, ir.PTR);
        self.m.funcs[mi].vSym[ga] = THREADED_NAME;
        let one = ref self.m.funcs[mi].newValue0(ir.OP_CONST, ir.I64);
        self.m.funcs[mi].vAuxInt[one] = 1;
        let st = ref self.m.funcs[mi].newValue2(ir.OP_STORE, ir.VOID, ga, one);
        ref self.m.funcs[mi].insertAt(e, k, st);
        ref self.m.funcs[mi].insertAt(e, k, one);
        ref self.m.funcs[mi].insertAt(e, k, ga);
    }

    fn allocaT(ref self, int t) : int {
        let s = ref self.sizeOf(t);
        ref self.alloca(s, self.out1)
    }

    // ---------------------------------------------------------------- strings

    fn strData(ref self, str s) : str {
        let have = self.strLits.get(s);
        if have >= 0 { return ".str.{have}"; }
        let id = self.strLits.count;
        ref self.strLits.put(s, id);
        let n = ".str.{id}";
        var g = ir.newGlobal(n, s.len() + 1, 1);
        g.hasData = true;
        var i = 0;
        while i < s.len() {
            ref g.data.push(s.byteAt(i));
            i += 1;
        }
        ref g.data.push(0);
        g.readOnly = true;
        ref self.m.addGlobal(g);
        n
    }

    // strLit builds a str {ptr, len, buf = null} in a temp and returns its address.
    fn strLit(ref self, str s) : int {
        let tmp = ref self.alloca(24, 8);
        let sym = ref self.strData(s);
        let ga = ref self.globalAddr(sym);
        ref self.store(tmp, ga);
        let p8 = ref self.ptrAdd(tmp, 8);
        let n = ref self.i64(s.len());
        ref self.store(p8, n);
        let p16 = ref self.ptrAdd(tmp, 16);
        let z = ref self.iconst(ir.PTR, 0);
        ref self.store(p16, z);
        tmp
    }

    // ---------------------------------------------------------------- names

    fn unique(ref self, view str base0) : str {
        var base = sanitize(base0);
        if base == "" { base = "f"; }
        var n = base;
        var i = 2;
        while self.used.has(n) {
            n = "{base}.{i}";
            i += 1;
        }
        ref self.used.put(n, 1);
        n
    }

    fn fnName(ref self, int fi) : str {
        let have = self.fnNames.get(fi);
        if have >= 0 { return self.names[have]; }
        let fd = self.c.fiDecl[fi];
        let fl = self.c.tr.f[fd];
        var n = "";
        if fl & ast.FN_EXTERNC != 0 {
            n = self.c.tr.s[fd];
            let cn = ldebug.cNameOf(ref self, fd);
            if cn != "" { n = cn; }
            ref self.used.put(n, 1);
        } else if fl & ast.FN_EXPORTC != 0 {
            // @cname("c_name") names the exported symbol, as it names an
            // extern one
            n = self.c.tr.s[fd];
            let cn = ldebug.cNameOf(ref self, fd);
            if cn != "" { n = cn; }
            ref self.used.put(n, 1);
        } else {
            var base = self.c.tr.s[fd];
            let selfT = self.c.fiSelf[fi];
            let m = self.c.modOf(fd);
            if selfT >= 0 {
                base = "{self.c.typeStr(selfT)}.{base}";
            } else if m >= 0 {
                base = "{self.c.mName[m]}.{base}";
            }
            let targs = self.c.fiTypeArgs[fi];
            if targs.len() > 0 {
                var sb = StrBuf.new();
                var i = 0;
                while i < targs.len() {
                    if i > 0 { ref sb.write(","); }
                    ref sb.write(self.c.typeStr(targs[i]));
                    i += 1;
                }
                base = "{base}<{sb.str()}>";
            }
            n = ref self.unique(base);
        }
        ref self.fnNames.put(fi, self.names.len());
        ref self.names.push(n);
        ref self.queue.push(fi);
        n
    }

    // ---------------------------------------------------------------- signatures

    // bisSig: [sret] [env] [self] params..., with params as mode, type pairs.
    fn bisSig(ref self, int selfT, int selfMode, bool hasSelf, view List<int> ps, int ret, bool env) : SigShape {
        var sh = SigShape { params: List<int>(), ret: ir.VOID, sret: false, env: false };
        let rt = ref self.scalarOf(ret);
        if rt >= 0 {
            sh.ret = rt;
        } else {
            sh.sret = true;
            sh.ret = ir.VOID;
            ref sh.params.push(ir.PTR);
        }
        if env {
            sh.env = true;
            ref sh.params.push(ir.PTR);
        }
        if hasSelf { ref self.addSigParam(ref sh, selfT, selfMode); }
        var i = 0;
        while i < ps.len() {
            ref self.addSigParam(ref sh, ps[i + 1], ps[i]);
            i += 2;
        }
        sh
    }

    fn addSigParam(ref self, ref SigShape sh, int t, int m) {
        if m != ast.M_VALUE {
            ref sh.params.push(ir.PTR);
            return;
        }
        let st = ref self.scalarOf(t);
        if st >= 0 { ref sh.params.push(voidParam(st)); } else { ref sh.params.push(ir.PTR); }
    }

    fn fiSig(ref self, int fi) : SigShape {
        let fd = self.c.fiDecl[fi];
        ref self.bisSig(self.c.fiSelf[fi], self.c.tr.c[fd], self.c.hasSelf(fd), self.c.fiPTypes[fi].clone(), self.c.fiRet[fi], false)
    }

    // cSig computes the SysV C signature for an extern function.
    fn cSig(ref self, view List<int> ps, int ret, bool variadic) : ir.Sig {
        var sig = ir.newSig(List<int>(), ir.VOID);
        sig.cabi = true;
        sig.variadic = variadic;
        var hasInfo = false;
        let none = List<int>();
        let rt = ref self.scalarOf(ret);
        if rt >= 0 {
            sig.ret = rt;
            if self.isShortSigned(ret) { sig.signed = 1; }
        } else {
            let s = ref self.sizeOf(ret);
            ref self.hfaOf(ret);
            sig.retHfaN = self.hfaN;
            sig.retHfaElem = self.hfaElem;
            sig.retHfaOff = self.hfaOff;
            // riscv32 has two registers of 4 bytes for a result
            if s <= (self.c.targetArch() == "riscv32" ? 8 : 16) {
                sig.retStruct = true;
                sig.retSize = s;
                ref self.eightClasses(ret);
                sig.retC0 = self.out1;
                sig.retC1 = self.out2;
            } else {
                sig.retMem = true;
                sig.retSize = s;
                ref sig.params.push(ir.PTR);
                ref sig.addArgInfo(ir.ARG_SCALAR, 0, 0, 0, 0, 0, ir.VOID, none);
            }
            sig.ret = ir.VOID;
        }
        for p in ps {
            let st = ref self.scalarOf(p);
            if st >= 0 {
                ref sig.params.push(st);
                if self.isShortSigned(p) && sig.params.len() < 63 { sig.signed |= 1 << sig.params.len(); }
                ref sig.addArgInfo(ir.ARG_SCALAR, 0, 0, 0, 0, 0, ir.VOID, none);
                continue;
            }
            hasInfo = true;
            let s = ref self.sizeOf(p);
            let a = self.out1;
            ref sig.params.push(ir.PTR);
            ref self.hfaOf(p);
            let hn = self.hfaN;
            let he = self.hfaElem;
            let ho = self.hfaOff;
            if s <= 16 && !self.hasUnalignedOrMixed(p) {
                ref self.eightClasses(p);
                ref sig.addArgInfo(ir.ARG_STRUCTREGS, s, self.out1, self.out2, a, hn, he, ho);
            } else {
                ref sig.addArgInfo(ir.ARG_STRUCTMEM, s, 0, 0, a, hn, he, ho);
            }
        }
        if !hasInfo {
            sig.aiClass = List<int>();
            sig.aiSize = List<int>();
            sig.aiC0 = List<int>();
            sig.aiC1 = List<int>();
            sig.aiAlign = List<int>();
            sig.aiHfaN = List<int>();
            sig.aiHfaElem = List<int>();
            sig.aiHfaOff = List<int>();
        }
        sig
    }

    // isShortSigned reports whether t is an i8 or i16, by any name.
    fn isShortSigned(view self, int t0) : bool {
        var t = t0;
        loop {
            let k = self.c.ty.kind[t];
            if k != types.T_RANGED && k != types.T_DISTINCT && k != types.T_CNAMED || self.c.ty.elem[t] < 0 { break; }
            t = self.c.ty.elem[t];
        }
        t == types.K_I8 || t == types.K_I16
    }

    fn hasUnalignedOrMixed(view self, int t) : bool {
        self.c.ty.kind[t] == types.T_STRUCT && self.c.ty.sPacked[self.c.ty.info[t]]
    }
}

// The HFA walk and the eightbyte classification keep their state here.
impl Lower {
    // hfaOf computes the homogeneous floating-point aggregate t is (AAPCS64)
    // into hfaN (0 when none), hfaElem and hfaOff (4 offsets).
    fn hfaOf(ref self, int t) {
        self.hfaN = 0;
        self.hfaElem = ir.VOID;
        self.hfaOff = List<int>();
        self.hfaOk = true;
        ref self.hfaWalk(t, 0);
        if !self.hfaOk || self.hfaN == 0 {
            self.hfaN = 0;
            self.hfaElem = ir.VOID;
            self.hfaOff = List<int>();
        }
        while self.hfaOff.len() < 4 { ref self.hfaOff.push(0); }
    }

    fn hfaWalk(ref self, int t, int off) {
        if !self.hfaOk { return; }
        let st = ref self.scalarOf(t);
        if st >= 0 {
            if !ir.isFloat(st) || self.hfaN == 4 || (self.hfaN > 0 && st != self.hfaElem) {
                self.hfaOk = false;
                return;
            }
            self.hfaElem = st;
            ref self.hfaOff.push(off & 65535);
            self.hfaN += 1;
            return;
        }
        let k = self.c.ty.kind[t];
        if k == types.T_STRUCT {
            let fList4 = self.c.ty.sFields[self.c.ty.info[t]];
            for f in fList4 {
                let fo = ref self.fieldOffset(t, f);
                ref self.hfaWalk(self.c.ty.fType[f], off + fo);
            }
        } else if k == types.T_CNAMED {
            let ri = self.c.ty.info[t];
            if self.c.ty.rCKind[ri] == "union" {
                self.hfaOk = false;
                return;
            }
            let fList5 = self.c.ty.rFields[ri];
            for f in fList5 {
                let fo = ref self.fieldOffset(t, f);
                ref self.hfaWalk(self.c.ty.fType[f], off + fo);
            }
        } else if k == types.T_ARRAY {
            let es = ref self.sizeOf(self.c.ty.elem[t]);
            var i = 0;
            while i < self.c.ty.n[t] {
                ref self.hfaWalk(self.c.ty.elem[t], off + i * es);
                i += 1;
            }
        } else {
            self.hfaOk = false;
        }
    }

    // eightClasses classifies each eightbyte of a small struct (SysV) into
    // out1 and out2.
    fn eightClasses(ref self, int t) {
        self.ecFloat0 = true;
        self.ecFloat1 = true;
        ref self.ecWalk(t, 0);
        self.out1 = if self.ecFloat0 { ir.CLASS_SSE } else { ir.CLASS_INT };
        self.out2 = if self.ecFloat1 { ir.CLASS_SSE } else { ir.CLASS_INT };
    }

    fn ecClear(ref self, int i) { if i == 0 { self.ecFloat0 = false; } else { self.ecFloat1 = false; } }

    fn ecWalk(ref self, int t, int off) {
        let st = ref self.scalarOf(t);
        if st >= 0 {
            if !ir.isFloat(st) { ref self.ecClear(off / 8); }
            return;
        }
        let k = self.c.ty.kind[t];
        if k == types.T_STRUCT {
            let fList6 = self.c.ty.sFields[self.c.ty.info[t]];
            for f in fList6 {
                let fo = ref self.fieldOffset(t, f);
                ref self.ecWalk(self.c.ty.fType[f], off + fo);
            }
        } else if k == types.T_CNAMED {
            let fList7 = self.c.ty.rFields[self.c.ty.info[t]];
            for f in fList7 {
                let fo = ref self.fieldOffset(t, f);
                ref self.ecWalk(self.c.ty.fType[f], off + fo);
            }
        } else if k == types.T_ARRAY {
            let es = ref self.sizeOf(self.c.ty.elem[t]);
            var i = 0;
            while i < self.c.ty.n[t] {
                ref self.ecWalk(self.c.ty.elem[t], off + i * es);
                i += 1;
            }
        } else {
            ref self.ecClear(off / 8);
            let s = ref self.sizeOf(t);
            if off + s > 8 && off < 8 { self.ecFloat1 = false; }
        }
    }

    // ---------------------------------------------------------------- driver

    // lowerModule lowers all reachable functions.
    fn lowerModule(ref self) {
        var mainFi = -1;
        var fi = 0;
        while fi < self.c.fiDecl.len() {
            let fd = self.c.fiDecl[fi];
            let m = self.c.modOf(fd);
            if self.c.tr.s[fd] == "main" && m == self.c.main && self.c.fiSelf[fi] < 0 { mainFi = fi; }
            if m >= 0 && !self.c.mIsStd[m] && self.c.fiChecked[fi] && self.c.tr.f[fd] & ast.FN_EXTERNC == 0 && fi >= self.skipBelow && self.skipBodies.get(fi) < 0 { ref self.fnName(fi); }
            fi += 1;
        }
        if self.library {
            ref self.genLibraryEntry();
        } else if mainFi >= 0 {
            ref self.genEntry(mainFi);
        }
        ref self.drainQueues();
        if self.c.targetOS() == "esp" || self.c.targetOS() == "uefi" || self.c.targetOS() == "osmx" { ref self.genRuntime(); }
        lunwind.prune(ref self);
        ref self.markThreadedIfExported();
        for l in self.c.links { ref self.m.libs.push(l); }
    }

    // genRuntime lowers what a program has in place of a C library: std.core's
    // exported functions that the module calls (on uefi and osmx the math
    // functions: sys_uefi.bi keeps the others), unless the program exports
    // one of that name itself. For an ESP32 chip also those the backend calls
    // for what the chip has no instructions for, whose names start with __,
    // and exit, where main ends.
    fn genRuntime(ref self) {
        let esp = self.c.targetOS() == "esp";
        var own = util.StrMap.new();
        for f in self.m.funcs {
            if f.linkage == ir.LINK_EXPORT { ref own.put(f.name, 1); }
        }
        var defs = util.StrMap.new();
        for s in 0..self.c.syName.len() {
            if self.c.syKind[s] != checker.S_FUNC || self.c.syFn[s] < 0 { continue; }
            let fd = self.c.syFn[s];
            let m = self.c.modOf(fd);
            if m < 0 || !self.c.mIsStd[m] || self.c.tr.f[fd] & ast.FN_EXPORTC == 0 { continue; }
            var n = ldebug.cNameOf(ref self, fd);
            if n == "" { n = self.c.tr.s[fd]; }
            if own.get(n) >= 0 { continue; }
            ref defs.put(n, fd);
            if esp && (n.startsWith("__") || n == "exit") { ref self.exported(fd); }
        }
        var i = 0;
        loop {
            ref self.drainQueues();
            if i >= self.m.funcs.len() { break; }
            while i < self.m.funcs.len() {
                let fd = if self.m.funcs[i].linkage == ir.LINK_IMPORT { defs.get(self.m.funcs[i].name) } else { -1 };
                if fd >= 0 { ref self.exported(fd); }
                i += 1;
            }
        }
    }

    fn exported(ref self, int fd) {
        let fi = ref self.c.instFn(fd, ref self.c.newEnv(), -1, fd);
        ref self.c.drain();
        ref self.fnName(fi);
    }

    fn drainQueues(ref self) {
        while self.queueHead < self.queue.len() || self.gqHead < self.gqKind.len() {
            while self.queueHead < self.queue.len() {
                let fi = self.queue[self.queueHead];
                self.queueHead += 1;
                if self.fnIR.get(fi) != -1 || fi < self.skipBelow || self.skipBodies.get(fi) >= 0 { continue; }
                ref self.c.drain();
                let n0 = self.m.funcs.len();
                lstmt.genFunc(ref self, fi);
                ref self.compactFrom(n0);
            }
            while self.gqHead < self.gqKind.len() {
                let g = self.gqHead;
                self.gqHead += 1;
                let n0 = self.m.funcs.len();
                if self.gqSerde[g] && self.gqKind[g] != "" {
                    // a copy: genVariant can queue more, moving gqKind's strings
                    let kind = self.gqKind[g];
                    lserde.genVariant(ref self, kind, self.gqRw[g], self.gqT[g], self.gqFn[g]);
                } else if self.gqSerde[g] {
                    lserde.genSerde(ref self, self.gqDec[g], self.gqRw[g], self.gqT[g], self.gqFn[g]);
                } else {
                    let savePos = self.curPos;
                    self.curPos = GLUE_POS;
                    lcall.genGlue(ref self, self.gqKind[g], self.gqT[g], self.gqFn[g]);
                    self.curPos = savePos;
                }
                ref self.compactFrom(n0);
            }
        }
    }

    // compactFrom compacts the functions lowering just finished: those from
    // n0 on in the module
    fn compactFrom(ref self, int n0) {
        var i = n0;
        while i < self.m.funcs.len() {
            ref self.m.funcs[i].compact();
            i += 1;
        }
    }

    fn queueGlue(ref self, str kind, int t, int gf) {
        ref self.gqSerde.push(false);
        ref self.gqKind.push(kind);
        ref self.gqT.push(t);
        ref self.gqRw.push(-1);
        ref self.gqDec.push(false);
        ref self.gqFn.push(gf);
    }

    fn queueSerde(ref self, bool dec, int rw, int t, int gf) {
        ref self.gqSerde.push(true);
        ref self.gqKind.push("");
        ref self.gqT.push(t);
        ref self.gqRw.push(rw);
        ref self.gqDec.push(dec);
        ref self.gqFn.push(gf);
    }

    // std looks up a prelude function by name and instantiates it.
    fn std(ref self, view str name) : int {
        let s = self.c.lookupIn(self.c.prelude, name);
        if s < 0 || self.c.syKind[s] != checker.S_FUNC {
            ref self.errorf("internal: std function {name} is missing");
            return -1;
        }
        let fd = self.c.syFn[s];
        let fi = ref self.c.instFn(fd, ref self.c.newEnv(), -1, fd);
        ref self.c.drain();
        fi
    }

    fn stdType(ref self, view str name) : int {
        let s = self.c.lookupIn(self.c.prelude, name);
        if s < 0 || self.c.syKind[s] != checker.S_TYPE {
            ref self.errorf("internal: std type {name} is missing");
            return types.K_VOID;
        }
        ref self.c.typeFromSym(s, List<int>(), -1)
    }

    fn method(ref self, int t, view str name) : int {
        let fi = ccall.findMethodQuiet(ref self.c, t, name);
        if fi < 0 {
            ref self.errorf("internal: {self.c.typeStr(t)} has no method {name}");
            return -1;
        }
        ref self.c.drain();
        fi
    }

    // libc declares an imported C function and returns its index in m.funcs.
    fn libc(ref self, str name, view List<int> params, int ret) : int {
        var sig = ir.newSig(params, ret);
        sig.cabi = true;
        let f = ref self.m.importFunc(name, sig, "");
        if name == "abort" || name == "exit" || name == "_exit" { self.m.funcs[f].noReturn = true; }
        f
    }

    fn callC(ref self, int f, view List<int> args) : int {
        let ret = self.m.funcs[f].sig.ret;
        let v = ref self.emit(ir.OP_CALL, ret, args);
        ref self.setSym(v, self.m.funcs[f].name);
        ref self.setSig(v, self.m.funcs[f].sig);
        if self.m.funcs[f].noReturn { ref self.unreachable(); }
        v
    }

    // newFunc adds a function to the module and returns its index.
    fn newFunc(ref self, str name, view List<int> params, int ret) : int { ref self.m.newFunc(name, params, ret) }

    // genLibraryEntry emits a shared library's entry points (LIB_INIT and
    // LIB_FINI on ELF, which the dynamic loader calls from DT_INIT_ARRAY
    // with argc and argv, and from DT_FINI_ARRAY; DllMain on Windows), which
    // set up the library's own copy of the runtime when it is loaded and
    // flush its output when it is unloaded or the process exits.
    fn genLibraryEntry(ref self) {
        let init = ref self.std("rtInit");
        let exit = ref self.std("rtExit");
        if self.c.targetOS() == "windows" {
            // BOOL DllMain(HINSTANCE, DWORD reason, LPVOID)
            var ps = List<int>();
            ref ps.push(ir.PTR);
            ref ps.push(ir.I32);
            ref ps.push(ir.PTR);
            let f = ref self.newFunc(LIB_DLLMAIN, ps, ir.I32);
            self.m.funcs[f].linkage = ir.LINK_EXPORT;
            self.m.funcs[f].abi = ir.ABI_C;
            self.m.funcs[f].sig.cabi = true;
            self.m.entry = LIB_DLLMAIN;
            var fs = newLfn(f, self.m.funcs[f].entry(), self.m.funcs[f].paramValues.len());
            fs.isMain = true;
            ref self.enterFn(fs);
            lstmt.pushFrame(ref self, FR_FN);
            let reason = self.paramValue(1);
            let attach = ref self.newBlock();
            let other = ref self.newBlock();
            let detach = ref self.newBlock();
            let done = ref self.newBlock();
            let one = ref self.iconst(ir.I32, 1);
            ref self.branch(ref lstmt.icmp(ref self, ir.PRED_EQ, reason, one), attach, other);
            ref self.setBlock(attach);
            if init >= 0 {
                var args = List<int>();
                ref args.push(ref self.iconst(ir.I32, 0));
                ref args.push(ref self.iconst(ir.PTR, 0));
                lcall.callFi(ref self, init, -1, args);
            }
            ref self.jump(done);
            ref self.setBlock(other);
            let zero = ref self.iconst(ir.I32, 0);
            ref self.branch(ref lstmt.icmp(ref self, ir.PRED_EQ, reason, zero), detach, done);
            ref self.setBlock(detach);
            if exit >= 0 { lcall.callFi(ref self, exit, -1, List<int>()); }
            ref self.jump(done);
            ref self.setBlock(done);
            ref self.endRet(ref self.iconst(ir.I32, 1));
            lstmt.popFrame(ref self);
            ref self.finishFunc();
            ref self.leaveFn();
            return;
        }
        var ps = List<int>();
        ref ps.push(ir.I32);
        ref ps.push(ir.PTR);
        let f = ref self.newFunc(LIB_INIT, ps, ir.VOID);
        self.m.funcs[f].linkage = ir.LINK_EXPORT;
        self.m.funcs[f].abi = ir.ABI_C;
        self.m.funcs[f].sig.cabi = true;
        self.m.entry = LIB_INIT;
        var fs = newLfn(f, self.m.funcs[f].entry(), self.m.funcs[f].paramValues.len());
        fs.isMain = true;
        ref self.enterFn(fs);
        lstmt.pushFrame(ref self, FR_FN);
        if init >= 0 {
            var args = List<int>();
            ref args.push(self.paramValue(0));
            ref args.push(self.paramValue(1));
            lcall.callFi(ref self, init, -1, args);
        }
        ref self.endRet(-1);
        lstmt.popFrame(ref self);
        ref self.finishFunc();
        ref self.leaveFn();

        let g = ref self.newFunc(LIB_FINI, List<int>(), ir.VOID);
        self.m.funcs[g].linkage = ir.LINK_EXPORT;
        self.m.funcs[g].abi = ir.ABI_C;
        self.m.funcs[g].sig.cabi = true;
        self.m.fini = LIB_FINI;
        var gs = newLfn(g, self.m.funcs[g].entry(), 0);
        ref self.enterFn(gs);
        lstmt.pushFrame(ref self, FR_FN);
        if exit >= 0 { lcall.callFi(ref self, exit, -1, List<int>()); }
        ref self.endRet(-1);
        lstmt.popFrame(ref self);
        ref self.finishFunc();
        ref self.leaveFn();
    }

    // genEntry emits the C-ABI main that runs the Bismuth program.
    fn genEntry(ref self, int mainFi) {
        var ps = List<int>();
        ref ps.push(ir.I32);
        ref ps.push(ir.PTR);
        let f = ref self.newFunc("main", ps, ir.I32);
        self.m.funcs[f].linkage = ir.LINK_EXPORT;
        self.m.funcs[f].abi = ir.ABI_C;
        self.m.funcs[f].sig.cabi = true;
        self.m.entry = "main";
        var fs = newLfn(f, self.m.funcs[f].entry(), self.m.funcs[f].paramValues.len());
        fs.isMain = true;
        ref self.enterFn(fs);
        lstmt.pushFrame(ref self, FR_FN);
        let init = ref self.std("rtInit");
        if init >= 0 {
            var args = List<int>();
            ref args.push(self.paramValue(0));
            ref args.push(self.paramValue(1));
            lcall.callFi(ref self, init, -1, args);
        }
        let exit = ref self.std("rtExit");
        let ret = self.c.fiRet[mainFi];
        var code = -1;
        if ret == types.K_VOID {
            lcall.callFi(ref self, mainFi, -1, List<int>());
            code = ref self.iconst(ir.I32, 0);
        } else if self.c.ty.isInt(ret) {
            let r = lcall.callFi(ref self, mainFi, -1, List<int>());
            code = ref self.emit1(ir.OP_TRUNC, ir.I32, r);
        } else {
            let tmp = ref self.allocaT(ret);
            lcall.callFi(ref self, mainFi, tmp, List<int>());
            let tag = ref self.load(ir.I32, tmp);
            let errB = ref self.newBlock();
            let okB = ref self.newBlock();
            let done = ref self.newBlock();
            let one = ref self.iconst(ir.I32, 1);
            let isErr = ref lstmt.icmp(ref self, ir.PRED_EQ, tag, one);
            ref self.branch(isErr, errB, okB);
            // error: print it
            ref self.setBlock(errB);
            let et = self.c.ty.resultErr(ret);
            let eoff = ref self.variantFieldOffset(self.c.ty.variant(ret, "Err"), 0);
            let ep = ref self.ptrAdd(tmp, eoff);
            let pe = ref self.std("printMainError");
            if pe >= 0 {
                let s = lexpr.formatToStr(ref self, et, ep);
                var args = List<int>();
                ref args.push(s);
                lcall.callFi(ref self, pe, -1, args);
            }
            if exit >= 0 { lcall.callFi(ref self, exit, -1, List<int>()); }
            let errRet = ref self.iconst(ir.I32, 1);
            ref self.endRet(errRet);
            ref self.setBlock(okB);
            let okT = self.c.ty.resultOk(ret);
            if self.c.ty.isInt(okT) {
                let ooff = ref self.variantFieldOffset(self.c.ty.variant(ret, "Ok"), 0);
                let op = ref self.ptrAdd(tmp, ooff);
                let sc = ref self.scalarOf(okT);
                let okv = ref self.load(sc, op);
                if ir.size(sc) > 4 {
                    code = ref self.emit1(ir.OP_TRUNC, ir.I32, okv);
                } else if ir.size(sc) < 4 {
                    code = ref self.emit1(self.c.ty.isSigned(okT) ? ir.OP_SEXT : ir.OP_ZEXT, ir.I32, okv);
                } else {
                    code = okv;
                }
            } else {
                code = ref self.iconst(ir.I32, 0);
            }
            ref self.jump(done);
            ref self.setBlock(done);
            code = ref self.emit1(ir.OP_PHI, ir.I32, code);
        }
        if exit >= 0 { lcall.callFi(ref self, exit, -1, List<int>()); }
        ref self.endRet(code);
        lstmt.popFrame(ref self);
        ref self.finishFunc();
        ref self.leaveFn();
    }

    // finishFunc removes blocks unreachable from the entry and ends blocks
    // that never got a terminator.
    fn finishFunc(ref self) {
        let fx = self.fs.fi;
        let nb = self.m.funcs[fx].numBlocks();
        var reach = util.bools(nb, false);
        var stack = List<int>();
        ref stack.push(self.m.funcs[fx].entry());
        while stack.len() > 0 {
            let b = stack[stack.len() - 1];
            ref stack.truncate(stack.len() - 1);
            if reach[b] { continue; }
            reach[b] = true;
            var i = self.m.funcs[fx].bSuccs[b].len() - 1;
            while i >= 0 {
                ref stack.push(self.m.funcs[fx].bSuccs[b][i]);
                i -= 1;
            }
        }
        var keep = List<int>();
        let blocks = self.m.funcs[fx].blocks;
        for b in blocks {
            if reach[b] {
                ref keep.push(b);
                continue;
            }
            for s in self.m.funcs[fx].bSuccs[b] {
                var i = 0;
                while i < self.m.funcs[fx].bPreds[s].len() {
                    if self.m.funcs[fx].bPreds[s][i] == b {
                        ir.removeAt(ref self.m.funcs[fx].bPreds[s], i);
                        for v in self.m.funcs[fx].bValues[s] {
                            if self.m.funcs[fx].vOp[v] == ir.OP_PHI && i < self.m.funcs[fx].vArgs[v].len() { ir.removeAt(ref self.m.funcs[fx].vArgs[v], i); }
                        }
                        break;
                    }
                    i += 1;
                }
            }
        }
        self.m.funcs[fx].blocks = keep;
        for b in self.m.funcs[fx].blocks {
            if self.m.funcs[fx].bKind[b] == ir.BLOCK_PLAIN && self.m.funcs[fx].bSuccs[b].len() == 0 {
                self.m.funcs[fx].bKind[b] = if self.m.funcs[fx].ret == ir.VOID { ir.BLOCK_RET } else { ir.BLOCK_UNREACHABLE };
            }
        }
        ref self.m.funcs[fx].computeUses();
        let err = verify.verifyFunc(self.m.funcs[fx]);
        if err != "" { ref self.errorf("internal compiler error (IR): {err}"); }
    }
}

// THREADED_NAME is the process-wide flag std's threadStart sets before it
// starts a second thread (core.static<int>("rt.threaded")).
const THREADED_NAME = "static.rt.threaded";

// GLUE_POS is curPos while glue (copy, drop, eq...) is lowered: no
// position in the program.
const GLUE_POS = -2;

// voidParam gives a void parameter (a generic T = void) a dummy i64 word.
fn voidParam(int t) : int { if t == ir.VOID { ir.I64 } else { t } }

fn sanitize(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let r = s.byteAt(i);
        if (r >= 97 && r <= 122) || (r >= 65 && r <= 90) || (r >= 48 && r <= 57) || r == 95 || r == 46 {
            ref sb.writeByte(r);
        } else if r == 60 || r == 44 || r == 40 {
            ref sb.writeByte(95);
        } else if r == 63 {
            ref sb.write("_opt");
        } else if r == 42 {
            ref sb.write("p");
        } else if r == 33 {
            ref sb.write("_or_");
        }
        i += 1;
    }
    sb.str()
}
