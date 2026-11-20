// gen: name resolution, type checking and lowering from the syntax tree to
// IR. Values are 8 bytes: scalars, or pointers to heap objects for str,
// List<T>, StrBuf and structs. Copies follow the language's value
// semantics: a value taken from a place (variable, field, element) is
// cloned when it must become owned (a let, an argument passed by copy, a
// field initializer, an assignment); results of calls and literals are
// already owned.

import ast;
import ir;
import util;
import lexer;
import parser;

const TY_VOID = 0;
const TY_INT = 1;
const TY_U8 = 2;
const TY_BOOL = 3;
const TY_STR = 4;
const TY_STRBUF = 5;
const TY_RESSTR = 6;
const TY_RESVOID = 7;
const TY_F64 = 8;

const TK_PRIM = 0;
const TK_LIST = 1;
const TK_STRUCT = 2;
const TK_ENUM = 3;

const S_NONE = 0;
const S_MODULE = 1;
const S_TYPE = 2;
const S_CONST = 3;
const S_FUNC = 4;
const S_VARIANT = 5;
const S_FS = 6;
const S_OS = 7;
const SYM_SHIFT = 1048576;

const LV_REG = 0;
const LV_PTR = 1;

const PL_REG = 0;
const PL_MEM = 1;

const GLOBALS_SIZE = 512;

// Memory tags on loads and stores: what the access touches. Accesses with
// different tags never overlap; 0 is unknown (the runtime's intrinsics and
// ref'd scalar slots) and may overlap anything. See ir.mayAlias.
const TAG_HDR = 1;
const TAG_STR = 2;

fn fieldTag(int t) : int { ir.TAG_FIELD + t }
fn elemTag(int et) : int { ir.TAG_ELEM + et }

// queue item kinds
const Q_FN = 0;
const Q_CLONE = 1;
const Q_NAME = 2;
const Q_DROP = 3;
const Q_TRUNC = 4;

struct Gen {
    ast.Ast tr;
    ir.Program prog;
    List<str> modNames;
    List<int> modNodes;
    int rtModule;
    util.StrMap syms;

    List<int> tKind;
    List<int> tElem;
    List<str> tName;
    List<int> tModule;
    List<int> tNode;
    List<int> tFieldStart;
    List<int> tFieldCount;
    util.IntMap listTypes;
    List<str> fldName;
    List<int> fldType;
    List<int> fldDefault;
    util.StrMap members;
    util.StrMap variants;

    List<str> fnName;
    List<int> fnModule;
    List<int> fnNode;
    List<int> fnSelf;
    List<int> fnRecv;
    List<int> fnRet;
    List<int> fnPStart;
    List<int> fnPCount;
    List<int> fnIr;
    List<int> pType;
    List<int> pMode;
    List<str> pName;

    List<int> cNode;
    List<int> cModule;

    util.IntMap cloneFns;
    util.IntMap nameFns;
    util.IntMap dropFns;
    util.IntMap truncFns;
    util.StrMap strLits;

    List<int> qKind;
    List<int> qArg;
    List<int> qIr;

    ir.Func f;
    int curModule;
    int curBlock;
    int retType;
    List<str> lName;
    List<int> lReg;
    List<int> lType;
    List<int> lStore;
    List<bool> lMut;
    List<int> lMode;
    List<int> scopeMarks;
    List<int> breakTargets;
    List<int> contTargets;
    List<int> loopMarks;
    util.StrMap refNames;
    int lastType;
    bool lastOwned;
    int plKind;
    int plReg;
    int plOff;
    int plSize;
    int plLocal;
    int plTag;
    int symKind;
    int symId;
    bool recvOwned;
    bool safeUse;
    bool freshStr;
    List<bool> lFresh;
    List<bool> lEscaped;
}

fn newGen() : Gen {
    var g = Gen {
        tr: ast.newAst(),
        prog: ir.Program { funcs: List<ir.Func>(), data: List<u8>(), entry: -1, initFn: -1, exitFn: -1 },
        modNames: List<str>(), modNodes: List<int>(), rtModule: -1, syms: util.StrMap.new(),
        tKind: List<int>(), tElem: List<int>(), tName: List<str>(), tModule: List<int>(), tNode: List<int>(),
        tFieldStart: List<int>(), tFieldCount: List<int>(), listTypes: util.IntMap.new(),
        fldName: List<str>(), fldType: List<int>(), fldDefault: List<int>(), members: util.StrMap.new(), variants: util.StrMap.new(),
        fnName: List<str>(), fnModule: List<int>(), fnNode: List<int>(), fnSelf: List<int>(), fnRecv: List<int>(),
        fnRet: List<int>(), fnPStart: List<int>(), fnPCount: List<int>(), fnIr: List<int>(),
        pType: List<int>(), pMode: List<int>(), pName: List<str>(),
        cNode: List<int>(), cModule: List<int>(),
        cloneFns: util.IntMap.new(), nameFns: util.IntMap.new(), dropFns: util.IntMap.new(), truncFns: util.IntMap.new(), strLits: util.StrMap.new(),
        qKind: List<int>(), qArg: List<int>(), qIr: List<int>(),
        f: ir.newFunc("", 0), curModule: 0, curBlock: 0, retType: TY_VOID,
        lName: List<str>(), lReg: List<int>(), lType: List<int>(), lStore: List<int>(), lMut: List<bool>(), lMode: List<int>(),
        scopeMarks: List<int>(), breakTargets: List<int>(), contTargets: List<int>(), loopMarks: List<int>(), refNames: util.StrMap.new(),
        lastType: TY_VOID, lastOwned: false, plKind: 0, plReg: 0, plOff: 0, plSize: 8, plLocal: -1, plTag: 0, symKind: 0, symId: 0, recvOwned: false, safeUse: false, freshStr: false, lFresh: List<bool>(), lEscaped: List<bool>(),
    };
    ref g.addPrim("void");
    ref g.addPrim("int");
    ref g.addPrim("u8");
    ref g.addPrim("bool");
    ref g.addPrim("str");
    ref g.addPrim("StrBuf");
    ref g.addPrim("result<str>");
    ref g.addPrim("result<void>");
    ref g.addPrim("f64");
    var i = 0;
    while i < GLOBALS_SIZE {
        ref g.prog.data.push(0);
        i += 1;
    }
    g
}

fn lastDot(view str s) : int {
    var i = s.len() - 1;
    while i >= 0 {
        if s.byteAt(i) == 46 { return i; }
        i -= 1;
    }
    -1
}

impl Gen {
    // ---------------------------------------------------------------- errors

    // isIntLit reports whether e is an integer literal, possibly negated;
    // intLitVal is its value.
    fn isIntLit(view self, int e) : bool {
        let k = self.tr.kind[e];
        if k == ast.N_INT { return true; }
        k == ast.N_UNARY && self.tr.a[e] == lexer.P_MINUS && self.tr.kind[self.tr.b[e]] == ast.N_INT && self.tr.s[self.tr.b[e]] == ""
    }

    fn intLitVal(view self, int e) : int {
        if self.tr.kind[e] == ast.N_INT { return self.tr.a[e]; }
        -self.tr.a[self.tr.b[e]]
    }

    fn unparen(view self, int e) : int {
        var x = e;
        while self.tr.kind[x] == ast.N_PAREN { x = self.tr.a[x]; }
        x
    }

    fn fail(view self, int node, str msg) : int {
        util.die("{self.tr.where(node)}: error: {msg}");
        -1
    }

    // ---------------------------------------------------------------- types

    fn addPrim(ref self, str name) : int {
        let t = self.tKind.len();
        ref self.tKind.push(TK_PRIM);
        ref self.tElem.push(-1);
        ref self.tName.push(name);
        ref self.tModule.push(-1);
        ref self.tNode.push(-1);
        ref self.tFieldStart.push(0);
        ref self.tFieldCount.push(0);
        t
    }

    fn listOf(ref self, int elem) : int {
        let t0 = self.listTypes.get(elem);
        if t0 >= 0 { return t0; }
        let t = ref self.addPrim("List<{self.tName[elem]}>");
        self.tKind[t] = TK_LIST;
        self.tElem[t] = elem;
        ref self.listTypes.put(elem, t);
        t
    }

    fn isAgg(view self, int t) : bool {
        t == TY_STRBUF || self.tKind[t] == TK_LIST || self.tKind[t] == TK_STRUCT
    }

    fn isIntLike(view self, int t) : bool { t == TY_INT || t == TY_U8 }

    fn elemSize(view self, int listType) : int {
        let e = self.tElem[listType];
        if e == TY_U8 || e == TY_BOOL { 1 } else { 8 }
    }

    fn resolveType(ref self, int node, int m) : int {
        let k = self.tr.kind[node];
        if k == ast.N_TLIST {
            let e = ref self.resolveType(self.tr.a[node], m);
            return ref self.listOf(e);
        }
        let s = self.tr.s[node];
        if s == "int" || s == "i64" { return TY_INT; }
        if s == "u8" || s == "byte" { return TY_U8; }
        if s == "bool" { return TY_BOOL; }
        if s == "f64" { return TY_F64; }
        if s == "str" { return TY_STR; }
        if s == "void" { return TY_VOID; }
        if s == "StrBuf" { return TY_STRBUF; }
        let dot = lastDot(s);
        var mm = m;
        var name = s;
        if dot >= 0 {
            let alias = s.sub(0, dot);
            name = s.sub(dot + 1, s.len());
            let sym = self.syms.get("{m}:{alias}");
            if sym < 0 || sym / SYM_SHIFT != S_MODULE { return self.fail(node, "unknown module {alias}"); }
            mm = sym % SYM_SHIFT;
        }
        let sym = self.syms.get("{mm}:{name}");
        if sym < 0 || sym / SYM_SHIFT != S_TYPE { return self.fail(node, "unknown type {s}"); }
        sym % SYM_SHIFT
    }

    // ---------------------------------------------------------------- declarations

    fn addModule(ref self, str name, int node) : int {
        let m = self.modNames.len();
        ref self.modNames.push(name);
        ref self.modNodes.push(node);
        m
    }

    fn moduleIndex(view self, view str name) : int {
        var i = 0;
        while i < self.modNames.len() {
            if self.modNames[i] == name { return i; }
            i += 1;
        }
        -1
    }

    fn addFn(ref self, int node, int m, int selfType) : int {
        let id = self.fnName.len();
        ref self.fnName.push(self.tr.s[node]);
        ref self.fnModule.push(m);
        ref self.fnNode.push(node);
        ref self.fnSelf.push(selfType);
        ref self.fnRecv.push(self.tr.c[node]);
        ref self.fnRet.push(TY_VOID);
        ref self.fnPStart.push(0);
        ref self.fnPCount.push(0);
        ref self.fnIr.push(-1);
        id
    }

    // declare registers the names of every module (pass 1: types and
    // imports; pass 2: consts, functions, fields and signatures).
    fn declare(ref self) {
        var m = 0;
        while m < self.modNames.len() {
            let mn = self.modNodes[m];
            var i = 0;
            while i < self.tr.count(mn) {
                let d = self.tr.kid(mn, i);
                let k = self.tr.kind[d];
                if k == ast.N_STRUCT || k == ast.N_ENUM {
                    let t = ref self.addPrim(self.tr.s[d]);
                    self.tKind[t] = if k == ast.N_STRUCT { TK_STRUCT } else { TK_ENUM };
                    self.tModule[t] = m;
                    self.tNode[t] = d;
                    ref self.define(m, self.tr.s[d], S_TYPE, t, d);
                } else if k == ast.N_IMPORT {
                    let path = self.tr.s[d];
                    let dot = lastDot(path);
                    var alias = path;
                    if dot >= 0 { alias = path.sub(dot + 1, path.len()); }
                    if path == "std.io.fs" {
                        ref self.define(m, alias, S_FS, 0, d);
                    } else if path == "std.os" {
                        ref self.define(m, alias, S_OS, 0, d);
                    } else {
                        let target = self.moduleIndex(path);
                        if target < 0 { self.fail(d, "module {path} was not loaded"); }
                        ref self.define(m, alias, S_MODULE, target, d);
                    }
                }
                i += 1;
            }
            m += 1;
        }
        m = 0;
        while m < self.modNames.len() {
            let mn = self.modNodes[m];
            var i = 0;
            while i < self.tr.count(mn) {
                let d = self.tr.kid(mn, i);
                let k = self.tr.kind[d];
                if k == ast.N_CONST {
                    let c = self.cNode.len();
                    ref self.cNode.push(d);
                    ref self.cModule.push(m);
                    ref self.define(m, self.tr.s[d], S_CONST, c, d);
                } else if k == ast.N_FN {
                    if self.tr.c[d] != ast.M_NONE { self.fail(d, "a function outside a struct or impl cannot take self"); }
                    let id = ref self.addFn(d, m, -1);
                    ref self.define(m, self.tr.s[d], S_FUNC, id, d);
                } else if k == ast.N_STRUCT {
                    let t = self.syms.get("{m}:{self.tr.s[d]}") % SYM_SHIFT;
                    ref self.declareStruct(t, d, m);
                } else if k == ast.N_ENUM {
                    let t = self.syms.get("{m}:{self.tr.s[d]}") % SYM_SHIFT;
                    var j = 0;
                    while j < self.tr.count(d) {
                        let v = self.tr.kid(d, j);
                        let key = "{t}.{self.tr.s[v]}";
                        if self.variants.has(key) { self.fail(v, "duplicate variant {self.tr.s[v]}"); }
                        ref self.variants.put(key, j);
                        j += 1;
                    }
                    self.tFieldCount[t] = self.tr.count(d);
                } else if k == ast.N_IMPL {
                    let sym = self.syms.get("{m}:{self.tr.s[d]}");
                    if sym < 0 || sym / SYM_SHIFT != S_TYPE { self.fail(d, "impl of unknown type {self.tr.s[d]}"); }
                    let t = sym % SYM_SHIFT;
                    var j = 0;
                    while j < self.tr.count(d) {
                        ref self.declareMethod(t, self.tr.kid(d, j), m);
                        j += 1;
                    }
                }
                i += 1;
            }
            m += 1;
        }
        // signatures
        var fid = 0;
        while fid < self.fnName.len() {
            ref self.resolveSig(fid);
            fid += 1;
        }
    }

