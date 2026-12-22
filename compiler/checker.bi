// check: the type checker's state and core (a port of check.go): modules,
// scopes and symbols, type resolution, struct and enum instantiation and
// layout, virtual methods, function instances and the checking queue.
// The checking of expressions, calls and statements lives in cexpr, ccall
// and cstmt, as free functions over a ref Checker.
//
// Representation. Types are ids in types.Types. Symbols, scopes, function
// contexts, function instances, modules and type environments are ids
// into the parallel lists below. AST nodes are ids into ast.Ast; what the
// checker learns about a node is stored in the node annotation lists (n*),
// which lowering reads. A generic function's body is cloned per instance,
// as in Go, so annotations are per node.

import minstall.fpath;
import std.io.fs;
import std.os;
import util;
import ast;
import parser;
import types;
import cexpr;
import ccall;
import cstmt;
import cconst;
import cvirt;
import ctask;
import cimport;
import mshader.sir;

// symbol kinds
const S_VAR = 0;
const S_CONST = 1;
const S_FUNC = 2;
const S_TYPE = 3;
const S_MODULE = 4;
const S_CMOD = 5;
const S_BUILTIN = 6;

// importedType's answer when two imported modules both have the type
const AMBIGUOUS_TYPE = -2;

// how deep type arguments may nest in an instance of a generic: deeper
// ones come from a generic that uses itself with an ever deeper type
// argument (f<List<T>> in f<T>), which would instantiate forever
const MAX_TYPE_NESTING = 64;
// how many types a type argument may be made of, its parts counted each
// time they appear: one that doubles each step (p((x, x)) in p<T>) grows
// its names and layout exponentially long before it nests 64 levels deep
const MAX_TYPE_SIZE = 4096;

// syTypeVal of a type declaration while its definition is being resolved
const TYPEDECL_RESOLVING = -2;

// function context kinds
const CX_FN = 0;
const CX_LAMBDA = 1;
const CX_PAR = 2;

// member kinds (nKind of an N_FIELD)
const MK_UNRESOLVED = 0;
const MK_FIELD = 1;
const MK_TUPLEFIELD = 2;
const MK_SWIZZLE = 3;
const MK_METHOD = 4;
const MK_PROP = 5;
const MK_MODULE = 6;
const MK_VARIANT = 7;
const MK_STATIC = 8;
const MK_RCFIELD = 9;
const MK_CFIELD = 10;
const MK_CMEMBER = 11;
const MK_BUILTIN = 12;

// call kinds (nKind of an N_CALL)
const CK_UNRESOLVED = 0;
const CK_FUNC = 1;
const CK_METHOD = 2;
const CK_CLOSURE = 3;
const CK_BUILTIN = 4;
const CK_CONVERT = 5;
const CK_VECCTOR = 6;
const CK_VARIANT = 7;
const CK_C = 8;
const CK_STRUCTCTOR = 9;
const CK_CFN = 10;

// node flags (nFlags)
const NF_SAFE = 1;
const NF_THROUGHRC = 2;
const NF_RECVDEREF = 4;
const NF_LAZYTASK = 8;
const NF_SUPER = 16;
const NF_HANDLE = 32;
const NF_NULL = 64;
const NF_SWAP = 128;
const NF_NULLABLE = 256;
const NF_DIVERGES = 512;
const NF_ONTASK = 1024;
const NF_ASERR = 2048;
const NF_INPLACE = 4096;   // a for loop advances its iterator variable itself

// const value kinds
const CV_INT = 0;
const CV_FLOAT = 1;
const CV_BOOL = 2;
const CV_STR = 3;
const CV_CHAR = 4;
const CV_AGG = 5;

struct Checker {
    ast.Ast tr;
    types.Types ty;

    // diagnostics
    List<str> dFile;
    List<int> dLine;
    List<int> dCol;
    List<str> dMsg;
    List<bool> dWarn;
    int errors;

    // configuration
    str target;
    // arch is the target CPU, amd64 (also for "") or arm64: it picks the
    // std files written for one (sched_darwin_arm64.bi)
    str arch = "";
    // chip is the ESP32 chip --target names, for target esp
    str chip = "";
    // library is a --library build
    bool library = false;
    bool noLint;
    bool noChecks;
    bool debug;
    str stdDir;
    // the embedded standard library (useEmbeddedStd): used when stdDir is ""
    List<str> embPaths;
    List<str> embSrcs;
    str userDir;
    // userPath: more directories a program's own imports are looked up in,
    // after userDir (bic's -I flags)
    List<str> userPath = List<str>();
    str cc;                 // the C compiler import c runs ("": $CC, else cc)
    str allocOpt;           // --allocator: "" (or "c") for the C library's heap, "bismuth"
    int allocT;             // the struct behind every allocation (ccall.checkAllocator), -1 for the C library
    List<str> includes;     // extra include directories for import c
    // editor tooling (Go's Config.ReadFile and the analysis): open editor
    // text by path (an index in overlayText), and soft, which records
    // syntax errors as diagnostics instead of ending the program
    util.StrMap overlay;
    List<str> overlayText;
    bool soft;
    // std modules checkAll checks as it does the user's, every declaration
    // and body, for the language server showing a std file (eanalysis's
    // stdModule)
    List<int> alsoChecked;
    // checkModules leaves out the modules below this index: an earlier
    // checkModules checked them, and this checker continues that one with
    // more modules loaded (the language server's analysis on a base, #725)
    int baseMods = 0;

    // modules
    List<str> mName;
    List<str> mDir;
    List<List<int>> mFiles;
    List<int> mScope;
    List<bool> mIsStd;
    List<bool> mPrelude;
    List<List<int>> mImpls;
    List<List<int>> mCImports;
    // each module's imports of Bismuth modules: their S_MODULE symbols
    List<List<int>> mImports;
    cimport.CState cst;     // the C modules (Go's CMods) and their symbols
    util.StrMap mods;
    int main;

    // scopes
    List<int> scParent;
    List<util.StrMap> scSyms;
    List<util.StrMap> scPaths;
    List<bool> scHasPaths;
    int universe;
    int prelude;

    // symbols
    List<str> syName;
    List<int> syKind;
    List<int> syType;
    List<bool> syMutable;
    List<bool> syIsParam;
    List<int> syMode;
    List<int> syCtx;
    List<int> syPos;
    List<int> syConst;
    List<int> syConstDecl;
    List<bool> syUntyped;
    List<int> syFn;
    List<int> syTypeVal;
    List<int> syTypeDecl;
    List<int> syMod;
    List<int> syCMod;
    List<str> syBuiltin;
    List<int> syNarrowOf;
    List<int> syNarrowCtx;
    List<int> syNarrowLoops;
    List<bool> syBinding;
    // sySlice: for a local Slice viewing a List place (let s = xs.asSlice()),
    // that place's node; -1 otherwise (cstmt.trackSlice)
    List<int> sySlice;
    List<bool> syParElem;
    List<bool> syReduce;
    List<bool> syUsed;
    List<bool> syPriv;
    List<bool> syIsSelf;
    List<bool> syAssigned;

    // function contexts
    List<int> cxParent;
    List<int> cxKind;
    List<int> cxRet;
    List<bool> cxAsync;
    List<bool> cxUnsafe;
    List<int> cxInst;
    List<int> cxLambda;
    List<int> cxPar;
    List<List<int>> cxCaptures;
    List<int> cxLoops;
    List<util.StrMap> cxLamMut;
    List<bool> cxLamMutDone;

    // function instances
    List<int> fiDecl;
    List<int> fiEnv;
    List<List<int>> fiTypeArgs;
    List<int> fiSelf;
    List<List<int>> fiParams;
    List<List<int>> fiPTypes;
    List<int> fiRet;
    List<int> fiBody;
    List<str> fiCName;
    List<bool> fiChecked;
    List<bool> fiQueued;
    List<int> fiCtx;
    List<int> fiMod;
    List<int> fiSelfSym;
    List<bool> fiGeneric;
    List<bool> fiUsed;
    List<str> fiKey;
    List<int> fiPos;
    List<int> fiParent; // the instance whose body asked for it, or -1
    util.StrMap insts;
    List<int> queue;
    int queueHead;

    // type environments: names bound to types (-1: no environment)
    List<List<str>> envNames;
    List<List<int>> envTypes;

    // method tables: "head|name" -> entry list; head -> names
    util.StrMap methodIdx;
    List<List<int>> methodImpls;
    List<List<int>> methodFns;
    util.StrMap headIdx;
    List<List<str>> headNames;

    // per-declaration facts: the module of a declaration node and the impl
    // (N_IMPL or N_STRUCT) of a method; implicit impl type parameters
    util.IntMap declMod;
    util.IntMap fnImpl;
    util.IntMap implExtra;
    List<List<str>> implExtraNames;

    // current state
    int mod;
    int scope;
    int cur;
    int env;
    int selfType;
    int unsafeN;
    // the integer literal being checked as the operand of a unary minus
    // (-128 fits in i8 although 128 does not); -1 for none
    int negLit;
    int symID;
    int lastAlign;
    int lastRet;
    // structs whose layout is being computed, innermost last: one met again
    // contains itself by value (through a generic struct, as Page<S> in S)
    List<int> laying;
    // default argument expressions being checked at a call (ccall.bindArgs),
    // innermost last: one met again depends on itself, as in
    // fn f(int a = f())
    List<int> defaulting;
    // structs and enums needsDrop is in, innermost last: met again, they
    // contain themselves by value (an error reported by sizeOf)
    List<int> dropping;
    // memoized results of needsDrop(t): -1 unknown, 0 false, 1 true
    List<int> dropCache = List<int>();
    // the function instance whose body is being checked (-1 for none), and
    // those in which an instantiation went too deep: the rest of their
    // errors would only be about the types left incomplete there
    int checkingFi;
    util.IntMap quietFis;
    // error recovery: pz is set while the expression being checked has a
    // part that already failed (an error reported there, or a local left
    // void by one), and pzDepth counts the cexpr.check frames open; errors
    // about such an expression are follow-on noise and are not reported
    bool pz = false;
    int pzDepth = 0;
    // > 0 while checking the arguments of a call that already failed
    // (ccall.checkArgsLoose): a lambda there has nothing to infer from
    int looseArgs = 0;
    // typeDepth's results by type
    util.IntMap tyDepth;
    // typeSize's results by type
    util.IntMap tySize;
    // copy warnings on by-value parameters, held until checkAll knows which
    // functions are used as values (whose type fixes the parameter mode)
    List<int> cwNode;
    List<int> cwFn;
    List<str> cwMsg;
    // by-value parameters (keyed by their declaration node, which a
    // generic's instances share) that the body changes or hands on whole:
    // view would not compile or would copy anyway, so no copy advice
    util.IntMap cwOwned;
    // set while an argument is checked for a view parameter: its coerce
    // reads the value and hands nothing on
    bool cwViewArg;
    // what each function may change through its ref parameters (#218,
    // #224): rwFi, rwParam (-1 for self) and rwNode (the place changed,
    // reached through the parameter) per change, rwCall and
    // rwSlot the call it is passed to by ref (-1: changed in place)
    List<int> rwFi;
    List<int> rwParam;
    List<int> rwNode;
    List<int> rwCall;
    List<int> rwSlot;
    // calls to check once those are known: the callee must not change
    // pvPath relative to its argument in slot pvSlot (-1: the receiver)
    List<int> pvCall;
    List<int> pvSlot;
    List<str> pvPath;
    List<str> pvMsg;
    List<str> pvBase;

    int resultDecl;
    int strbufDecl;
    // collect's nesting, and the modules whose impls wait for the
    // outermost collect to end (so a module in an import cycle sees the
    // types of the modules that import it)
    int collectDepth = 0;
    // last-use moves (lexpr.movable): uses of each local of an aggregate
    // type counted in check order (the root of a narrowing), the count at
    // each name, and the locals a lambda, defer or slice keeps reading
    util.IntMap useCount = util.IntMap.new();
    // arguments passed to a view T parameter as a Shared<T> handle: the
    // argument's node to the handle's deref function instance (argVal
    // passes the address of the value the handle holds)
    util.IntMap viewDeref = util.IntMap.new();
    // a Shared<T>? argument passed as a view T? (#775): its deref method
    util.IntMap viewOptDeref = util.IntMap.new();
    // places read by view inside an object behind a Shared handle that the
    // call, or the loop's body, may change through another handle (#785):
    // the view reads a copy taken first (a view argument, a loop's list)
    util.IntMap viewCopy = util.IntMap.new();
    // generic aliases (type Pair<T> = ...): 1 while one expands, 0 once checked
    util.IntMap aliasExpanding = util.IntMap.new();
    // core.includeStr calls: the call's node to the constant holding the
    // file's text
    util.IntMap includeStrs = util.IntMap.new();
    util.IntMap nameUse = util.IntMap.new();
    util.IntMap useNoMove = util.IntMap.new();
    // ... and evaluation order (#348): the statements being checked, one
    // per block level (moveStmts), the loops around the current point
    // (moveLoops), and for each let local or by-value parameter the level
    // of its block (a parameter's is the body's) and the loops around it. A use moves only when it is the one use of its
    // local in that level's statement and no loop lies between the two;
    // stmtUse and stmtCount follow the statement of each local's latest use.
    List<int> moveStmts = List<int>();
    // labels (#799): the labelled loops and blocks around the current point
    // (name, its loop's index or -1 for a block, context, defer depth), and
    // the goto marks of the blocks being checked (name, the block's depth in
    // blkStack, its statement index, context, defer depth); blkStack and
    // blkIdx are those blocks and the statement each is at
    List<str> lblNames = List<str>();
    List<int> lblLoop = List<int>();
    List<int> lblCtx = List<int>();
    List<int> lblDefer = List<int>();
    List<str> gtNames = List<str>();
    List<int> gtDepth = List<int>();
    List<int> gtIdx = List<int>();
    List<int> blkStack = List<int>();
    List<int> blkIdx = List<int>();
    List<int> blkCtx = List<int>();
    int moveLoops = 0;
    util.IntMap declLevel = util.IntMap.new();
    util.IntMap declLoops = util.IntMap.new();
    util.IntMap stmtUse = util.IntMap.new();
    util.IntMap stmtCount = util.IntMap.new();
    List<int> implMods = List<int>();
    int listDecl;
    int mapDecl;

    List<int> tests;
    List<int> hot;
    List<int> spawns;
    List<int> lambdas;
    List<int> parFors;
    // escCalls: calls passing a value that can hold a function to a
    // parameter, with the context and function they were checked in; once
    // every body is checked, an argument for a parameter its callee keeps in
    // a detached task is checked like the task itself (#533)
    List<int> escCalls;
    List<int> escCallee;
    List<int> escCtx;
    List<int> escFi;
    // iterating: the iterables (places) of the for loops being checked,
    // innermost last; changing one in its loop's body is an error
    List<int> iterating;
    // views into Shared objects, checked against what may change the
    // object through another handle (#785): the call or loop, the place
    List<int> shViewAt;
    List<int> shViewArg;
    // slices: the locals tracked in sySlice in the function being checked
    List<int> slices;
    List<str> links;
    List<int> structList;
    List<int> enumList;
    util.IntMap serdeDefaults;
    // serdeHooks: a type's own serialize<W> / deserialize<R> methods,
    // instantiated for a writer or reader (key "ser:rw:t" or "de:rw:t")
    util.StrMap serdeHooks;

    // constants
    List<int> cvKind;
    List<int> cvI;
    List<bool> cvU;
    List<f64> cvF;
    List<bool> cvB;
    List<str> cvS;
    List<int> cvX;

    // node annotations: a list per annotation most nodes have, a sparse
    // column (util.SparseInts) for those few nodes set (#513)
    List<int> nT;
    util.SparseInts nTo;
    List<int> nSym;
    util.SparseInts nSym2;
    List<int> nInst;
    util.SparseInts nInst2;
    List<int> nKind;
    List<int> nRef;
    util.SparseInts nRef2;
    util.SparseInts nRef3;
    util.SparseInts nRecv;
    util.SparseInts nMode;
    util.SparseStrs nStr;
    util.SparseInts nFlags;
    // the node's four pool lists (l1..l4): -1, or where its eight
    // (start, count) words begin in nLHdr; most nodes have none
    List<int> nLx;
    List<int> nLHdr;
    List<int> pool;

    // compiled shader stages (CheckShaders): the shader table, the outputs,
    // and per function instance 1 + its output index (0: failed)
    sir.Sh sh;
    List<sir.Out> shOuts;
    util.IntMap shaders;
    // precompiled shader binaries to make (shaderbin.modes; Go's
    // Config.Precompile) and the compilers' names, asked once per build
    int shBinModes;
    List<str> shBinIDs;

    // scratch results for ported functions with several results: the
    // callee sets them just before returning, the caller reads them at once
    int out1;
    int out2;
    bool outOk;
    str outStr;
    // why matchImpl last turned an impl down for an unmet bound of its
    // type parameters, for the "has no method" error
    str implBoundMiss;
}

fn newChecker(view ast.Ast tr, str stdDir, str target) : Checker {
    var c = Checker {
        tr: tr, ty: types.newTypes(),
        dFile: List<str>(), dLine: List<int>(), dCol: List<int>(), dMsg: List<str>(), dWarn: List<bool>(), errors: 0,
        target: target, noLint: false, noChecks: false, debug: false, stdDir: stdDir, embPaths: List<str>(), embSrcs: List<str>(), userDir: ".", cc: "", allocOpt: "", allocT: -1, includes: List<str>(),
        overlay: util.StrMap.new(), overlayText: List<str>(), soft: false, alsoChecked: List<int>(),
        mName: List<str>(), mDir: List<str>(), mFiles: List<List<int>>(), mScope: List<int>(), mIsStd: List<bool>(), mPrelude: List<bool>(),
        mImpls: List<List<int>>(), mCImports: List<List<int>>(), mImports: List<List<int>>(), cst: cimport.newCState(), mods: util.StrMap.new(), main: -1,
        scParent: List<int>(), scSyms: List<util.StrMap>(), scPaths: List<util.StrMap>(), scHasPaths: List<bool>(), universe: 0, prelude: 0,
        syName: List<str>(), syKind: List<int>(), syType: List<int>(), syMutable: List<bool>(), syIsParam: List<bool>(), syMode: List<int>(),
        syCtx: List<int>(), syPos: List<int>(), syConst: List<int>(), syConstDecl: List<int>(), syUntyped: List<bool>(), syFn: List<int>(),
        syTypeVal: List<int>(), syTypeDecl: List<int>(), syMod: List<int>(), syCMod: List<int>(), syBuiltin: List<str>(), syNarrowOf: List<int>(),
        syNarrowCtx: List<int>(), syNarrowLoops: List<int>(), syBinding: List<bool>(), sySlice: List<int>(), syParElem: List<bool>(), syReduce: List<bool>(),
        syUsed: List<bool>(), syPriv: List<bool>(), syIsSelf: List<bool>(), syAssigned: List<bool>(),
        cxParent: List<int>(), cxKind: List<int>(), cxRet: List<int>(), cxAsync: List<bool>(), cxUnsafe: List<bool>(), cxInst: List<int>(),
        cxLambda: List<int>(), cxPar: List<int>(), cxCaptures: List<List<int>>(), cxLoops: List<int>(), cxLamMut: List<util.StrMap>(),
        cxLamMutDone: List<bool>(),
        fiDecl: List<int>(), fiEnv: List<int>(), fiTypeArgs: List<List<int>>(), fiSelf: List<int>(), fiParams: List<List<int>>(),
        fiPTypes: List<List<int>>(), fiRet: List<int>(), fiBody: List<int>(), fiCName: List<str>(), fiChecked: List<bool>(), fiQueued: List<bool>(),
        fiCtx: List<int>(), fiMod: List<int>(), fiSelfSym: List<int>(), fiGeneric: List<bool>(), fiUsed: List<bool>(), fiKey: List<str>(),
        fiPos: List<int>(), fiParent: List<int>(), insts: util.StrMap.new(), queue: List<int>(), queueHead: 0,
        envNames: List<List<str>>(), envTypes: List<List<int>>(),
        methodIdx: util.StrMap.new(), methodImpls: List<List<int>>(), methodFns: List<List<int>>(), headIdx: util.StrMap.new(), headNames: List<List<str>>(),
        declMod: util.IntMap.new(), fnImpl: util.IntMap.new(), implExtra: util.IntMap.new(), implExtraNames: List<List<str>>(),
        mod: -1, scope: -1, cur: -1, env: -1, selfType: -1, unsafeN: 0, negLit: -1, symID: 0, lastAlign: 1, lastRet: 0, laying: List<int>(), defaulting: List<int>(), dropping: List<int>(), checkingFi: -1, quietFis: util.IntMap.new(), tyDepth: util.IntMap.new(), tySize: util.IntMap.new(), cwNode: List<int>(), cwFn: List<int>(), cwMsg: List<str>(), cwOwned: util.IntMap.new(), cwViewArg: false,
        rwFi: List<int>(), rwParam: List<int>(), rwNode: List<int>(), rwCall: List<int>(), rwSlot: List<int>(), pvCall: List<int>(), pvSlot: List<int>(), pvPath: List<str>(), pvMsg: List<str>(), pvBase: List<str>(),
        resultDecl: -1, strbufDecl: -1, listDecl: -1, mapDecl: -1,
        tests: List<int>(), hot: List<int>(), spawns: List<int>(), lambdas: List<int>(), parFors: List<int>(), escCalls: List<int>(), escCallee: List<int>(), escCtx: List<int>(), escFi: List<int>(), iterating: List<int>(), shViewAt: List<int>(), shViewArg: List<int>(), slices: List<int>(), links: List<str>(),
        structList: List<int>(), enumList: List<int>(), serdeDefaults: util.IntMap.new(), serdeHooks: util.StrMap.new(),
        cvKind: List<int>(), cvI: List<int>(), cvU: List<bool>(), cvF: List<f64>(), cvB: List<bool>(), cvS: List<str>(), cvX: List<int>(),
        nT: List<int>(), nTo: util.SparseInts.new(-1), nSym: List<int>(), nSym2: util.SparseInts.new(-1), nInst: List<int>(), nInst2: util.SparseInts.new(-1), nKind: List<int>(),
        nRef: List<int>(), nRef2: util.SparseInts.new(-1), nRef3: util.SparseInts.new(-1), nRecv: util.SparseInts.new(-1), nMode: util.SparseInts.new(0), nStr: util.SparseStrs.new(), nFlags: util.SparseInts.new(0),
        nLx: List<int>(), nLHdr: List<int>(), pool: List<int>(),
        sh: sir.newSh(), shOuts: List<sir.Out>(), shaders: util.IntMap.new(), shBinModes: 0, shBinIDs: List<str>(),
        out1: 0, out2: 0, outOk: false, outStr: "", implBoundMiss: "",
    };
    c.universe = ref c.newScope(-1);
    ref c.initUniverse();
    c.prelude = ref c.newScope(c.universe);
    c
}

// isChipSuffix reports whether name_suf.bi is one of the ESP32 chips'
// files.
fn isChipSuffix(view str suf) : bool {
    for x in ["esp", "espidf", "espbare", "esp32", "esp32s3", "esp32c3", "esp32c6", "esp32h2", "qemurv32", "qemuxtensa"] {
        if suf == x { return true; }
    }
    false
}

impl Checker {
    // ---------------------------------------------------------------- diagnostics

    fn diag(ref self, int node, str msg, bool warn) {
        if self.checkingFi >= 0 && self.quietFis.get(self.checkingFi) >= 0 { return; }
        if self.pz && self.pzDepth > 0 { return; }
        var file = "";
        var line = 0;
        var col = 0;
        if node >= 0 && node < self.tr.pos.len() {
            let p = self.tr.pos[node];
            let f = p / 4294967296;
            let off = p % 4294967296;
            file = self.tr.fileNames[f];
            line = self.tr.lineAt(f, off);
            col = self.tr.colAt(f, off);
        }
        ref self.dFile.push(file);
        ref self.dLine.push(line);
        ref self.dCol.push(col);
        ref self.dMsg.push(warn ? msg : "{msg}{self.instNote()}");
        ref self.dWarn.push(warn);
        if !warn { self.errors += 1; }
    }

    // instNote names, for an error in the body of a std generic instance,
    // where the program's own code asked for that instance: an error
    // inside List.sort says which sort call in the program caused it.
    fn instNote(view self) : str {
        var fi = self.checkingFi;
        if fi < 0 || !self.fiGeneric[fi] || self.fiMod[fi] < 0 || !self.mIsStd[self.fiMod[fi]] { return ""; }
        let name = self.tr.s[self.fiDecl[fi]];
        var depth = 0;
        while fi >= 0 && depth < 16 {
            let pos = self.fiPos[fi];
            let parent = self.fiParent[fi];
            let inStd = parent >= 0 && self.fiMod[parent] >= 0 && self.mIsStd[self.fiMod[parent]];
            if !inStd {
                if pos < 0 || pos >= self.tr.pos.len() { return ""; }
                let p = self.tr.pos[pos];
                let f = p / 4294967296;
                let off = p % 4294967296;
                return " (in {name}, used at {self.tr.fileNames[f]}:{self.tr.lineAt(f, off)}:{self.tr.colAt(f, off)})";
            }
            fi = parent;
            depth += 1;
        }
        ""
    }

    fn errf(ref self, int node, str msg) { ref self.diag(node, msg, false); }

    // errFile reports an error about a whole file, at its first line.
    fn errFile(ref self, str file, str msg) {
        ref self.dFile.push(file);
        ref self.dLine.push(1);
        ref self.dCol.push(1);
        ref self.dMsg.push(msg);
        ref self.dWarn.push(false);
        self.errors += 1;
    }

    fn warnf(ref self, int node, str msg) {
        if self.mod >= 0 && self.mIsStd[self.mod] { return; }
        ref self.diag(node, msg, true);
    }

    fn hasErrors(view self) : bool { self.errors > 0 }

    // fileOf and lineOf give a node's file name and line.
    fn fileOf(view self, int node) : str { self.tr.fileNames[self.tr.pos[node] / 4294967296] }

    fn lineOf(view self, int node) : int {
        let p = self.tr.pos[node];
        self.tr.lineAt(p / 4294967296, p % 4294967296)
    }

    // colOf is a node's column (in bytes, from 1).
    fn colOf(view self, int node) : int {
        let p = self.tr.pos[node];
        self.tr.colAt(p / 4294967296, p % 4294967296)
    }

    // finalType is the type an expression ends up as: its conversion, or
    // its own type.
    fn finalType(view self, int e) : int { if self.nTo.get(e) >= 0 { self.nTo.get(e) } else { self.nT[e] } }

    // posStr renders a node's position as file:line:col.
    fn posStr(view self, int node) : str {
        if node < 0 { return ":0:0"; }
        self.tr.where(node)
    }

    // formatDiags renders the diagnostics sorted by position, without
    // duplicates, as FormatDiags does.
    fn formatDiags(view self) : str { self.formatDiagsColor(false) }

    // formatDiagsColor is Go's FormatDiags: sorted, deduplicated, with the
    // kind colored on a terminal.
    fn formatDiagsColor(view self, bool color) : str {
        let n = self.dMsg.len();
        var idx = List<int>.withCapacity(n);
        var i = 0;
        while i < n {
            ref idx.push(i);
            i += 1;
        }
        // stable insertion sort by file, line, col
        i = 1;
        while i < n {
            let x = idx[i];
            var j = i - 1;
            while j >= 0 && self.diagLess(x, idx[j]) {
                idx[j + 1] = idx[j];
                j -= 1;
            }
            idx[j + 1] = x;
            i += 1;
        }
        var sb = StrBuf.new();
        var seen = util.StrMap.new();
        for k in idx {
            let kind = if self.dWarn[k] { "warning" } else { "error" };
            let line = "{self.dFile[k]}:{self.dLine[k]}:{self.dCol[k]}: {kind}: {self.dMsg[k]}";
            if seen.has(line) { continue; }
            ref seen.put(line, 1);
            if color {
                let col = if self.dWarn[k] { "\u{1b}[33m" } else { "\u{1b}[31m" };
                ref sb.write("{self.dFile[k]}:{self.dLine[k]}:{self.dCol[k]}: {col}{kind}\u{1b}[0m: {self.dMsg[k]}");
                ref sb.write("\n");
                continue;
            }
            ref sb.write(line);
            ref sb.write("\n");
        }
        sb.str()
    }

    // errorCount is the number of errors formatDiags shows: an error
    // reported twice at the same place (a constant checked at each use)
    // counts once.
    fn errorCount(view self) : int {
        var seen = util.StrMap.new();
        var n = 0;
        var k = 0;
        while k < self.dMsg.len() {
            if !self.dWarn[k] {
                let line = "{self.dFile[k]}:{self.dLine[k]}:{self.dCol[k]}: {self.dMsg[k]}";
                if !seen.has(line) {
                    ref seen.put(line, 1);
                    n += 1;
                }
            }
            k += 1;
        }
        n
    }

    fn diagLess(view self, int a, int b) : bool {
        if self.dFile[a] != self.dFile[b] { return strLess(self.dFile[a], self.dFile[b]); }
        if self.dLine[a] != self.dLine[b] { return self.dLine[a] < self.dLine[b]; }
        self.dCol[a] < self.dCol[b]
    }

    // ---------------------------------------------------------------- scopes and symbols

    fn newScope(ref self, int parent) : int {
        let id = self.scParent.len();
        ref self.scParent.push(parent);
        ref self.scSyms.push(util.StrMap.new());
        ref self.scPaths.push(util.StrMap.new());
        ref self.scHasPaths.push(false);
        id
    }

    fn scopeGet(view self, int sc, view str name) : int { self.scSyms[sc].get(name) }

    fn scopePut(ref self, int sc, str name, int sym) { ref self.scSyms[sc].put(name, sym); }

    fn lookupIn(view self, int sc0, view str name) : int {
        var sc = sc0;
        while sc >= 0 {
            let s = self.scSyms[sc].get(name);
            if s >= 0 { return s; }
            sc = self.scParent[sc];
        }
        -1
    }

    // addSym makes a symbol without an id or context (declarations).
    fn addSym(ref self, str name, int kind) : int {
        let id = self.syName.len();
        ref self.syName.push(name);
        ref self.syKind.push(kind);
        ref self.syType.push(-1);
        ref self.syMutable.push(false);
        ref self.syIsParam.push(false);
        ref self.syMode.push(ast.M_VALUE);
        ref self.syCtx.push(-1);
        ref self.syPos.push(-1);
        ref self.syConst.push(-1);
        ref self.syConstDecl.push(-1);
        ref self.syUntyped.push(false);
        ref self.syFn.push(-1);
        ref self.syTypeVal.push(-1);
        ref self.syTypeDecl.push(-1);
        ref self.syMod.push(-1);
        ref self.syCMod.push(-1);
        ref self.syBuiltin.push("");
        ref self.syNarrowOf.push(-1);
        ref self.syNarrowCtx.push(-1);
        ref self.syNarrowLoops.push(0);
        ref self.syBinding.push(false);
        ref self.sySlice.push(-1);
        ref self.syParElem.push(false);
        ref self.syReduce.push(false);
        ref self.syUsed.push(false);
        ref self.syPriv.push(false);
        ref self.syIsSelf.push(false);
        ref self.syAssigned.push(false);
        id
    }

    // newSym makes a symbol of the current function context.
    fn newSym(ref self, str name, int kind, int t) : int {
        self.symID += 1;
        let s = ref self.addSym(name, kind);
        self.syType[s] = t;
        self.syCtx[s] = self.cur;
        s
    }

    fn initUniverse(ref self) {
        var k = 0;
        while k <= types.K_STR {
            ref self.addTypeSym(self.universe, types.primName(k), k);
            k += 1;
        }
        ref self.addTypeSym(self.universe, "never", types.K_NEVER);
        ref self.addTypeSym(self.universe, "int", types.K_I64);
        ref self.addTypeSym(self.universe, "uint", types.K_U64);
        ref self.addTypeSym(self.universe, "float", types.K_F32);
        ref self.addTypeSym(self.universe, "byte", types.K_U8);
        let m = ref self.addSym("mem", S_BUILTIN);
        self.syBuiltin[m] = "mem";
        ref self.scopePut(self.universe, "mem", m);
        let co = ref self.addSym("core", S_BUILTIN);
        self.syBuiltin[co] = "core";
        ref self.scopePut(self.universe, "core", co);
    }

    fn addTypeSym(ref self, int sc, str name, int t) {
        let s = ref self.addSym(name, S_TYPE);
        self.syTypeVal[s] = t;
        ref self.scopePut(sc, name, s);
    }

    fn curScope(view self) : int {
        if self.scope >= 0 { return self.scope; }
        if self.mod >= 0 { return self.mScope[self.mod]; }
        self.prelude
    }

    // ---------------------------------------------------------------- function contexts

    fn newCtx(ref self, int kind, int parent, int ret) : int {
        let id = self.cxParent.len();
        ref self.cxParent.push(parent);
        ref self.cxKind.push(kind);
        ref self.cxRet.push(ret);
        ref self.cxAsync.push(false);
        ref self.cxUnsafe.push(false);
        ref self.cxInst.push(-1);
        ref self.cxLambda.push(-1);
        ref self.cxPar.push(-1);
        ref self.cxCaptures.push(List<int>());
        ref self.cxLoops.push(0);
        ref self.cxLamMut.push(util.StrMap.new());
        ref self.cxLamMutDone.push(false);
        id
    }

    fn addCapture(ref self, int cx, int sym) {
        for s in self.cxCaptures[cx] { if s == sym { return; } }
        ref self.cxCaptures[cx].push(sym);
    }

    // ---------------------------------------------------------------- environments

    fn newEnv(ref self) : int {
        let id = self.envNames.len();
        ref self.envNames.push(List<str>());
        ref self.envTypes.push(List<int>());
        id
    }

    fn copyEnv(ref self, int e) : int {
        let id = ref self.newEnv();
        if e >= 0 {
            var i = 0;
            while i < self.envNames[e].len() {
                ref self.envNames[id].push(self.envNames[e][i]);
                ref self.envTypes[id].push(self.envTypes[e][i]);
                i += 1;
            }
        }
        id
    }

    // envGet is the type bound to name, or -1.
    fn envGet(view self, int e, view str name) : int {
        if e < 0 { return -1; }
        var i = 0;
        while i < self.envNames[e].len() {
            if self.envNames[e][i] == name { return self.envTypes[e][i]; }
            i += 1;
        }
        -1
    }

    fn envHas(view self, int e, view str name) : bool {
        if e < 0 { return false; }
        for n in self.envNames[e] { if n == name { return true; } }
        false
    }

    fn envSet(ref self, int e, str name, int t) {
        var i = 0;
        while i < self.envNames[e].len() {
            if self.envNames[e][i] == name {
                self.envTypes[e][i] = t;
                return;
            }
            i += 1;
        }
        ref self.envNames[e].push(name);
        ref self.envTypes[e].push(t);
    }

    fn envLen(view self, int e) : int { if e < 0 { 0 } else { self.envNames[e].len() } }

    // ---------------------------------------------------------------- annotations

    // grow makes the annotation lists cover every node.
    fn grow(ref self) {
        let n = self.tr.kind.len();
        while self.nT.len() < n {
            ref self.nT.push(-1);
            ref self.nSym.push(-1);
            ref self.nInst.push(-1);
            ref self.nKind.push(0);
            ref self.nRef.push(-1);
            ref self.nLx.push(-1);
        }
    }

    fn setL1(ref self, int n, view List<int> items) { ref self.setL(n, 0, items); }
    fn setL2(ref self, int n, view List<int> items) { ref self.setL(n, 1, items); }
    fn setL3(ref self, int n, view List<int> items) { ref self.setL(n, 2, items); }
    fn setL4(ref self, int n, view List<int> items) { ref self.setL(n, 3, items); }

    fn setL(ref self, int n, int k, view List<int> items) {
        if self.nLx[n] < 0 {
            self.nLx[n] = self.nLHdr.len();
            var i = 0;
            while i < 8 { ref self.nLHdr.push(0); i += 1; }
        }
        let h = self.nLx[n] + 2 * k;
        self.nLHdr[h] = self.pool.len();
        self.nLHdr[h + 1] = items.len();
        for x in items { ref self.pool.push(x); }
    }

    // lStart and lCount are where node n's list k (0 to 3) starts in pool and its length
    fn lStart(view self, int n, int k) : int {
        let h = self.nLx[n];
        if h < 0 { 0 } else { self.nLHdr[h + 2 * k] }
    }
    fn lCount(view self, int n, int k) : int {
        let h = self.nLx[n];
        if h < 0 { 0 } else { self.nLHdr[h + 2 * k + 1] }
    }

    // copyLists gives node c node n's lists (c's own header: setL may change it later)
    fn copyLists(ref self, int c, int n) {
        let h = self.nLx[n];
        if h < 0 { self.nLx[c] = -1; return; }
        let nh = self.nLHdr.len();
        var i = 0;
        while i < 8 { ref self.nLHdr.push(self.nLHdr[h + i]); i += 1; }
        self.nLx[c] = nh;
    }

    fn l1(view self, int n) : List<int> { self.slice(self.lStart(n, 0), self.lCount(n, 0)) }
    fn l4(view self, int n) : List<int> { self.slice(self.lStart(n, 3), self.lCount(n, 3)) }
    fn l2(view self, int n) : List<int> { self.slice(self.lStart(n, 1), self.lCount(n, 1)) }
    fn l3(view self, int n) : List<int> { self.slice(self.lStart(n, 2), self.lCount(n, 2)) }

    fn slice(view self, int start, int count) : List<int> {
        var out = List<int>.withCapacity(count);
        var i = 0;
        while i < count {
            ref out.push(self.pool[start + i]);
            i += 1;
        }
        out
    }

    fn hasFlag(view self, int n, int f) : bool { self.nFlags.get(n) & f != 0 }
    fn setFlag(ref self, int n, int f) { ref self.nFlags.set(n, self.nFlags.get(n) | f); }

    // ty and setTy are an expression's own type (EB.T); conv and setConv
    // the type its context converts it to (EB.To).
    fn tyOf(view self, int n) : int { self.nT[n] }
    fn setTy(ref self, int n, int t) { self.nT[n] = t; }
    fn conv(view self, int n) : int { self.nTo.get(n) }
    fn setConv(ref self, int n, int t) { ref self.nTo.set(n, t); }

    // ---------------------------------------------------------------- constants

    fn newConst(ref self, int kind) : int {
        let id = self.cvKind.len();
        ref self.cvKind.push(kind);
        ref self.cvI.push(0);
        ref self.cvU.push(false);
        ref self.cvF.push(0.0);
        ref self.cvB.push(false);
        ref self.cvS.push("");
        ref self.cvX.push(-1);
        id
    }

    fn constInt(ref self, int v, bool unsigned) : int {
        let id = ref self.newConst(CV_INT);
        self.cvI[id] = v;
        self.cvU[id] = unsigned;
        id
    }

    fn constFloat(ref self, f64 v) : int {
        let id = ref self.newConst(CV_FLOAT);
        self.cvF[id] = v;
        id
    }