    fn define(ref self, int m, str name, int kind, int id, int node) {
        let key = "{m}:{name}";
        if self.syms.has(key) { self.fail(node, "{name} is declared twice"); }
        ref self.syms.put(key, kind * SYM_SHIFT + id);
    }

    fn declareStruct(ref self, int t, int d, int m) {
        self.tFieldStart[t] = self.fldName.len();
        var nf = 0;
        var j = 0;
        while j < self.tr.count(d) {
            let mem = self.tr.kid(d, j);
            if self.tr.kind[mem] == ast.N_FIELDDECL {
                var q = self.tFieldStart[t];
                while q < self.fldName.len() {
                    if self.fldName[q] == self.tr.s[mem] { self.fail(mem, "duplicate field {self.tr.s[mem]}"); }
                    q += 1;
                }
                ref self.fldName.push(self.tr.s[mem]);
                ref self.fldType.push(-1);
                ref self.fldDefault.push(self.tr.b[mem]);
                nf += 1;
            } else {
                ref self.declareMethod(t, mem, m);
            }
            j += 1;
        }
        self.tFieldCount[t] = nf;
    }

    fn declareMethod(ref self, int t, int fnode, int m) {
        let id = ref self.addFn(fnode, m, t);
        let key = "{t}.{self.tr.s[fnode]}";
        if self.members.has(key) { self.fail(fnode, "method {self.tr.s[fnode]} is declared twice"); }
        ref self.members.put(key, id);
    }

    // resolveFields fills in field types once every type is declared.
    fn resolveFields(ref self) {
        var t = 0;
        while t < self.tKind.len() {
            if self.tKind[t] == TK_STRUCT {
                let d = self.tNode[t];
                var q = self.tFieldStart[t];
                var j = 0;
                while j < self.tr.count(d) {
                    let mem = self.tr.kid(d, j);
                    if self.tr.kind[mem] == ast.N_FIELDDECL {
                        self.fldType[q] = ref self.resolveType(self.tr.a[mem], self.tModule[t]);
                        if self.fldType[q] == TY_VOID { self.fail(mem, "a field cannot be void"); }
                        q += 1;
                    }
                    j += 1;
                }
            }
            t += 1;
        }
    }

    fn resolveSig(ref self, int fid) {
        let n = self.fnNode[fid];
        let m = self.fnModule[fid];
        self.fnPStart[fid] = self.pType.len();
        self.fnPCount[fid] = self.tr.count(n);
        var i = 0;
        while i < self.tr.count(n) {
            let p = self.tr.kid(n, i);
            let t = ref self.resolveType(self.tr.a[p], m);
            ref self.pType.push(t);
            ref self.pMode.push(self.tr.b[p]);
            ref self.pName.push(self.tr.s[p]);
            i += 1;
        }
        if self.tr.a[n] >= 0 {
            self.fnRet[fid] = ref self.resolveType(self.tr.a[n], m);
        }
    }

    // ---------------------------------------------------------------- symbols

    // resolveStatic looks a name chain up as a module, type, const,
    // function or enum variant. It returns S_NONE for values.
    fn resolveStatic(ref self, int e) : int {
        self.symKind = S_NONE;
        let k = self.tr.kind[e];
        if k == ast.N_NAME {
            let name = self.tr.s[e];
            if self.findLocal(name) >= 0 { return S_NONE; }
            let sym = self.syms.get("{self.curModule}:{name}");
            if sym >= 0 {
                self.symKind = sym / SYM_SHIFT;
                self.symId = sym % SYM_SHIFT;
                return self.symKind;
            }
            if name == "StrBuf" {
                self.symKind = S_TYPE;
                self.symId = TY_STRBUF;
                return S_TYPE;
            }
            return S_NONE;
        }
        if k == ast.N_FIELD {
            let inner = ref self.resolveStatic(self.tr.a[e]);
            let name = self.tr.s[e];
            if inner == S_MODULE {
                let m = self.symId;
                let sym = self.syms.get("{m}:{name}");
                if sym < 0 { return self.fail(e, "{self.modNames[m]}.{name} is not declared"); }
                self.symKind = sym / SYM_SHIFT;
                self.symId = sym % SYM_SHIFT;
                return self.symKind;
            }
            if inner == S_TYPE {
                let t = self.symId;
                if self.tKind[t] == TK_ENUM {
                    let v = self.variants.get("{t}.{name}");
                    if v < 0 { return self.fail(e, "{self.tName[t]} has no variant {name}"); }
                    self.symKind = S_VARIANT;
                    self.symId = v;
                    return S_VARIANT;
                }
                self.symKind = S_NONE;
                return S_NONE;
            }
            self.symKind = S_NONE;
            return S_NONE;
        }
        S_NONE
    }

    // ---------------------------------------------------------------- locals

    fn findLocal(view self, view str name) : int {
        var i = self.lName.len() - 1;
        while i >= 0 {
            if self.lName[i] == name { return i; }
            i -= 1;
        }
        -1
    }

    fn addLocal(ref self, str name, int reg, int t, int store, bool mut, int mode) : int {
        let id = self.lName.len();
        ref self.lName.push(name);
        ref self.lReg.push(reg);
        ref self.lType.push(t);
        ref self.lStore.push(store);
        ref self.lMut.push(mut);
        ref self.lMode.push(mode);
        ref self.lFresh.push(false);
        ref self.lEscaped.push(false);
        id
    }

    fn pushScope(ref self) { ref self.scopeMarks.push(self.lName.len()); }

    // owns reports whether local i holds a value this function must drop.
    fn owns(view self, int i) : bool {
        self.lStore[i] == LV_REG && self.lMode[i] == ast.M_VALUE && self.isAgg(self.lType[i])
    }

    // dropLocals drops the owned locals from index `from` on, newest first,
    // except the register `keep` (a value being moved out).
    fn dropLocals(ref self, int from, int keep) {
        if self.f.terminated(self.curBlock) { return; }
        var i = self.lName.len() - 1;
        while i >= from {
            if self.owns(i) && self.lReg[i] != keep { ref self.dropVal(self.lReg[i], self.lType[i]); }
            i -= 1;
        }
    }

    // dropFreshStrings frees the scope's fresh strings that were only read
    // (lengths, bytes, comparisons, interpolation, StrBuf.write, print).
    // It runs at the scope's normal end only, where every use is known.
    fn dropFreshStrings(ref self, int from, int keep) {
        if self.f.terminated(self.curBlock) { return; }
        var i = self.lName.len() - 1;
        while i >= from {
            if self.lFresh[i] && !self.lEscaped[i] && self.lReg[i] != keep {
                let v = self.lReg[i];
                ref self.rt2("free", v, ref self.bin(ir.O_ADD, ref self.load(v, 0, 8, TAG_STR), ref self.konst(9)));
            }
            i -= 1;
        }
    }

    fn popScope(ref self) {
        let mark = self.scopeMarks[self.scopeMarks.len() - 1];
        ref self.scopeMarks.truncate(self.scopeMarks.len() - 1);
        ref self.lName.truncate(mark);
        ref self.lReg.truncate(mark);
        ref self.lType.truncate(mark);
        ref self.lStore.truncate(mark);
        ref self.lMut.truncate(mark);
        ref self.lMode.truncate(mark);
        ref self.lFresh.truncate(mark);
        ref self.lEscaped.truncate(mark);
    }

    // ---------------------------------------------------------------- emission

    fn emit(ref self, int op, int dst, int a, int b, int c, int d, int imm) : int {
        let i = ref self.f.inst(op, dst, a, b, c, d, imm);
        ref self.f.blocks[self.curBlock].push(i);
        i
    }

    fn reg(ref self) : int { ref self.f.newReg() }
    fn block(ref self) : int { ref self.f.newBlock() }
    fn setBlock(ref self, int b) { self.curBlock = b; }

    fn konst(ref self, int v) : int {
        let r = ref self.reg();
        ref self.emit(ir.O_CONST, r, -1, -1, -1, -1, v);
        r
    }

    fn mov(ref self, int dst, int src) { ref self.emit(ir.O_MOV, dst, src, -1, -1, -1, 0); }

    fn copyReg(ref self, int src) : int {
        let r = ref self.f.newRegOf(self.f.cls[src]);
        ref self.mov(r, src);
        r
    }

    fn bin(ref self, int op, int x, int y) : int {
        let r = ref self.reg();
        ref self.emit(op, r, x, y, -1, -1, 0);
        r
    }

    fn cmp(ref self, int cc, int x, int y) : int {
        let r = ref self.reg();
        ref self.emit(ir.O_CMP, r, x, y, cc, -1, 0);
        r
    }

    // load and store carry a memory tag (see TAG_HDR) for alias analysis.
    fn load(ref self, int addr, int off, int size, int tag) : int {
        let r = ref self.reg();
        ref self.emit(ir.O_LOAD, r, addr, -1, size, tag, off);
        r
    }

    fn store(ref self, int addr, int off, int val, int size, int tag) {
        if self.f.cls[val] == ir.CLS_FLOAT {
            ref self.emit(ir.O_FSTORE, -1, addr, val, 8, tag, off);
            return;
        }
        ref self.emit(ir.O_STORE, -1, addr, val, size, tag, off);
    }

    // loadT loads a value of type t.
    fn loadT(ref self, int addr, int off, int size, int tag, int t) : int {
        if t == TY_F64 {
            let r = ref self.f.newFReg();
            ref self.emit(ir.O_FLOAD, r, addr, -1, 8, tag, off);
            return r;
        }
        ref self.load(addr, off, size, tag)
    }

    fn fconst(ref self, int bits) : int {
        let r = ref self.f.newFReg();
        ref self.emit(ir.O_FCONST, r, -1, -1, 8, -1, bits);
        r
    }

    fn jmp(ref self, int target) {
        if !self.f.terminated(self.curBlock) { ref self.emit(ir.O_JMP, -1, target, -1, -1, -1, 0); }
    }

    fn brcmp(ref self, int cc, int x, int y, int t, int e) {
        ref self.emit(ir.O_BRCMP, -1, x, y, cc, e, t);
    }

    fn ret(ref self, int v) { ref self.emit(ir.O_RET, -1, v, -1, -1, -1, 0); }

    fn call(ref self, int irFn, view List<int> args, bool result) : int {
        let start = self.f.args.len();
        for a in args { ref self.f.args.push(a); }
        var r = -1;
        if result { r = ref self.reg(); }
        ref self.emit(ir.O_CALL, r, start, args.len(), -1, -1, irFn);
        r
    }

    fn rtFn(ref self, str name) : int {
        let sym = self.syms.get("{self.rtModule}:{name}");
        if sym < 0 { util.die("internal error: runtime function {name} is missing"); }
        ref self.requestFn(sym % SYM_SHIFT)
    }

    fn rtResult(view self, str name) : bool {
        let sym = self.syms.get("{self.rtModule}:{name}");
        self.fnRet[sym % SYM_SHIFT] != TY_VOID
    }

    fn callRt(ref self, str name, view List<int> args) : int {
        let f = ref self.rtFn(name);
        ref self.call(f, args, self.rtResult(name))
    }

    fn rt0(ref self, str name) : int {
        let args = List<int>();
        ref self.callRt(name, args)
    }

    fn rt1(ref self, str name, int x) : int {
        var args = List<int>();
        ref args.push(x);
        ref self.callRt(name, args)
    }

    fn rt2(ref self, str name, int x, int y) : int {
        var args = List<int>();
        ref args.push(x);
        ref args.push(y);
        ref self.callRt(name, args)
    }

    fn rt3(ref self, str name, int x, int y, int z) : int {
        var args = List<int>();
        ref args.push(x);
        ref args.push(y);
        ref args.push(z);
        ref self.callRt(name, args)
    }

    // dead starts a fresh block after a jump or return, for code that follows it.
    fn dead(ref self) { self.curBlock = ref self.block(); }

    fn strLit(ref self, str s) : int {
        var off = self.strLits.get(s);
        if off < 0 {
            off = self.prog.data.len();
            var n = s.len();
            var k = 0;
            while k < 8 {
                ref self.prog.data.push(u8(n & 255));
                n = n >> 8;
                k += 1;
            }
            var i = 0;
            while i < s.len() {
                ref self.prog.data.push(s.byteAt(i));
                i += 1;
            }
            ref self.prog.data.push(0);
            while self.prog.data.len() % 8 != 0 { ref self.prog.data.push(0); }
            ref self.strLits.put(s, off);
        }
        let r = ref self.reg();
        ref self.emit(ir.O_GADDR, r, -1, -1, -1, -1, off);
        r
    }

    // ---------------------------------------------------------------- work queue

    fn requestFn(ref self, int fid) : int {
        if self.fnIr[fid] >= 0 { return self.fnIr[fid]; }
        let id = self.prog.funcs.len();
        var name = self.fnName[fid];
        if self.fnSelf[fid] >= 0 { name = "{self.tName[self.fnSelf[fid]]}.{name}"; }
        ref self.prog.funcs.push(ir.newFunc("{self.modNames[self.fnModule[fid]]}.{name}", 0));
        self.fnIr[fid] = id;
        ref self.enqueue(Q_FN, fid, id);
        id
    }

    fn enqueue(ref self, int kind, int arg, int irId) {
        ref self.qKind.push(kind);
        ref self.qArg.push(arg);
        ref self.qIr.push(irId);
    }

    fn cloneFn(ref self, int t) : int {
        let have = self.cloneFns.get(t);
        if have >= 0 { return have; }
        let id = self.prog.funcs.len();
        ref self.prog.funcs.push(ir.newFunc("clone.{self.tName[t]}", 1));
        ref self.cloneFns.put(t, id);
        ref self.enqueue(Q_CLONE, t, id);
        id
    }

    fn dropFn(ref self, int t) : int {
        let have = self.dropFns.get(t);
        if have >= 0 { return have; }
        let id = self.prog.funcs.len();
        ref self.prog.funcs.push(ir.newFunc("drop.{self.tName[t]}", 1));
        ref self.dropFns.put(t, id);
        ref self.enqueue(Q_DROP, t, id);
        id
    }

    fn truncFn(ref self, int t) : int {
        let have = self.truncFns.get(t);
        if have >= 0 { return have; }
        let id = self.prog.funcs.len();
        ref self.prog.funcs.push(ir.newFunc("truncate.{self.tName[t]}", 2));
        ref self.truncFns.put(t, id);
        ref self.enqueue(Q_TRUNC, t, id);
        id
    }

    fn nameFn(ref self, int t) : int {
        let have = self.nameFns.get(t);
        if have >= 0 { return have; }
        let id = self.prog.funcs.len();
        ref self.prog.funcs.push(ir.newFunc("name.{self.tName[t]}", 1));
        ref self.nameFns.put(t, id);
        ref self.enqueue(Q_NAME, t, id);
        id
    }

    // run generates every queued function until the queue is empty.
    fn run(ref self) {
        var qi = 0;
        while qi < self.qKind.len() {
            let k = self.qKind[qi];
            if k == Q_FN { ref self.genFn(self.qArg[qi]); }
            else if k == Q_CLONE { ref self.genClone(self.qArg[qi]); }
            else if k == Q_DROP { ref self.genDrop(self.qArg[qi]); }
            else if k == Q_TRUNC { ref self.genTrunc(self.qArg[qi]); }
            else { ref self.genName(self.qArg[qi]); }
            self.verify();
            self.prog.funcs[self.qIr[qi]] = self.f;
            qi += 1;
        }
    }

    // verify checks that every block reachable from the entry ends in a
    // jump, branch or return.
    fn verify(view self) {
        var seen = util.bools(self.f.blocks.len(), false);
        var stack = List<int>();
        ref stack.push(0);
        seen[0] = true;
        while stack.len() > 0 {
            let b = stack[stack.len() - 1];
            ref stack.truncate(stack.len() - 1);
            if !self.f.terminated(b) { util.die("internal error: block {b} of {self.f.name} has no terminator"); }
            var q = 0;
            while q < self.f.succCount(b) {
                let s = self.f.succAt(b, q);
                if !seen[s] {
                    seen[s] = true;
                    ref stack.push(s);
                }
                q += 1;
            }
        }
    }

    // ---------------------------------------------------------------- glue

    fn cloneVal(ref self, int v, int t) : int {
        if !self.isAgg(t) { return v; }
        let fnId = ref self.cloneFn(t);
        var args = List<int>();
        ref args.push(v);
        ref self.call(fnId, args, true)
    }

    fn genClone(ref self, int t) {
        self.f = ir.newFunc("clone.{self.tName[t]}", 1);
        self.curBlock = ref self.block();
        let p = 0;
        if t == TY_STRBUF {
            let r = ref self.rt2("listCloneFlat", p, ref self.konst(1));
            ref self.ret(r);
            return;
        }
        if self.tKind[t] == TK_LIST {
            let e = self.tElem[t];
            let q = ref self.rt2("listCloneFlat", p, ref self.konst(self.elemSize(t)));
            if self.isAgg(e) {
                let i = ref self.konst(0);
                let n = ref self.load(q, 8, 8, TAG_HDR);
                let hdr = ref self.block();
                let body = ref self.block();
                let done = ref self.block();
                ref self.jmp(hdr);
                ref self.setBlock(hdr);
                ref self.brcmp(ir.CC_LT, i, n, body, done);
                ref self.setBlock(body);
                let data = ref self.load(q, 0, 8, TAG_HDR);
                let addr = ref self.bin(ir.O_ADD, data, ref self.bin(ir.O_SHL, i, ref self.konst(3)));
                let x = ref self.load(addr, 0, 8, elemTag(e));
                let y = ref self.cloneVal(x, e);
                ref self.store(addr, 0, y, 8, elemTag(e));
                ref self.emit(ir.O_ADD, i, i, ref self.konst(1), -1, -1, 0);
                ref self.jmp(hdr);
                ref self.setBlock(done);
            }
            ref self.ret(q);
            return;
        }
        // struct
        let nf = self.tFieldCount[t];
        let q = ref self.rt1("alloc", ref self.konst(nf * 8));
        var i = 0;
        while i < nf {
            let ft = self.fldType[self.tFieldStart[t] + i];
            let x = ref self.load(p, i * 8, 8, fieldTag(t));
            let y = ref self.cloneVal(x, ft);
            ref self.store(q, i * 8, y, 8, fieldTag(t));
            i += 1;
        }
        ref self.ret(q);
    }

    fn dropVal(ref self, int v, int t) {
        if !self.isAgg(t) { return; }
        let fnId = ref self.dropFn(t);
        var args = List<int>();
        ref args.push(v);
        ref self.call(fnId, args, false);
    }

    // shellSize is the size of the object an aggregate value points to.
    fn shellSize(view self, int t) : int {
        if self.tKind[t] == TK_STRUCT { self.tFieldCount[t] * 8 } else { 24 }
    }

    // dropFields drops what an object owns, leaving its shell allocated.
    fn dropFields(ref self, int p, int t) {
        if self.tKind[t] == TK_STRUCT {
            var i = 0;
            while i < self.tFieldCount[t] {
                let ft = self.fldType[self.tFieldStart[t] + i];
                if self.isAgg(ft) { ref self.dropVal(ref self.load(p, i * 8, 8, fieldTag(t)), ft); }
                i += 1;
            }
            return;
        }
        // a List or StrBuf: its elements, then its buffer
        if self.tKind[t] == TK_LIST && self.isAgg(self.tElem[t]) {
            ref self.dropElems(p, ref self.konst(0), self.tElem[t]);
        }
        let es = if t == TY_STRBUF { 1 } else { self.elemSize(t) };
        ref self.rt2("free", ref self.load(p, 0, 8, TAG_HDR), ref self.bin(ir.O_MUL, ref self.load(p, 16, 8, TAG_HDR), ref self.konst(es)));
    }

    // dropElems drops the elements of list p from index `from` to its end.
    fn dropElems(ref self, int p, int from, int et) {
        let i = ref self.copyReg(from);
        let hdr = ref self.block();
        let body = ref self.block();
        let done = ref self.block();
        ref self.jmp(hdr);
        ref self.setBlock(hdr);
        ref self.brcmp(ir.CC_LT, i, ref self.load(p, 8, 8, TAG_HDR), body, done);
        ref self.setBlock(body);
        let data = ref self.load(p, 0, 8, TAG_HDR);
        ref self.dropVal(ref self.load(ref self.bin(ir.O_ADD, data, ref self.bin(ir.O_SHL, i, ref self.konst(3))), 0, 8, elemTag(et)), et);
        ref self.emit(ir.O_ADD, i, i, ref self.konst(1), -1, -1, 0);
        ref self.jmp(hdr);
        ref self.setBlock(done);
    }

    fn freeShell(ref self, int p, int t) {
        ref self.rt2("free", p, ref self.konst(self.shellSize(t)));
    }

    fn genDrop(ref self, int t) {
        self.f = ir.newFunc("drop.{self.tName[t]}", 1);
        self.curBlock = ref self.block();
        let live = ref self.block();
        let none = ref self.block();
        ref self.brcmp(ir.CC_EQ, 0, ref self.konst(0), none, live);
        ref self.setBlock(none);
        ref self.ret(-1);
        ref self.setBlock(live);
        ref self.dropFields(0, t);
        ref self.freeShell(0, t);
        ref self.ret(-1);
    }

    // genTrunc makes truncate(list, n) for lists whose elements own memory.
    fn genTrunc(ref self, int t) {
        self.f = ir.newFunc("truncate.{self.tName[t]}", 2);
        self.curBlock = ref self.block();
        let ok = ref self.block();
        let skip = ref self.block();
        ref self.brcmp(ir.CC_LT, 1, ref self.load(0, 8, 8, TAG_HDR), ok, skip);
        ref self.setBlock(ok);
        ref self.dropElems(0, 1, self.tElem[t]);
        ref self.jmp(skip);
        ref self.setBlock(skip);
        ref self.rt2("truncate", 0, 1);
        ref self.ret(-1);
    }

    fn genName(ref self, int t) {
        self.f = ir.newFunc("name.{self.tName[t]}", 1);
        self.curBlock = ref self.block();
        let d = self.tNode[t];
        var i = 0;
        while i < self.tr.count(d) {
            let yes = ref self.block();
            let no = ref self.block();
            ref self.brcmp(ir.CC_EQ, 0, ref self.konst(i), yes, no);
            ref self.setBlock(yes);
            ref self.ret(ref self.strLit(self.tr.s[self.tr.kid(d, i)]));
            ref self.setBlock(no);
            i += 1;
        }
        ref self.ret(ref self.strLit("?"));
    }

    // copyInto overwrites the object at dst with the owned object src.
    fn copyInto(ref self, int dst, int src, int t) {
        var n = 3;
        var tag = TAG_HDR;
        if self.tKind[t] == TK_STRUCT {
            n = self.tFieldCount[t];
            tag = fieldTag(t);
        }
        var i = 0;
        while i < n {
            ref self.store(dst, i * 8, ref self.load(src, i * 8, 8, tag), 8, tag);
            i += 1;
        }
    }

    // ---------------------------------------------------------------- functions

    fn genFn(ref self, int fid) {
        let n = self.fnNode[fid];
        if self.tr.e[n] >= 0 { self.fail(n, "generic functions are not supported yet"); }
        if self.tr.b[n] < 0 { self.fail(n, "extern functions are not supported yet"); }
        let nm = self.fnName[fid];
        let selfT = self.fnSelf[fid];
        let recv = self.fnRecv[fid];
        var np = self.fnPCount[fid];
        if recv != ast.M_NONE { np += 1; }
        self.f = ir.newFunc(self.prog.funcs[self.fnIr[fid]].name, np);
        // the runtime's panics and exit never return, so code generation
        // need not keep registers alive across calls to them
        self.f.noReturn = self.fnModule[fid] == self.rtModule && (nm == "panic" || nm == "panicIndex" || nm == "panicConv" || nm == "matchFail" || nm == "exit");
        // the runtime's slow paths stay calls, out of the loops they sit in
        self.f.noInline = self.fnModule[fid] == self.rtModule && (nm == "grow" || nm == "reserve" || nm == "copyBytes" ||
            nm == "sbWrite" || nm == "sbWriteInt" || nm == "sbWriteBool" || nm == "sbStr" || nm == "strSub" || nm == "newStr" ||
            nm == "print" || nm == "eprint" || nm == "args" || nm == "readText" || nm == "writeBytes");
        self.curModule = self.fnModule[fid];
        self.retType = self.fnRet[fid];
        self.lName = List<str>();
        self.lReg = List<int>();
        self.lType = List<int>();
        self.lStore = List<int>();
        self.lMut = List<bool>();
        self.lMode = List<int>();
        self.lFresh = List<bool>();
        self.lEscaped = List<bool>();
        self.scopeMarks = List<int>();
        self.breakTargets = List<int>();
        self.contTargets = List<int>();
        self.refNames = util.StrMap.new();
        var id = n;
        while id < self.tr.d[n] {
            if self.tr.kind[id] == ast.N_REF && self.tr.kind[self.tr.a[id]] == ast.N_NAME {
                ref self.refNames.put(self.tr.s[self.tr.a[id]], 1);
            }
            id += 1;
        }
        self.curBlock = ref self.block();
        var r = 0;
        if recv != ast.M_NONE {
            if recv == ast.M_REF && !self.isAgg(selfT) { self.fail(n, "ref self is only supported on structs"); }
            ref self.addLocal("self", 0, selfT, LV_REG, recv == ast.M_VALUE, recv);
            r = 1;
        }
        var i = 0;
        while i < self.fnPCount[fid] {
            let pi = self.fnPStart[fid] + i;
            let t = self.pType[pi];
            let mode = self.pMode[pi];
            if t == TY_F64 && mode != ast.M_REF { self.f.cls[r] = ir.CLS_FLOAT; }
            if mode == ast.M_REF && !self.isAgg(t) {
                ref self.addLocal(self.pName[pi], r, t, LV_PTR, true, mode);
            } else if mode == ast.M_VALUE && !self.isAgg(t) && self.refNames.has(self.pName[pi]) {
                let slot = ref self.newSlot();
                ref self.store(slot, 0, r, 8, 0);
                ref self.addLocal(self.pName[pi], slot, t, LV_PTR, true, mode);
            } else {
                ref self.addLocal(self.pName[pi], r, t, LV_REG, mode == ast.M_VALUE, mode);
            }
            r += 1;
            i += 1;
        }
        let v = ref self.genBlockValue(self.tr.b[n], self.retType);
        if !self.f.terminated(self.curBlock) {
            let vt = self.lastType;
            ref self.dropLocals(0, v);
            self.lastType = vt;
            if self.retType == TY_VOID {
                ref self.ret(-1);
            } else {
                if v < 0 || self.lastType != self.retType { self.fail(n, "{self.fnName[fid]} must return a {self.tName[self.retType]}"); }
                ref self.ret(v);
            }
        }
    }