    fn constBool(ref self, bool v) : int {
        let id = ref self.newConst(CV_BOOL);
        self.cvB[id] = v;
        id
    }

    fn constStr(ref self, str v) : int {
        let id = ref self.newConst(CV_STR);
        self.cvS[id] = v;
        id
    }

    // ---------------------------------------------------------------- modules

    fn newModule(ref self, str name, str dir, bool isStd) : int {
        let id = self.mName.len();
        ref self.mName.push(name);
        ref self.mDir.push(dir);
        ref self.mFiles.push(List<int>());
        ref self.mScope.push(-1);
        ref self.mIsStd.push(isStd);
        ref self.mPrelude.push(false);
        ref self.mImpls.push(List<int>());
        ref self.mCImports.push(List<int>());
        ref self.mImports.push(List<int>());
        id
    }

    fn modOf(view self, int decl) : int { self.declMod.get(decl) }

    fn targetOS(view self) : str { if self.target == "" { "linux" } else { self.target } }

    fn targetArch(view self) : str { if self.arch == "" { "amd64" } else { self.arch } }

    // parse parses a file into the tree and returns its N_MODULE node.
    fn parse(ref self, str modName, str path, str src) : int {
        if !self.soft {
            let m = parser.parseFile(ref self.tr, modName, path, src, false);
            ref self.grow();
            return m;
        }
        var pe = parser.newParseErrors();
        let m = parser.parseFileE(ref self.tr, modName, path, src, false, true, ref pe);
        ref self.grow();
        let file = self.tr.fileNames.len() - 1;
        var k = 0;
        while k < pe.errOffs.len() {
            ref self.diagOff(file, pe.errOffs[k], pe.errMsgs[k]);
            k += 1;
        }
        if pe.arrows > 0 { ref self.diagOff(file, pe.arrowOff, parser.arrowMessage(pe.arrows)); }
        m
    }

    // diagOff reports an error at a byte offset of a parsed file.
    fn diagOff(ref self, int file, int off, str msg) {
        let src = self.tr.fileSrcs[file];
        var line = 1;
        var col = 1;
        var i = 0;
        if off >= ast.REL_POS {
            // a position relative to an interpolation's text (as Go reports
            // the lexing errors inside one)
            line = (off - ast.REL_POS) / 65536 + 1;
            col = (off - ast.REL_POS) % 65536 + 1;
            i = off;
        } else if off >= ast.VIRTUAL_POS {
            col = off - ast.VIRTUAL_POS + 1;
            i = off;
        }
        while i < off && i < src.len() {
            if src.byteAt(i) == 10 {
                line += 1;
                col = 1;
            } else {
                col += 1;
            }
            i += 1;
        }
        ref self.dFile.push(self.tr.fileNames[file]);
        ref self.dLine.push(line);
        ref self.dCol.push(col);
        ref self.dMsg.push(msg);
        ref self.dWarn.push(false);
        self.errors += 1;
    }

    // readUser reads a user file: the editor's text when it has one.
    fn readUser(view self, view str path) : str {
        let i = self.overlay.get(path);
        if i >= 0 { return self.overlayText[i]; }
        fs.readText(path).or("")
    }

    fn userExists(view self, view str path) : bool { self.overlay.has(path) || fs.exists(path) }

    // loadMain loads the program's main file and, through its imports,
    // the modules it uses.
    fn loadMain(ref self, str path, str src) : int {
        // on Windows a backslash separates too: "C:\dir\main.bi" imports from C:\dir (#613)
        let slash = lastSep(path);
        // a drive's root keeps its separator: "C:\main.bi" is in "C:\", not "C:"
        let root = slash == 2 && path.byteAt(1) == 58;
        // with forward slashes, as loadUser joins it with "/": C:\dir became
        // C:\dir/lib.bi, a path that matched no document the language server
        // had open and no URI it wrote (#617)
        self.userDir = fpath.toSlash(absDir(if root { path.sub(0, 3) } else if slash >= 0 { path.sub(0, slash) } else { "." }));
        for pn in preludeModules() {
            let m = ref self.loadStd(pn);
            if m < 0 { continue; }
            self.mPrelude[m] = true;
            let sc = self.mScope[m];
            let syms = self.scSyms[sc];
            var i = 0;
            while i <= syms.mask {
                if syms.used[i] {
                    let s = syms.vals[i];
                    if !self.syPriv[s] && self.syKind[s] != S_MODULE { ref self.scopePut(self.prelude, syms.keys[i], s); }
                }
                i += 1;
            }
        }
        var base = path;
        if slash >= 0 { base = path.sub(slash + 1, path.len()); }
        if base.len() > 3 && base.sub(base.len() - 3, base.len()) == ".bi" { base = base.sub(0, base.len() - 3); }
        let m = ref self.newModule(base, self.userDir, false);
        ref self.mods.put("main:{base}", m);
        let f = ref self.parse(base, path, src);
        ref self.mFiles[m].push(f);
        ref self.collect(m);
        self.main = m;
        m
    }

    // loadStd loads a std namespace by its full name (std.net, say): every
    // .bi file of its directory that the target wants, in name order.
    fn loadStd(ref self, str name) : int {
        let have = self.mods.get("std:{name}");
        if have >= 0 { return have; }
        if !isStdPath(name) || name == STD_ROOT { return -1; }
        let rel = dotsToSlashes(name.sub(STD_ROOT.len() + 1, name.len()));
        let dir = if self.stdDir == "" { "std/{rel}" } else { "{self.stdDir}/{rel}" };
        let names = self.stdList(rel);
        var files = List<str>();
        var any = false;
        // on the web, a module with a web port named for it (std/window's
        // window_web.bi) leaves out every _linux and _unix file
        let last = rel.rfind("/");
        let whole = self.targetOS() == "web" && names.contains("{last == null ? rel : rel.sub(last + 1, rel.len())}_web.bi");
        for n in names {
            if n.len() < 3 || n.sub(n.len() - 3, n.len()) != ".bi" { continue; }
            any = true;
            if self.wantsFileIn(n, names, whole) { ref files.push(n); }
        }
        if !any { return -1; }
        let sorted = sortStrs(files);
        let m = ref self.newModule(name, dir, true);
        ref self.mods.put("std:{name}", m);
        for n in sorted {
            let src = self.stdRead("{rel}/{n}");
            let f = ref self.parse(name, "std/{rel}/{n}", src);
            ref self.mFiles[m].push(f);
        }
        ref self.collect(m);
        m
    }

    // wantsFile reports whether a std file is built for the target:
    // name_linux.bi, name_windows.bi, name_darwin.bi and name_unix.bi are
    // for their OS only, and name_amd64.bi and name_arm64.bi (also after
    // an OS, name_darwin_arm64.bi) for their CPU only.
    fn wantsFile(view self, view str n) : bool { self.wantsFileIn(n, List<str>(), false) }

    // wantsFileIn is wantsFile with the module's other file names: on the
    // web (wasm32), name_web.bi is taken, and where a module has none,
    // its name_linux.bi and name_unix.bi (the runtime there emulates the
    // C library and Linux they call); webWhole (the module has a
    // {module}_web.bi) leaves out every name_linux.bi and name_unix.bi.
    fn wantsFileIn(view self, view str n, view List<str> names, bool webWhole) : bool {
        var base = n.sub(0, n.len() - 3);
        for a in ["amd64", "arm64", "wasm32", "xtensa", "riscv32"] {
            let suf = "_{a}";
            if base.len() > suf.len() && base.sub(base.len() - suf.len(), base.len()) == suf {
                if a != self.targetArch() { return false; }
                base = base.sub(0, base.len() - suf.len());
            }
        }
        let t = self.targetOS();
        let cut = base.rfind("_");
        if cut != null {
            let suf = base.sub(cut + 1, base.len());
            let stem = base.sub(0, cut);
            if isChipSuffix(suf) {
                if t != "esp" { return false; }
                // name_esp32c3.bi is for that chip, name_espidf.bi and
                // name_espbare.bi for a library and for a program of its own
                return suf == "esp" || suf == self.chip || suf == (if self.library { "espidf" } else { "espbare" });
            }
            // the UEFI runtime's arithmetic needs no firmware
            if t == "esp" && suf == "uefi" { return stem == "flt" || stem == "math"; }
        }
        for o in ["linux", "windows", "darwin", "unix", "web", "uefi", "osmx", "osmium"] {
            let suf = "_{o}";
            if base.len() > suf.len() && base.sub(base.len() - suf.len(), base.len()) == suf {
                if t == "web" && (o == "linux" || o == "unix") {
                    if webWhole { return false; }
                    let stem = base.sub(0, base.len() - suf.len());
                    return !names.contains("{stem}_web.bi");
                }
                if t == "osmx" && o == "uefi" {
                    let stem = base.sub(0, base.len() - suf.len());
                    return !names.contains("{stem}_osmx.bi") && !names.contains("{stem}_osmium.bi");
                }
                // a file named for OSMX's old name (_osmium.bi) is OSMX's,
                // unless an _osmx.bi beside it says otherwise
                if o == "osmium" {
                    let stem = base.sub(0, base.len() - suf.len());
                    return t == "osmx" && !names.contains("{stem}_osmx.bi");
                }
                if o == "unix" { return t == "linux" || t == "darwin"; }
                return o == t;
            }
        }
        true
    }

    fn loadUser(ref self, str name, int pos) : int {
        let have = self.mods.get("main:{name}");
        if have >= 0 { return have; }
        // the program's own directory first, then each -I directory
        var dirs = List<str>();
        ref dirs.push(self.userDir);
        for d in self.userPath { ref dirs.push(d); }
        var path = "";
        var dir = "";
        for d in dirs {
            if path != "" { break; }
            let base = "{d}/{dotsToSlashes(name)}";
            var cands = List<str>();
            ref cands.push("{base}.bi");
            ref cands.push("{base}_{self.targetOS()}.bi");
            if self.targetOS() == "web" { ref cands.push("{base}_linux.bi"); }
            if self.targetOS() == "esp" { cands = ["{base}.bi", "{base}_{self.chip}.bi", "{base}_{self.targetArch()}.bi", "{base}_esp.bi"]; }
            if self.targetOS() == "osmx" {
                ref cands.push("{base}_osmium.bi");
                ref cands.push("{base}_uefi.bi");
            }
            if self.targetOS() != "windows" && self.targetOS() != "uefi" && self.targetOS() != "esp" && self.targetOS() != "osmx" { ref cands.push("{base}_unix.bi"); }
            for cand in cands {
                if path == "" && self.userExists(cand) {
                    path = cand;
                    dir = d;
                }
            }
        }
        if path == "" { return -1; }
        let src = self.readUser(path);
        let m = ref self.newModule(name, dir, false);
        ref self.mods.put("main:{name}", m);
        let f = ref self.parse(name, path, src);
        ref self.mFiles[m].push(f);
        ref self.collect(m);
        m
    }

    fn declare(ref self, int sc, int s, int node) {
        let old = self.scopeGet(sc, self.syName[s]);
        if old >= 0 && self.syKind[old] != S_MODULE {
            ref self.errf(node, "{self.syName[s]} is already declared at {self.posStr(self.syPos[old])}");
            return;
        }
        // a declaration would hide a module this file imports under the
        // same name, and every use of the module would then fail (#365)
        if old >= 0 && self.syMod[old] >= 0 && self.sameFile(self.syPos[old], node) && self.tr.kind[self.syPos[old]] == ast.N_IMPORT {
            let path = self.mName[self.syMod[old]];
            ref self.errf(node, "{self.syName[s]} is already imported as {path} at {self.posStr(self.syPos[old])}; rename one of them or import it under another name (import {path} as ...)");
            return;
        }
        self.syPos[s] = node;
        ref self.scopePut(sc, self.syName[s], s);
    }

    fn declSym(ref self, int m, str name, int kind, int node) : int {
        let s = ref self.addSym(name, kind);
        self.syMod[s] = m;
        ref self.declare(self.mScope[m], s, node);
        s
    }

    // checkDupMembers reports a field (of struct d) or variant (of enum d)
    // declared twice, at the declaration; resolveStruct and resolveEnum
    // then keep only the first.
    fn checkDupMembers(ref self, int d) {
        let isEnum = self.tr.kind[d] == ast.N_ENUM;
        var seen = util.StrMap.new();
        var i = 0;
        while i < self.tr.count(d) {
            let x = self.tr.kid(d, i);
            i += 1;
            if !isEnum && (self.tr.kind[x] != ast.N_FIELDDECL || self.tr.s[x] == "") { continue; }
            let n = self.tr.s[x];
            let old = seen.get(n);
            if old >= 0 {
                let what = if isEnum { "variant" } else { "field" };
                let kind = if isEnum { "enum" } else { "struct" };
                ref self.errf(x, "duplicate {what} {n} in {kind} {self.tr.s[d]} (first declared at {self.posStr(old)})");
                continue;
            }
            ref seen.put(n, x);
        }
    }

    // collect declares a module's top-level names and registers its impls.
    fn collect(ref self, int m) {
        self.collectDepth += 1;
        self.mScope[m] = ref self.newScope(self.prelude);
        let save = self.mod;
        self.mod = m;
        let files = self.mFiles[m];
        for f in files {
            var di = 0;
            while di < self.tr.count(f) {
                let d = self.tr.kid(f, di);
                di += 1;
                let k = self.tr.kind[d];
                if k == ast.N_IMPORT {
                    ref self.collectImport(m, d);
                } else if k == ast.N_STRUCT {
                    ref self.declMod.put(d, m);
                    let s = ref self.declSym(m, self.tr.s[d], S_TYPE, d);
                    self.syTypeDecl[s] = d;
                    ref self.lintName(d, self.tr.s[d], "type");
                    ref self.checkDupMembers(d);
                    // methods written in the body form an impl of the struct
                    var any = false;
                    var i = 0;
                    while i < self.tr.count(d) {
                        let x = self.tr.kid(d, i);
                        if self.tr.kind[x] == ast.N_FN {
                            ref self.declMod.put(x, m);
                            ref self.fnImpl.put(x, d);
                            ref self.lintName(x, self.tr.s[x], "fn");
                            any = true;
                        }
                        i += 1;
                    }
                    if any { ref self.mImpls[m].push(d); }
                } else if k == ast.N_ENUM {
                    ref self.declMod.put(d, m);
                    let s = ref self.declSym(m, self.tr.s[d], S_TYPE, d);
                    self.syTypeDecl[s] = d;
                    ref self.lintName(d, self.tr.s[d], "type");
                    ref self.checkDupMembers(d);
                    var i = 0;
                    while i < self.tr.count(d) {
                        let v = self.tr.kid(d, i);
                        if self.tr.a[v] < 0 { ref self.lintName(v, self.tr.s[v], "variant"); }
                        i += 1;
                    }
                    if self.mIsStd[m] && self.tr.s[d] == "Result" { self.resultDecl = d; }
                } else if k == ast.N_TYPEDECL {
                    ref self.declMod.put(d, m);
                    let s = ref self.declSym(m, self.tr.s[d], S_TYPE, d);
                    self.syTypeDecl[s] = d;
                    ref self.lintName(d, self.tr.s[d], "type");
                } else if k == ast.N_CONST {
                    ref self.declMod.put(d, m);
                    let s = ref self.declSym(m, self.tr.s[d], S_CONST, d);
                    self.syConstDecl[s] = d;
                    ref self.lintName(d, self.tr.s[d], "const");
                } else if k == ast.N_FN {
                    ref self.declMod.put(d, m);
                    let s = ref self.addSym(self.tr.s[d], S_FUNC);
                    self.syFn[s] = d;
                    self.syMod[s] = m;
                    self.syPriv[s] = self.tr.f[d] & ast.FN_PRIV != 0;
                    ref self.declare(self.mScope[m], s, d);
                    ref self.lintName(d, self.tr.s[d], "fn");
                } else if k == ast.N_IMPL {
                    ref self.declMod.put(d, m);
                    ref self.mImpls[m].push(d);
                    var i = 0;
                    while i < self.tr.count(d) {
                        let x = self.tr.kid(d, i);
                        ref self.declMod.put(x, m);
                        ref self.fnImpl.put(x, d);
                        ref self.lintName(x, self.tr.s[x], "fn");
                        i += 1;
                    }
                } else if k == ast.N_ASSERT {
                    ref self.declMod.put(d, m);
                }
            }
        }
        for f in files {
            var di = 0;
            while di < self.tr.count(f) {
                let d = self.tr.kid(f, di);
                di += 1;
                if self.tr.kind[d] != ast.N_STRUCT || !self.mIsStd[m] { continue; }
                let n = self.tr.s[d];
                if n == "StrBuf" { self.strbufDecl = d; }
                if n == "List" { self.listDecl = d; }
                if n == "Map" { self.mapDecl = d; }
            }
        }
        self.mod = save;
        ref self.implMods.push(m);
        self.collectDepth -= 1;
        if self.collectDepth > 0 { return; }
        // a module registering its impls may load another: that one's
        // impls join this loop
        self.collectDepth = 1;
        var i = 0;
        while i < self.implMods.len() {
            let im = self.implMods[i];
            i += 1;
            let saveM = self.mod;
            self.mod = im;
            for id in self.mImpls[im] { ref self.registerImpl(id); }
            self.mod = saveM;
        }
        ref self.implMods.clear();
        self.collectDepth = 0;
    }

    fn collectImport(ref self, int m, int imp) {
        let alias = self.tr.s2.get(imp);
        if self.tr.f[imp] == 1 {
            let cm = cimport.importC(ref self, imp, m);
            if cm >= 0 {
                let s = ref self.addSym(alias, S_CMOD);
                self.syCMod[s] = cm;
                self.syPriv[s] = true;
                ref self.declare(self.mScope[m], s, imp);
            }
            return;
        }
        let path = self.tr.s[imp];
        var im = -1;
        if isStdPath(path) {
            im = ref self.loadStd(path);
        } else if !self.mIsStd[m] {
            im = ref self.loadUser(path, imp);
        }
        if im < 0 {
            ref self.errf(imp, "unknown module {path}{self.stdHint(path)}");
            return;
        }
        let old = self.scopeGet(self.mScope[m], alias);
        if old >= 0 && self.syKind[old] == S_MODULE && self.syMod[old] != im && self.sameFile(self.syPos[old], imp) {
            ref self.errf(imp, "{alias} is already imported as {self.mName[self.syMod[old]]} at {self.posStr(self.syPos[old])}; import one of them under another name (import {path} as ...)");
            return;
        }
        if old >= 0 && self.syKind[old] != S_MODULE && self.syKind[old] != S_CMOD && self.sameFile(self.syPos[old], imp) {
            ref self.errf(imp, "{alias} is already declared at {self.posStr(self.syPos[old])}; rename one of them or import it under another name (import {path} as ...)");
            return;
        }
        let s = ref self.addSym(alias, S_MODULE);
        self.syMod[s] = im;
        self.syPos[s] = imp;
        ref self.scopePut(self.mScope[m], alias, s);
        ref self.mImports[m].push(s);
    }

    // importedType finds a type name that no scope declares among the
    // types of the modules m imports (not C modules), so Entity works
    // as gm.Entity does: the symbol, -1 when no import has it, or
    // AMBIGUOUS_TYPE when two different modules do. Callers come here
    // only after every scope has missed, so the module's own names, the
    // prelude's and the built-in types win over an import's, and code
    // that compiled before means what it did.
    fn importedType(view self, int m, view str name) : int {
        if m < 0 { return -1; }
        var found = -1;
        for ms in self.mImports[m] {
            let im = self.syMod[ms];
            if im < 0 || self.mScope[im] < 0 { continue; }
            let s = self.scopeGet(self.mScope[im], name);
            if s < 0 || self.syKind[s] != S_TYPE || self.syPriv[s] { continue; }
            if found >= 0 && found != s { return AMBIGUOUS_TYPE; }
            found = s;
        }
        found
    }

    // errAmbiguousType reports a type name two imports of module m have,
    // naming each prefix that picks one.
    fn errAmbiguousType(ref self, int node, int m, view str name) {
        var have = List<str>();
        var seen = List<int>();
        for ms in self.mImports[m] {
            let im = self.syMod[ms];
            if im < 0 || self.mScope[im] < 0 { continue; }
            let s = self.scopeGet(self.mScope[im], name);
            if s < 0 || self.syKind[s] != S_TYPE || self.syPriv[s] || seen.contains(s) { continue; }
            ref seen.push(s);
            ref have.push("{self.syName[ms]}.{name}");
        }
        ref self.errf(node, "{name} is ambiguous: more than one imported module has it; write {have.join(" or ")}");
    }

    fn sameFile(view self, int a, int b) : bool {
        a >= 0 && b >= 0 && self.tr.pos[a] / 4294967296 == self.tr.pos[b] / 4294967296
    }

    // stdHint suggests the std namespace a module name was probably meant to be.
    fn stdHint(view self, view str name) : str {
        let all = self.stdNamespaces();
        var inner = List<str>();
        for ns in all {
            if startsWith(ns, "{name}.") { ref inner.push(ns); }
        }
        if isStdPath(name) && inner.len() > 0 {
            return " ({name} only groups other namespaces: {joinStrs(sortStrs(inner), ", ")})";
        }
        var cands = List<str>();
        for ns in all {
            if ns == "std.core" { continue; }
            if ns == "std.{name}" || endsWith(ns, ".{name}") { ref cands.push(ns); }
        }
        if cands.len() == 0 { return ""; }
        let sorted = sortStrs(cands);
        " (the standard library's is {joinStrs(sorted, " or ")}: import {sorted[0]};)"
    }

    // stdNamespaces lists every std directory that holds .bi files.
    fn stdNamespaces(view self) : List<str> {
        var out = List<str>();
        if self.stdDir == "" {
            self.walkEmb("", STD_ROOT, ref out);
            return out;
        }
        self.walkStd(self.stdDir, STD_ROOT, ref out);
        out
    }

    // useEmbeddedStd makes the checker read std from these sources (paths
    // relative to std/) instead of a directory.
    fn useEmbeddedStd(ref self, List<str> paths, List<str> srcs) {
        self.stdDir = "";
        self.embPaths = paths;
        self.embSrcs = srcs;
    }

    // stdList lists the entries of std directory rel (files and
    // directories), from disk or the embedded sources.
    fn stdList(view self, view str rel) : List<str> {
        if self.stdDir != "" { return fs.listDir("{self.stdDir}/{rel}").or(List<str>()); }
        var out = List<str>();
        let pre = if rel == "" { "" } else { "{rel}/" };
        for p in self.embPaths {
            if !p.startsWith(pre) { continue; }
            let rest = p.sub(pre.len(), p.len());
            let slash = rest.find("/") ?? -1;
            let n = if slash >= 0 { rest.sub(0, slash) } else { rest };
            var dup = false;
            for x in out {
                if x == n { dup = true; }
            }
            if !dup { ref out.push(n); }
        }
        out
    }

    fn stdRead(view self, view str rel) : str {
        if self.stdDir != "" { return fs.readText("{self.stdDir}/{rel}").or(""); }
        var i = 0;
        while i < self.embPaths.len() {
            if self.embPaths[i] == rel { return self.embSrcs[i]; }
            i += 1;
        }
        ""
    }

    fn walkEmb(view self, str rel, str ns, ref List<str> out) {
        let names = self.stdList(rel);
        var hasBi = false;
        for n in names {
            if n.len() > 3 && n.sub(n.len() - 3, n.len()) == ".bi" { hasBi = true; }
        }
        if hasBi && ns != STD_ROOT { ref out.push(ns); }
        for n in sortStrs(names) {
            if n.len() == 0 || n.byteAt(0) == 46 { continue; }
            if n.len() > 3 && n.sub(n.len() - 3, n.len()) == ".bi" { continue; }
            let sub = if rel == "" { n } else { "{rel}/{n}" };
            self.walkEmb(sub, "{ns}.{n}", ref out);
        }
    }

    fn walkStd(view self, str dir, str ns, ref List<str> out) {
        let names = fs.listDir(dir).or(List<str>());
        var hasBi = false;
        for n in names {
            if n.len() > 3 && n.sub(n.len() - 3, n.len()) == ".bi" { hasBi = true; }
        }
        if hasBi && ns != STD_ROOT { ref out.push(ns); }
        for n in sortStrs(names) {
            if n.len() == 0 || n.byteAt(0) == 46 { continue; }
            if n.len() > 3 && n.sub(n.len() - 3, n.len()) == ".bi" { continue; }
            if fs.listDir("{dir}/{n}").isOk() { self.walkStd("{dir}/{n}", "{ns}.{n}", ref out); }
        }
    }

    fn lintName(ref self, int node, view str name, view str kind) {
        if (self.mod >= 0 && self.mIsStd[self.mod]) || self.noLint || name == "_" || startsWith(name, "_") { return; }
        if self.generatedNode(node) { return; }
        if kind == "type" || kind == "variant" {
            if !isPascal(name) { ref self.diag(node, "{kind} name {name} should be PascalCase", true); }
        } else if kind == "fn" || kind == "var" || kind == "field" {
            if !isCamel(name) { ref self.diag(node, "{kind} name {name} should be camelCase", true); }
        } else if kind == "const" {
            if !isScreaming(name) { ref self.diag(node, "constant name {name} should be SCREAMING_CASE", true); }
        }
    }

    // generatedNode reports whether node is in a generated file (one that
    // starts with a "// Code generated ... DO NOT EDIT." line).
    fn generatedNode(view self, int node) : bool {
        if node < 0 { return false; }
        let f = self.tr.pos[node] / 4294967296;
        isGenerated(self.tr.fileSrcs[f])
    }
}

// ---------------------------------------------------------------- helpers

const STD_ROOT = "std";

// opStr is the Go compiler's spelling of an operator token (N_BINARY.a,
// N_UNARY.a, N_ASSIGN.a).
fn opStr(int k) : str {
    match k {
        20 => "+",
        21 => "-",
        22 => "*",
        23 => "/",
        24 => "%",
        25 => "&",
        26 => "|",
        27 => "^",
        28 => "!",
        29 => "~",
        30 => "<",
        31 => ">",
        32 => "=",
        38 => "==",
        39 => "!=",
        40 => "<=",
        41 => ">=",
        42 => "&&",
        43 => "||",
        44 => "+=",
        45 => "-=",
        46 => "*=",
        47 => "/=",
        48 => "%=",
        49 => "&=",
        50 => "|=",
        51 => "^=",
        52 => "<<",
        53 => "<<=",
        56 => "??",
        200 => ">>",
        201 => ">>=",
        _ => "?",
    }
}

// quote renders s as Go's %q does for printable ASCII text.
fn quote(view str s) : str {
    var sb = StrBuf.new();
    ref sb.writeByte(34);
    var i = 0;
    while i < s.len() {
        let b = s.byteAt(i);
        if b == 34 || b == 92 {
            ref sb.writeByte(92);
            ref sb.writeByte(b);
        } else if b == 10 {
            ref sb.write("\\n");
        } else if b == 9 {
            ref sb.write("\\t");
        } else if b == 13 {
            ref sb.write("\\r");
        } else if b < 32 || b == 127 {
            ref sb.write("\\x");
            ref sb.writeByte(hexDigit(int(b) >> 4));
            ref sb.writeByte(hexDigit(int(b) & 15));
        } else {
            ref sb.writeByte(b);
        }
        i += 1;
    }
    ref sb.writeByte(34);
    sb.str()
}

fn hexDigit(int v) : u8 { if v < 10 { u8(48 + v) } else { u8(87 + v) } }

fn preludeModules() : List<str> {
    var out = List<str>();
    ref out.push("std.core");
    out
}

fn isStdPath(view str name) : bool { name == STD_ROOT || startsWith(name, "std.") }

fn startsWith(view str s, view str p) : bool { s.len() >= p.len() && s.sub(0, p.len()) == p }
fn endsWith(view str s, view str p) : bool { s.len() >= p.len() && s.sub(s.len() - p.len(), s.len()) == p }

fn dotsToSlashes(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let b = s.byteAt(i);
        if b == 46 { ref sb.writeByte(47); } else { ref sb.writeByte(b); }
        i += 1;
    }
    sb.str()
}

fn strLess(view str a, view str b) : bool {
    let n = if a.len() < b.len() { a.len() } else { b.len() };
    var i = 0;
    while i < n {
        let x = a.byteAt(i);
        let y = b.byteAt(i);
        if x != y { return x < y; }
        i += 1;
    }
    a.len() < b.len()
}

fn sortStrs(view List<str> xs) : List<str> {
    var out = List<str>.withCapacity(xs.len());
    for x in xs { ref out.push(x); }
    var i = 1;
    while i < out.len() {
        let x = out[i];
        var j = i - 1;
        while j >= 0 && strLess(x, out[j]) {
            out[j + 1] = out[j];
            j -= 1;
        }
        out[j + 1] = x;
        i += 1;
    }
    out
}

fn joinStrs(view List<str> xs, view str sep) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < xs.len() {
        if i > 0 { ref sb.write(sep); }
        ref sb.write(xs[i]);
        i += 1;
    }
    sb.str()
}

fn isUpperByte(int b) : bool { b >= 65 && b <= 90 }
fn isLowerByte(int b) : bool { b >= 97 && b <= 122 }

fn hasUnderscore(view str s) : bool {
    var i = 0;
    while i < s.len() {
        if s.byteAt(i) == 95 { return true; }
        i += 1;
    }
    false
}

fn isPascal(view str s) : bool { s.len() > 0 && isUpperByte(int(s.byteAt(0))) && !hasUnderscore(s) }
fn isCamel(view str s) : bool { s.len() > 0 && isLowerByte(int(s.byteAt(0))) && !hasUnderscore(s) }

fn isScreaming(view str s) : bool {
    var i = 0;
    while i < s.len() {
        if isLowerByte(int(s.byteAt(i))) { return false; }
        i += 1;
    }
    true
}

// isGenerated reports whether a source's first line is of the form
// "// Code generated ... DO NOT EDIT.".
fn isGenerated(view str src) : bool {
    var i = 0;
    if src.len() >= 3 && src.byteAt(0) == 239 && src.byteAt(1) == 187 && src.byteAt(2) == 191 { i = 3; }
    var j = i;
    while j < src.len() && src.byteAt(j) != 10 { j += 1; }
    let line = trimSpace(src.sub(i, j));
    startsWith(line, "// Code generated ") && endsWith(line, " DO NOT EDIT.")
}

fn isSpaceByte(int b) : bool { b == 32 || b == 9 || b == 10 || b == 13 || b == 11 || b == 12 }

fn trimSpace(view str s) : str {
    var i = 0;
    var j = s.len();
    while i < j && isSpaceByte(int(s.byteAt(i))) { i += 1; }
    while j > i && isSpaceByte(int(s.byteAt(j - 1))) { j -= 1; }
    s.sub(i, j)
}

// ---------------------------------------------------------------- methods and types

impl Checker {
    // tnMod and tnName split a type name node into its qualifier and name.
    fn tnMod(view self, int te) : str {
        if self.tr.kind[te] == ast.N_TLIST { return ""; }
        let s = self.tr.s[te];
        let dot = util.lastByte(s, 46);
        if dot < 0 { "" } else { s.sub(0, dot) }
    }

    fn tnName(view self, int te) : str {
        if self.tr.kind[te] == ast.N_TLIST { return "List"; }
        let s = self.tr.s[te];
        let dot = util.lastByte(s, 46);
        if dot < 0 { s } else { s.sub(dot + 1, s.len()) }
    }

    // tnArgs are a type name's type arguments.
    fn tnArgs(view self, int te) : List<int> {
        var out = List<int>();
        if self.tr.kind[te] == ast.N_TLIST {
            ref out.push(self.tr.a[te]);
            return out;
        }
        var i = 0;
        while i < self.tr.count2(te) {
            ref out.push(self.tr.kid2(te, i));
            i += 1;
        }
        out
    }

    fn isTyName(view self, int te) : bool { te >= 0 && (self.tr.kind[te] == ast.N_TNAME || self.tr.kind[te] == ast.N_TLIST) }

    // typeParamNames lists the names of a declaration's type parameters
    // (an impl's include the implicit ones registerImpl found).
    fn typeParamNames(view self, int decl) : List<str> {
        var out = List<str>();
        let h = self.tr.e.get(decl);
        if h >= 0 {
            var i = 0;
            while i < self.tr.count(h) {
                ref out.push(self.tr.s[self.tr.kid(h, i)]);
                i += 1;
            }
        }
        let x = self.implExtra.get(decl);
        if x >= 0 { for n in self.implExtraNames[x] { ref out.push(n); } }
        out
    }

    // typeParamNodes lists the N_TYPEPARAM nodes of a declaration.
    fn typeParamNodes(view self, int decl) : List<int> {
        var out = List<int>();
        let h = self.tr.e.get(decl);
        if h >= 0 {
            var i = 0;
            while i < self.tr.count(h) {
                ref out.push(self.tr.kid(h, i));
                i += 1;
            }
        }
        out
    }

    fn typeParamCount(view self, int decl) : int {
        let h = self.tr.e.get(decl);
        var n = if h >= 0 { self.tr.count(h) } else { 0 };
        let x = self.implExtra.get(decl);
        if x >= 0 { n += self.implExtraNames[x].len(); }
        n
    }

    // implTarget is the type expression an impl is for (-1 for a struct's
    // own methods, whose target is the struct itself).
    fn implTarget(view self, int im) : int { if self.tr.kind[im] == ast.N_IMPL { self.tr.a[im] } else { -1 } }

    fn headOfTypeExpr(ref self, int te, view List<str> tparams) : str {
        let k = self.tr.kind[te];
        if k == ast.N_TNAME || k == ast.N_TLIST {
            let name = self.tnName(te);
            for tp in tparams { if tp == name { return "*blanket"; } }
            let save = self.env;
            self.env = -1;
            let sym = ref self.lookupTypeSym(te);
            self.env = save;
            if sym == AMBIGUOUS_TYPE { return ""; }
            if sym < 0 {
                ref self.errf(te, "unknown type {name} in impl");
                return "";
            }
            if self.syTypeVal[sym] >= 0 { return self.headOf(self.syTypeVal[sym]); }
            let d = self.syTypeDecl[sym];
            if d < 0 { return ""; }
            let dk = self.tr.kind[d];
            if dk == ast.N_STRUCT { return "struct:{d}"; }
            if dk == ast.N_ENUM { return "enum:{d}"; }
            if dk == ast.N_TYPEDECL { return "tdecl:{d}"; }
            return "";
        }
        if k == ast.N_TNULL { return "nullable"; }
        if k == ast.N_TPTR { return "ptr"; }
        if k == ast.N_TARRAY { return "array"; }
        if k == ast.N_TTUPLE { return "tuple"; }
        ""
    }

    fn headOf(view self, int t) : str {
        let k = self.ty.kind[t];
        if k == types.T_PRIM { return "prim:{types.primName(t)}"; }
        if k == types.T_STRUCT || k == types.T_ENUM {
            return "{if k == types.T_STRUCT { "struct" } else { "enum" }}:{self.ty.n[t]}";
        }
        if k == types.T_BUILTIN { return "builtin:{self.ty.name[t]}"; }
        if k == types.T_RANGED || k == types.T_DISTINCT { return "tdecl:{self.ty.rDecl[self.ty.info[t]]}"; }
        if k == types.T_NULLABLE { return "nullable"; }
        if k == types.T_PTR { return "ptr"; }
        if k == types.T_CFN { return "cfn"; }
        if k == types.T_ARRAY { return "array"; }
        if k == types.T_TUPLE { return "tuple"; }
        ""
    }

    fn registerImpl(ref self, int id) {
        var h = "";
        if self.tr.kind[id] == ast.N_STRUCT {
            h = "struct:{id}";
        } else {
            let target = self.tr.a[id];
            // impl List<T> where T is not a known type: T is an impl type parameter
            if self.isTyName(target) && self.tr.e.get(id) < 0 {
                var extra = List<str>();
                let save = self.mod;
                self.mod = self.modOf(id);
                for a in self.tnArgs(target) {
                    if self.tr.kind[a] == ast.N_TNAME && self.tnMod(a) == "" && self.tr.count2(a) == 0 && self.lookupTypeSymQuiet(self.tnName(a)) == -1 {
                        ref extra.push(self.tnName(a));
                    }
                }
                self.mod = save;
                if extra.len() > 0 {
                    ref self.implExtra.put(id, self.implExtraNames.len());
                    ref self.implExtraNames.push(extra);
                }
            }
            let save = self.mod;
            self.mod = self.modOf(id);
            h = ref self.headOfTypeExpr(target, self.typeParamNames(id));
            self.mod = save;
        }
        if h == "" { return; }
        if self.headIdx.get(h) < 0 {
            ref self.headIdx.put(h, self.headNames.len());
            ref self.headNames.push(List<str>());
        }
        let hi = self.headIdx.get(h);
        var i = 0;
        while i < self.tr.count(id) {
            let fd = self.tr.kid(id, i);
            i += 1;
            if self.tr.kind[fd] != ast.N_FN { continue; }
            let key = "{h}|{self.tr.s[fd]}";
            var mi = self.methodIdx.get(key);
            if mi < 0 {
                mi = self.methodImpls.len();
                ref self.methodIdx.put(key, mi);
                ref self.methodImpls.push(List<int>());
                ref self.methodFns.push(List<int>());
                ref self.headNames[hi].push(self.tr.s[fd]);
            }
            ref self.methodImpls[mi].push(id);
            ref self.methodFns[mi].push(fd);
        }
    }

    // methodEntries is the entry list index for head and name, or -1.
    fn methodEntries(view self, view str head, view str name) : int { self.methodIdx.get("{head}|{name}") }

    // lookupTypeSymQuiet finds a type by name as the module sees it,
    // its imports' included, with no diagnostic: -1 when there is none,
    // AMBIGUOUS_TYPE when two imports have it.
    fn lookupTypeSymQuiet(view self, view str n) : int {
        let sc = if self.mod >= 0 { self.mScope[self.mod] } else { self.prelude };
        let s = self.lookupIn(sc, n);
        if s >= 0 { return if self.syKind[s] == S_TYPE { s } else { -1 }; }
        self.importedType(self.mod, n)
    }

    fn lookupTypeSym(ref self, int tn) : int {
        let mod = self.tnMod(tn);
        let name = self.tnName(tn);
        if mod == "core" {
            let ms = self.lookupIn(self.curScope(), "core");
            if ms >= 0 && self.syKind[ms] == S_BUILTIN {
                let s = self.lookupIn(self.prelude, name);
                if s >= 0 && self.syKind[s] == S_TYPE { return s; }
                return -1;
            }
        }
        if mod != "" {
            let ms = self.lookupIn(self.curScope(), mod);
            if ms < 0 {
                ref self.errf(tn, "unknown module {mod}");
                return -1;
            }
            if self.syKind[ms] == S_MODULE {
                let s = self.scopeGet(self.mScope[self.syMod[ms]], name);
                if s < 0 || self.syKind[s] != S_TYPE { return -1; }
                return s;
            }
            if self.syKind[ms] == S_CMOD {
                let ct = cimport.cType(ref self, self.syCMod[ms], name, tn);
                if ct < 0 { return -1; }
                let s = ref self.addSym(name, S_TYPE);
                self.syTypeVal[s] = ct;
                return s;
            }
            return -1;
        }
        let s = self.lookupIn(self.curScope(), name);
        if s < 0 {
            let t = self.importedType(self.mod, name);
            if t == AMBIGUOUS_TYPE { ref self.errAmbiguousType(tn, self.mod, name); }
            return t;
        }
        if self.syKind[s] != S_TYPE { return -1; }
        s
    }