    fn newSlot(ref self) : int {
        let r = ref self.reg();
        ref self.emit(ir.O_SLOT, r, -1, -1, -1, -1, self.f.nslots);
        self.f.nslots += 1;
        r
    }

    // ---------------------------------------------------------------- blocks and statements

    // genBlockValue lowers a block and returns its value register (-1 for void).
    fn genBlockValue(ref self, int b, int want) : int {
        ref self.pushScope();
        var i = 0;
        while i < self.tr.count(b) {
            ref self.genStmt(self.tr.kid(b, i));
            i += 1;
        }
        var v = -1;
        self.lastType = TY_VOID;
        let tail = self.tr.a[b];
        let mark = self.scopeMarks[self.scopeMarks.len() - 1];
        if tail >= 0 {
            let li = if self.tr.kind[tail] == ast.N_NAME { self.findLocal(self.tr.s[tail]) } else { -1 };
            if li >= mark && self.owns(li) {
                // the block's own local dies here: move it out
                v = self.lReg[li];
                self.lastType = self.lType[li];
            } else {
                v = ref self.ownedExpr(tail, want);
            }
        }
        let t = self.lastType;
        ref self.dropLocals(mark, v);
        ref self.dropFreshStrings(mark, v);
        ref self.popScope();
        self.lastType = t;
        self.lastOwned = true;
        v
    }

    // discard drops an owned aggregate value nothing uses.
    fn discard(ref self, int v) {
        if v >= 0 && self.lastOwned && self.isAgg(self.lastType) && !self.f.terminated(self.curBlock) {
            ref self.dropVal(v, self.lastType);
        }
    }

    fn genStmt(ref self, int s) {
        let k = self.tr.kind[s];
        if k == ast.N_LET { ref self.genLet(s); return; }
        if k == ast.N_ASSIGN { ref self.genAssign(s); return; }
        if k == ast.N_EXPRSTMT {
            ref self.discard(ref self.genExpr(self.tr.a[s], -1));
            return;
        }
        if k == ast.N_IF || k == ast.N_MATCH || k == ast.N_BLOCK {
            ref self.discard(ref self.genExpr(s, -1));
            return;
        }
        // Loops are rotated: the test runs once before the loop and again at
        // the bottom (the latch, a block made after the body so it is laid
        // out last), so an iteration takes one branch. continue jumps to an
        // early block that only jumps to the latch; jump threading removes it.
        if k == ast.N_WHILE {
            let body = ref self.block();
            let cont = ref self.block();
            let done = ref self.block();
            ref self.genCond(self.tr.a[s], body, done);
            ref self.setBlock(body);
            ref self.breakTargets.push(done);
            ref self.contTargets.push(cont);
            ref self.loopMarks.push(self.lName.len());
            ref self.discard(ref self.genBlockValue(self.tr.b[s], -1));
            ref self.breakTargets.truncate(self.breakTargets.len() - 1);
            ref self.contTargets.truncate(self.contTargets.len() - 1);
            ref self.loopMarks.truncate(self.loopMarks.len() - 1);
            let latch = ref self.block();
            ref self.jmp(latch);
            ref self.setBlock(cont);
            ref self.jmp(latch);
            ref self.setBlock(latch);
            ref self.genCond(self.tr.a[s], body, done);
            ref self.setBlock(done);
            return;
        }
        if k == ast.N_FORRANGE {
            let lo = ref self.genExpr(self.tr.a[s], TY_INT);
            if !self.isIntLike(self.lastType) { self.fail(s, "range bounds must be integers"); }
            let i = ref self.copyReg(lo);
            let hi = ref self.copyReg(ref self.genExpr(self.tr.b[s], TY_INT));
            let body = ref self.block();
            let cont = ref self.block();
            let done = ref self.block();
            let cc = if self.tr.d[s] == 1 { ir.CC_LE } else { ir.CC_LT };
            ref self.brcmp(cc, i, hi, body, done);
            ref self.setBlock(body);
            ref self.loopMarks.push(self.lName.len());
            ref self.pushScope();
            let x = ref self.copyReg(i);
            ref self.addLocal(self.tr.s[s], x, TY_INT, LV_REG, false, ast.M_VALUE);
            ref self.breakTargets.push(done);
            ref self.contTargets.push(cont);
            ref self.discard(ref self.genBlockValue(self.tr.c[s], -1));
            ref self.breakTargets.truncate(self.breakTargets.len() - 1);
            ref self.contTargets.truncate(self.contTargets.len() - 1);
            ref self.loopMarks.truncate(self.loopMarks.len() - 1);
            ref self.popScope();
            let latch = ref self.block();
            ref self.jmp(latch);
            ref self.setBlock(cont);
            ref self.jmp(latch);
            ref self.setBlock(latch);
            ref self.emit(ir.O_ADD, i, i, ref self.konst(1), -1, -1, 0);
            ref self.brcmp(cc, i, hi, body, done);
            ref self.setBlock(done);
            return;
        }
        if k == ast.N_FORIN {
            let l = ref self.genExpr(self.tr.a[s], -1);
            let lt = self.lastType;
            if self.tKind[lt] != TK_LIST { self.fail(s, "for ... in needs a List, not {self.tName[lt]}"); }
            let lst = ref self.copyReg(l);
            let i = ref self.copyReg(ref self.konst(0));
            let body = ref self.block();
            let cont = ref self.block();
            let done = ref self.block();
            ref self.brcmp(ir.CC_LT, i, ref self.load(lst, 8, 8, TAG_HDR), body, done);
            ref self.setBlock(body);
            ref self.loopMarks.push(self.lName.len());
            ref self.pushScope();
            // i < len was just tested, so the element needs no bounds check
            let data = ref self.load(lst, 0, 8, TAG_HDR);
            let es = self.elemSize(lt);
            let addr = if es == 1 { ref self.bin(ir.O_ADD, data, i) } else { ref self.bin(ir.O_ADD, data, ref self.bin(ir.O_SHL, i, ref self.konst(3))) };
            let x = ref self.loadT(addr, 0, es, elemTag(self.tElem[lt]), self.tElem[lt]);
            ref self.addLocal(self.tr.s[s], x, self.tElem[lt], LV_REG, false, ast.M_VIEW);
            ref self.breakTargets.push(done);
            ref self.contTargets.push(cont);
            ref self.discard(ref self.genBlockValue(self.tr.b[s], -1));
            ref self.breakTargets.truncate(self.breakTargets.len() - 1);
            ref self.contTargets.truncate(self.contTargets.len() - 1);
            ref self.loopMarks.truncate(self.loopMarks.len() - 1);
            ref self.popScope();
            let latch = ref self.block();
            ref self.jmp(latch);
            ref self.setBlock(cont);
            ref self.jmp(latch);
            ref self.setBlock(latch);
            ref self.emit(ir.O_ADD, i, i, ref self.konst(1), -1, -1, 0);
            ref self.brcmp(ir.CC_LT, i, ref self.load(lst, 8, 8, TAG_HDR), body, done);
            ref self.setBlock(done);
            return;
        }
        if k == ast.N_BREAK || k == ast.N_CONTINUE {
            if self.breakTargets.len() == 0 { self.fail(s, "break or continue outside a loop"); }
            let top = self.breakTargets.len() - 1;
            ref self.dropLocals(self.loopMarks[top], -1);
            if k == ast.N_BREAK { ref self.jmp(self.breakTargets[top]); } else { ref self.jmp(self.contTargets[top]); }
            ref self.dead();
            return;
        }
        if k == ast.N_RETURN {
            let x = self.tr.a[s];
            if x < 0 {
                if self.retType != TY_VOID { self.fail(s, "return needs a value"); }
                ref self.dropLocals(0, -1);
                ref self.ret(-1);
            } else {
                var v = -1;
                let li = if self.tr.kind[x] == ast.N_NAME { self.findLocal(self.tr.s[x]) } else { -1 };
                if li >= 0 && self.lStore[li] == LV_REG && self.lMode[li] == ast.M_VALUE {
                    // returning a local moves it
                    v = self.lReg[li];
                    self.lastType = self.lType[li];
                } else {
                    v = ref self.ownedExpr(x, self.retType);
                }
                if self.lastType != self.retType { self.fail(s, "return type is {self.tName[self.retType]}, not {self.tName[self.lastType]}"); }
                ref self.dropLocals(0, v);
                ref self.ret(v);
            }
            ref self.dead();
            return;
        }
        self.fail(s, "unsupported statement");
    }

    fn genLet(ref self, int s) {
        if self.tr.f[s] == 1 { self.fail(s, "tuple destructuring is not supported yet"); }
        var want = -1;
        if self.tr.a[s] >= 0 { want = ref self.resolveType(self.tr.a[s], self.curModule); }
        let v = ref self.ownedExpr(self.tr.b[s], want);
        // fresh only straight from a producer, never through if, match,
        // blocks or calls (a branch could yield a literal or a shared string)
        let init = self.tr.b[s];
        var fresh = self.freshStr && self.tr.kind[init] == ast.N_INTERP;
        if self.freshStr && self.tr.kind[init] == ast.N_CALL && self.tr.kind[self.tr.a[init]] == ast.N_FIELD {
            let m = self.tr.s[self.tr.a[init]];
            fresh = m == "sub" || m == "str";
        }
        let t = self.lastType;
        if t == TY_VOID { self.fail(s, "{self.tr.s[s]} would have type void"); }
        if want >= 0 && t != want { self.fail(s, "cannot use {self.tName[t]} as {self.tName[want]}"); }
        let mut = self.tr.c[s] == 1;
        let name = self.tr.s[s];
        if !self.isAgg(t) && self.refNames.has(name) {
            let slot = ref self.newSlot();
            ref self.store(slot, 0, v, 8, 0);
            ref self.addLocal(name, slot, t, LV_PTR, mut, ast.M_VALUE);
        } else {
            let r = ref self.copyReg(v);
            let li = ref self.addLocal(name, r, t, LV_REG, mut, ast.M_VALUE);
            // a new string only this let holds: freed at the scope's end
            // unless it escapes (see dropFreshStrings)
            if t == TY_STR && !mut && fresh { self.lFresh[li] = true; }
        }
    }

    // placeType gives the type of an assignable expression without
    // generating code for it.
    fn placeType(ref self, int e) : int {
        let k = self.tr.kind[e];
        if k == ast.N_NAME || k == ast.N_SELF {
            let name = if k == ast.N_SELF { "self" } else { self.tr.s[e] };
            let li = self.findLocal(name);
            if li < 0 { return self.fail(e, "cannot assign to {name}"); }
            return self.lType[li];
        }
        if k == ast.N_FIELD {
            let t = ref self.placeType(self.tr.a[e]);
            let fi = self.fieldIndex(t, self.tr.s[e], e);
            return self.fldType[self.tFieldStart[t] + fi];
        }
        if k == ast.N_INDEX {
            let t = ref self.placeType(self.tr.a[e]);
            if self.tKind[t] != TK_LIST { return self.fail(e, "cannot index {self.tName[t]}"); }
            return self.tElem[t];
        }
        self.fail(e, "cannot assign to this expression")
    }