    // ---------------------------------------------------------------- type resolution

    fn resolveType(ref self, int te) : int {
        if te < 0 { return types.K_VOID; }
        let k = self.tr.kind[te];
        if k == ast.N_TNAME || k == ast.N_TLIST { return ref self.resolveTyName(te); }
        if k == ast.N_TNULL {
            let e = ref self.resolveType(self.tr.a[te]);
            if e == types.K_VOID { ref self.errf(te, "void? is not a type"); }
            return ref self.ty.mkNullable(e);
        }
        if k == ast.N_TRESULT {
            let ok = ref self.resolveType(self.tr.a[te]);
            let er = ref self.resolveType(self.tr.b[te]);
            return ref self.mkResult(ok, er, te);
        }
        if k == ast.N_TPTR { return ref self.ty.mkPtr(ref self.resolveType(self.tr.a[te])); }
        if k == ast.N_TTUPLE {
            var es = List<int>();
            var i = 0;
            while i < self.tr.count(te) {
                ref es.push(ref self.resolveType(self.tr.kid(te, i)));
                i += 1;
            }
            return ref self.ty.mkTuple(es);
        }
        if k == ast.N_TFN { return ref self.resolveFnType(te); }
        if k == ast.N_TARRAY {
            let cv = cconst.constEval(ref self, self.tr.a[te]);
            var n = 0;
            if cv < 0 || self.cvKind[cv] != CV_INT {
                ref self.errf(te, "array size must be a constant integer");
            } else {
                n = self.cvI[cv];
            }
            return ref self.ty.mkArray(n, ref self.resolveType(self.tr.b[te]));
        }
        types.K_VOID
    }

    fn resolveFnType(ref self, int te) : int {
        var ps = List<int>();
        var i = 0;
        while i < self.tr.count(te) {
            let p = self.tr.kid(te, i);
            ref ps.push(self.tr.b[p]);
            ref ps.push(ref self.resolveType(self.tr.a[p]));
            i += 1;
        }
        var r = types.K_VOID;
        if self.tr.a[te] >= 0 { r = ref self.resolveType(self.tr.a[te]); }
        let fl = self.tr.f[te];
        if fl & ast.FT_C != 0 {
            var cps = List<int>();
            i = 0;
            while i < self.tr.count(te) {
                if ps[2 * i] != ast.M_VALUE {
                    ref self.errf(self.tr.a[self.tr.kid(te, i)], "a C function pointer's parameters are passed by copy (C has no ref or view)");
                }
                ref cps.push(ps[2 * i + 1]);
                i += 1;
            }
            if fl & ast.FT_COM != 0 {
                if cps.len() == 0 {
                    ref self.errf(te, "a COM method takes the object pointer (this) as its first parameter");
                } else if self.ty.kind[cps[0]] != types.T_PTR {
                    ref self.errf(self.tr.a[self.tr.kid(te, 0)], "a COM method's first parameter is the object pointer (this), not {self.typeStr(cps[0])}");
                }
                if fl & ast.FT_VARIADIC != 0 { ref self.errf(te, "a COM method (extern com fn) can't be variadic"); }
                return ref self.ty.mkComFn(cps, r);
            }
            return ref self.ty.mkCFn(cps, r, fl & ast.FT_VARIADIC != 0);
        }
        if fl & ast.FT_VARIADIC != 0 { ref self.errf(te, "only a C function pointer type (extern c fn) can be variadic"); }
        ref self.ty.mkFunc(ps, r)
    }

    fn mkResult(ref self, int ok, int er, int node) : int {
        if self.resultDecl < 0 {
            ref self.errf(node, "Result is not available (std core not loaded)");
            return types.K_VOID;
        }
        var args = List<int>();
        ref args.push(ok);
        ref args.push(er);
        ref self.instEnum(self.resultDecl, args)
    }

    fn resolveTyName(ref self, int v) : int {
        let mod = self.tnMod(v);
        let name = self.tnName(v);
        let targs = self.tnArgs(v);
        if mod == "" {
            if self.envHas(self.env, name) {
                if targs.len() > 0 { ref self.errf(v, "type parameter {name} takes no type arguments"); }
                return self.envGet(self.env, name);
            }
            if name == "Self" {
                if self.selfType < 0 {
                    ref self.errf(v, "Self is only valid inside impl blocks");
                    return types.K_VOID;
                }
                return self.selfType;
            }
            if name == "Result" && targs.len() == 2 {
                let ok = ref self.resolveType(targs[0]);
                let er = ref self.resolveType(targs[1]);
                return ref self.mkResult(ok, er, v);
            }
        }
        var sym = ref self.lookupTypeSym(v);
        if sym == AMBIGUOUS_TYPE { return types.K_VOID; }
        if sym < 0 && mod == "" && name == "Rc" {
            let s = self.lookupIn(self.prelude, "Shared");
            if s >= 0 && self.syKind[s] == S_TYPE {
                ref self.warnf(v, "Rc is now called Shared; write Shared<...> (`bic fmt --fix -w .` rewrites it)");
                sym = s;
            }
        }
        if sym < 0 {
            if mod == "" {
                let s = self.lookupIn(self.curScope(), name);
                if s >= 0 {
                    ref self.errf(v, "{name} is not a type");
                    return types.K_VOID;
                }
            }
            let full = if mod != "" { "{mod}.{name}" } else { name };
            ref self.errf(v, "unknown type {full}");
            return types.K_VOID;
        }
        var args = List<int>();
        for a in targs { ref args.push(ref self.resolveType(a)); }
        ref self.typeFromSym(sym, args, v)
    }

    fn typeFromSym(ref self, int sym, view List<int> args, int node) : int {
        if self.syTypeVal[sym] >= 0 {
            if args.len() > 0 { ref self.errf(node, "{self.syName[sym]} takes no type arguments"); }
            return self.syTypeVal[sym];
        }
        let d = self.syTypeDecl[sym];
        if d < 0 { return types.K_VOID; }
        let k = self.tr.kind[d];
        if k == ast.N_STRUCT || k == ast.N_ENUM {
            let want = self.typeParamCount(d);
            if args.len() != want {
                ref self.errf(node, "{self.tr.s[d]} expects {want} type argument(s), got {args.len()}");
                return types.K_VOID;
            }
            if k == ast.N_STRUCT { return ref self.instStruct(d, args); }
            return ref self.instEnum(d, args);
        }
        if k == ast.N_TYPEDECL {
            if self.typeParamCount(d) > 0 { return ref self.instAlias(d, args, node); }
            if args.len() > 0 {
                ref self.errf(node, "{self.tr.s[d]} takes no type arguments");
                return types.K_VOID;
            }
            return ref self.resolveTypeDecl(sym, d);
        }
        types.K_VOID
    }

    // instAlias is generic alias d (type Pair<T> = (T, T);) with args for
    // its type parameters: its definition resolved where they are bound,
    // so Pair<int> is the very type (int, int).
    fn instAlias(ref self, int d, view List<int> args, int node) : int {
        let name = self.tr.s[d];
        let want = self.typeParamCount(d);
        if args.len() != want {
            ref self.errf(node, "{name} expects {want} type argument(s), got {args.len()}");
            return types.K_VOID;
        }
        // a distinct or ranged generic is reported once, by checkGenericAlias
        if self.tr.f[d] == 1 || self.tr.b[d] >= 0 { return types.K_VOID; }
        let key = "Y{d}<{types.keyOf(args)}";
        let have = self.ty.intern.get(key);
        if have >= 0 { return have; }
        if self.aliasExpanding.get(d) == 1 {
            // met again while expanding its own definition: type L<T> = List<L<T>>;
            ref self.errf(d, "type {name} is defined in terms of itself");
            return types.K_VOID;
        }
        ref self.aliasExpanding.put(d, 1);
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        self.mod = self.modOf(d);
        self.env = ref self.declEnv(d, args);
        self.scope = -1;
        let t = ref self.resolveType(self.tr.a[d]);
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        ref self.aliasExpanding.put(d, 0);
        ref self.ty.intern.put(key, t);
        t
    }

    // checkGenericAlias checks a generic alias's definition once, with its
    // type parameters unbound: the names it uses, and that it is neither
    // distinct nor ranged (those make a new type, which a generic can't).
    fn checkGenericAlias(ref self, int d) {
        if self.aliasExpanding.get(d) >= 0 { return; }
        let name = self.tr.s[d];
        if self.tr.f[d] == 1 {
            ref self.errf(d, "a distinct type can't take type parameters: write a generic struct instead (struct {name}<...> \{ ... \})");
            ref self.aliasExpanding.put(d, 0);
            return;
        }
        if self.tr.b[d] >= 0 {
            ref self.errf(d, "a ranged type can't take type parameters");
            ref self.aliasExpanding.put(d, 0);
            return;
        }
        var args = List<int>();
        for n in self.typeParamNames(d) { ref args.push(ref self.ty.newTParam(n)); }
        ref self.instAlias(d, args, d);
    }

    fn resolveTypeDecl(ref self, int sym, int d) : int {
        if self.syTypeVal[sym] >= 0 { return self.syTypeVal[sym]; }
        if self.typeParamCount(d) > 0 {
            // a generic alias is no type until its uses give the arguments
            ref self.checkGenericAlias(d);
            return types.K_VOID;
        }
        if self.syTypeVal[sym] == TYPEDECL_RESOLVING {
            // met again while resolving its own definition: type T = U; type U = T;
            ref self.errf(d, "type {self.tr.s[d]} is defined in terms of itself");
            return types.K_VOID;
        }
        self.syTypeVal[sym] = TYPEDECL_RESOLVING;
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        self.mod = self.modOf(d);
        self.env = -1;
        self.scope = -1;
        let base = ref self.resolveType(self.tr.a[d]);
        if self.tr.f[d] == 1 {
            let t = ref self.ty.newRanged(types.T_DISTINCT, self.tr.s[d], base, self.mod, d);
            self.syTypeVal[sym] = t;
        } else if self.tr.b[d] >= 0 {
            if !self.ty.isNumeric(base) {
                ref self.errf(d, "ranged types need a numeric base type");
                self.syTypeVal[sym] = base;
                self.mod = saveMod;
                self.env = saveEnv;
                self.scope = saveScope;
                return base;
            }
            let r = ref self.ty.newRanged(types.T_RANGED, self.tr.s[d], base, self.mod, d);
            let ri = self.ty.info[r];
            let lo = cconst.constEval(ref self, self.tr.b[d]);
            let hi = cconst.constEval(ref self, self.tr.c[d]);
            if lo < 0 || hi < 0 {
                ref self.errf(d, "range bounds must be constants");
            } else if self.ty.isFloat(base) {
                self.ty.rIsF[ri] = true;
                self.ty.rFLo[ri] = self.asFloat(lo);
                self.ty.rFHi[ri] = self.asFloat(hi);
            } else {
                self.ty.rLo[ri] = self.cvI[lo];
                self.ty.rHi[ri] = self.cvI[hi];
                if self.tr.d.get(d) != 1 { self.ty.rHi[ri] -= 1; }
                if self.ty.rLo[ri] > self.ty.rHi[ri] { ref self.errf(d, "empty range {self.ty.rLo[ri]}..={self.ty.rHi[ri]}"); }
            }
            self.syTypeVal[sym] = r;
        } else {
            self.syTypeVal[sym] = base;
        }
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        self.syTypeVal[sym]
    }

    fn asFloat(view self, int cv) : f64 {
        if self.cvKind[cv] == CV_FLOAT { return self.cvF[cv]; }
        if self.cvU[cv] && self.cvI[cv] < 0 {
            // an unsigned value above 2^63
            let half = self.cvI[cv] >> 1 & 9223372036854775807;
            return f64(half) * 2.0 + f64(self.cvI[cv] & 1);
        }
        f64(self.cvI[cv])
    }

    fn typeStr(view self, int t) : str {
        if t < 0 { return "<nil>"; }
        let k = self.ty.kind[t];
        if k == types.T_MODULE { return "module {self.mName[self.ty.n[t]]}"; }
        if k == types.T_CMOD { return cimport.cModString(self, self.ty.n[t]); }
        if k == types.T_CNAMED { return cimport.cNamedString(self, t); }
        self.ty.show(t)
    }

    // ---------------------------------------------------------------- instantiation

    fn instStruct(ref self, int d, view List<int> args) : int {
        let key = "S{d}<{types.keyOf(args)}";
        let have = self.ty.intern.get(key);
        if have >= 0 { return have; }
        var name = self.tr.s[d];
        if args.len() > 0 { name = "{name}<{self.argNames(args)}>"; }
        let s = ref self.ty.newStruct(d, self.modOf(d), name, args);
        let si = self.ty.info[s];
        self.ty.sPacked[si] = self.tr.f[d] & ast.ST_PACKED != 0;
        self.ty.sEndian[si] = self.tr.s2.get(d);
        self.ty.sSize[si] = -1;
        ref self.ty.intern.put(key, s);
        if ref self.tooDeep(d, args, "struct") {
            // left without fields, so it instantiates nothing further
            self.ty.sState[si] = 1;
            return s;
        }
        var concrete = true;
        for a in args { if self.ty.hasTypeParams(a) { concrete = false; } }
        if concrete { ref self.structList.push(s); }
        s
    }

    fn instEnum(ref self, int d, view List<int> args) : int {
        let key = "E{d}<{types.keyOf(args)}";
        let have = self.ty.intern.get(key);
        if have >= 0 { return have; }
        var name = self.tr.s[d];
        if args.len() > 0 { name = "{name}<{self.argNames(args)}>"; }
        let e = ref self.ty.newEnum(d, self.modOf(d), name, args);
        self.ty.eIsResult[self.ty.info[e]] = d == self.resultDecl;
        ref self.ty.intern.put(key, e);
        if ref self.tooDeep(d, args, "enum") {
            // left without variants, so it instantiates nothing further
            self.ty.eResolved[self.ty.info[e]] = true;
            return e;
        }
        var concrete = true;
        for a in args { if self.ty.hasTypeParams(a) { concrete = false; } }
        if concrete { ref self.enumList.push(e); }
        e
    }

    // tooDeep reports (at generic struct or enum d) type arguments nested
    // deeper than MAX_TYPE_NESTING. A std generic only gets a looser limit:
    // the user generic that nests it (List<A<List<T>>> in A<T>) reaches
    // the limit soon after and is the one to blame.
    fn tooDeep(ref self, int d, view List<int> args, view str kind) : bool {
        let limit = self.nestingLimit(d);
        var deep = false;
        for a in args { if ref self.typeDepth(a) > limit { deep = true; } }
        let n = self.tr.s[d];
        if !deep {
            let sizeLimit = if limit > MAX_TYPE_NESTING { 4 * MAX_TYPE_SIZE } else { MAX_TYPE_SIZE };
            var big = false;
            for a in args { if ref self.typeSize(a) > sizeLimit { big = true; } }
            if !big { return false; }
            ref self.errf(d, "generic {kind} {n} is instantiated with a type argument made of over {sizeLimit} types: does it use itself with a type argument that grows each step (like {n}<(T, T)> in {n}<T>)?");
            if self.checkingFi >= 0 { ref self.quietFis.put(self.checkingFi, 1); }
            return true;
        }
        ref self.errf(d, "generic {kind} {n} is instantiated with type arguments nested over {limit} levels deep: does it use itself with an ever deeper type argument (like {n}<List<T>> in {n}<T>)?");
        if self.checkingFi >= 0 { ref self.quietFis.put(self.checkingFi, 1); }
        true
    }

    // typeDepth is how deep t nests type arguments and the elements of T?,
    // arrays, pointers, tuples and function types: 0 for int, 1 for
    // List<int>, 2 for List<int?>. Remembered, as a type can share its
    // parts (a tuple (T, T) of a big T).
    fn typeDepth(ref self, int t) : int {
        if t < 0 { return 0; }
        let have = self.tyDepth.get(t);
        if have >= 0 { return have; }
        let k = self.ty.kind[t];
        var d = 0;
        if k == types.T_NULLABLE || k == types.T_PTR || k == types.T_ARRAY || k == types.T_BUILTIN {
            if self.ty.elem[t] >= 0 { d = 1 + ref self.typeDepth(self.ty.elem[t]); }
        } else if k == types.T_TUPLE || k == types.T_STRUCT || k == types.T_ENUM || k == types.T_FUNC {
            var i = 0;
            while i < self.ty.ll[t] {
                // a function type's list alternates parameter modes and types
                if k != types.T_FUNC || i % 2 == 1 {
                    let x = 1 + ref self.typeDepth(self.ty.listAt(t, i));
                    if x > d { d = x; }
                }
                i += 1;
            }
            if k == types.T_FUNC && self.ty.elem[t] >= 0 {
                let x = 1 + ref self.typeDepth(self.ty.elem[t]);
                if x > d { d = x; }
            }
        }
        ref self.tyDepth.put(t, d);
        d
    }

    // typeSize is how many types t is made of, counting shared parts each
    // time they appear (so (T, T) is 1 + 2 * typeSize(T)), saturating past
    // what tooDeep allows. Remembered by type.
    fn typeSize(ref self, int t) : int {
        if t < 0 { return 0; }
        let have = self.tySize.get(t);
        if have >= 0 { return have; }
        let cap = 16 * MAX_TYPE_SIZE;
        let k = self.ty.kind[t];
        var n = 1;
        if k == types.T_NULLABLE || k == types.T_PTR || k == types.T_ARRAY || k == types.T_BUILTIN {
            if self.ty.elem[t] >= 0 { n += ref self.typeSize(self.ty.elem[t]); }
        } else if k == types.T_TUPLE || k == types.T_STRUCT || k == types.T_ENUM || k == types.T_FUNC {
            var i = 0;
            while i < self.ty.ll[t] && n <= cap {
                if k != types.T_FUNC || i % 2 == 1 { n += ref self.typeSize(self.ty.listAt(t, i)); }
                i += 1;
            }
            if k == types.T_FUNC && self.ty.elem[t] >= 0 { n += ref self.typeSize(self.ty.elem[t]); }
        }
        if n > cap { n = cap + 1; }
        ref self.tySize.put(t, n);
        n
    }

    fn nestingLimit(view self, int d) : int {
        let m = self.modOf(d);
        if m >= 0 && self.mIsStd[m] { 4 * MAX_TYPE_NESTING } else { MAX_TYPE_NESTING }
    }

    fn argNames(view self, view List<int> args) : str {
        var sb = StrBuf.new();
        var i = 0;
        while i < args.len() {
            if i > 0 { ref sb.write(", "); }
            ref sb.write(self.typeStr(args[i]));
            i += 1;
        }
        sb.str()
    }

    // declEnv binds a declaration's type parameters to args in a new env.
    fn declEnv(ref self, int decl, view List<int> args) : int {
        let e = ref self.newEnv();
        let names = self.typeParamNames(decl);
        var i = 0;
        while i < names.len() {
            if i < args.len() { ref self.envSet(e, names[i], args[i]); }
            i += 1;
        }
        e
    }