    // genAssign evaluates the right-hand side first, then the place, so a
    // right-hand side that grows a list cannot leave the place stale.
    fn genAssign(ref self, int s) {
        let op = self.tr.a[s];
        let lhs = self.tr.b[s];
        let pt = ref self.placeType(lhs);
        var v = -1;
        if op == lexer.P_ASSIGN {
            v = ref self.ownedExpr(self.tr.c[s], pt);
            if self.lastType != pt { self.fail(s, "cannot assign {self.tName[self.lastType]} to {self.tName[pt]}"); }
        } else {
            if !self.isIntLike(pt) && pt != TY_BOOL && pt != TY_F64 { self.fail(s, "compound assignment needs an integer"); }
            v = ref self.genExpr(self.tr.c[s], pt);
            if self.lastType != pt { self.fail(s, "mismatched types {self.tName[pt]} and {self.tName[self.lastType]}"); }
        }
        ref self.genPlace(lhs);
        let ptag = self.plTag;
        let pk = self.plKind;
        let preg = self.plReg;
        let poff = self.plOff;
        let psize = self.plSize;
        let plocal = self.plLocal;
        if op == lexer.P_ASSIGN {
            if pk == PL_REG {
                if self.isAgg(pt) && self.lMode[plocal] == ast.M_REF {
                    // replace the caller's object in place
                    ref self.dropFields(preg, pt);
                    ref self.copyInto(preg, v, pt);
                    ref self.freeShell(v, pt);
                } else {
                    if self.isAgg(pt) && self.owns(plocal) { ref self.dropVal(preg, pt); }
                    ref self.mov(preg, v);
                }
            } else {
                if self.isAgg(pt) { ref self.dropVal(ref self.load(preg, poff, psize, ptag), pt); }
                ref self.store(preg, poff, v, psize, ptag);
            }
            return;
        }
        let cur = if pk == PL_REG { preg } else { ref self.loadT(preg, poff, psize, ptag, pt) };
        let y = v;
        if pt == TY_F64 {
            let fop = match op {
                44 => ir.O_FADD,
                45 => ir.O_FSUB,
                46 => ir.O_FMUL,
                47 => ir.O_FDIV,
                _ => -1,
            };
            if fop < 0 { self.fail(s, "operator needs integers, not f64"); }
            if pk == PL_REG {
                ref self.emit(fop, preg, cur, y, 8, -1, 0);
            } else {
                let r = ref self.f.newFReg();
                ref self.emit(fop, r, cur, y, 8, -1, 0);
                ref self.store(preg, poff, r, psize, ptag);
            }
            return;
        }
        let iop = match op {
            44 => ir.O_ADD,
            45 => ir.O_SUB,
            46 => ir.O_MUL,
            47 => ir.O_DIV,
            48 => ir.O_REM,
            49 => ir.O_AND,
            50 => ir.O_OR,
            51 => ir.O_XOR,
            _ => ir.O_SHL,
        };
        if pk == PL_REG {
            ref self.emit(iop, preg, cur, y, -1, -1, 0);
        } else {
            let r = ref self.bin(iop, cur, y);
            ref self.store(preg, poff, r, psize, ptag);
        }
    }

    // genPlace resolves an assignable expression into plKind/plReg/plOff/plSize
    // and sets lastType to its type.
    fn genPlace(ref self, int e) {
        let k = self.tr.kind[e];
        self.plLocal = -1;
        if k == ast.N_NAME || k == ast.N_SELF {
            let name = if k == ast.N_SELF { "self" } else { self.tr.s[e] };
            let li = self.findLocal(name);
            if li < 0 { self.fail(e, "cannot assign to {name}"); }
            if !self.lMut[li] && !(self.lMode[li] == ast.M_REF) { self.fail(e, "{name} cannot be assigned (it is a let binding or a view)"); }
            self.lastType = self.lType[li];
            self.plLocal = li;
            self.plTag = 0;
            if self.lStore[li] == LV_PTR {
                self.plKind = PL_MEM;
                self.plReg = self.lReg[li];
                self.plOff = 0;
                self.plSize = 8;
            } else {
                self.plKind = PL_REG;
                self.plReg = self.lReg[li];
            }
            return;
        }
        if k == ast.N_FIELD {
            ref self.checkMutable(self.tr.a[e]);
            let obj = ref self.genExpr(self.tr.a[e], -1);
            let t = self.lastType;
            let fi = self.fieldIndex(t, self.tr.s[e], e);
            self.plKind = PL_MEM;
            self.plReg = obj;
            self.plOff = fi * 8;
            self.plSize = 8;
            self.plTag = fieldTag(t);
            self.lastType = self.fldType[self.tFieldStart[t] + fi];
            return;
        }
        if k == ast.N_INDEX {
            ref self.checkMutable(self.tr.a[e]);
            let lst = ref self.genExpr(self.tr.a[e], -1);
            let lt = self.lastType;
            if self.tKind[lt] != TK_LIST { self.fail(e, "cannot index {self.tName[lt]}"); }
            let idx = ref self.genExpr(self.tr.b[e], TY_INT);
            if self.lastType != TY_INT { self.fail(e, "an index must be an int"); }
            self.plKind = PL_MEM;
            self.plReg = ref self.elemAddr(lst, idx, lt);
            self.plOff = 0;
            self.plSize = self.elemSize(lt);
            self.plTag = elemTag(self.tElem[lt]);
            self.lastType = self.tElem[lt];
            return;
        }
        self.fail(e, "cannot assign to this expression");
    }

    // checkMutable rejects writes through let bindings and views.
    fn checkMutable(ref self, int e) {
        let k = self.tr.kind[e];
        if k == ast.N_NAME || k == ast.N_SELF {
            let name = if k == ast.N_SELF { "self" } else { self.tr.s[e] };
            let li = self.findLocal(name);
            if li >= 0 && !self.lMut[li] && self.lMode[li] != ast.M_REF {
                self.fail(e, "{name} cannot be changed (it is a let binding or a view)");
            }
            return;
        }
        if k == ast.N_FIELD || k == ast.N_INDEX { ref self.checkMutable(self.tr.a[e]); }
    }

    fn fieldIndex(view self, int t, view str name, int node) : int {
        if self.tKind[t] != TK_STRUCT { return self.fail(node, "{self.tName[t]} has no field {name}"); }
        var i = 0;
        let start = self.tFieldStart[t];
        while i < self.tFieldCount[t] {
            if self.fldName[start + i] == name { return i; }
            i += 1;
        }
        self.fail(node, "{self.tName[t]} has no field {name}")
    }

    // genPush appends v to list l inline; only a full list calls the
    // runtime, to grow it.
    fn genPush(ref self, int l, int v, int es, int tag) {
        let n = ref self.load(l, 8, 8, TAG_HDR);
        let full = ref self.block();
        let ok = ref self.block();
        ref self.brcmp(ir.CC_EQ, n, ref self.load(l, 16, 8, TAG_HDR), full, ok);
        ref self.setBlock(full);
        ref self.rt3("grow", l, ref self.konst(es), ref self.bin(ir.O_ADD, n, ref self.konst(1)));
        ref self.jmp(ok);
        ref self.setBlock(ok);
        let data = ref self.load(l, 0, 8, TAG_HDR);
        let addr = if es == 1 { ref self.bin(ir.O_ADD, data, n) } else { ref self.bin(ir.O_ADD, data, ref self.bin(ir.O_SHL, n, ref self.konst(3))) };
        ref self.store(addr, 0, v, es, tag);
        ref self.store(l, 8, ref self.bin(ir.O_ADD, n, ref self.konst(1)), 8, TAG_HDR);
    }

    // elemAddr bounds-checks idx and returns the element's address.
    fn elemAddr(ref self, int lst, int idx, int lt) : int {
        let n = ref self.load(lst, 8, 8, TAG_HDR);
        let ok = ref self.block();
        let bad = ref self.block();
        ref self.brcmp(ir.CC_ULT, idx, n, ok, bad);
        ref self.setBlock(bad);
        ref self.rt2("panicIndex", idx, n);
        ref self.ret(-1);
        ref self.setBlock(ok);
        let data = ref self.load(lst, 0, 8, TAG_HDR);
        if self.elemSize(lt) == 1 { return ref self.bin(ir.O_ADD, data, idx); }
        ref self.bin(ir.O_ADD, data, ref self.bin(ir.O_SHL, idx, ref self.konst(3)))
    }

    fn elemLoad(ref self, int lst, int idx, int lt) : int {
        let a = ref self.elemAddr(lst, idx, lt);
        ref self.loadT(a, 0, self.elemSize(lt), elemTag(self.tElem[lt]), self.tElem[lt])
    }

    // ---------------------------------------------------------------- conditions

    fn isCmpOp(view self, int op) : bool {
        op == lexer.P_EQ || op == lexer.P_NE || op == lexer.P_LT || op == lexer.P_LE || op == lexer.P_GT || op == lexer.P_GE
    }

    fn ccOf(view self, int op) : int {
        match op {
            38 => ir.CC_EQ,
            39 => ir.CC_NE,
            30 => ir.CC_LT,
            40 => ir.CC_LE,
            31 => ir.CC_GT,
            _ => ir.CC_GE,
        }
    }

    fn genCond(ref self, int e0, int t, int f) {
        let e = self.unparen(e0);
        let k = self.tr.kind[e];
        if k == ast.N_BINARY {
            let op = self.tr.a[e];
            if op == lexer.P_ANDAND {
                let mid = ref self.block();
                ref self.genCond(self.tr.b[e], mid, f);
                ref self.setBlock(mid);
                ref self.genCond(self.tr.c[e], t, f);
                return;
            }
            if op == lexer.P_OROR {
                let mid = ref self.block();
                ref self.genCond(self.tr.b[e], t, mid);
                ref self.setBlock(mid);
                ref self.genCond(self.tr.c[e], t, f);
                return;
            }
            if self.isCmpOp(op) {
                ref self.genOperands(e);
                let x = self.plReg;
                let y = self.plOff;
                let ot = self.lastType;
                if ot == TY_STR {
                    if op != lexer.P_EQ && op != lexer.P_NE { self.fail(e, "strings compare only with == and !="); }
                    let r = ref self.rt2("strEq", x, y);
                    let z = ref self.konst(0);
                    ref self.brcmp(if op == lexer.P_EQ { ir.CC_NE } else { ir.CC_EQ }, r, z, t, f);
                    return;
                }
                if ot == TY_F64 {
                    ref self.emit(ir.O_BRFCMP, 8, x, y, self.ccOf(op), f, t);
                    return;
                }
                self.checkComparable(e, ot, op);
                ref self.brcmp(self.ccOf(op), x, y, t, f);
                return;
            }
        }
        if k == ast.N_UNARY && self.tr.a[e] == lexer.P_BANG {
            ref self.genCond(self.tr.b[e], f, t);
            return;
        }
        if k == ast.N_BOOL {
            ref self.jmp(if self.tr.a[e] == 1 { t } else { f });
            return;
        }
        let v = ref self.genExpr(e, TY_BOOL);
        if self.lastType != TY_BOOL { self.fail(e, "a condition must be a bool, not {self.tName[self.lastType]}"); }
        ref self.brcmp(ir.CC_NE, v, ref self.konst(0), t, f);
    }

    fn checkComparable(view self, int e, int t, int op) {
        if self.isIntLike(t) { return; }
        if (t == TY_BOOL || self.tKind[t] == TK_ENUM) && (op == lexer.P_EQ || op == lexer.P_NE) { return; }
        self.fail(e, "cannot compare values of type {self.tName[t]}");
    }

    // genOperands evaluates both sides of a binary node into plReg/plOff,
    // adapting an integer literal on either side to the other's type.
    fn genOperands(ref self, int e) {
        let l = self.tr.b[e];
        let r = self.tr.c[e];
        var x = -1;
        var y = -1;
        var t = -1;
        if self.isIntLit(l) && !self.isIntLit(r) {
            self.safeUse = self.tr.kind[r] == ast.N_NAME;
            y = ref self.genExpr(r, -1);
            t = self.lastType;
            x = ref self.genExpr(l, t);
        } else {
            self.safeUse = self.tr.kind[l] == ast.N_NAME;
            x = ref self.genExpr(l, -1);
            t = self.lastType;
            self.safeUse = self.tr.kind[r] == ast.N_NAME;
            y = ref self.genExpr(r, t);
        }
        self.safeUse = false;
        if self.lastType != t { self.fail(e, "mismatched types {self.tName[t]} and {self.tName[self.lastType]}"); }
        self.plReg = x;
        self.plOff = y;
        self.lastType = t;
    }

    // ---------------------------------------------------------------- expressions

    fn ownedExpr(ref self, int e, int want) : int {
        let v = ref self.genExpr(e, want);
        if !self.lastOwned && self.isAgg(self.lastType) {
            let t = self.lastType;
            let c = ref self.cloneVal(v, t);
            self.lastType = t;
            self.lastOwned = true;
            return c;
        }
        self.lastOwned = true;
        v
    }

    fn genExpr(ref self, int e0, int want) : int {
        let e = self.unparen(e0);
        let k = self.tr.kind[e];
        self.lastOwned = true;
        self.freshStr = false;
        if k == ast.N_FLOAT {
            self.lastType = TY_F64;
            return ref self.fconst(util.parseFloat(self.tr.s[e], false));
        }
        if k == ast.N_INT || self.isIntLit(e) {
            let v = self.intLitVal(e);
            if want == TY_F64 {
                self.lastType = TY_F64;
                return ref self.fconst(util.parseFloat("{v}", false));
            }
            if want == TY_U8 {
                if v < 0 || v > 255 { self.fail(e, "{v} does not fit in u8"); }
                self.lastType = TY_U8;
            } else {
                self.lastType = TY_INT;
            }
            return ref self.konst(v);
        }
        if k == ast.N_BOOL {
            self.lastType = TY_BOOL;
            return ref self.konst(self.tr.a[e]);
        }
        if k == ast.N_STR {
            self.lastType = TY_STR;
            return ref self.strLit(self.tr.s[e]);
        }
        if k == ast.N_INTERP { return ref self.genInterp(e); }
        if k == ast.N_NAME || k == ast.N_SELF {
            let name = if k == ast.N_SELF { "self" } else { self.tr.s[e] };
            let li = self.findLocal(name);
            if li >= 0 {
                // a string read anywhere but a reading position may be kept
                if !self.safeUse { self.lEscaped[li] = true; }
                self.safeUse = false;
                self.lastType = self.lType[li];
                self.lastOwned = false;
                if self.lStore[li] == LV_PTR { return ref self.loadT(self.lReg[li], 0, 8, 0, self.lType[li]); }
                return self.lReg[li];
            }
            return ref self.genStatic(e, want);
        }
        if k == ast.N_FIELD {
            let sk = ref self.resolveStatic(e);
            if sk != S_NONE { return ref self.genStatic(e, want); }
            let obj = ref self.genExpr(self.tr.a[e], -1);
            let t = self.lastType;
            let fi = self.fieldIndex(t, self.tr.s[e], e);
            self.lastType = self.fldType[self.tFieldStart[t] + fi];
            self.lastOwned = false;
            return ref self.loadT(obj, fi * 8, 8, fieldTag(t), self.lastType);
        }
        if k == ast.N_INDEX {
            let lst = ref self.genExpr(self.tr.a[e], -1);
            let lt = self.lastType;
            if self.tKind[lt] != TK_LIST { return self.fail(e, "cannot index {self.tName[lt]}"); }
            let idx = ref self.genExpr(self.tr.b[e], TY_INT);
            if self.lastType != TY_INT { return self.fail(e, "an index must be an int"); }
            let v = ref self.elemLoad(lst, idx, lt);
            self.lastType = self.tElem[lt];
            self.lastOwned = false;
            return v;
        }
        if k == ast.N_CALL { return ref self.genCall(e, want); }
        if k == ast.N_REF { return ref self.genExpr(self.tr.a[e], want); }
        if k == ast.N_BINARY { return ref self.genBinary(e, want); }
        if k == ast.N_UNARY {
            let op = self.tr.a[e];
            if op == lexer.P_BANG {
                let x = ref self.genExpr(self.tr.b[e], TY_BOOL);
                if self.lastType != TY_BOOL { return self.fail(e, "! needs a bool"); }
                self.lastOwned = true;
                return ref self.bin(ir.O_XOR, x, ref self.konst(1));
            }
            let x = ref self.genExpr(self.tr.b[e], want);
            if self.lastType == TY_F64 && op == lexer.P_MINUS {
                self.lastOwned = true;
                let r = ref self.f.newFReg();
                ref self.emit(ir.O_FNEG, r, x, -1, 8, -1, 0);
                return r;
            }
            if self.lastType != TY_INT { return self.fail(e, "unary operator needs an int"); }
            self.lastOwned = true;
            let r = ref self.reg();
            ref self.emit(if op == lexer.P_MINUS { ir.O_NEG } else { ir.O_NOT }, r, x, -1, -1, -1, 0);
            return r;
        }
        if k == ast.N_STRUCTLIT { return ref self.genStructLit(e); }
        if k == ast.N_NEWLIST {
            let et = ref self.resolveType(self.tr.a[e], self.curModule);
            let t = ref self.listOf(et);
            var r = -1;
            if self.tr.b[e] >= 0 {
                let n = ref self.genExpr(self.tr.b[e], TY_INT);
                if self.lastType != TY_INT { return self.fail(e, "withCapacity takes an int"); }
                r = ref self.rt2("listWithCap", n, ref self.konst(self.elemSize(t)));
            } else {
                r = ref self.rt0("listNew");
            }
            self.lastType = t;
            self.lastOwned = true;
            return r;
        }
        if k == ast.N_LISTLIT { return ref self.genListLit(e, want); }
        if k == ast.N_IF { return ref self.genIf(e, want); }
        if k == ast.N_MATCH { return ref self.genMatch(e, want); }
        if k == ast.N_BLOCK {
            let v = ref self.genBlockValue(e, want);
            self.lastOwned = true;
            return v;
        }
        self.fail(e, "unsupported expression")
    }

    // genStatic lowers a name chain that denotes a const or an enum variant.
    fn genStatic(ref self, int e, int want) : int {
        let sk = ref self.resolveStatic(e);
        self.lastOwned = true;
        if sk == S_CONST { return ref self.genConst(self.symId, want); }
        if sk == S_VARIANT {
            // the enum type is the inner chain's type
            ref self.resolveStatic(self.tr.a[e]);
            let t = self.symId;
            ref self.resolveStatic(e);
            self.lastType = t;
            return ref self.konst(self.symId);
        }
        if self.tr.kind[e] == ast.N_NAME { return self.fail(e, "unknown name {self.tr.s[e]}"); }
        self.fail(e, "this name is not a value")
    }

    fn genConst(ref self, int c, int want) : int {
        let n = self.cNode[c];
        let saved = self.curModule;
        self.curModule = self.cModule[c];
        var w = want;
        if self.tr.a[n] >= 0 { w = ref self.resolveType(self.tr.a[n], self.curModule); }
        let x = self.tr.b[n];
        let xk = self.tr.kind[x];
        if !self.isIntLit(x) && xk != ast.N_STR && xk != ast.N_BOOL && !(xk == ast.N_FIELD || xk == ast.N_NAME) {
            self.fail(n, "a const must be a literal");
        }
        let v = ref self.genExpr(x, w);
        self.curModule = saved;
        v
    }

    fn genBinary(ref self, int e, int want) : int {
        let op = self.tr.a[e];
        if op == lexer.P_ANDAND || op == lexer.P_OROR || self.isCmpOp(op) {
            let r = ref self.reg();
            let t = ref self.block();
            let f = ref self.block();
            let done = ref self.block();
            ref self.genCond(e, t, f);
            ref self.setBlock(t);
            ref self.emit(ir.O_CONST, r, -1, -1, -1, -1, 1);
            ref self.jmp(done);
            ref self.setBlock(f);
            ref self.emit(ir.O_CONST, r, -1, -1, -1, -1, 0);
            ref self.jmp(done);
            ref self.setBlock(done);
            self.lastType = TY_BOOL;
            self.lastOwned = true;
            return r;
        }
        ref self.genOperands(e);
        let x = self.plReg;
        let y = self.plOff;
        let t = self.lastType;
        if t == TY_F64 {
            let fop = match op {
                20 => ir.O_FADD,
                21 => ir.O_FSUB,
                22 => ir.O_FMUL,
                23 => ir.O_FDIV,
                _ => -1,
            };
            if fop < 0 { return self.fail(e, "operator needs integers, not f64"); }
            self.lastOwned = true;
            let r = ref self.f.newFReg();
            ref self.emit(fop, r, x, y, 8, -1, 0);
            return r;
        }
        if !self.isIntLike(t) && !(t == TY_BOOL && (op == lexer.P_AMP || op == lexer.P_PIPE || op == lexer.P_CARET)) {
            return self.fail(e, "operator needs integers, not {self.tName[t]}");
        }
        let iop = match op {
            20 => ir.O_ADD,
            21 => ir.O_SUB,
            22 => ir.O_MUL,
            23 => ir.O_DIV,
            24 => ir.O_REM,
            25 => ir.O_AND,
            26 => ir.O_OR,
            27 => ir.O_XOR,
            52 => ir.O_SHL,
            _ => ir.O_SHR,
        };
        self.lastType = t;
        self.lastOwned = true;
        ref self.bin(iop, x, y)
    }

    // genListLit builds [a, b, ...]: a List of the expected element type,
    // or of the first element's type.
    fn genListLit(ref self, int e, int want) : int {
        var et = -1;
        if want >= 0 && self.tKind[want] == TK_LIST { et = self.tElem[want]; }
        let n = self.tr.count(e);
        if et < 0 && n == 0 { return self.fail(e, "an empty list literal needs a known type"); }
        var vals = List<int>();
        var i = 0;
        while i < n {
            let x = self.tr.kid(e, i);
            let v = ref self.ownedExpr(x, et);
            if et < 0 { et = self.lastType; }
            if self.lastType != et { return self.fail(x, "list element is a {self.tName[self.lastType]}, not a {self.tName[et]}"); }
            ref vals.push(v);
            i += 1;
        }
        let t = ref self.listOf(et);
        let l = ref self.rt0("listNew");
        for v in vals {
            ref self.genPush(l, v, self.elemSize(t), elemTag(self.tElem[t]));
        }
        self.lastType = t;
        self.lastOwned = true;
        l
    }

    // genInterp builds an interpolated string in one allocation: the
    // parts are evaluated, their lengths summed, and each is written in
    // place (literal text byte by byte, numbers by the runtime).
    fn genInterp(ref self, int e) : int {
        let n = self.tr.count(e);
        var vals = List<int>.withCapacity(n);
        var kinds = List<int>.withCapacity(n);
        var lens = List<int>.withCapacity(n);
        var total = -1;
        var fixed = 0;
        var i = 0;
        while i < n {
            let p = self.tr.kid(e, i);
            if self.tr.kind[p] == ast.N_STR {
                // literal text: written directly
                ref vals.push(p);
                ref kinds.push(0);
                ref lens.push(-1);
                fixed += self.tr.s[p].len();
                i += 1;
                continue;
            }
            self.safeUse = self.tr.kind[p] == ast.N_NAME;
            var v = ref self.genExpr(p, -1);
            self.safeUse = false;
            let t = self.lastType;
            var len = -1;
            var kind = 1;
            if self.isIntLike(t) {
                kind = 2;
                len = ref self.rt1("intLen", v);
            } else {
                if t == TY_BOOL {
                    v = ref self.rt1("boolStr", v);
                } else if self.tKind[t] == TK_ENUM {
                    let fnId = ref self.nameFn(t);
                    var args = List<int>();
                    ref args.push(v);
                    v = ref self.call(fnId, args, true);
                } else if t != TY_STR {
                    return self.fail(p, "cannot interpolate a {self.tName[t]}");
                }
                len = ref self.load(v, 0, 8, TAG_STR);
            }
            ref vals.push(v);
            ref kinds.push(kind);
            ref lens.push(len);
            total = if total < 0 { len } else { ref self.bin(ir.O_ADD, total, len) };
            i += 1;
        }
        var size = ref self.konst(fixed);
        if total >= 0 { size = ref self.bin(ir.O_ADD, total, size); }
        let r = ref self.rt1("newStr", size);
        var pos = ref self.bin(ir.O_ADD, r, ref self.konst(8));
        i = 0;
        while i < n {
            let k = kinds[i];
            if k == 0 {
                let text = self.tr.s[vals[i]];
                var j = 0;
                while j + 8 <= text.len() {
                    var word = 0;
                    var q = 7;
                    while q >= 0 {
                        word = (word << 8) | int(text.byteAt(j + q));
                        q -= 1;
                    }
                    ref self.store(pos, j, ref self.konst(word), 8, 0);
                    j += 8;
                }
                while j < text.len() {
                    ref self.store(pos, j, ref self.konst(int(text.byteAt(j))), 1, 0);
                    j += 1;
                }
                if text.len() > 0 { pos = ref self.bin(ir.O_ADD, pos, ref self.konst(text.len())); }
            } else {
                if k == 2 {
                    ref self.rt3("writeInt", pos, vals[i], lens[i]);
                } else {
                    ref self.rt3("copyBytes", pos, ref self.bin(ir.O_ADD, vals[i], ref self.konst(8)), lens[i]);
                }
                pos = ref self.bin(ir.O_ADD, pos, lens[i]);
            }
            i += 1;
        }
        self.lastType = TY_STR;
        self.lastOwned = true;
        self.freshStr = true;
        r
    }