    // byValueStruct is the struct a field of type t holds inline while it
    // is still being resolved (-1 for none).
    fn byValueStruct(view self, int t) : int {
        let k = self.ty.kind[t];
        if k == types.T_STRUCT { return t; }
        if k == types.T_NULLABLE || k == types.T_ARRAY { return self.byValueStruct(self.ty.elem[t]); }
        if k == types.T_TUPLE {
            var i = 0;
            while i < self.ty.ll[t] {
                let st = self.byValueStruct(self.ty.listAt(t, i));
                if st >= 0 && self.ty.sResolving[self.ty.info[st]] && self.ty.sState[self.ty.info[st]] == 0 { return st; }
                i += 1;
            }
        }
        -1
    }

    fn structResolved(view self, int s) : bool { self.ty.sState[self.ty.info[s]] != 0 }

    fn resolveStruct(ref self, int s) {
        let si = self.ty.info[s];
        if self.ty.sState[si] != 0 || self.ty.sResolving[si] { return; }
        self.ty.sResolving[si] = true;
        let d = self.ty.sDecl[si];
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        let saveSelf = self.selfType;
        self.mod = self.modOf(d);
        self.scope = -1;
        self.env = ref self.declEnv(d, self.ty.listOf(s));
        self.selfType = s;
        if self.tr.a[d] >= 0 { ref self.resolveBase(s); }
        var own = self.declaresVirtual(s);
        let base = self.ty.sBase[si];
        if own && base >= 0 && !self.ty.sPoly[self.ty.info[base]] {
            ref self.errf(d, "{self.tr.s[d]} extends {self.typeStr(base)}, which has no virtual methods, so {self.tr.s[d]} can't add any: a family's virtual methods start in its first struct (declare one in {self.typeStr(self.ty.root(base))})");
            own = false;
        }
        self.ty.sPoly[si] = (base >= 0 && self.ty.sPoly[self.ty.info[base]]) || own;
        if self.ty.sPoly[si] && self.ty.sPacked[si] { ref self.errf(d, "a packed struct cannot have virtual methods"); }
        var pad = 0;
        var i = 0;
        while i < self.tr.count(d) {
            let fd = self.tr.kid(d, i);
            i += 1;
            if self.tr.kind[fd] != ast.N_FIELDDECL { continue; }
            if self.tr.s[fd] == "" {
                if self.tr.d.get(fd) >= 0 { pad += self.tr.d.get(fd); }
                continue;
            }
            let ft = ref self.resolveType(self.tr.a[fd]);
            if ft == types.K_VOID { continue; }
            let st = self.byValueStruct(ft);
            if st >= 0 && self.ty.sResolving[self.ty.info[st]] && self.ty.sState[self.ty.info[st]] == 0 {
                let sn = self.typeStr(st);
                ref self.errf(fd, "struct {self.tr.s[d]} contains itself by value; use Shared<{sn}> (or Shared<{sn}>? for an optional link)");
                continue;
            }
            if base >= 0 {
                let bf = self.ty.field(base, self.tr.s[fd]);
                if bf >= 0 {
                    ref self.errf(fd, "field {self.tr.s[fd]} is already in {self.typeStr(base)}, which {self.tr.s[d]} extends (declared at {self.posStr(self.ty.fPos[bf])})");
                    continue;
                }
            }
            // a duplicate field, reported by checkDupMembers
            if self.ty.field(s, self.tr.s[fd]) >= 0 { continue; }
            let f = ref self.ty.newField(self.tr.s[fd], ft, s);
            self.ty.fPriv[f] = self.tr.f[fd] & ast.FD_PRIV != 0;
            self.ty.fDefault[f] = self.tr.b[fd];
            self.ty.fAlign[f] = if self.tr.c[fd] >= 0 { self.tr.c[fd] } else { 0 };
            self.ty.fPadPre[f] = pad;
            self.ty.fIndex[f] = self.ty.sFields[si].len();
            self.ty.fPos[f] = fd;
            self.ty.fAttrs[f] = fd;
            pad = 0;
            ref self.ty.sFields[si].push(f);
            ref self.lintName(fd, self.tr.s[fd], "field");
        }
        self.ty.sTailPad[si] = pad;
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        self.selfType = saveSelf;
        self.ty.sState[si] = 1;
        self.ty.sResolving[si] = false;
        if !ref self.layoutStruct(s) { self.ty.sSize[si] = -1; }
        if base >= 0 && self.ty.sPoly[si] && self.ty.sSize[si] >= 0 {
            let r = self.ty.root(s);
            if self.ty.sAlign[si] > self.ty.sAlign[self.ty.info[r]] {
                ref self.errf(d, "{self.typeStr(s)} is aligned to {self.ty.sAlign[si]} bytes, more than {self.typeStr(r)} ({self.ty.sAlign[self.ty.info[r]]}): a struct with virtual methods can't raise its family's alignment");
            }
        }
        if self.typeParamCount(d) == 0 && (self.ty.sPoly[si] || base >= 0) { ref self.resolveVirtuals(s); }
    }

    // layoutStruct places the struct's own fields after its header (the
    // vtable pointer, or the whole base) and sets its size and alignment.
    fn layoutStruct(ref self, int s) : bool {
        ref self.laying.push(s);
        let ok = ref self.layoutFields(s);
        ref self.laying.pop();
        ok
    }

    fn layoutFields(ref self, int s) : bool {
        let si = self.ty.info[s];
        var off = 0;
        var maxA = 1;
        var first = 0;
        let base = self.ty.sBase[si];
        if base >= 0 {
            let bi = self.ty.info[base];
            if self.ty.sSize[bi] < 0 { return false; }
            off = self.ty.sSize[bi];
            maxA = self.ty.sAlign[bi];
            first = self.ty.sFields[bi].len();
        } else if self.ty.sPoly[si] {
            off = 8;
            maxA = 8;
        }
        let fields = self.ty.sFields[si];
        var i = first;
        while i < fields.len() {
            let f = fields[i];
            i += 1;
            let sz = ref self.sizeOf(self.ty.fType[f]);
            if sz < 0 { return false; }
            var al = self.lastAlign;
            off += self.ty.fPadPre[f];
            if self.ty.sPacked[si] { al = 1; }
            if self.ty.fAlign[f] > 0 { al = self.ty.fAlign[f]; }
            off = types.alignUp(off, al);
            self.ty.fOffset[f] = off;
            off += sz;
            if al > maxA { maxA = al; }
        }
        off += self.ty.sTailPad[si];
        off = ref self.placeLive(s, off);
        self.ty.sSize[si] = types.alignUp(off, maxA);
        self.ty.sAlign[si] = maxA;
        true
    }

    // placeLive gives s its live byte (see types.sLive) at off, or the one
    // in its base, and returns the offset after it.
    fn placeLive(ref self, int s, int off) : int {
        let si = self.ty.info[s];
        let base = self.ty.sBase[si];
        if base >= 0 && self.ty.sLive[self.ty.info[base]] >= 0 {
            self.ty.sLive[si] = self.ty.sLive[self.ty.info[base]];
            return off;
        }
        if !self.wantsLive(s) { return off; }
        self.ty.sLive[si] = off;
        off + 1
    }

    // wantsLive reports whether s needs its own live byte: it declares a
    // drop or clone method, has no vtable (whose pointer marks a live value
    // already) and isn't packed (its bytes are a fixed format). A struct
    // marked @zeroIsEmpty, whose all-zero value is empty and needs no
    // drop or clone (List, Shared), keeps using zero as moved-out instead.
    fn wantsLive(view self, int s) : bool {
        let si = self.ty.info[s];
        if self.ty.sPacked[si] || self.ty.sPoly[si] { return false; }
        if self.ownMethods(s, "drop") < 0 && self.ownMethods(s, "clone") < 0 { return false; }
        let d = self.ty.sDecl[si];
        if d >= 0 {
            var i = 0;
            while i < self.tr.count2(d) {
                if self.tr.s[self.tr.kid2(d, i)] == "zeroIsEmpty" { return false; }
                i += 1;
            }
        }
        true
    }

    // resolveBase resolves the struct s extends and takes its fields.
    fn resolveBase(ref self, int s) {
        let si = self.ty.info[s];
        let d = self.ty.sDecl[si];
        let bt = ref self.resolveType(self.tr.a[d]);
        if self.ty.kind[bt] != types.T_STRUCT {
            if bt != types.K_VOID { ref self.errf(d, "{self.tr.s[d]} can only extend a struct, not {self.typeStr(bt)}"); }
            return;
        }
        let bi = self.ty.info[bt];
        if self.ty.sDecl[bi] < 0 || self.ty.sMod[bi] < 0 {
            ref self.errf(d, "{self.tr.s[d]} cannot extend {self.typeStr(bt)}");
            return;
        }
        // a generic struct may extend a plain one (each instance is a
        // struct of the family); a generic one cannot be extended
        if self.ty.ll[bt] > 0 {
            ref self.errf(d, "generic structs cannot be extended yet ({self.tr.s[d]} : {self.typeStr(bt)})");
            return;
        }
        if self.tr.f[d] & ast.ST_PACKED != 0 || self.ty.sPacked[bi] {
            ref self.errf(d, "packed structs cannot extend or be extended ({self.tr.s[d]} : {self.typeStr(bt)})");
            return;
        }
        if self.ty.sResolving[bi] && self.ty.sState[bi] == 0 {
            ref self.errf(d, "{self.tr.s[d]} extends itself through {self.typeStr(bt)}");
            return;
        }
        ref self.resolveStruct(bt);
        if self.ty.extends(bt, s) {
            ref self.errf(d, "{self.tr.s[d]} extends itself through {self.typeStr(bt)}");
            return;
        }
        self.ty.sBase[si] = bt;
        ref self.ty.sSubs[bi].push(s);
        ref self.dropCache.clear();
        for f in self.ty.sFields[bi].clone() { ref self.ty.sFields[si].push(f); }
    }

    // ownMethodNames lists the names of the methods declared on s itself.
    fn ownMethodNames(view self, int s) : List<str> {
        let hi = self.headIdx.get(self.headOf(s));
        if hi < 0 { return List<str>(); }
        self.headNames[hi]
    }

    fn ownMethods(view self, int s, view str name) : int { self.methodEntries(self.headOf(s), name) }

    fn declaresVirtual(view self, int s) : bool {
        for n in self.ownMethodNames(s) {
            let mi = self.ownMethods(s, n);
            let fdList1 = self.methodFns[mi];
            for fd in fdList1 {
                if self.tr.f[fd] & ast.FN_VIRTUAL != 0 { return true; }
            }
        }
        false
    }

    fn hasSelf(view self, int fd) : bool { self.tr.c[fd] != ast.M_NONE }

    // resolveVirtuals builds s's virtual slots and the method it uses for
    // each, checking that overrides match what they replace.
    fn resolveVirtuals(ref self, int s) {
        let si = self.ty.info[s];
        if self.ty.sVirtDone[si] { return; }
        ref self.resolveStruct(s);
        if self.ty.sVirtDone[si] { return; }
        self.ty.sVirtDone[si] = true;
        let b = self.ty.sBase[si];
        if b >= 0 {
            ref self.resolveVirtuals(b);
            let bi = self.ty.info[b];
            for x in self.ty.sSlots[bi].clone() { ref self.ty.sSlots[si].push(x); }
            for x in self.ty.sImpls[bi].clone() { ref self.ty.sImpls[si].push(x); }
        }
        let names = sortStrs(self.ownMethodNames(s));
        for name in names {
            let mi = self.ownMethods(s, name);
            var withSelf = List<int>();
            let fdList2 = self.methodFns[mi];
            for fd in fdList2 {
                if self.hasSelf(fd) {
                    ref withSelf.push(fd);
                } else if self.tr.f[fd] & ast.FN_VIRTUAL != 0 {
                    ref self.errf(fd, "virtual fn {name} needs a receiver: view self or ref self");
                }
            }
            if withSelf.len() == 0 { continue; }
            let fd = withSelf[0];
            let virt = self.tr.f[fd] & ast.FN_VIRTUAL != 0;
            let slot = self.ty.slot(s, name);
            let isVirt = slot >= 0 || virt;
            if isVirt && withSelf.len() > 1 { ref self.errf(withSelf[1], "virtual fn {name} cannot be overloaded"); }
            if slot < 0 && !virt {
                if b >= 0 && name != "drop" && name != "clone" && name != "format" {
                    let owner = self.inheritedMethodOwner(b, name);
                    if owner >= 0 {
                        let os = self.typeStr(owner);
                        ref self.errf(fd, "{self.typeStr(s)}.{name} replaces {os}.{name}, which is not virtual; write `virtual fn {name}` in {os} to let structs that extend it replace it");
                    }
                }
                continue;
            }
            if self.tr.e.get(fd) >= 0 {
                ref self.errf(fd, "virtual fn {name} cannot have type parameters");
                continue;
            }
            if self.tr.c[fd] == ast.M_VALUE {
                ref self.errf(fd, "virtual fn {name} takes view self or ref self, not a copy");
                continue;
            }
            if self.tr.f[fd] & ast.FN_ASYNC != 0 {
                ref self.errf(fd, "virtual fn {name} cannot be async");
                continue;
            }
            if slot < 0 {
                let sl = self.ty.slName.len();
                ref self.ty.slName.push(name);
                ref self.ty.slIndex.push(self.ty.sSlots[si].len());
                ref self.ty.slDecl.push(fd);
                ref self.ty.slOwner.push(s);
                ref self.ty.sSlots[si].push(sl);
                ref self.ty.sImpls[si].push(ref self.newVImpl(fd, s));
                continue;
            }
            let owner = self.ty.slOwner[slot];
            if self.tr.b[fd] < 0 {
                ref self.errf(fd, "{self.typeStr(s)}.{name} overrides {self.typeStr(owner)}.{name}, so it needs a body");
            }
            let msg = ref self.overrideMismatch(slot, fd, s);
            if msg != "" {
                ref self.errf(fd, "{self.typeStr(s)}.{name} does not match {self.typeStr(owner)}.{name}: {msg}");
                continue;
            }
            self.ty.sImpls[si][self.ty.slIndex[slot]] = ref self.newVImpl(fd, s);
        }
        self.ty.sAbstract[si] = false;
        let imList3 = self.ty.sImpls[si];
        for im in imList3 {
            if self.tr.b[self.ty.viFn[im]] < 0 { self.ty.sAbstract[si] = true; }
        }
    }

    fn newVImpl(ref self, int fd, int owner) : int {
        let id = self.ty.viFn.len();
        ref self.ty.viFn.push(fd);
        ref self.ty.viOwner.push(owner);
        id
    }

    // overrideMismatch describes how fd, declared on s, differs from the
    // virtual method it replaces ("" when it matches).
    fn overrideMismatch(ref self, int slot, int fd, int s) : str {
        let sd = self.ty.slDecl[slot];
        if self.tr.c[fd] != self.tr.c[sd] {
            return "the receiver is {types.modePrefix(self.tr.c[fd])}self, not {types.modePrefix(self.tr.c[sd])}self";
        }
        if self.tr.count(fd) != self.tr.count(sd) {
            return "it takes {self.tr.count(fd)} parameter(s), not {self.tr.count(sd)}";
        }
        let be = ref self.newEnv();
        let bps = ref self.fnSigParams(sd, be, self.ty.slOwner[slot]);
        let bret = self.lastRet;
        let fe = ref self.newEnv();
        let ps = ref self.fnSigParams(fd, fe, s);
        let ret = self.lastRet;
        var i = 0;
        while i * 2 < ps.len() {
            if ps[2 * i] != bps[2 * i] || ps[2 * i + 1] != bps[2 * i + 1] {
                return "parameter {self.tr.s[self.tr.kid(fd, i)]} is {types.modePrefix(ps[2 * i])}{self.typeStr(ps[2 * i + 1])}, not {types.modePrefix(bps[2 * i])}{self.typeStr(bps[2 * i + 1])}";
            }
            i += 1;
        }
        if ret != bret { return "it returns {self.typeStr(ret)}, not {self.typeStr(bret)}"; }
        if (self.tr.f[fd] & ast.FN_UNSAFE) != (self.tr.f[sd] & ast.FN_UNSAFE) { return "one of them is unsafe"; }
        ""
    }

    // inheritedMethodOwner finds the struct on b or its bases that has a
    // method with self named name (-1 for none).
    fn inheritedMethodOwner(view self, int b, view str name) : int {
        var x = b;
        while x >= 0 {
            let mi = self.ownMethods(x, name);
            if mi >= 0 {
                for fd in self.methodFns[mi] { if self.hasSelf(fd) { return x; } }
            }
            x = self.ty.sBase[self.ty.info[x]];
        }
        -1
    }

    fn inheritedMethodFn(view self, int b, view str name) : int {
        var x = b;
        while x >= 0 {
            let mi = self.ownMethods(x, name);
            if mi >= 0 {
                for fd in self.methodFns[mi] { if self.hasSelf(fd) { return fd; } }
            }
            x = self.ty.sBase[self.ty.info[x]];
        }
        -1
    }

    fn resolveEnum(ref self, int e) {
        let ei = self.ty.info[e];
        if self.ty.eResolved[ei] { return; }
        self.ty.eResolved[ei] = true;
        let d = self.ty.eDecl[ei];
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        let saveSelf = self.selfType;
        self.mod = self.modOf(d);
        self.scope = -1;
        self.env = ref self.declEnv(d, self.ty.listOf(e));
        self.selfType = e;
        var i = 0;
        while i < self.tr.count(d) {
            let vd = self.tr.kid(d, i);
            if self.ty.variant(e, self.tr.s[vd]) >= 0 {
                // a duplicate variant, reported by checkDupMembers
                i += 1;
                continue;
            }
            let v = ref self.ty.newVariant(self.tr.s[vd], i, e);
            if self.tr.a[vd] >= 0 {
                let ft = ref self.resolveType(self.tr.a[vd]);
                self.ty.vFrom[v] = ft;
                let f = ref self.ty.newField("value", ft, -1);
                ref self.ty.vFields[v].push(f);
            }
            var j = 0;
            while j < self.tr.count(vd) {
                let p = self.tr.kid(vd, j);
                let ft = ref self.resolveType(self.tr.a[p]);
                if ft != types.K_VOID {
                    var n = self.tr.s[p];
                    if n == "" { n = "_{j}"; }
                    let f = ref self.ty.newField(n, ft, -1);
                    self.ty.fIndex[f] = self.ty.vFields[v].len();
                    self.ty.fAttrs[f] = p;
                    ref self.ty.vFields[v].push(f);
                }
                j += 1;
            }
            ref self.ty.eVariants[ei].push(v);
            i += 1;
        }
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        self.selfType = saveSelf;
    }
}

// ---------------------------------------------------------------- functions

impl Checker {
    // fnSigParams resolves a function's parameter modes and types (as
    // mode, type pairs) under env; the result type is left in lastRet.
    fn fnSigParams(ref self, int fd, int env, int selfT) : List<int> {
        var ps = List<int>();
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        let saveSelf = self.selfType;
        self.mod = self.modOf(fd);
        self.env = env;
        self.scope = -1;
        self.selfType = selfT;
        var i = 0;
        while i < self.tr.count(fd) {
            let p = self.tr.kid(fd, i);
            ref ps.push(self.tr.b[p]);
            ref ps.push(ref self.resolveType(self.tr.a[p]));
            i += 1;
        }
        var ret = types.K_VOID;
        if self.tr.a[fd] >= 0 { ret = ref self.resolveType(self.tr.a[fd]); }
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        self.selfType = saveSelf;
        self.lastRet = ret;
        ps
    }

    fn newInst(ref self, int fd, int env, int selfT, str key, int pos) : int {
        let id = self.fiDecl.len();
        ref self.fiDecl.push(fd);
        ref self.fiEnv.push(env);
        ref self.fiTypeArgs.push(List<int>());
        ref self.fiSelf.push(selfT);
        ref self.fiParams.push(List<int>());
        ref self.fiPTypes.push(List<int>());
        ref self.fiRet.push(types.K_VOID);
        ref self.fiBody.push(-1);
        ref self.fiCName.push("");
        ref self.fiChecked.push(false);
        ref self.fiQueued.push(false);
        ref self.fiCtx.push(-1);
        ref self.fiMod.push(self.modOf(fd));
        ref self.fiSelfSym.push(-1);
        ref self.fiGeneric.push(false);
        ref self.fiUsed.push(false);
        ref self.fiKey.push(key);
        ref self.fiPos.push(pos);
        ref self.fiParent.push(self.checkingFi);
        id
    }

    // instFn returns the instance of fd for the complete environment env
    // (impl and fn type parameters all bound).
    fn instFn(ref self, int fd, int env, int selfT, int pos) : int {
        var sb = StrBuf.new();
        ref sb.write("{fd}|");
        if env >= 0 {
            let names = sortStrs(self.envNames[env]);
            for n in names { ref sb.write("{n}={self.envGet(env, n)};"); }
        }
        if selfT >= 0 { ref sb.write("self={selfT}"); }
        let key = sb.str();
        let have = self.insts.get(key);
        if have >= 0 { return have; }
        let e = ref self.copyEnv(env);
        let fi = ref self.newInst(fd, e, selfT, key, pos);
        let tps = self.typeParamNodes(fd);
        for tp in tps { ref self.fiTypeArgs[fi].push(self.envGet(e, self.tr.s[tp])); }
        let im = self.fnImpl.get(fd);
        self.fiGeneric[fi] = tps.len() > 0 || (im >= 0 && self.typeParamCount(im) > 0);
        ref self.insts.put(key, fi);
        self.fiPTypes[fi] = ref self.fnSigParams(fd, e, selfT);
        self.fiRet[fi] = self.lastRet;
        for tp in tps {
            let t = self.envGet(e, self.tr.s[tp]);
            if t >= 0 { ref self.checkBounds(tp, t, pos); }
        }
        if self.fiGeneric[fi] && env >= 0 {
            let limit = self.nestingLimit(fd);
            var deep = false;
            for n in self.envNames[e] {
                if ref self.typeDepth(self.envGet(e, n)) > limit { deep = true; }
            }
            if !deep {
                let sizeLimit = if limit > MAX_TYPE_NESTING { 4 * MAX_TYPE_SIZE } else { MAX_TYPE_SIZE };
                var big = false;
                for n in self.envNames[e] {
                    if ref self.typeSize(self.envGet(e, n)) > sizeLimit { big = true; }
                }
                if big {
                    ref self.errf(pos, "generic fn {self.tr.s[fd]} is instantiated with a type argument made of over {sizeLimit} types: does it call itself with a type argument that grows each step (like {self.tr.s[fd]}<(T, T)> in {self.tr.s[fd]}<T>)?");
                    if self.checkingFi >= 0 { ref self.quietFis.put(self.checkingFi, 1); }
                    return fi;
                }
            }
            if deep {
                // its body is not checked, so it instantiates nothing further
                ref self.errf(pos, "generic fn {self.tr.s[fd]} is instantiated with type arguments nested over {limit} levels deep: does it call itself with an ever deeper type argument (like {self.tr.s[fd]}<List<T>> in {self.tr.s[fd]}<T>)?");
                if self.checkingFi >= 0 { ref self.quietFis.put(self.checkingFi, 1); }
                return fi;
            }
        }
        let body = self.tr.b[fd];
        if body >= 0 {
            if self.fiGeneric[fi] { self.fiBody[fi] = ref self.cloneExpr(body); } else { self.fiBody[fi] = body; }
        }
        if self.tr.f[fd] & ast.FN_TEST != 0 { ref self.tests.push(fi); }
        if self.tr.f[fd] & ast.FN_HOT != 0 { ref self.hot.push(fi); }
        ref self.enqueue(fi);
        fi
    }

    fn checkBounds(ref self, int tp, int t, int pos) {
        var i = 0;
        while i < self.tr.count(tp) {
            let b = self.tr.s[self.tr.kid(tp, i)];
            if !ref self.satisfies(t, b) {
                ref self.errf(pos, "{self.typeStr(t)} does not satisfy {b} (required by type parameter {self.tr.s[tp]})");
            }
            i += 1;
        }
    }

    fn satisfies(ref self, int t, view str bound) : bool {
        if bound == "Int" { return self.ty.isInt(t); }
        if bound == "Float" { return self.ty.isFloat(t); }
        if bound == "Num" { return self.ty.isNumeric(t); }
        if bound == "Ord" {
            if self.ty.isNumeric(t) || t == types.K_STR || self.ty.kindOf(t) == types.K_CHAR { return true; }
            // a type that defines opCmp is ordered, as < and > on it are
            let fi = ccall.findMethodQuiet(ref self, t, "opCmp");
            return fi >= 0 && self.fiPTypes[fi].len() == 2;
        }
        if bound == "Eq" || bound == "Hash" { return cexpr.hasEq(ref self, t); }
        if bound == "Vec" { return self.ty.isVec(t); }
        if bound == "Copy" { return !ref self.needsDrop(t); }
        if bound == "Any" || bound == "Send" || bound == "Fmt" || bound == "Arith" { return true; }
        // a struct: T must be it or extend it (T: Component)
        let r = cvirt.satisfiesStruct(ref self, t, bound);
        if r >= 0 { return r == 1; }
        true
    }

    fn enqueue(ref self, int fi) {
        if self.fiQueued[fi] { return; }
        self.fiQueued[fi] = true;
        ref self.queue.push(fi);
    }

    // checkAll checks the user modules and drains the instantiation queue.
    fn checkAll(ref self) {
        ref self.checkModules();
        ref self.finishChecks();
    }