    fn genStructLit(ref self, int e) : int {
        let t = ref self.resolveType(self.tr.a[e], self.curModule);
        if self.tKind[t] != TK_STRUCT { return self.fail(e, "{self.tName[t]} is not a struct"); }
        // every initializer must name a field
        var j = 0;
        while j < self.tr.count(e) {
            let fi = self.tr.kid(e, j);
            self.fieldIndex(t, self.tr.s[fi], fi);
            var j2 = j + 1;
            while j2 < self.tr.count(e) {
                if self.tr.s[self.tr.kid(e, j2)] == self.tr.s[fi] { self.fail(fi, "field {self.tr.s[fi]} is set twice"); }
                j2 += 1;
            }
            j += 1;
        }
        let nf = self.tFieldCount[t];
        let start = self.tFieldStart[t];
        // evaluate initializers in field order
        var vals = List<int>();
        var i = 0;
        while i < nf {
            let ft = self.fldType[start + i];
            var init = -1;
            var j3 = 0;
            while j3 < self.tr.count(e) {
                let fi = self.tr.kid(e, j3);
                if self.tr.s[fi] == self.fldName[start + i] { init = self.tr.a[fi]; }
                j3 += 1;
            }
            var v = -1;
            if init >= 0 {
                v = ref self.ownedExpr(init, ft);
            } else {
                let def = self.fldDefault[start + i];
                if def < 0 { return self.fail(e, "missing field {self.fldName[start + i]} in {self.tName[t]}"); }
                let saved = self.curModule;
                self.curModule = self.tModule[t];
                v = ref self.ownedExpr(def, ft);
                self.curModule = saved;
            }
            if self.lastType != ft { return self.fail(e, "field {self.fldName[start + i]} is a {self.tName[ft]}, not a {self.tName[self.lastType]}"); }
            ref vals.push(v);
            i += 1;
        }
        let p = ref self.rt1("alloc", ref self.konst(nf * 8));
        i = 0;
        while i < nf {
            ref self.store(p, i * 8, vals[i], 8, fieldTag(t));
            i += 1;
        }
        self.lastType = t;
        self.lastOwned = true;
        p
    }

    fn genIf(ref self, int e, int want) : int {
        let r = ref self.reg();
        let tb = ref self.block();
        let eb = ref self.block();
        let done = ref self.block();
        ref self.genCond(self.tr.a[e], tb, eb);
        ref self.setBlock(tb);
        let v1 = ref self.genBlockValue(self.tr.b[e], want);
        var t = self.lastType;
        if v1 >= 0 && !self.f.terminated(self.curBlock) { ref self.mov(r, v1); }
        ref self.jmp(done);
        ref self.setBlock(eb);
        let el = self.tr.c[e];
        if el >= 0 {
            var w = want;
            if t != TY_VOID { w = t; }
            let v2 = if self.tr.kind[el] == ast.N_IF { ref self.genIf(el, w) } else { ref self.genBlockValue(el, w) };
            if v2 >= 0 && !self.f.terminated(self.curBlock) { ref self.mov(r, v2); }
            if t == TY_VOID || v1 < 0 { t = self.lastType; }
            else if self.lastType != TY_VOID && self.lastType != t { return self.fail(e, "if branches have different types: {self.tName[t]} and {self.tName[self.lastType]}"); }
        } else {
            t = TY_VOID;
        }
        ref self.jmp(done);
        ref self.setBlock(done);
        self.lastType = t;
        self.lastOwned = true;
        if t == TY_VOID { return -1; }
        if t == TY_F64 { self.f.cls[r] = ir.CLS_FLOAT; }
        r
    }

    fn genMatch(ref self, int e, int want) : int {
        self.safeUse = self.tr.kind[self.tr.a[e]] == ast.N_NAME;
        let v = ref self.copyReg(ref self.genExpr(self.tr.a[e], -1));
        self.safeUse = false;
        let st = self.lastType;
        let r = ref self.reg();
        let done = ref self.block();
        var rt = -1;
        var i = 0;
        while i < self.tr.count(e) {
            let arm = self.tr.kid(e, i);
            let body = ref self.block();
            let next = ref self.block();
            var j = 0;
            while j < self.tr.count(arm) {
                let pat = self.tr.kid(arm, j);
                let fail = if j == self.tr.count(arm) - 1 { next } else { ref self.block() };
                ref self.genPattern(pat, v, st, body, fail);
                ref self.setBlock(fail);
                j += 1;
            }
            ref self.setBlock(body);
            var w = want;
            if rt >= 0 && rt != TY_VOID { w = rt; }
            let x = self.tr.a[arm];
            let bv = if self.tr.kind[x] == ast.N_BLOCK { ref self.genBlockValue(x, w) } else { ref self.ownedExpr(x, w) };
            if !self.f.terminated(self.curBlock) {
                if rt < 0 || rt == TY_VOID { rt = self.lastType; }
                else if rt != self.lastType && self.lastType != TY_VOID && rt != TY_VOID { return self.fail(x, "match arms have different types: {self.tName[rt]} and {self.tName[self.lastType]}"); }
                if bv >= 0 { ref self.mov(r, bv); }
            }
            ref self.jmp(done);
            ref self.setBlock(next);
            i += 1;
        }
        ref self.rt0("matchFail");
        ref self.jmp(done);
        ref self.setBlock(done);
        if rt < 0 { rt = TY_VOID; }
        self.lastType = rt;
        self.lastOwned = true;
        if rt == TY_VOID { return -1; }
        if rt == TY_F64 { self.f.cls[r] = ir.CLS_FLOAT; }
        r
    }

    fn genPattern(ref self, int pat, int v, int st, int yes, int no) {
        let k = self.tr.kind[pat];
        if k == ast.N_PWILD {
            ref self.jmp(yes);
            return;
        }
        if k == ast.N_PINT {
            if self.tr.b[pat] == 1 {
                if st != TY_BOOL { self.fail(pat, "a bool pattern needs a bool"); }
            } else if !self.isIntLike(st) {
                self.fail(pat, "an integer pattern needs an integer, not {self.tName[st]}");
            }
            ref self.brcmp(ir.CC_EQ, v, ref self.konst(self.tr.a[pat]), yes, no);
            return;
        }
        if k == ast.N_PRANGE {
            if !self.isIntLike(st) { self.fail(pat, "a range pattern needs an integer"); }
            let mid = ref self.block();
            ref self.brcmp(ir.CC_GE, v, ref self.konst(self.tr.a[pat]), mid, no);
            ref self.setBlock(mid);
            ref self.brcmp(if self.tr.c[pat] == 1 { ir.CC_LE } else { ir.CC_LT }, v, ref self.konst(self.tr.b[pat]), yes, no);
            return;
        }
        if k == ast.N_PSTR {
            if st != TY_STR { self.fail(pat, "a string pattern needs a str"); }
            let r = ref self.rt2("strEq", v, ref self.strLit(self.tr.s[pat]));
            ref self.brcmp(ir.CC_NE, r, ref self.konst(0), yes, no);
            return;
        }
        // variant name
        if self.tKind[st] != TK_ENUM { self.fail(pat, "{self.tr.s[pat]} is not a pattern for {self.tName[st]}"); }
        let val = self.variants.get("{st}.{self.tr.s[pat]}");
        if val < 0 { self.fail(pat, "{self.tName[st]} has no variant {self.tr.s[pat]}"); }
        ref self.brcmp(ir.CC_EQ, v, ref self.konst(val), yes, no);
    }

    // ---------------------------------------------------------------- calls

    fn argCount(view self, int e, int n) {
        if self.tr.count(e) != n { self.fail(e, "expected {n} argument(s), got {self.tr.count(e)}"); }
    }

    fn arg(view self, int e, int i) : int { self.tr.kid(e, i) }

    // typedArg lowers argument i expecting type t (by copy).
    fn typedArg(ref self, int e, int i, int t) : int {
        let v = ref self.ownedExpr(self.arg(e, i), t);
        if self.lastType != t && self.curModule != self.rtModule { self.fail(self.arg(e, i), "expected {self.tName[t]}, got {self.tName[self.lastType]}"); }
        v
    }

    fn viewArg(ref self, int e, int i, int t) : int {
        var a = self.arg(e, i);
        if self.tr.kind[a] == ast.N_REF { a = self.tr.a[a]; }
        let v = ref self.genExpr(a, t);
        if self.lastType != t && self.curModule != self.rtModule { self.fail(a, "expected {self.tName[t]}, got {self.tName[self.lastType]}"); }
        v
    }

    // genNewList makes List<et>() or, with cap >= 0, List<et>.withCapacity(cap).
    fn genNewList(ref self, int elemNode, int capNode) : int {
        let et = ref self.resolveType(elemNode, self.curModule);
        let t = ref self.listOf(et);
        var r = -1;
        if capNode >= 0 {
            let n = ref self.genExpr(capNode, TY_INT);
            if self.lastType != TY_INT { return self.fail(capNode, "withCapacity takes an int"); }
            r = ref self.rt2("listWithCap", n, ref self.konst(self.elemSize(t)));
        } else {
            r = ref self.rt0("listNew");
        }
        self.lastType = t;
        self.lastOwned = true;
        r
    }

    fn genCall(ref self, int e, int want) : int {
        let callee = self.tr.a[e];
        let ck = self.tr.kind[callee];
        self.lastOwned = true;
        if ck == ast.N_NAME && self.tr.s[callee] == "List" && self.tr.count2(e) == 1 && self.tr.count(e) == 0 {
            return ref self.genNewList(self.tr.kid2(e, 0), -1);
        }
        if ck == ast.N_FIELD && self.tr.s[callee] == "withCapacity" && self.tr.kind[self.tr.a[callee]] == ast.N_TYPEEXPR {
            let tn = self.tr.a[self.tr.a[callee]];
            if self.tr.kind[tn] == ast.N_TLIST && self.tr.count(e) == 1 { return ref self.genNewList(self.tr.a[tn], self.tr.kid(e, 0)); }
        }
        if self.tr.count2(e) > 0 { return self.fail(e, "generic calls are not supported yet"); }
        if ck == ast.N_NAME {
            let name = self.tr.s[callee];
            if self.findLocal(name) < 0 {
                let sk = ref self.resolveStatic(callee);
                if sk == S_FUNC { return ref self.genUserCall(e, self.symId, -1, -1); }
                if self.curModule == self.rtModule && name.len() > 2 && name.byteAt(0) == 95 && name.byteAt(1) == 95 {
                    return ref self.genIntrinsic(e, name);
                }
                return ref self.genBuiltin(e, name, want);
            }
            return self.fail(e, "{name} is not a function");
        }
        if ck == ast.N_FIELD {
            let obj = self.tr.a[callee];
            let m = self.tr.s[callee];
            let sk = ref self.resolveStatic(obj);
            if sk == S_MODULE {
                let mod = self.symId;
                let sym = self.syms.get("{mod}:{m}");
                if sym < 0 || sym / SYM_SHIFT != S_FUNC { return self.fail(e, "{self.modNames[mod]}.{m} is not a function"); }
                return ref self.genUserCall(e, sym % SYM_SHIFT, -1, -1);
            }
            if sk == S_FS || sk == S_OS { return ref self.genStdCall(e, sk, m); }
            if sk == S_TYPE {
                let t = self.symId;
                if t == TY_STRBUF && m == "new" {
                    self.argCount(e, 0);
                    self.lastType = TY_STRBUF;
                    let r = ref self.rt0("listNew");
                    self.lastType = TY_STRBUF;
                    self.lastOwned = true;
                    return r;
                }
                let fid = self.members.get("{t}.{m}");
                if fid < 0 { return self.fail(e, "{self.tName[t]} has no function {m}"); }
                if self.fnRecv[fid] != ast.M_NONE { return self.fail(e, "{m} is a method; call it on a value"); }
                return ref self.genUserCall(e, fid, -1, -1);
            }
            if sk != S_NONE { return self.fail(e, "cannot call a method on this"); }
            // a method call on a value
            self.safeUse = self.tr.kind[obj] == ast.N_NAME;
            let objv = ref self.genExpr(obj, -1);
            self.safeUse = false;
            let t = self.lastType;
            let owned = self.lastOwned;
            if t == TY_STR { return ref self.genStrMethod(e, objv, m); }
            if t == TY_STRBUF { return ref self.genBufMethod(e, objv, m); }
            if self.tKind[t] == TK_LIST { return ref self.genListMethod(e, objv, t, m); }
            if t == TY_RESSTR || t == TY_RESVOID { return ref self.genResultMethod(e, objv, t, m); }
            if self.tKind[t] == TK_STRUCT || self.tKind[t] == TK_ENUM {
                let fid = self.members.get("{t}.{m}");
                if fid < 0 { return self.fail(e, "{self.tName[t]} has no method {m}"); }
                if self.fnRecv[fid] == ast.M_NONE { return self.fail(e, "{m} is a static function; call it as {self.tName[t]}.{m}(...)"); }
                if self.fnRecv[fid] == ast.M_REF { ref self.checkMutable(obj); }
                var recv = objv;
                if self.fnRecv[fid] == ast.M_VALUE && !owned { recv = ref self.cloneVal(objv, t); }
                self.recvOwned = owned;
                return ref self.genUserCall(e, fid, recv, t);
            }
            return self.fail(e, "{self.tName[t]} has no method {m}");
        }
        self.fail(e, "cannot call this expression")
    }