    // checkModules checks the declarations and bodies of the user modules
    // from baseMods on, and what they instantiate. finishChecks then runs the
    // checks that need every body checked; until it does, more modules can be
    // loaded and checked on top (eanalysis.analyzeOn).
    fn checkModules(ref self) {
        cvirt.resolveFamilies(ref self);
        for m in self.checkedMods() {
            if m < self.baseMods { continue; }
            self.mod = m;
            let fList4 = self.mFiles[m];
            for f in fList4 {
                var di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    let k = self.tr.kind[d];
                    if k == ast.N_CONST {
                        cconst.constOf(ref self, self.scopeGet(self.mScope[m], self.tr.s[d]));
                    } else if k == ast.N_TYPEDECL {
                        let s = self.scopeGet(self.mScope[m], self.tr.s[d]);
                        if s >= 0 { ref self.resolveTypeDecl(s, d); }
                    }
                }
                // functions, structs, enums and impls, in the order Go's File lists them
                di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    if self.tr.kind[d] == ast.N_FN && self.tr.e.get(d) < 0 { ref self.instFn(d, ref self.newEnv(), -1, d); }
                }
                di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    if self.tr.kind[d] == ast.N_STRUCT && self.tr.e.get(d) < 0 {
                        let st = ref self.instStruct(d, List<int>());
                        ref self.resolveStruct(st);
                        ref self.structHooks(st);
                        ref self.checkFieldDefaults(st);
                    }
                }
                di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    if self.tr.kind[d] == ast.N_ENUM && self.tr.e.get(d) < 0 {
                        let et = ref self.instEnum(d, List<int>());
                        ref self.resolveEnum(et);
                        // lays it out, reporting one that contains itself by value
                        ref self.sizeOf(et);
                    }
                }
                di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    let k = self.tr.kind[d];
                    if k != ast.N_IMPL && !(k == ast.N_STRUCT && self.hasMethods(d)) { continue; }
                    if self.typeParamCount(d) > 0 { continue; }
                    let saveMod = self.mod;
                    let saveEnv = self.env;
                    let saveScope = self.scope;
                    let saveSelf = self.selfType;
                    self.mod = m;
                    self.scope = -1;
                    self.env = ref self.newEnv();
                    let selfT = ref self.implSelfType(d);
                    var i = 0;
                    while i < self.tr.count(d) {
                        let fd = self.tr.kid(d, i);
                        i += 1;
                        if self.tr.kind[fd] == ast.N_FN && self.tr.e.get(fd) < 0 { ref self.instFn(fd, ref self.newEnv(), selfT, fd); }
                    }
                    self.mod = saveMod;
                    self.env = saveEnv;
                    self.scope = saveScope;
                    self.selfType = saveSelf;
                }
            }
            self.mod = -1;
        }
        ref self.drain();
        for m in self.checkedMods() {
            if m < self.baseMods { continue; }
            self.mod = m;
            let fList5 = self.mFiles[m];
            for f in fList5 {
                var di = 0;
                while di < self.tr.count(f) {
                    let d = self.tr.kid(f, di);
                    di += 1;
                    if self.tr.kind[d] == ast.N_ASSERT {
                        self.scope = -1;
                        cconst.checkComptimeAssert(ref self, d);
                    }
                }
            }
        }
        self.mod = -1;
        ref self.drain();
    }

    // finishChecks runs the checks over every checked body: lambdas kept by
    // detached tasks, state shared with tasks, changes through ref
    // parameters, and the copy advice held for functions used as values.
    fn finishChecks(ref self) {
        cexpr.checkEscapingParams(ref self);
        ctask.checkTaskSharing(ref self);
        cstmt.checkRefChanges(ref self);
        // a function used as a value or spawned keeps its parameter modes: no advice
        var i = 0;
        while i < self.cwNode.len() {
            // nor for one the body changes, passes by ref or hands on whole
            if self.scPaths[self.universe].get("cexpr:fnval{self.cwFn[i]}") < 0 && self.cwOwned.get(self.cwNode[i]) < 0 { ref self.diag(self.cwNode[i], self.cwMsg[i], true); }
            i += 1;
        }
        ref self.cwNode.clear();
        ref self.cwFn.clear();
        ref self.cwMsg.clear();
    }

    fn hasMethods(view self, int sd) : bool {
        var i = 0;
        while i < self.tr.count(sd) {
            if self.tr.kind[self.tr.kid(sd, i)] == ast.N_FN { return true; }
            i += 1;
        }
        false
    }

    // implSelfType resolves the type an impl (or a struct's own methods)
    // is for, in the current environment.
    fn implSelfType(ref self, int im) : int {
        if self.tr.kind[im] == ast.N_STRUCT {
            var args = List<int>();
            for n in self.typeParamNames(im) {
                var t = self.envGet(self.env, n);
                if t < 0 { t = types.K_VOID; }
                ref args.push(t);
            }
            return ref self.instStruct(im, args);
        }
        ref self.resolveType(self.tr.a[im])
    }

    fn drain(ref self) {
        while self.queueHead < self.queue.len() {
            let fi = self.queue[self.queueHead];
            self.queueHead += 1;
            ref self.checkFnBody(fi);
        }
        var i = 0;
        while i < self.structList.len() {
            let s = self.structList[i];
            ref self.resolveStruct(s);
            ref self.structHooks(s);
            i += 1;
        }
        if self.queueHead < self.queue.len() { ref self.drain(); }
    }

    // checkedMods are the modules checkAll checks whole: the user's, then
    // alsoChecked.
    fn checkedMods(view self) : List<int> {
        var out = self.userMods();
        for m in self.alsoChecked {
            if !out.contains(m) { ref out.push(m); }
        }
        out
    }

    fn userMods(view self) : List<int> {
        var names = List<str>();
        var ids = List<int>();
        var i = 0;
        while i < self.mName.len() {
            if !self.mIsStd[i] {
                ref names.push(self.mName[i]);
                ref ids.push(i);
            }
            i += 1;
        }
        let sorted = sortStrs(names);
        var out = List<int>();
        for n in sorted {
            var j = 0;
            while j < names.len() {
                if names[j] == n { ref out.push(ids[j]); }
                j += 1;
            }
        }
        out
    }

    // structHooks finds user-defined drop, clone and format methods.
    fn structHooks(ref self, int s) {
        let si = self.ty.info[s];
        if self.ty.sHooksDone[si] { return; }
        self.ty.sHooksDone[si] = true;
        let d = self.ty.sDecl[si];
        for h in ["drop", "clone", "format"] {
            let fi = ccall.findMethod(ref self, s, h, d);
            if fi < 0 { continue; }
            if self.fiSelf[fi] != s && h != "format" { continue; }
            let fd = self.fiDecl[fi];
            if h == "drop" {
                if self.tr.c[fd] != ast.M_REF || self.fiPTypes[fi].len() != 0 {
                    ref self.errf(fd, "drop must be fn drop(ref self)");
                    continue;
                }
                self.ty.sDropHook[si] = fi;
            } else if h == "clone" {
                if self.fiRet[fi] != s || self.fiPTypes[fi].len() != 0 {
                    ref self.errf(fd, "clone must be fn clone(view self) : {self.typeStr(s)}");
                    continue;
                }
                self.ty.sCloneHook[si] = fi;
            } else {
                self.ty.sFormatHook[si] = fi;
            }
        }
    }

    fn checkFieldDefaults(ref self, int s) {
        let saveScope = self.scope;
        let saveMod = self.mod;
        self.scope = -1;
        self.mod = self.ty.sMod[self.ty.info[s]];
        let fList6 = self.ty.sFields[self.ty.info[s]];
        for f in fList6 {
            // an inherited field's default is checked with its own struct, in its module
            let o = self.ty.fOwner[f];
            if o >= 0 && o != s { continue; }
            let def = self.ty.fDefault[f];
            if def >= 0 {
                let x = ref self.cloneExpr(def);
                cexpr.check(ref self, x, self.ty.fType[f]);
                cexpr.coerce(ref self, x, self.ty.fType[f], false);
            }
        }
        self.mod = saveMod;
        self.scope = saveScope;
    }

    // scalarType reports whether t is passed in a register.
    fn scalarType(ref self, int t) : bool {
        let k = self.ty.kind[t];
        if k == types.T_PRIM { return t != types.K_STR; }
        if k == types.T_RANGED || k == types.T_DISTINCT || k == types.T_PTR || k == types.T_CFN { return true; }
        if k == types.T_ENUM {
            ref self.resolveEnum(t);
            return !self.ty.hasPayload(t);
        }
        false
    }

    fn checkFnBody(ref self, int fi) {
        if self.fiChecked[fi] { return; }
        self.fiChecked[fi] = true;
        let fd = self.fiDecl[fi];
        let saveMod = self.mod;
        let saveEnv = self.env;
        let saveScope = self.scope;
        let saveCur = self.cur;
        let saveSelf = self.selfType;
        let saveUnsafe = self.unsafeN;
        let saveFi = self.checkingFi;
        let saveSlices = self.slices.len();
        self.checkingFi = fi;
        let fl = self.tr.f[fd];
        let m = self.modOf(fd);
        self.mod = m;
        self.env = self.fiEnv[fi];
        self.selfType = self.fiSelf[fi];
        self.unsafeN = 0;
        if fl & (ast.FN_UNSAFE | ast.FN_EXTERNC) != 0 { self.unsafeN = 1; }
        let ctx = ref self.newCtx(CX_FN, -1, self.fiRet[fi]);
        self.cxAsync[ctx] = fl & ast.FN_ASYNC != 0;
        self.cxInst[ctx] = fi;
        self.cxUnsafe[ctx] = fl & ast.FN_UNSAFE != 0;
        self.fiCtx[fi] = ctx;
        self.cur = ctx;
        self.scope = ref self.newScope(self.mScope[m]);
        if self.hasSelf(fd) {
            let s = ref self.newSym("self", S_VAR, self.fiSelf[fi]);
            self.syIsParam[s] = true;
            self.syMode[s] = self.tr.c[fd];
            self.syIsSelf[s] = true;
            self.syMutable[s] = self.tr.c[fd] != ast.M_VIEW;
            ref self.scopePut(self.scope, "self", s);
            self.fiSelfSym[fi] = s;
        }
        var i = 0;
        while i < self.tr.count(fd) {
            let p = self.tr.kid(fd, i);
            let pt = self.fiPTypes[fi][2 * i + 1];
            let s = ref self.newSym(self.tr.s[p], S_VAR, pt);
            self.syIsParam[s] = true;
            self.syMode[s] = self.tr.b[p];
            self.syMutable[s] = self.tr.b[p] != ast.M_VIEW;
            self.syPos[s] = p;
            if self.scopeGet(self.scope, self.tr.s[p]) >= 0 { ref self.errf(p, "duplicate parameter {self.tr.s[p]}"); }
            ref self.scopePut(self.scope, self.tr.s[p], s);
            ref self.fiParams[fi].push(s);
            if self.tr.b[p] == ast.M_VALUE { cstmt.paramMoves(ref self, s); }
            ref self.lintName(p, self.tr.s[p], "var");
            if self.tr.b[p] == ast.M_VALUE && fl & ast.FN_EXTERNC == 0 {
                let sz = ref self.sizeOf(pt);
                // once per parameter: a generic's instances share it
                if sz > 64 && !(self.mod >= 0 && self.mIsStd[self.mod]) && !self.cwNode.contains(p) {
                    ref self.cwNode.push(p);
                    ref self.cwFn.push(fd);
                    ref self.cwMsg.push("parameter {self.tr.s[p]} copies {sz} bytes; consider `view {self.typeStr(pt)} {self.tr.s[p]}`");
                }
            }
            if self.tr.c[p] >= 0 {
                let x = ref self.cloneExpr(self.tr.c[p]);
                cexpr.check(ref self, x, pt);
                cexpr.coerce(ref self, x, pt, false);
            }
            i += 1;
        }
        var done = false;
        if fl & ast.FN_EXPORTC != 0 {
            i = 0;
            while i < self.tr.count(fd) {
                let t = self.fiPTypes[fi][2 * i + 1];
                if ref self.needsDrop( t) {
                    ref self.errf(self.tr.kid(fd, i), "an export c fn parameter cannot own memory ({self.typeStr(t)} is not a C type)");
                }
                i += 1;
            }
            if ref self.needsDrop( self.fiRet[fi]) {
                ref self.errf(fd, "an export c fn result cannot own memory ({self.typeStr(self.fiRet[fi])} is not a C type)");
            }
        }
        if fl & ast.FN_EXTERNC != 0 || self.tr.b[fd] < 0 { done = true; }
        if !done {
            if fl & ast.FN_HOT != 0 && !self.mIsStd[m] {
                ref self.warnf(fd, "@hot: hot reload is not implemented yet; {self.tr.s[fd]} compiles as a normal function");
            }
            if self.tr.s[fd] == "main" && self.fnImpl.get(fd) < 0 && m == self.main {
                let r = self.fiRet[fi];
                var ok = r == types.K_VOID || r == types.K_I32 || r == types.K_I64;
                if self.ty.isResult(r) {
                    let o = self.ty.resultOk(r);
                    if o == types.K_VOID || o == types.K_I32 || o == types.K_I64 { ok = true; }
                }
                if !ok || self.fiParams[fi].len() > 0 { ref self.errf(fd, "main must be fn main() with return type void, int, or void ! E"); }
            }
            ref self.checkBody(self.fiBody[fi], self.fiRet[fi], fd);
        }
        self.mod = saveMod;
        self.env = saveEnv;
        self.scope = saveScope;
        self.cur = saveCur;
        self.selfType = saveSelf;
        self.unsafeN = saveUnsafe;
        self.checkingFi = saveFi;
        ref self.slices.truncate(saveSlices);
    }

    // checkBody checks a function or lambda body against its return type.
    fn checkBody(ref self, int body, int ret, int pos) {
        if self.tr.kind[body] == ast.N_BLOCK {
            cstmt.checkBlock(ref self, body, ret, true);
            let tail = self.tr.a[body];
            if tail >= 0 {
                cexpr.coerceReturn(ref self, tail, ret);
            } else if ret != types.K_VOID && !self.hasFlag(body, NF_DIVERGES) {
                if self.ty.isResult(ret) && self.ty.resultOk(ret) == types.K_VOID { return; }
                ref self.errf(pos, "missing return: function returns {self.typeStr(ret)} but control reaches the end of its body");
            }
            return;
        }
        ref self.moveStmts.push(body);
        cexpr.check(ref self, body, ret);
        ref self.moveStmts.pop();
        cexpr.coerceReturn(ref self, body, ret);
    }

    // ---------------------------------------------------------------- AST cloning

    // cloneExpr copies the subtree at n into new nodes (declarations stay
    // shared, as in Go's cloneExpr).
    fn cloneExpr(ref self, int n) : int {
        if n < 0 { return -1; }
        let r = ref self.cloneNode(n);
        ref self.grow();
        r
    }

    fn cloneNode(ref self, int n) : int {
        let k = self.tr.kind[n];
        let id = ref self.tr.node(k, self.tr.pos[n]);
        self.tr.f[id] = self.tr.f[n];
        self.tr.s[id] = self.tr.s[n];
        ref self.tr.s2.set(id, self.tr.s2.get(n));
        // children first: a slot may name one of them (N_INDEX's b is its
        // first index), and must then name the same clone
        var orig = List<int>();
        var copies = List<int>();
        if self.tr.lcount[n] > 0 {
            var kids = List<int>();
            var i = 0;
            while i < self.tr.lcount[n] {
                let x = self.tr.kid(n, i);
                let cx = ref self.cloneNode(x);
                ref kids.push(cx);
                ref orig.push(x);
                ref copies.push(cx);
                i += 1;
            }
            ref self.tr.setList(id, kids);
        }
        if self.tr.lcount2.get(n) > 0 {
            var kids = List<int>();
            var i = 0;
            while i < self.tr.lcount2.get(n) {
                let x = self.tr.kid2(n, i);
                let cx = ref self.cloneNode(x);
                ref kids.push(cx);
                ref orig.push(x);
                ref copies.push(cx);
                i += 1;
            }
            ref self.tr.setList2(id, kids);
        }
        let vs = valueSlots(k);
        let a = ref self.cloneSlotIn(self.tr.a[n], vs & 1 != 0, orig, copies);
        self.tr.a[id] = a;
        let b = ref self.cloneSlotIn(self.tr.b[n], vs & 2 != 0, orig, copies);
        self.tr.b[id] = b;
        let c = ref self.cloneSlotIn(self.tr.c[n], vs & 4 != 0, orig, copies);
        self.tr.c[id] = c;
        let d = ref self.cloneSlotIn(self.tr.d.get(n), vs & 8 != 0, orig, copies);
        ref self.tr.d.set(id, d);
        let e = ref self.cloneSlotIn(self.tr.e.get(n), vs & 16 != 0, orig, copies);
        ref self.tr.e.set(id, e);
        if k == ast.N_FN || k == ast.N_LAMBDA { ref self.tr.d.set(id, self.tr.kind.len()); }
        id
    }

    fn cloneSlotIn(ref self, int v, bool isValue, view List<int> orig, view List<int> copies) : int {
        if isValue || v < 0 { return v; }
        var i = 0;
        while i < orig.len() {
            if orig[i] == v { return copies[i]; }
            i += 1;
        }
        ref self.cloneNode(v)
    }

    fn cloneSlot(ref self, int v, bool isValue) : int {
        if isValue || v < 0 { return v; }
        ref self.cloneNode(v)
    }

    // ---------------------------------------------------------------- sizes

    // sizeOf is the size of t in bytes (-1 when unknown, as for opaque C
    // types); its alignment is left in lastAlign.
    fn sizeOf(ref self, int t) : int {
        let k = self.ty.kind[t];
        if k == types.T_PRIM {
            self.lastAlign = types.primAlign(t);
            return types.primSize(t);
        }
        if k == types.T_RANGED || k == types.T_DISTINCT { return ref self.sizeOf(self.ty.elem[t]); }
        if k == types.T_PTR || k == types.T_CFN {
            self.lastAlign = 8;
            return 8;
        }
        if k == types.T_FUNC {
            self.lastAlign = 8;
            return 16;
        }
        if k == types.T_BUILTIN {
            self.lastAlign = 8;
            if self.ty.name[t] == "Slice" { return 16; }
            return 8;
        }
        if k == types.T_NULLABLE {
            if self.ptrNullable(t) {
                self.lastAlign = 8;
                return 8;
            }
            let s = ref self.sizeOf(self.ty.elem[t]);
            if self.nicheNullable(t) { return s; }
            if s < 0 { return -1; }
            let a = self.lastAlign;
            self.lastAlign = a;
            return types.alignUp(s + 1, a);
        }
        if k == types.T_ARRAY {
            let s = ref self.sizeOf(self.ty.elem[t]);
            if s < 0 { return -1; }
            return s * self.ty.n[t];
        }
        if k == types.T_TUPLE {
            var off = 0;
            var maxA = 1;
            var i = 0;
            while i < self.ty.ll[t] {
                let s = ref self.sizeOf(self.ty.listAt(t, i));
                if s < 0 { return -1; }
                let a = self.lastAlign;
                off = types.alignUp(off, a) + s;
                if a > maxA { maxA = a; }
                i += 1;
            }
            self.lastAlign = maxA;
            return types.alignUp(off, maxA);
        }
        if k == types.T_STRUCT {
            if self.laying.contains(t) {
                let si0 = self.ty.info[t];
                let d = self.ty.sDecl[si0];
                let sn = self.typeStr(t);
                if d >= 0 { ref self.errf(d, "struct {sn} contains itself by value through {self.typeStr(self.laying[self.laying.len() - 1])}; use Shared<{sn}> (or Shared<{sn}>? for an optional link)"); }
                return -1;
            }
            ref self.resolveStruct(t);
            let si = self.ty.info[t];
            if self.ty.sSize[si] < 0 { return -1; }
            self.lastAlign = self.ty.sAlign[si];
            return self.ty.sSize[si];
        }
        if k == types.T_ENUM {
            ref self.resolveEnum(t);
            if !self.ty.hasPayload(t) {
                self.lastAlign = 4;
                return 4;
            }
            if self.laying.contains(t) {
                let d = self.ty.eDecl[self.ty.info[t]];
                let en = self.typeStr(t);
                if d >= 0 {
                    if self.laying[self.laying.len() - 1] == t {
                        ref self.errf(d, "enum {en} contains itself by value; use Shared<{en}> (or Shared<{en}>? for an optional link)");
                    } else {
                        ref self.errf(d, "enum {en} contains itself by value through {self.typeStr(self.laying[self.laying.len() - 1])}; use Shared<{en}> (or Shared<{en}>? for an optional link)");
                    }
                }
                return -1;
            }
            ref self.laying.push(t);
            let s = ref self.enumSize(t);
            ref self.laying.pop();
            return s;
        }
        if k == types.T_CNAMED { return cimport.cNamedSize(ref self, t); }
        -1
    }

    // enumSize is the size of enum t with payloads: a 4-byte tag, then
    // room for the largest variant's fields.
    fn enumSize(ref self, int t) : int {
        var maxS = 0;
        var maxA = 4;
        for v in self.ty.enumVariants(t) {
            var off = 0;
            var va = 1;
            let fList7 = self.ty.vFields[v];
            for f in fList7 {
                let s = ref self.sizeOf(self.ty.fType[f]);
                if s < 0 { return -1; }
                let a = self.lastAlign;
                off = types.alignUp(off, a) + s;
                if a > va { va = a; }
            }
            off = types.alignUp(off, va);
            if off > maxS { maxS = off; }
            if va > maxA { maxA = va; }
        }
        self.lastAlign = maxA;
        types.alignUp(types.alignUp(4, maxA) + maxS, maxA)
    }

    // nicheNullable reports whether t is a nullable with no flag: null is
    // the all-zero value, told apart by a zero first word. These are
    // Shared<T>? and Weak<T>? (ptrNullable) and str? (and a ranged or
    // distinct str's), since a live str never has a null data pointer: an
    // empty one points at an empty literal, and a declaration without an
    // initializer stores that literal (lstmt.zeroInit).
    fn nicheNullable(view self, int t) : bool {
        if self.ty.kind[t] != types.T_NULLABLE { return false; }
        self.strNullable(t) || self.ptrNullable(t)
    }

    // strNullable reports whether t is str? (or a ranged or distinct
    // str's T?), one str with null as the null data pointer.
    fn strNullable(view self, int t) : bool {
        if self.ty.kind[t] != types.T_NULLABLE { return false; }
        var e = self.ty.elem[t];
        while self.ty.kind[e] == types.T_RANGED || self.ty.kind[e] == types.T_DISTINCT { e = self.ty.elem[e]; }
        e == types.K_STR
    }

    // ptrNullable reports whether t is a Shared<T>? or Weak<T>? stored as
    // a plain pointer (null is the null pointer).
    fn ptrNullable(view self, int t) : bool {
        if self.ty.kind[t] != types.T_NULLABLE { return false; }
        let st = self.ty.elem[t];
        if self.ty.kind[st] != types.T_STRUCT { return false; }
        let si = self.ty.info[st];
        let d = self.ty.sDecl[si];
        let m = self.ty.sMod[si];
        if d < 0 || m < 0 || !self.mIsStd[m] { return false; }
        let n = self.tr.s[d];
        if n != "Shared" && n != "Weak" { return false; }
        var fields = 0;
        var i = 0;
        while i < self.tr.count(d) {
            if self.tr.kind[self.tr.kid(d, i)] == ast.N_FIELDDECL { fields += 1; }
            i += 1;
        }
        fields == 1
    }

    // ---------------------------------------------------------------- substitution and unification

    fn subst(ref self, int t, int env) : int {
        if t < 0 || self.envLen(env) == 0 { return t; }
        let k = self.ty.kind[t];
        if k == types.T_TPARAM {
            let r = self.envGet(env, self.ty.name[t]);
            if r >= 0 { return r; }
            return t;
        }
        if k == types.T_NULLABLE { return ref self.ty.mkNullable(ref self.subst(self.ty.elem[t], env)); }
        if k == types.T_PTR { return ref self.ty.mkPtr(ref self.subst(self.ty.elem[t], env)); }
        if k == types.T_ARRAY { return ref self.ty.mkArray(self.ty.n[t], ref self.subst(self.ty.elem[t], env)); }
        if k == types.T_TUPLE {
            var es = List<int>();
            for e in self.ty.listOf(t) { ref es.push(ref self.subst(e, env)); }
            return ref self.ty.mkTuple(es);
        }
        if k == types.T_FUNC {
            var ps = List<int>();
            let l = self.ty.listOf(t);
            var i = 0;
            while i < l.len() {
                ref ps.push(l[i]);
                ref ps.push(ref self.subst(l[i + 1], env));
                i += 2;
            }
            return ref self.ty.mkFunc(ps, ref self.subst(self.ty.elem[t], env));
        }
        if k == types.T_BUILTIN {
            if self.ty.elem[t] < 0 { return t; }
            return ref self.ty.mkBuiltin(self.ty.name[t], ref self.subst(self.ty.elem[t], env));
        }
        if k == types.T_STRUCT || k == types.T_ENUM {
            if self.ty.ll[t] == 0 { return t; }
            var as = List<int>();
            for a in self.ty.listOf(t) { ref as.push(ref self.subst(a, env)); }
            if k == types.T_STRUCT { return ref self.instStruct(self.ty.n[t], as); }
            return ref self.instEnum(self.ty.n[t], as);
        }
        t
    }

    // unifyArg is unify for an argument of type t passed to a parameter of
    // type p: a MutSlice<U> argument also fits a Slice<T> parameter, as it
    // converts to Slice<U>.
    fn unifyArg(ref self, int p, int t, int env) : bool {
        if p >= 0 && t >= 0 && ccall.stdSliceKind(self, p) == "Slice" && ccall.stdSliceKind(self, t) == "MutSlice" {
            return ref self.unify(self.ty.listAt(p, 0), self.ty.listAt(t, 0), env);
        }
        ref self.unify(p, t, env)
    }

    // unify matches pattern p against t, binding p's type parameters in env.
    fn unify(ref self, int p, int t, int env) : bool {
        if p == t { return true; }
        if p < 0 || t < 0 { return false; }
        let k = self.ty.kind[p];
        if k == types.T_TPARAM {
            let name = self.ty.name[p];
            let b = self.envGet(env, name);
            if b >= 0 { return b == t; }
            if t == types.K_UINT || t == types.K_UFLOAT || t == types.K_NULL || t == types.K_NEVER { return true; }
            ref self.envSet(env, name, t);
            return true;
        }
        let tk = self.ty.kind[t];
        if k == types.T_NULLABLE {
            if tk == types.T_NULLABLE { return ref self.unify(self.ty.elem[p], self.ty.elem[t], env); }
            return ref self.unify(self.ty.elem[p], t, env);
        }
        if k == types.T_PTR { return tk == types.T_PTR && ref self.unify(self.ty.elem[p], self.ty.elem[t], env); }
        if k == types.T_ARRAY { return tk == types.T_ARRAY && self.ty.n[t] == self.ty.n[p] && ref self.unify(self.ty.elem[p], self.ty.elem[t], env); }
        if k == types.T_TUPLE || k == types.T_STRUCT || k == types.T_ENUM {
            if tk != k || self.ty.ll[t] != self.ty.ll[p] { return false; }
            if k != types.T_TUPLE && self.ty.n[t] != self.ty.n[p] { return false; }
            var i = 0;
            while i < self.ty.ll[p] {
                if !ref self.unify(self.ty.listAt(p, i), self.ty.listAt(t, i), env) { return false; }
                i += 1;
            }
            return true;
        }
        if k == types.T_FUNC {
            if tk != types.T_FUNC || self.ty.ll[t] != self.ty.ll[p] { return false; }
            var i = 1;
            while i < self.ty.ll[p] {
                if !ref self.unify(self.ty.listAt(p, i), self.ty.listAt(t, i), env) { return false; }
                i += 2;
            }
            return ref self.unify(self.ty.elem[p], self.ty.elem[t], env);
        }
        if k == types.T_BUILTIN {
            if tk != types.T_BUILTIN || self.ty.name[t] != self.ty.name[p] { return false; }
            if self.ty.elem[p] < 0 { return self.ty.elem[t] < 0; }
            return ref self.unify(self.ty.elem[p], self.ty.elem[t], env);
        }
        false
    }
}

// valueSlots says which of a node's slots a..e (bits 1, 2, 4, 8, 16) hold
// plain values rather than child nodes.
fn valueSlots(int k) : int {
    if k == ast.N_INT || k == ast.N_CHAR || k == ast.N_UNARY || k == ast.N_BINARY || k == ast.N_ASSIGN || k == ast.N_REDUCE || k == ast.N_PLACE { return 1; }
    if k == ast.N_BOOL || k == ast.N_PINT { return 3; }
    if k == ast.N_PRANGE { return 7; }
    if k == ast.N_RANGE || k == ast.N_TYPETEST || k == ast.N_LET { return 4; }
    if k == ast.N_FN { return 12; }
    if k == ast.N_PARAM || k == ast.N_TPARAM { return 2; }
    if k == ast.N_FIELDDECL { return 12; }
    if k == ast.N_TYPEDECL || k == ast.N_FORRANGE || k == ast.N_LAMBDA { return 8; }
    0
}

// ---------------------------------------------------------------- drop analysis

impl Checker {
    fn needsDrop(ref self, int t) : bool {
        if t < 0 { return false; }
        if t < self.dropCache.len() && self.dropCache[t] >= 0 { return self.dropCache[t] == 1; }
        let r = ref self.needsDropCompute(t);
        if self.dropping.len() == 0 {
            while self.dropCache.len() <= t { ref self.dropCache.push(-1); }
            self.dropCache[t] = r ? 1 : 0;
        }
        r
    }

    fn needsDropCompute(ref self, int t) : bool {
        let k = self.ty.kind[t];
        if k == types.T_PRIM { return t == types.K_STR; }
        if k == types.T_STRUCT || k == types.T_ENUM {
            if self.dropping.contains(t) { return false; }
            ref self.dropping.push(t);
            let r = ref self.needsDropNamed(t);
            ref self.dropping.pop();
            return r;
        }
        if k == types.T_NULLABLE || k == types.T_ARRAY || k == types.T_RANGED || k == types.T_DISTINCT { return ref self.needsDrop(self.ty.elem[t]); }
        if k == types.T_TUPLE {
            var i = 0;
            while i < self.ty.ll[t] {
                if ref self.needsDrop(self.ty.listAt(t, i)) { return true; }
                i += 1;
            }
        }
        false
    }

    // needsDropNamed is needsDrop for a struct or enum.
    fn needsDropNamed(ref self, int t) : bool {
        let k = self.ty.kind[t];
        if k == types.T_STRUCT {
            ref self.resolveStruct(t);
            ref self.structHooks(t);
            let si = self.ty.info[t];
            if self.ty.sPoly[si] && self.ty.sSubs[si].len() > 0 { return ref self.familyNeedsDrop(t); }
            return ref self.needsDropExact(t);
        }
        if k == types.T_ENUM {
            ref self.resolveEnum(t);
            let ei = self.ty.info[t];
            var vi = 0;
            while vi < self.ty.eVariants[ei].len() {
                let v = self.ty.eVariants[ei][vi];
                var fi = 0;
                while fi < self.ty.vFields[v].len() {
                    if ref self.needsDrop(self.ty.fType[self.ty.vFields[v][fi]]) { return true; }
                    fi += 1;
                }
                vi += 1;
            }
        }
        false
    }

    fn familyNeedsDrop(ref self, int st) : bool {
        if ref self.needsDropExact(st) { return true; }
        let si = self.ty.info[st];
        var i = 0;
        while i < self.ty.sSubs[si].len() {
            if ref self.familyNeedsDrop(self.ty.sSubs[si][i]) { return true; }
            i += 1;
        }
        false
    }

    // needsDropExact reports whether a value of exactly type st needs dropping.
    fn needsDropExact(ref self, int st) : bool {
        ref self.resolveStruct(st);
        var x = st;
        while x >= 0 {
            ref self.structHooks(x);
            if self.ty.sDropHook[self.ty.info[x]] >= 0 { return true; }
            x = self.ty.sBase[self.ty.info[x]];
        }
        let si = self.ty.info[st];
        var i = 0;
        while i < self.ty.sFields[si].len() {
            if ref self.needsDrop(self.ty.fType[self.ty.sFields[si][i]]) { return true; }
            i += 1;
        }
        false
    }
}

// lastSep is the index of a path's last separator: / and, on Windows, \ too; -1 for none.
fn lastSep(view str p) : int {
    var i = p.len() - 1;
    while i >= 0 {
        if fpath.isSep(p.byteAt(i)) { return i; }
        i -= 1;
    }
    -1
}

// absDir is Go's filepath.Abs of a directory: joined to the working
// directory (os.Getwd: $PWD when it names it) and cleaned.
fn absDir(view str dir) : str {
    var err = "";
    let a = fpath.abs(dir, ref err);
    if err != "" { return "{dir}"; }
    a
}

// cleanPath is Go's filepath.Clean of an absolute path.
fn cleanPath(view str p) : str {
    var parts = List<str>();
    for seg in p.split("/") {
        if seg == "" || seg == "." { continue; }
        if seg == ".." {
            if parts.len() > 0 { ref parts.pop(); }
            continue;
        }
        ref parts.push(seg);
    }
    if parts.len() == 0 { return "/"; }
    var sb = StrBuf.new();
    for seg in parts {
        ref sb.write("/");
        ref sb.write(seg);
    }
    sb.str()
}