    fn genUserCall(ref self, int e, int fid, int recv, int recvType) : int {
        let np = self.fnPCount[fid];
        self.argCount(e, np);
        var args = List<int>();
        // owned temporaries the callee only borrows, dropped after the call
        var temps = List<int>();
        var tempTypes = List<int>();
        if recv >= 0 {
            ref args.push(recv);
            if self.recvOwned && self.fnRecv[fid] != ast.M_VALUE && self.isAgg(recvType) {
                ref temps.push(recv);
                ref tempTypes.push(recvType);
            }
        }
        var i = 0;
        while i < np {
            let pi = self.fnPStart[fid] + i;
            let t = self.pType[pi];
            let mode = self.pMode[pi];
            var a = self.arg(e, i);
            if mode == ast.M_REF {
                if self.tr.kind[a] != ast.N_REF { self.fail(a, "pass a ref argument with ref"); }
                a = self.tr.a[a];
                ref self.checkMutable(a);
                if self.isAgg(t) {
                    let v = ref self.genExpr(a, t);
                    if self.lastType != t { self.fail(a, "expected {self.tName[t]}, got {self.tName[self.lastType]}"); }
                    ref args.push(v);
                } else {
                    ref args.push(ref self.genAddr(a, t));
                }
            } else if mode == ast.M_VIEW {
                let v = ref self.viewArg(e, i, t);
                ref args.push(v);
                if self.lastOwned && self.isAgg(t) {
                    ref temps.push(v);
                    ref tempTypes.push(t);
                }
            } else {
                ref args.push(ref self.typedArg(e, i, t));
            }
            i += 1;
        }
        let irFn = ref self.requestFn(fid);
        let rt = self.fnRet[fid];
        let r = ref self.call(irFn, args, rt != TY_VOID);
        if rt == TY_F64 { self.f.cls[r] = ir.CLS_FLOAT; }
        var q = 0;
        while q < temps.len() {
            ref self.dropVal(temps[q], tempTypes[q]);
            q += 1;
        }
        self.lastType = rt;
        self.lastOwned = true;
        r
    }

    // genAddr gives the address of a scalar place, for a ref argument.
    fn genAddr(ref self, int a, int t) : int {
        ref self.genPlace(a);
        if self.lastType != t { self.fail(a, "expected {self.tName[t]}, got {self.tName[self.lastType]}"); }
        if self.plKind == PL_REG { return self.fail(a, "internal error: {self.tr.s[a]} has no address"); }
        if self.plSize != 8 { return self.fail(a, "cannot pass a byte element by ref"); }
        if self.plOff == 0 { return self.plReg; }
        ref self.bin(ir.O_ADD, self.plReg, ref self.konst(self.plOff))
    }

    fn genBuiltin(ref self, int e, str name, int want) : int {
        if name == "print" || name == "eprint" {
            self.argCount(e, 1);
            self.safeUse = self.tr.kind[self.arg(e, 0)] == ast.N_NAME;
            let s = ref self.viewArg(e, 0, TY_STR);
            self.safeUse = false;
            ref self.rt1(name, s);
            self.lastType = TY_VOID;
            return -1;
        }
        if name == "panic" {
            self.argCount(e, 1);
            let s = ref self.viewArg(e, 0, TY_STR);
            ref self.rt1("panic", s);
            self.lastType = TY_VOID;
            return -1;
        }
        if name == "f64" {
            self.argCount(e, 1);
            let v = ref self.genExpr(self.arg(e, 0), TY_F64);
            self.lastOwned = true;
            if self.lastType == TY_F64 { return v; }
            if !self.isIntLike(self.lastType) { return self.fail(e, "f64() converts numbers, not {self.tName[self.lastType]}"); }
            self.lastType = TY_F64;
            let r = ref self.f.newFReg();
            ref self.emit(ir.O_I2F, r, v, -1, 8, -1, 0);
            return r;
        }
        if name == "int" {
            self.argCount(e, 1);
            let v = ref self.genExpr(self.arg(e, 0), TY_INT);
            if self.lastType == TY_F64 {
                self.lastType = TY_INT;
                self.lastOwned = true;
                let r = ref self.reg();
                ref self.emit(ir.O_F2I, r, v, -1, 8, -1, 0);
                return r;
            }
            if !self.isIntLike(self.lastType) { return self.fail(e, "int() converts integers, not {self.tName[self.lastType]}"); }
            self.lastType = TY_INT;
            self.lastOwned = true;
            return v;
        }
        if name == "u8" {
            self.argCount(e, 1);
            let a = self.arg(e, 0);
            if self.isIntLit(a) {
                return ref self.genExpr(a, TY_U8);
            }
            let v = ref self.genExpr(a, TY_INT);
            if !self.isIntLike(self.lastType) { return self.fail(e, "u8() converts integers, not {self.tName[self.lastType]}"); }
            if self.lastType == TY_INT {
                let ok = ref self.block();
                let bad = ref self.block();
                ref self.brcmp(ir.CC_ULE, v, ref self.konst(255), ok, bad);
                ref self.setBlock(bad);
                ref self.rt1("panicConv", v);
                ref self.ret(-1);
                ref self.setBlock(ok);
            }
            self.lastType = TY_U8;
            self.lastOwned = true;
            return v;
        }
        self.fail(e, "unknown function {name}")
    }

    fn genIntrinsic(ref self, int e, str name) : int {
        var args = List<int>();
        var i = 0;
        while i < self.tr.count(e) {
            ref args.push(ref self.genExpr(self.arg(e, i), TY_INT));
            i += 1;
        }
        self.lastType = TY_INT;
        self.lastOwned = true;
        if name == "__load" { return ref self.load(args[0], 0, 8, 0); }
        if name == "__load8" { return ref self.load(args[0], 0, 1, 0); }
        if name == "__store" {
            ref self.store(args[0], 0, args[1], 8, 0);
            self.lastType = TY_VOID;
            return -1;
        }
        if name == "__store8" {
            ref self.store(args[0], 0, args[1], 1, 0);
            self.lastType = TY_VOID;
            return -1;
        }
        if name == "__bits" { return args[0]; }
        if name == "__global" {
            let r = ref self.reg();
            if !self.isIntLit(self.arg(e, 0)) { return self.fail(e, "__global takes a constant"); }
            ref self.emit(ir.O_GADDR, r, -1, -1, -1, -1, self.tr.a[self.arg(e, 0)] * 8);
            return r;
        }
        if name == "__syscall" {
            let start = self.f.args.len();
            for a in args { ref self.f.args.push(a); }
            let r = ref self.reg();
            ref self.emit(ir.O_SYSCALL, r, start, args.len(), -1, -1, 0);
            return r;
        }
        self.fail(e, "unknown intrinsic {name}")
    }

    fn genStdCall(ref self, int e, int sk, str m) : int {
        if sk == S_OS {
            if m == "args" {
                self.argCount(e, 0);
                let r = ref self.rt0("args");
                self.lastType = ref self.listOf(TY_STR);
                self.lastOwned = true;
                return r;
            }
            if m == "exit" {
                self.argCount(e, 1);
                ref self.rt1("exit", ref self.typedArg(e, 0, TY_INT));
                self.lastType = TY_VOID;
                return -1;
            }
        } else {
            if m == "readText" {
                self.argCount(e, 1);
                let r = ref self.rt1("readText", ref self.viewArg(e, 0, TY_STR));
                self.lastType = TY_RESSTR;
                self.lastOwned = true;
                return r;
            }
            if m == "writeBytes" {
                self.argCount(e, 2);
                let p = ref self.viewArg(e, 0, TY_STR);
                let d = ref self.viewArg(e, 1, ref self.listOf(TY_U8));
                let r = ref self.rt2("writeBytes", p, d);
                self.lastType = TY_RESVOID;
                self.lastOwned = true;
                return r;
            }
            if m == "exists" {
                self.argCount(e, 1);
                let r = ref self.rt1("exists", ref self.viewArg(e, 0, TY_STR));
                self.lastType = TY_BOOL;
                return r;
            }
            if m == "setExecutable" {
                self.argCount(e, 1);
                let r = ref self.rt1("setExecutable", ref self.viewArg(e, 0, TY_STR));
                self.lastType = TY_RESVOID;
                return r;
            }
        }
        self.fail(e, "unsupported standard library function {m}")
    }

    fn genResultMethod(ref self, int e, int v, int t, str m) : int {
        if m == "or" && t == TY_RESSTR {
            self.argCount(e, 1);
            let r = ref self.copyReg(v);
            let bad = ref self.block();
            let done = ref self.block();
            ref self.brcmp(ir.CC_EQ, v, ref self.konst(0), bad, done);
            ref self.setBlock(bad);
            ref self.mov(r, ref self.typedArg(e, 0, TY_STR));
            ref self.jmp(done);
            ref self.setBlock(done);
            self.lastType = TY_STR;
            self.lastOwned = true;
            return r;
        }
        if m == "expect" {
            self.argCount(e, 1);
            let bad = ref self.block();
            let ok = ref self.block();
            let errVal = if t == TY_RESSTR { 0 } else { -1 };
            ref self.brcmp(ir.CC_EQ, v, ref self.konst(errVal), bad, ok);
            ref self.setBlock(bad);
            ref self.rt1("panic", ref self.viewArg(e, 0, TY_STR));
            ref self.ret(-1);
            ref self.setBlock(ok);
            self.lastOwned = true;
            if t == TY_RESSTR {
                self.lastType = TY_STR;
                return v;
            }
            self.lastType = TY_VOID;
            return -1;
        }
        self.fail(e, "unsupported result method {m}")
    }

    fn genStrMethod(ref self, int e, int s, str m) : int {
        self.lastOwned = true;
        if m == "len" {
            self.argCount(e, 0);
            self.lastType = TY_INT;
            return ref self.load(s, 0, 8, TAG_STR);
        }
        if m == "byteAt" {
            self.argCount(e, 1);
            let i = ref self.typedArg(e, 0, TY_INT);
            let n = ref self.load(s, 0, 8, TAG_STR);
            let ok = ref self.block();
            let bad = ref self.block();
            ref self.brcmp(ir.CC_ULT, i, n, ok, bad);
            ref self.setBlock(bad);
            ref self.rt2("panicIndex", i, n);
            ref self.ret(-1);
            ref self.setBlock(ok);
            self.lastType = TY_U8;
            self.lastOwned = true;
            return ref self.load(ref self.bin(ir.O_ADD, s, i), 8, 1, TAG_STR);
        }
        if m == "sub" {
            self.argCount(e, 2);
            let a = ref self.typedArg(e, 0, TY_INT);
            let b = ref self.typedArg(e, 1, TY_INT);
            self.lastType = TY_STR;
            self.lastOwned = true;
            let r = ref self.rt3("strSub", s, a, b);
            self.freshStr = true;
            return r;
        }
        if m == "isEmpty" {
            self.argCount(e, 0);
            self.lastType = TY_BOOL;
            return ref self.cmp(ir.CC_EQ, ref self.load(s, 0, 8, TAG_STR), ref self.konst(0));
        }
        self.fail(e, "unsupported str method {m}")
    }

    fn genListMethod(ref self, int e, int l, int t, str m) : int {
        let et = self.tElem[t];
        self.lastOwned = true;
        if m == "len" {
            self.argCount(e, 0);
            self.lastType = TY_INT;
            return ref self.load(l, 8, 8, TAG_HDR);
        }
        if m == "isEmpty" {
            self.argCount(e, 0);
            self.lastType = TY_BOOL;
            return ref self.cmp(ir.CC_EQ, ref self.load(l, 8, 8, TAG_HDR), ref self.konst(0));
        }
        if m == "push" {
            self.argCount(e, 1);
            ref self.checkMutable(self.tr.a[self.tr.a[e]]);
            let v = ref self.typedArg(e, 0, et);
            ref self.genPush(l, v, self.elemSize(t), elemTag(self.tElem[t]));
            self.lastType = TY_VOID;
            return -1;
        }
        if m == "clear" || m == "truncate" {
            self.argCount(e, if m == "clear" { 0 } else { 1 });
            ref self.checkMutable(self.tr.a[self.tr.a[e]]);
            let n = if m == "clear" { ref self.konst(0) } else { ref self.typedArg(e, 0, TY_INT) };
            if self.isAgg(et) {
                let fnId = ref self.truncFn(t);
                var args = List<int>();
                ref args.push(l);
                ref args.push(n);
                ref self.call(fnId, args, false);
            } else if m == "clear" {
                ref self.store(l, 8, n, 8, TAG_HDR);
            } else {
                ref self.rt2("truncate", l, n);
            }
            self.lastType = TY_VOID;
            return -1;
        }
        self.fail(e, "unsupported List method {m}")
    }

    fn genBufMethod(ref self, int e, int b, str m) : int {
        self.lastOwned = true;
        if m == "len" {
            self.argCount(e, 0);
            self.lastType = TY_INT;
            return ref self.load(b, 8, 8, TAG_HDR);
        }
        if m == "write" {
            self.argCount(e, 1);
            self.safeUse = self.tr.kind[self.arg(e, 0)] == ast.N_NAME;
            let sv = ref self.viewArg(e, 0, TY_STR);
            self.safeUse = false;
            ref self.rt2("sbWrite", b, sv);
            self.lastType = TY_VOID;
            return -1;
        }
        if m == "writeByte" {
            self.argCount(e, 1);
            ref self.genPush(b, ref self.typedArg(e, 0, TY_U8), 1, elemTag(TY_STRBUF));
            self.lastType = TY_VOID;
            return -1;
        }
        if m == "str" {
            self.argCount(e, 0);
            self.lastType = TY_STR;
            let r = ref self.rt1("sbStr", b);
            self.freshStr = true;
            return r;
        }
        if m == "clear" {
            self.argCount(e, 0);
            ref self.store(b, 8, ref self.konst(0), 8, TAG_HDR);
            self.lastType = TY_VOID;
            return -1;
        }
        self.fail(e, "unsupported StrBuf method {m}")
    }
}
