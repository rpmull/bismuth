// interp: executes IR directly over a simulated byte-addressable memory
// (a port of compiler/ir/interp.go, and of cmd/bic/interp.go's runInterp,
// which runs a program's main the way `bic run --interp` does). It is the
// semantic oracle for optimizer tests: it detects undefined behaviour
// (out-of-bounds or use-after-free accesses, branching on undef, division
// by zero, reaching Unreachable, ...) and reports it as a trap.
//
// Addresses are (object id << 32) | offset; object 0 is the null object.
// Every global, alloca, heap block and function gets its own object, so any
// access outside an object's bounds is detected.
//
// Undef tracking: values derived from OpUndef, from uninitialised memory or
// from undefined conversions carry an "undef" mark (like LLVM poison), a
// mask of undefined bytes (bit i = byte i). The mark propagates through
// pure ops and memory; it becomes an error only when it is observed
// (branch, address, divisor, extern call argument).
//
// Errors. Go returns an error from every step; here the Interpreter
// records it (failed, msg = Go's err.Error(), and for exit(code) exited
// and exitCode) and every step returns at once when failed is set.
// Go's Externs map of closures is the driverExterns switch: runInterp
// turns on the overrides cmd/bic installs.

import util;
import mir.ir;
import mir.eval;
import mir.gofmt;
import mir.gomath;
import mir.print as irp;

const OBJ_NULL = 0;
const OBJ_GLOBAL = 1;
const OBJ_STACK = 2;
const OBJ_HEAP = 3;
const OBJ_FUNC = 4;

// extern ids (Go's builtinExterns, then cmd/bic's overrides)
const X_NONE = -1;
const X_MALLOC = 1;
const X_CALLOC = 2;
const X_REALLOC = 3;
const X_FREE = 4;
const X_MEMCPY = 5;
const X_MEMMOVE = 6;
const X_MEMSET = 7;
const X_MEMCMP = 8;
const X_STRLEN = 9;
const X_STRCMP = 10;
const X_WRITE = 11;
const X_PUTS = 12;
const X_PUTCHAR = 13;
const X_PRINTF = 14;
const X_SNPRINTF = 15;
const X_SPRINTF = 16;
const X_STRTOD = 17;
const X_SYSCONF = 18;
const X_ISATTY = 19;
const X_ABORT = 20;
const X_EXIT = 21;
// one-argument f64 math: X_MATH1 + gomath.M_* ; two-argument: X_MATH2 + ...
const X_MATH1 = 100;
const X_MATH2 = 200;
// cmd/bic
const X_ZERO = 300;
const X_ERRNO = 301;
const X_CSNPRINTF = 302;
const X_CSTRTOD = 303;
const X_POWF = 304;
// one-argument f32 math (computed in f64): X_F32 + gomath.M_*
const X_F32 = 400;
// two-argument f32 math (computed in f64): X_F32_2 + gomath.M_*
const X_F32_2 = 450;

struct Interpreter {
    int maxSteps;
    int maxDepth;
    int steps;
    int ops;
    // profileOn accumulates executed values per function (index in m.funcs)
    bool profileOn;
    List<int> profile;
    StrBuf stdout;
    StrBuf stderr;
    // driverExterns adds cmd/bic's externs (Go's it.Externs in runInterp)
    bool driverExterns;

    // memory objects
    // oMem: an object's bytes, then one definedness byte per byte (1:
    // defined); oFlags: its kind | 8 (read-only) | 16 (dead); oTag: its
    // name, an index in oNames when >= 0, else -1 - (fn << 32 | v + 2) for
    // alloca v (by-value copy when v is -2) of function fn. Function
    // objects come first: function fi is object fi + 1.
    List<List<u8>> oMem;
    List<u8> oFlags;
    List<int> oTag;
    List<str> oNames;

    util.StrMap symObj;
    util.StrMap funcs;
    List<str> funcNames;
    List<int> externOf;
    int depth;

    // error state
    bool failed;
    str msg;
    bool exited;
    int exitCode;
    // the undef mask of the last call's result, and of the last load
    int rUnd;
    int lUnd;
    // span's result
    int spId;
    int spOff;
    int spSize;
    // a returning frame's result; the call a frame makes (see runFrame)
    int rVal;
    int cFi;
    List<int> cArgs;
    List<int> cAund;
    List<int> cTemps;
    // coroutines: the stacks of std's cpuDispatch invocations (std.core.cpuCo*,
    // run here in place of their bodies, which use tasks); coFn the indexes of
    // cpuCoStart, cpuCoResume, cpuCoYield, cpuCoFinish and cpuCoEntry (-1 none)
    List<List<Frame>> coFrames;
    List<bool> coWaiting;
    int coDepth;
    List<int> coFn;
}

// Frame is one active call of a defined function: its values, the objects
// it allocated, and where it is (block b, next value i; entered: the
// block's phis and step accounting are done; callV: the call it waits on).
struct Frame {
    int fi;
    List<int> vals;
    List<int> und;
    // the high 8 bytes of 16-byte vector values (empty until one is set)
    List<int> hi;
    List<int> allocas;
    List<int> temps;
    List<int> args;
    List<int> aund;
    int b;
    int prev;
    int prevSucc;
    int i;
    bool entered;
    int callV;
}

fn newFrame(view ir.Func f, int fi, List<int> args, List<int> aund, List<int> temps) : Frame {
    let n = f.numValues();
    Frame {
        fi: fi, vals: util.ints(n, 0), und: util.ints(n, 0), hi: List<int>(), allocas: List<int>(), temps: temps, args: args, aund: aund,
        b: f.entry(), prev: -1, prevSucc: 0, i: 0, entered: false, callV: -1,
    }
}

// isExtern reports whether calls to f go to an extern (imported or no body).
fn isExtern(view ir.Func f) : bool { f.linkage == ir.LINK_IMPORT || f.blocks.len() == 0 }

const ACT_RET = 0;
const ACT_CALL = 1;
const ACT_ERR = 2;
const ACT_YIELD = 3;   // a coroutine called cpuCoYield

// newInterpreter prepares memory (globals with relocations, function
// addresses) for m.
fn newInterpreter(view ir.Module m) : Interpreter {
    var it = Interpreter {
        maxSteps: 0, maxDepth: 0, steps: 0, ops: 0, profileOn: false, profile: util.ints(m.funcs.len(), 0),
        stdout: StrBuf.new(), stderr: StrBuf.new(), driverExterns: false,
        oMem: List<List<u8>>(), oFlags: List<u8>(), oTag: List<int>(), oNames: List<str>(),
        symObj: util.StrMap.new(), funcs: util.StrMap.new(), funcNames: List<str>(), externOf: util.ints(m.funcs.len(), -2), depth: 0,
        failed: false, msg: "", exited: false, exitCode: 0, rUnd: 0, lUnd: 0, spId: 0, spOff: 0, spSize: 0,
        rVal: 0, cFi: 0, cArgs: List<int>(), cAund: List<int>(), cTemps: List<int>(),
        coFrames: List<List<Frame>>(), coWaiting: List<bool>(), coDepth: 0, coFn: List<int>(),
    };
    for n in ["std.core.cpuCoStart", "std.core.cpuCoResume", "std.core.cpuCoYield", "std.core.cpuCoFinish", "std.core.cpuCoEntry"] {
        var k = -1;
        for i in 0..m.funcs.len() {
            if m.funcs[i].name == n { k = i; }
        }
        ref it.coFn.push(k);
    }
    ref it.oNames.push("malloc");
    ref it.oNames.push("realloc");
    ref it.oNames.push("alloc");
    ref it.oNames.push("");
    ref it.newObj(0, OBJ_NULL, "");
    it.oFlags[0] = it.oFlags[0] | u8(16);
    var fi = 0;
    while fi < m.funcs.len() {
        let name = m.funcs[fi].name;
        ref it.funcNames.push(name);
        ref it.funcs.put(name, fi);
        let id = ref it.newObj(1, OBJ_FUNC, name);
        it.oFlags[id] = it.oFlags[id] | u8(8);
        ref it.symObj.put(name, id);
        fi += 1;
    }
    for g in m.globals {
        var size = g.size;
        if g.data.len() > size { size = g.data.len(); }
        if g.linkage == ir.LINK_IMPORT && size < 8 { size = 8; }
        let id = ref it.newObj(size, OBJ_GLOBAL, g.name);
        var i = 0;
        while i < g.data.len() && i < size {
            it.oMem[id][i] = g.data[i];
            i += 1;
        }
        i = 0;
        while i < size {
            it.oMem[id][size + i] = 1;
            i += 1;
        }
        if g.readOnly { it.oFlags[id] = it.oFlags[id] | u8(8); }
        ref it.symObj.put(g.name, id);
    }
    for g in m.globals {
        let id = it.symObj.get(g.name);
        let n = it.objSize(id);
        var k = 0;
        while k < g.relOff.len() {
            let s = it.symObj.get(g.relSym[k]);
            let off = g.relOff[k];
            if s >= 0 && off >= 0 && off + 8 <= n {
                putLE(ref it.oMem[id], off, 8, (s << 32) + g.relAddend[k]);
            }
            k += 1;
        }
    }
    it
}

fn putLE(ref List<u8> b, int off, int n, int x) {
    var i = 0;
    while i < n {
        b[off + i] = u8(eval.lshr(x, 8 * i) & 255);
        i += 1;
    }
}

fn getLE(view List<u8> b, int off, int n) : int {
    var x = 0;
    var i = 0;
    while i < n {
        x = x | (int(b[off + i]) << (8 * i));
        i += 1;
    }
    x
}

// fullMask is the mask of a completely undefined value of type t.
fn fullMask(int t) : int {
    let n = ir.size(t);
    if n >= 16 { return 65535; }
    if n >= 8 { return 255; }
    (1 << n) - 1
}

impl Interpreter {
    fn newObj(ref self, int size0, int kind, str name) : int {
        var size = size0;
        if size < 0 { size = 0; }
        var d = List<u8>.withCapacity(2 * size);
        var i = 0;
        while i < 2 * size {
            ref d.push(0);
            i += 1;
        }
        ref self.oMem.push(d);
        ref self.oFlags.push(u8(kind));
        var t = 3;
        if name == "malloc" {
            t = 0;
        } else if name == "realloc" {
            t = 1;
        } else if name == "alloc" {
            t = 2;
        } else if name != "" {
            t = self.oNames.len();
            ref self.oNames.push(name);
        }
        ref self.oTag.push(t);
        self.oFlags.len() - 1
    }

    // setOwner names an object after alloca v (-2: a by-value copy) of
    // function fi.
    fn setOwner(ref self, int id, int fi, int v) { self.oTag[id] = -1 - ((fi << 32) | (v + 2)); }

    fn kindOf(view self, int id) : int { int(self.oFlags[id] & u8(7)) }

    // kill marks an object dead (its storage is released: every later
    // access is an error before it would be read).
    fn kill(ref self, int id) {
        self.oFlags[id] = self.oFlags[id] | u8(16);
        self.oMem[id] = List<u8>();
    }

    fn objName(view self, int id) : str {
        let t = self.oTag[id];
        if t >= 0 { return self.oNames[t]; }
        let x = -1 - t;
        let fn0 = x >> 32;
        let v = (x & 4294967295) - 2;
        if v == -2 { return "{self.funcNames[fn0]}.byval"; }
        "{self.funcNames[fn0]}.v{v}"
    }

    // objSize is the size of a live object (Go's len(o.data)).
    fn objSize(view self, int id) : int { self.oMem[id].len() / 2 }

    // fail records an error (Go's returned error) and returns 0.
    fn fail(ref self, str msg) : int {
        self.failed = true;
        self.msg = msg;
        0
    }

    fn trap(ref self, str kind, str msg) : int { ref self.fail("{kind}: {msg}") }

    fn ub(ref self, str msg) : int { ref self.fail("ub: {msg}") }

    // wrap prefixes the recorded error (Go's fmt.Errorf("...: %w")).
    fn wrap(ref self, str prefix) {
        let m = self.msg;
        self.msg = "{prefix}{m}";
    }

    // symAddr is the simulated address of a global or function (-1 if none).
    fn symAddr(view self, view str name) : int {
        let id = self.symObj.get(name);
        if id < 0 { return -1; }
        id << 32
    }

    // alloc allocates a zeroed heap block and returns its address.
    fn alloc(ref self, int size) : int {
        let id = ref self.newObj(size, OBJ_HEAP, "alloc");
        let n = self.objSize(id);
        var i = 0;
        while i < n {
            self.oMem[id][n + i] = 1;
            i += 1;
        }
        id << 32
    }

    // span checks an access of n bytes at addr and sets spId and spOff.
    fn span(ref self, int addr, int n, bool write) : bool {
        let id = eval.lshr(addr, 32);
        let off = addr & 4294967295;
        if id == 0 || id >= self.oFlags.len() {
            ref self.ub("invalid address {gofmt.hexU(addr)}");
            return false;
        }
        let fl = self.oFlags[id];
        if (fl & u8(16)) != u8(0) {
            ref self.ub("access to freed/dead object {self.objName(id)} at {gofmt.hexU(addr)}");
            return false;
        }
        if int(fl & u8(7)) == OBJ_FUNC {
            ref self.ub("data access to function {self.objName(id)}");
            return false;
        }
        let size = self.oMem[id].len() / 2;
        if n < 0 || off + n > size {
            ref self.ub("out-of-bounds access [{off},{off + n}) of {self.objName(id)} (size {size})");
            return false;
        }
        if write && (fl & u8(8)) != u8(0) {
            ref self.ub("write to read-only {self.objName(id)}");
            return false;
        }
        self.spId = id;
        self.spOff = off;
        self.spSize = size;
        true
    }

    // writeBytes stores raw bytes into simulated memory.
    fn writeBytes(ref self, int addr, view List<u8> b) : bool {
        if !ref self.span(addr, b.len(), false) { return false; }
        let id = self.spId;
        let off = self.spOff;
        var i = 0;
        while i < b.len() {
            self.oMem[id][off + i] = b[i];
            self.oMem[id][self.spSize + off + i] = 1;
            i += 1;
        }
        true
    }

    fn writeStr(ref self, int addr, view str s, bool nul) : bool {
        var b = List<u8>.withCapacity(s.len() + 1);
        var i = 0;
        while i < s.len() {
            ref b.push(s.byteAt(i));
            i += 1;
        }
        if nul { ref b.push(0); }
        ref self.writeBytes(addr, b)
    }

    // readBytes loads raw bytes from simulated memory into out.
    fn readBytes(ref self, int addr, int n, ref List<u8> out) : bool {
        if !ref self.span(addr, n, false) { return false; }
        let id = self.spId;
        let off = self.spOff;
        ref out.clear();
        var i = 0;
        while i < n {
            ref out.push(self.oMem[id][off + i]);
            i += 1;
        }
        true
    }

    // writeInt stores an n-byte little-endian integer.
    fn writeInt(ref self, int addr, int n, int x) : bool {
        var b = List<u8>();
        var i = 0;
        while i < n {
            ref b.push(u8(eval.lshr(x, 8 * i) & 255));
            i += 1;
        }
        ref self.writeBytes(addr, b)
    }

    // readInt loads an n-byte little-endian integer.
    fn readInt(ref self, int addr, int n) : int {
        if !ref self.span(addr, n, false) { return 0; }
        getLE(self.oMem[self.spId], self.spOff, n)
    }

    // load reads a value of type t; its undef mask is in lUnd.
    fn load(ref self, int addr, int t) : int {
        let n = ir.size(t);
        self.lUnd = 0;
        if !ref self.span(addr, n, false) { return 0; }
        let id = self.spId;
        let off = self.spOff;
        var und = 0;
        var i = 0;
        while i < n {
            if self.oMem[id][self.spSize + off + i] == u8(0) { und = und | (1 << i); }
            i += 1;
        }
        var x = getLE(self.oMem[id], off, n);
        if t == ir.I1 && x > 1 {
            und = 1;
            x = x & 1;
        }
        self.lUnd = und;
        x
    }

    fn store(ref self, int addr, int t, int x, int und) : bool {
        let n = ir.size(t);
        if !ref self.span(addr, n, true) { return false; }
        let id = self.spId;
        let off = self.spOff;
        putLE(ref self.oMem[id], off, n, x);
        let d = self.spSize + off;
        var i = 0;
        while i < n {
            self.oMem[id][d + i] = if (und & (1 << i)) == 0 { u8(1) } else { u8(0) };
            i += 1;
        }
        true
    }

    fn copyMem(ref self, int dst, int src, int n, bool move) : bool {
        if n == 0 { return true; }
        if !ref self.span(src, n, false) { return false; }
        let so = self.spId;
        let soff = self.spOff;
        let ssize = self.spSize;
        if !ref self.span(dst, n, true) { return false; }
        let dobj = self.spId;
        let doff = self.spOff;
        let dsize = self.spSize;
        if !move && so == dobj && soff < doff + n && doff < soff + n && soff != doff {
            ref self.ub("overlapping memcpy");
            return false;
        }
        var data = List<u8>.withCapacity(n);
        var def = List<u8>.withCapacity(n);
        var i = 0;
        while i < n {
            ref data.push(self.oMem[so][soff + i]);
            ref def.push(self.oMem[so][ssize + soff + i]);
            i += 1;
        }
        i = 0;
        while i < n {
            self.oMem[dobj][doff + i] = data[i];
            self.oMem[dobj][dsize + doff + i] = def[i];
            i += 1;
        }
        true
    }

    fn setMem(ref self, int dst, int c, bool cund, int n) : bool {
        if n == 0 { return true; }
        if !ref self.span(dst, n, true) { return false; }
        let id = self.spId;
        let off = self.spOff;
        var i = 0;
        while i < n {
            self.oMem[id][off + i] = u8(c & 255);
            self.oMem[id][self.spSize + off + i] = if cund { u8(0) } else { u8(1) };
            i += 1;
        }
        true
    }

    // cString reads a NUL-terminated string into out.
    fn cString(ref self, int addr0, ref StrBuf out) : bool {
        ref out.clear();
        var addr = addr0;
        while true {
            if !ref self.span(addr, 1, false) { return false; }
            let id = self.spId;
            let off = self.spOff;
            if self.oMem[id][self.spSize + off] == u8(0) {
                ref self.ub("reading undefined byte in string");
                return false;
            }
            let c = self.oMem[id][off];
            if c == u8(0) { return true; }
            ref out.writeByte(c);
            addr += 1;
        }
        true
    }

    fn cStr(ref self, int addr) : str {
        var b = StrBuf.new();
        if !ref self.cString(addr, ref b) { return ""; }
        b.str()
    }

    // ---------------------------------------------------------------- calls

    // call runs the function named fn (Go's Interpreter.Call); the result's
    // undef mask is in rUnd.
    fn call(ref self, view ir.Module m, view str fname, view List<int> args0) : int {
        let fi = self.funcs.get(fname);
        if fi < 0 { return ref self.fail("no function {fname}"); }
        var types = List<int>();
        for p in m.funcs[fi].params { ref types.push(p); }
        while types.len() < args0.len() { ref types.push(ir.I64); }
        var args = List<int>();
        var i = 0;
        while i < args0.len() {
            if i < types.len() { ref args.push(eval.mask(types[i], args0[i])); } else { ref args.push(args0[i]); }
            i += 1;
        }
        let aund = util.ints(args.len(), 0);
        ref self.callF(m, fi, ref args, aund, types)
    }

    // callPtr calls the function at simulated address fp; externs use it to
    // run callbacks.
    fn callPtr(ref self, view ir.Module m, int fp, view List<int> args0) : int {
        let id = eval.lshr(fp, 32);
        if (fp & 4294967295) != 0 || id == 0 || id >= self.oFlags.len() || self.kindOf(id) != OBJ_FUNC {
            return ref self.ub("call to non-function {gofmt.hexU(fp)}");
        }
        let fi = id - 1;
        var types = List<int>();
        for p in m.funcs[fi].params { ref types.push(p); }
        while types.len() < args0.len() { ref types.push(ir.I64); }
        var args = args0.clone();
        let aund = util.ints(args.len(), 0);
        let r = ref self.callF(m, fi, ref args, aund, types);
        if !self.failed && self.rUnd != 0 { ref self.fail("result is undef"); }
        r
    }

    fn callF(ref self, view ir.Module m, int fi, ref List<int> args, view List<int> aund, view List<int> types) : int {
        self.rUnd = 0;
        if isExtern(m.funcs[fi]) {
            var i = 0;
            while i < aund.len() {
                if aund[i] != 0 { return ref self.ub("undef argument {i} to extern {m.funcs[fi].name}"); }
                i += 1;
            }
            if self.externOf[fi] == -2 { self.externOf[fi] = externId(m.funcs[fi].name, self.driverExterns); }
            let x = self.externOf[fi];
            if x != X_NONE {
                let r = ref self.extern(m, x, ref args, types);
                return eval.mask(m.funcs[fi].ret, r);
            }
            if m.funcs[fi].noReturn { return ref self.trap("panic", m.funcs[fi].name); }
            return ref self.trap("extern", "unknown extern {m.funcs[fi].name}");
        }
        var temps = List<int>();
        if !ref self.prologue(m, fi, ref args, ref temps) { return 0; }
        ref self.exec(m, fi, args.clone(), aund.clone(), temps)
    }

    // prologue enters a defined function: the depth check, and copies of
    // by-value struct arguments (C ABI), whose objects go to temps.
    fn prologue(ref self, view ir.Module m, int fi, ref List<int> args, ref List<int> temps) : bool {
        var maxDepth = self.maxDepth;
        if maxDepth == 0 { maxDepth = 20000; }
        if self.depth >= maxDepth {
            ref self.trap("depth", "call depth exceeded");
            return false;
        }
        self.depth += 1;
        let ai = m.funcs[fi].sig.aiClass.len();
        var i = 0;
        while i < ai {
            let cl = m.funcs[fi].sig.aiClass[i];
            if i < args.len() && (cl == ir.ARG_STRUCTMEM || cl == ir.ARG_STRUCTREGS) {
                let sz = m.funcs[fi].sig.aiSize[i];
                let id = ref self.newObj(sz, OBJ_STACK, "");
                ref self.setOwner(id, fi, -2);
                ref temps.push(id);
                if !ref self.copyMem(id << 32, args[i], sz, true) {
                    self.depth -= 1;
                    return false;
                }
                args[i] = id << 32;
            }
            i += 1;
        }
        true
    }

    // exec runs the defined function fi (entered with prologue) to its
    // return, with the calls it makes, on an explicit stack of frames (Go
    // recurses through call and run; the native stack is too small for
    // that); the result's undef mask is in rUnd.
    fn exec(ref self, view ir.Module m, int fi, List<int> args, List<int> aund, List<int> temps) : int {
        var frames = List<Frame>();
        ref frames.push(newFrame(m.funcs[fi], fi, args, aund, temps));
        while true {
            let top = frames.len() - 1;
            let tfi = frames[top].fi;
            var act = ref self.runFrame(m, m.funcs[tfi], ref frames[top]);
            if act == ACT_CALL {
                let cfi = self.cFi;
                ref frames.push(newFrame(m.funcs[cfi], cfi, mem.take(self.cArgs), mem.take(self.cAund), mem.take(self.cTemps)));
                continue;
            }
            if act == ACT_YIELD {
                ref self.ub("cpuCoYield in a call a coroutine's own stack does not run (a callback)");
                act = ACT_ERR;
            }
            // the frame returned or failed
            var k = frames.len() - 1;
            let stop = if act == ACT_ERR { 0 } else { k };
            while k >= stop {
                for id in frames[k].allocas { ref self.kill(id); }
                for id in frames[k].temps { ref self.kill(id); }
                self.depth -= 1;
                ref frames.pop();
                k -= 1;
            }
            if act == ACT_ERR {
                self.rUnd = 0;
                return 0;
            }
            if frames.len() == 0 { return self.rVal; }
            let c = frames.len() - 1;
            let v = frames[c].callV;
            let t = m.funcs[frames[c].fi].vType[v];
            frames[c].vals[v] = eval.mask(t, self.rVal);
            frames[c].und[v] = self.rUnd & fullMask(t);
            frames[c].i += 1;
        }
        0
    }

    // coStart makes a coroutine that runs std.core.cpuCoEntry with args:
    // its handle.
    fn coStart(ref self, view ir.Module m, List<int> args, List<int> aund) : int {
        let fi = self.coFn[4];
        if fi < 0 { return ref self.fail("no std.core.cpuCoEntry"); }
        var a = args;
        var temps = List<int>();
        if !ref self.prologue(m, fi, ref a, ref temps) { return 0; }
        var frames = List<Frame>();
        ref frames.push(newFrame(m.funcs[fi], fi, a, aund, temps));
        ref self.coFrames.push(frames);
        ref self.coWaiting.push(false);
        self.coFrames.len() - 1
    }

    // coResume runs coroutine co until it calls cpuCoYield (true) or
    // returns (false), as exec runs a call.
    fn coResume(ref self, view ir.Module m, int co) : bool {
        if co < 0 || co >= self.coFrames.len() || self.coFrames[co].len() == 0 {
            ref self.ub("cpuCoResume of coroutine {co}, which is not waiting");
            return false;
        }
        var frames = mem.take(self.coFrames[co]);
        if self.coWaiting[co] {
            // back from its cpuCoYield (void)
            let c = frames.len() - 1;
            let v = frames[c].callV;
            frames[c].vals[v] = 0;
            frames[c].und[v] = 0;
            frames[c].i += 1;
        }
        self.coDepth += 1;
        defer self.coDepth -= 1;
        while true {
            let top = frames.len() - 1;
            let tfi = frames[top].fi;
            let act = ref self.runFrame(m, m.funcs[tfi], ref frames[top]);
            if act == ACT_CALL {
                let cfi = self.cFi;
                ref frames.push(newFrame(m.funcs[cfi], cfi, mem.take(self.cArgs), mem.take(self.cAund), mem.take(self.cTemps)));
                continue;
            }
            if act == ACT_YIELD {
                self.coFrames[co] = frames;
                self.coWaiting[co] = true;
                return true;
            }
            var k = frames.len() - 1;
            let stop = if act == ACT_ERR { 0 } else { k };
            while k >= stop {
                for id in frames[k].allocas { ref self.kill(id); }
                for id in frames[k].temps { ref self.kill(id); }
                self.depth -= 1;
                ref frames.pop();
                k -= 1;
            }
            if act == ACT_ERR || frames.len() == 0 {
                self.coWaiting[co] = false;
                return false;
            }
            let c = frames.len() - 1;
            let v = frames[c].callV;
            let t = m.funcs[frames[c].fi].vType[v];
            frames[c].vals[v] = eval.mask(t, self.rVal);
            frames[c].und[v] = self.rUnd & fullMask(t);
            frames[c].i += 1;
        }
        false
    }

    // runFrame runs a frame until it returns (ACT_RET: the result is in
    // rVal and rUnd), calls a defined function (ACT_CALL: the callee, its
    // arguments and by-value copies are in cFi, cArgs, cAund, cTemps) or
    // fails (ACT_ERR).
    fn runFrame(ref self, view ir.Module m, view ir.Func f, ref Frame fr) : int {
        var maxSteps = self.maxSteps;
        if maxSteps == 0 { maxSteps = 50000000; }
        var b = fr.b;
        var phiTmp = List<int>();
        var phiUnd = List<int>();
        var phiHi = List<int>();
        var a = List<int>();
        while true {
            var i = fr.i;
            if !fr.entered {
                i = 0;
                if fr.prev >= 0 {
                    let j = f.edgePredIndex(fr.prev, fr.prevSucc);
                    let np = f.numPhis(b);
                    ref phiTmp.clear();
                    ref phiUnd.clear();
                    ref phiHi.clear();
                    let wide = fr.hi.len() > 0;
                    var k = 0;
                    while k < np {
                        let x = f.vArgs[f.bValues[b][k]][j];
                        ref phiTmp.push(fr.vals[x]);
                        ref phiUnd.push(fr.und[x]);
                        if wide { ref phiHi.push(fr.hi[x]); }
                        k += 1;
                    }
                    k = 0;
                    while k < np {
                        let v = f.bValues[b][k];
                        fr.vals[v] = phiTmp[k];
                        fr.und[v] = phiUnd[k];
                        if wide { fr.hi[v] = phiHi[k]; }
                        k += 1;
                    }
                    i = np;
                }
                let nv0 = f.bValues[b].len();
                self.steps += nv0 - i + 1;
                if self.steps > maxSteps {
                    ref self.trap("steps", "step limit exceeded");
                    break;
                }
                self.ops += 1;
                if self.profileOn { self.profile[fr.fi] += nv0 - i + 1; }
                fr.entered = true;
            }
            let nv = f.bValues[b].len();
            while i < nv {
                let v = f.bValues[b][i];
                let op = f.vOp[v];
                var r = 0;
                var u = 0;
                if ir.isVec(f.vType[v]) || op == ir.OP_VEXTRACT || (op == ir.OP_STORE && ir.isVec(f.vType[f.vArgs[v][1]])) {
                    if !ref self.vecStep(m, f, ref fr, v) { break; }
                    i += 1;
                    continue;
                }
                if op != ir.OP_CONST && op != ir.OP_COPY { self.ops += 1; }
                if op == ir.OP_CONST {
                    r = eval.constBits(f, v);
                } else if op == ir.OP_LOAD || op == ir.OP_ATOMICLOAD {
                    let p = f.vArgs[v][0];
                    if fr.und[p] != 0 {
                        ref self.ub("load through undef pointer (v{v})");
                        break;
                    }
                    r = ref self.load(fr.vals[p], f.vType[v]);
                    if self.failed {
                        ref self.wrap("{f.name} v{v}: ");
                        break;
                    }
                    u = self.lUnd;
                } else if op == ir.OP_STORE || op == ir.OP_ATOMICSTORE {
                    let p = f.vArgs[v][0];
                    let x = f.vArgs[v][1];
                    if fr.und[p] != 0 {
                        ref self.ub("store through undef pointer (v{v})");
                        break;
                    }
                    if !ref self.store(fr.vals[p], f.vType[x], fr.vals[x], fr.und[x]) {
                        ref self.wrap("{f.name} v{v}: ");
                        break;
                    }
                } else if op == ir.OP_PARAM {
                    let k = f.vAuxInt[v];
                    if k < fr.args.len() {
                        r = eval.mask(f.vType[v], fr.args[k]);
                        u = fr.aund[k] & fullMask(f.vType[v]);
                    } else {
                        u = fullMask(f.vType[v]);
                    }
                } else if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
                    let id = self.symObj.get(f.vSym[v]);
                    if id < 0 {
                        ref self.ub("unknown symbol {f.vSym[v]}");
                        break;
                    }
                    r = id << 32;
                } else if op == ir.OP_UNDEF {
                    u = fullMask(f.vType[v]);
                } else if op == ir.OP_PHI {
                    ref self.ub("phi v{v} entered without predecessor");
                    break;
                } else if op == ir.OP_ALLOCA {
                    let id = ref self.newObj(f.vAuxInt[v], OBJ_STACK, "");
                    ref self.setOwner(id, fr.fi, v);
                    ref fr.allocas.push(id);
                    r = id << 32;
                } else if op == ir.OP_ATOMICADD || op == ir.OP_ATOMICXCHG {
                    let p = f.vArgs[v][0];
                    let x = f.vArgs[v][1];
                    if fr.und[p] != 0 {
                        ref self.ub("atomic through undef pointer");
                        break;
                    }
                    let t = f.vType[v];
                    let old = ref self.load(fr.vals[p], t);
                    if self.failed { break; }
                    let ou = self.lUnd;
                    var nvl = fr.vals[x];
                    var nu = fr.und[x];
                    if op == ir.OP_ATOMICADD {
                        nvl = eval.mask(t, old + nvl);
                        if nu != 0 || ou != 0 { nu = fullMask(t); }
                    }
                    if !ref self.store(fr.vals[p], t, nvl, nu) { break; }
                    r = old;
                    u = ou;
                } else if op == ir.OP_ATOMICCAS {
                    let p = f.vArgs[v][0];
                    let e = f.vArgs[v][1];
                    let x = f.vArgs[v][2];
                    if fr.und[p] != 0 || fr.und[e] != 0 {
                        ref self.ub("cas with undef operand");
                        break;
                    }
                    let old = ref self.load(fr.vals[p], f.vType[e]);
                    if self.failed { break; }
                    if self.lUnd != 0 {
                        ref self.ub("cas on undefined memory");
                        break;
                    }
                    if old == fr.vals[e] {
                        if !ref self.store(fr.vals[p], f.vType[x], fr.vals[x], fr.und[x]) { break; }
                        r = 1;
                    }
                } else if op == ir.OP_FENCE {
                    // nothing
                } else if op == ir.OP_STACKALLOC {
                    // the interpreter's frames have no stack: an object that
                    // lives on
                    r = (ref self.newObj(fr.vals[f.vArgs[v][0]], OBJ_HEAP, "malloc")) << 32;
                } else if op == ir.OP_CPUID {
                    r = cpuid(fr.vals[f.vArgs[v][0]] & 4294967295, f.vAuxInt[v]);
                } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE || op == ir.OP_MEMSET {
                    let d = f.vArgs[v][0];
                    let s = f.vArgs[v][1];
                    let sz = f.vArgs[v][2];
                    if fr.und[sz] != 0 || fr.und[d] != 0 || (op != ir.OP_MEMSET && fr.und[s] != 0) {
                        ref self.ub("{ir.opName(op)} with undef operand (v{v})");
                        break;
                    }
                    var ok = false;
                    if op == ir.OP_MEMSET {
                        ok = ref self.setMem(fr.vals[d], fr.vals[s] & 255, fr.und[s] != 0, fr.vals[sz]);
                    } else {
                        ok = ref self.copyMem(fr.vals[d], fr.vals[s], fr.vals[sz], op == ir.OP_MEMMOVE);
                    }
                    if !ok {
                        ref self.wrap("{f.name} v{v}: ");
                        break;
                    }
                } else if op == ir.OP_CALL || op == ir.OP_CALLIND {
                    var callee = -1;
                    var first = 0;
                    if op == ir.OP_CALL {
                        callee = self.funcs.get(f.vSym[v]);
                        if callee < 0 {
                            ref self.ub("call to unknown function {f.vSym[v]}");
                            break;
                        }
                    } else {
                        let fp = f.vArgs[v][0];
                        if fr.und[fp] != 0 {
                            ref self.ub("indirect call through undef");
                            break;
                        }
                        let ad = fr.vals[fp];
                        let id = eval.lshr(ad, 32);
                        if (ad & 4294967295) != 0 || id >= self.oFlags.len() || self.kindOf(id) != OBJ_FUNC {
                            ref self.ub("indirect call to non-function {gofmt.hexU(ad)}");
                            break;
                        }
                        callee = id - 1;
                        first = 1;
                    }
                    let na = f.vArgs[v].len() - first;
                    var av = List<int>.withCapacity(na);
                    var au = List<int>.withCapacity(na);
                    var at = List<int>.withCapacity(na);
                    var k = first;
                    while k < f.vArgs[v].len() {
                        let x = f.vArgs[v][k];
                        ref av.push(fr.vals[x]);
                        ref au.push(fr.und[x]);
                        ref at.push(f.vType[x]);
                        k += 1;
                    }
                    let co = self.coFn.len() > 0 ? self.coFn.indexOf(callee) ?? -1 : -1;
                    if co >= 0 && co < 4 {
                        // std's cpuDispatch coroutines
                        if co == 2 {
                            if self.coDepth == 0 {
                                ref self.ub("cpuCoYield outside a coroutine");
                                break;
                            }
                            fr.i = i;
                            fr.callV = v;
                            return ACT_YIELD;
                        }
                        if co == 0 {
                            r = ref self.coStart(m, av, au);
                        } else if co == 1 {
                            r = ref self.coResume(m, av[0]) ? 1 : 0;
                        } else {
                            ref self.coFrames.clear();
                            ref self.coWaiting.clear();
                        }
                        if self.failed { break; }
                        r = eval.mask(f.vType[v], r);
                        u = 0;
                    } else if isExtern(m.funcs[callee]) {
                        r = ref self.callF(m, callee, ref av, au, at);
                        if self.failed { break; }
                        r = eval.mask(f.vType[v], r);
                        u = self.rUnd & fullMask(f.vType[v]);
                    } else {
                        // a defined function: the caller (exec) pushes its frame
                        var temps = List<int>();
                        if !ref self.prologue(m, callee, ref av, ref temps) { break; }
                        fr.i = i;
                        fr.callV = v;
                        self.cFi = callee;
                        self.cArgs = av;
                        self.cAund = au;
                        self.cTemps = temps;
                        return ACT_CALL;
                    }
                } else if op == ir.OP_COPY {
                    let x = f.vArgs[v][0];
                    r = fr.vals[x];
                    u = fr.und[x];
                } else {
                    // pure computation
                    let t = f.vType[v];
                    let na = f.vArgs[v].len();
                    ref a.clear();
                    var any = false;
                    var k = 0;
                    while k < na {
                        let x = f.vArgs[v][k];
                        ref a.push(fr.vals[x]);
                        if fr.und[x] != 0 { any = true; }
                        k += 1;
                    }
                    if any {
                        let u0 = fr.und[f.vArgs[v][0]];
                        if op == ir.OP_SELECT && u0 == 0 {
                            // only the chosen operand matters
                            if (a[0] & 1) != 0 { u = fr.und[f.vArgs[v][1]]; } else { u = fr.und[f.vArgs[v][2]]; }
                        } else if op == ir.OP_BITCAST || op == ir.OP_TRUNC {
                            // the low bytes only; an i1 is bit 0 of byte 0, so a
                            // flag loaded with the padding after it (a widened load
                            // of a nullable's has-byte) is defined when that byte is
                            u = u0 & fullMask(t);
                        } else if op == ir.OP_ZEXT && f.vType[f.vArgs[v][0]] != ir.I1 {
                            u = u0;
                        } else if (op == ir.OP_AND || op == ir.OP_OR || op == ir.OP_XOR) && t != ir.I1 {
                            // bytewise: byte i of the result depends on byte i only
                            let u1 = fr.und[f.vArgs[v][1]];
                            u = (u0 | u1) & fullMask(t);
                            // but a defined byte of zeros makes an AND's, and
                            // one of ones an OR's, whatever the other holds
                            if op != ir.OP_XOR {
                                let int sets = op == ir.OP_AND ? 0 : 255;
                                for k in 0..ir.size(t) {
                                    let b0 = (a[0] >> (8 * k)) & 255;
                                    let b1 = (a[1] >> (8 * k)) & 255;
                                    if (u0 & (1 << k) == 0 && b0 == sets) || (u1 & (1 << k) == 0 && b1 == sets) { u = u & ~(1 << k); }
                                }
                            }
                        } else if (op == ir.OP_SHL || op == ir.OP_LSHR) && t != ir.I1 && fr.und[f.vArgs[v][1]] == 0 && eval.urem(a[1], ir.bits(t)) % 8 == 0 {
                            // whole-byte shifts move the undefined bytes along
                            let sh = eval.urem(a[1], ir.bits(t)) / 8;
                            if op == ir.OP_SHL { u = (u0 << sh) & fullMask(t); } else { u = u0 >> sh; }
                        } else if op == ir.OP_SEXT && f.vType[f.vArgs[v][0]] != ir.I1 {
                            let src = f.vType[f.vArgs[v][0]];
                            if (u0 & (1 << (ir.size(src) - 1))) != 0 { u = fullMask(t); } else { u = u0; }
                        } else {
                            u = fullMask(t);
                        }
                    }
                    var at = ir.VOID;
                    if na > 0 { at = f.vType[f.vArgs[v][0]]; }
                    let isDiv = op == ir.OP_SDIV || op == ir.OP_UDIV || op == ir.OP_SREM || op == ir.OP_UREM;
                    if isDiv && fr.und[f.vArgs[v][1]] != 0 {
                        ref self.ub("division by undef (v{v})");
                        break;
                    }
                    if !eval.fold(op, t, at, f.vAuxInt[v], a, ref r) {
                        if isDiv {
                            if u == 0 {
                                ref self.ub("division by zero or overflow (v{v} in {f.name})");
                                break;
                            }
                        } else if op == ir.OP_FPTOSI || op == ir.OP_FPTOUI {
                            u = fullMask(t);
                        } else {
                            ref self.ub("cannot evaluate {irp.valueString(m, f, v)}");
                            break;
                        }
                    }
                }
                fr.vals[v] = r;
                fr.und[v] = u;
                i += 1;
            }
            if self.failed { break; }
            fr.entered = false;
            let kind = f.bKind[b];
            if kind == ir.BLOCK_PLAIN {
                fr.prev = b;
                fr.prevSucc = 0;
                b = f.bSuccs[b][0];
            } else if kind == ir.BLOCK_IF {
                let c = f.bControls[b][0];
                if fr.und[c] != 0 {
                    ref self.ub("branch on undef in {f.name} b{b}");
                    break;
                }
                fr.prev = b;
                if (fr.vals[c] & 1) != 0 { fr.prevSucc = 0; } else { fr.prevSucc = 1; }
                b = f.bSuccs[b][fr.prevSucc];
            } else if kind == ir.BLOCK_SWITCH {
                let c = f.bControls[b][0];
                if fr.und[c] != 0 {
                    ref self.ub("switch on undef in {f.name} b{b}");
                    break;
                }
                let x = fr.vals[c];
                let ct = f.vType[c];
                var k = f.bSwitchVals[b].len();
                var q = 0;
                while q < f.bSwitchVals[b].len() {
                    if eval.mask(ct, f.bSwitchVals[b][q]) == x {
                        k = q;
                        break;
                    }
                    q += 1;
                }
                fr.prev = b;
                fr.prevSucc = k;
                b = f.bSuccs[b][k];
            } else if kind == ir.BLOCK_RET {
                self.rUnd = 0;
                var result = 0;
                if f.bControls[b].len() > 0 {
                    let c = f.bControls[b][0];
                    result = fr.vals[c];
                    self.rUnd = fr.und[c];
                }
                self.rVal = result;
                return ACT_RET;
            } else {
                ref self.ub("reached unreachable in {f.name} b{b}");
                break;
            }
            fr.b = b;
            fr.i = 0;
        }
        ACT_ERR
    }

    // vecStep executes value v, which has a vector type or reads a vector
    // (eval's laneBits says how vectors are held); false if it failed.
    fn vecStep(ref self, view ir.Module m, view ir.Func f, ref Frame fr, int v) : bool {
        let op = f.vOp[v];
        let t = f.vType[v];
        if op != ir.OP_COPY { self.ops += 1; }
        var lo = 0;
        var hi = 0;
        var u = 0;
        if op == ir.OP_LOAD || op == ir.OP_STORE {
            let p = f.vArgs[v][0];
            if fr.und[p] != 0 {
                ref self.ub("vector {ir.opName(op)} through undef pointer (v{v})");
                return false;
            }
            let addr = fr.vals[p];
            let vt = if op == ir.OP_LOAD { t } else { f.vType[f.vArgs[v][1]] };
            let wide = ir.size(vt) == 16;
            if op == ir.OP_LOAD {
                lo = ref self.load(addr, ir.I64);
                u = self.lUnd;
                if wide && !self.failed {
                    hi = ref self.load(addr + 8, ir.I64);
                    u = u | (self.lUnd << 8);
                }
            } else {
                let x = f.vArgs[v][1];
                if ref self.store(addr, ir.I64, fr.vals[x], fr.und[x] & 255) && wide {
                    ref self.store(addr + 8, ir.I64, hiOf(fr, x), (fr.und[x] >> 8) & 255);
                }
            }
            if self.failed {
                ref self.wrap("{f.name} v{v}: ");
                return false;
            }
            if op == ir.OP_STORE { return true; }
        } else if op == ir.OP_COPY || op == ir.OP_BITCAST {
            let x = f.vArgs[v][0];
            lo = fr.vals[x];
            hi = hiOf(fr, x);
            u = fr.und[x];
        } else if op == ir.OP_UNDEF {
            u = fullMask(t);
        } else if op == ir.OP_SELECT {
            let c = f.vArgs[v][0];
            let x = if (fr.vals[c] & 1) != 0 { f.vArgs[v][1] } else { f.vArgs[v][2] };
            lo = fr.vals[x];
            hi = hiOf(fr, x);
            u = if fr.und[c] != 0 { fullMask(t) } else { fr.und[x] };
        } else if op == ir.OP_VBUILD || op == ir.OP_VSPLAT {
            var k = 0;
            while k < ir.lanes(t) {
                let x = f.vArgs[v][if op == ir.OP_VBUILD { k } else { 0 }];
                eval.setLane(t, ref lo, ref hi, k, fr.vals[x]);
                if fr.und[x] != 0 { u = u | eval.laneBytes(t, k); }
                k += 1;
            }
        } else if op == ir.OP_VEXTRACT {
            let x = f.vArgs[v][0];
            let xt = f.vType[x];
            let k = f.vAuxInt[v];
            lo = eval.laneBits(xt, fr.vals[x], hiOf(fr, x), k);
            if (fr.und[x] & eval.laneBytes(xt, k)) != 0 { u = fullMask(t); }
        } else if op >= ir.OP_FADD && op <= ir.OP_FMAX {
            let x = f.vArgs[v][0];
            let y = if f.vArgs[v].len() > 1 { f.vArgs[v][1] } else { x };
            eval.foldLanes(op, t, fr.vals[x], hiOf(fr, x), fr.vals[y], hiOf(fr, y), ref lo, ref hi);
            var k = 0;
            while k < ir.lanes(t) {
                let lm = eval.laneBytes(t, k);
                if ((fr.und[x] | fr.und[y]) & lm) != 0 { u = u | lm; }
                k += 1;
            }
        } else if op == ir.OP_ADD || op == ir.OP_SUB || (op >= ir.OP_AND && op <= ir.OP_ASHR) {
            // integer lanes; a shift's amount is a scalar
            let x = f.vArgs[v][0];
            let y = f.vArgs[v][1];
            let shift = op >= ir.OP_SHL;
            eval.foldLanes(op, t, fr.vals[x], hiOf(fr, x), fr.vals[y], if shift { 0 } else { hiOf(fr, y) }, ref lo, ref hi);
            var k = 0;
            while k < ir.lanes(t) {
                let lm = eval.laneBytes(t, k);
                if (fr.und[x] & lm) != 0 || (shift && fr.und[y] != 0) || (!shift && (fr.und[y] & lm) != 0) { u = u | lm; }
                k += 1;
            }
        } else if op == ir.OP_VSHUFFLE {
            let x = f.vArgs[v][0];
            let y = f.vArgs[v][1];
            let sm = f.vAuxInt[v];
            eval.shuffleLanes(t, sm, fr.vals[x], hiOf(fr, x), fr.vals[y], hiOf(fr, y), ref lo, ref hi);
            var k = 0;
            while k < ir.lanes(t) {
                let s = ir.shuffleLane(sm, k);
                let from = if s < 4 { fr.und[x] & eval.laneBytes(t, s) } else { fr.und[y] & eval.laneBytes(t, s - 4) };
                if from != 0 { u = u | eval.laneBytes(t, k); }
                k += 1;
            }
        } else {
            ref self.ub("cannot evaluate {irp.valueString(m, f, v)}");
            return false;
        }
        fr.vals[v] = lo;
        setHi(ref fr, f.numValues(), v, hi);
        fr.und[v] = u;
        true
    }

    // ---------------------------------------------------------------- libc subset

    fn extern(ref self, view ir.Module m, int x, ref List<int> a, view List<int> t) : int {
        if x >= X_F32_2 {
            let y = gomath.math2(x - X_F32_2, eval.f32From(a[0]), eval.f32From(a[1]));
            return eval.f32Bits(y);
        }
        if x >= X_F32 {
            let y = gomath.math1(x - X_F32, eval.f32From(a[0]));
            return eval.f32Bits(y);
        }
        if x >= X_ZERO { return ref self.driverExtern(x, a, t); }
        if x >= X_MATH2 { return eval.f64Bits(gomath.math2(x - X_MATH2, eval.f64From(a[0]), eval.f64From(a[1]))); }
        if x >= X_MATH1 { return eval.f64Bits(gomath.math1(x - X_MATH1, eval.f64From(a[0]))); }
        if x == X_MALLOC {
            let id = ref self.newObj(a[0], OBJ_HEAP, "malloc");
            return id << 32;
        }
        if x == X_CALLOC { return ref self.alloc(a[0] * a[1]); }
        if x == X_REALLOC {
            let id = ref self.newObj(a[1], OBJ_HEAP, "realloc");
            if a[0] != 0 {
                let okp = ref self.span(a[0], 0, false);
                if !okp || self.spOff != 0 || self.kindOf(self.spId) != OBJ_HEAP {
                    self.failed = false;
                    return ref self.ub("realloc of invalid pointer");
                }
                let o = self.spId;
                var k = 0;
                let ni = self.objSize(id);
                let no = self.objSize(o);
                let nn = if ni < no { ni } else { no };
                while k < nn {
                    self.oMem[id][k] = self.oMem[o][k];
                    self.oMem[id][ni + k] = self.oMem[o][no + k];
                    k += 1;
                }
                ref self.kill(o);
            }
            return id << 32;
        }
        if x == X_FREE {
            if a[0] == 0 { return 0; }
            let okp = ref self.span(a[0], 0, false);
            if !okp || self.spOff != 0 || self.kindOf(self.spId) != OBJ_HEAP {
                self.failed = false;
                return ref self.ub("free of invalid pointer {gofmt.hexU(a[0])}");
            }
            ref self.kill(self.spId);
            return 0;
        }
        if x == X_MEMCPY || x == X_MEMMOVE {
            ref self.copyMem(a[0], a[1], a[2], x == X_MEMMOVE);
            return a[0];
        }
        if x == X_MEMSET {
            ref self.setMem(a[0], a[1] & 255, false, a[2]);
            return a[0];
        }
        if x == X_MEMCMP {
            var p = List<u8>();
            var q = List<u8>();
            if !ref self.readBytes(a[0], a[2], ref p) { return 0; }
            if !ref self.readBytes(a[1], a[2], ref q) { return 0; }
            var k = 0;
            while k < p.len() {
                if p[k] < q[k] { return -1; }
                if p[k] > q[k] { return 1; }
                k += 1;
            }
            return 0;
        }
        if x == X_STRLEN {
            var s = StrBuf.new();
            ref self.cString(a[0], ref s);
            return s.len();
        }
        if x == X_STRCMP {
            let p = ref self.cStr(a[0]);
            if self.failed { return 0; }
            let q = ref self.cStr(a[1]);
            if self.failed { return 0; }
            return compareStr(p, q);
        }
        if x == X_WRITE {
            var p = List<u8>();
            if !ref self.readBytes(a[1], a[2], ref p) { return 0; }
            let fd = eval.signed(ir.I32, a[0] & 4294967295);
            if fd == 1 {
                for c in p { ref self.stdout.writeByte(c); }
            } else if fd == 2 {
                for c in p { ref self.stderr.writeByte(c); }
            } else {
                return -1;
            }
            return a[2];
        }
        if x == X_PUTS {
            let s = ref self.cStr(a[0]);
            if self.failed { return 0; }
            ref self.stdout.write(s);
            ref self.stdout.writeByte(10);
            return 1;
        }
        if x == X_PUTCHAR {
            ref self.stdout.writeByte(u8(a[0] & 255));
            return a[0] & 255;
        }
        if x == X_PRINTF {
            let s = ref self.printf(a, t, 0);
            if self.failed { return 0; }
            ref self.stdout.write(s);
            return s.len();
        }
        if x == X_SNPRINTF {
            let s = ref self.printf(a, t, 2);
            if self.failed { return 0; }
            let n = a[1];
            if n > 0 {
                var w = s;
                if w.len() >= n { w = s.sub(0, n - 1); }
                if !ref self.writeStr(a[0], w, true) { return 0; }
            }
            return s.len();
        }
        if x == X_SPRINTF {
            let s = ref self.printf(a, t, 1);
            if self.failed { return 0; }
            ref self.writeStr(a[0], s, true);
            return s.len();
        }
        if x == X_STRTOD {
            let s = ref self.cStr(a[0]);
            if self.failed { return 0; }
            // strings.TrimLeft(s, " \t\n")
            var skip = 0;
            while skip < s.len() && (s.byteAt(skip) == u8(32) || s.byteAt(skip) == u8(9) || s.byteAt(skip) == u8(10)) { skip += 1; }
            let tt = s.sub(skip, s.len());
            // longest prefix that parses
            var n = 0;
            var v = 0;
            var k = tt.len();
            while k > 0 {
                let p = gofmt.parseFloat(tt.sub(0, k));
                if p.ok {
                    n = k + skip;
                    v = p.bits;
                    break;
                }
                k -= 1;
            }
            if a[1] != 0 {
                if !ref self.writeInt(a[1], 8, a[0] + n) { return 0; }
            }
            return v;
        }
        if x == X_SYSCONF { return 4; }
        if x == X_ISATTY { return 0; }
        if x == X_ABORT { return ref self.trap("abort", "abort()"); }
        if x == X_EXIT {
            let code = eval.signed(ir.I32, a[0] & 4294967295);
            ref self.fail("exit({code})");
            self.exited = true;
            self.exitCode = code;
            return 0;
        }
        0
    }

    // driverExtern runs one of the externs cmd/bic's runInterp installs.
    fn driverExtern(ref self, int x, view List<int> a, view List<int> t) : int {
        if x == X_ZERO { return 0; }
        if x == X_ERRNO { return ref self.alloc(8); }
        if x == X_POWF {
            let y = gomath.pow(eval.f32From(a[0]), eval.f32From(a[1]));
            return eval.f32Bits(y);
        }
        if x == X_CSNPRINTF {
            let f = ref self.cStr(a[2]);
            if self.failed { return 0; }
            var rest = List<int>();
            var k = 3;
            while k < a.len() {
                ref rest.push(a[k]);
                k += 1;
            }
            // C's snprintf writes at most n - 1 bytes and a NUL, and
            // returns the length the whole text needs (fmt.bi retries
            // with a bigger buffer when it is n or more)
            let out = cfmt(f, rest);
            let n = a[1];
            if n > 0 {
                var w = out;
                if w.len() >= n { w = out.sub(0, n - 1); }
                if !ref self.writeStr(a[0], w, true) { return 0; }
            }
            return out.len();
        }
        if x == X_CSTRTOD {
            let s = ref self.cStr(a[0]);
            if self.failed { return 0; }
            var n = s.len();
            let p = gofmt.parseFloat(gofmt.trimSpace(s));
            if !p.ok { n = 0; }
            if a[1] != 0 { ref self.writeInt(a[1], 8, a[0] + n); }
            return p.bits;
        }
        0
    }

    // printf formats a C printf call (a[s] is the format string's address).
    fn printf(ref self, view List<int> a, view List<int> t, int s) : str {
        let format = ref self.cStr(a[s]);
        if self.failed { return ""; }
        var ai = s + 1;
        var out = StrBuf.new();
        let n = format.len();
        var i = 0;
        while i < n {
            let c = format.byteAt(i);
            if c != u8(37) {
                ref out.writeByte(c);
                i += 1;
                continue;
            }
            i += 1;
            if i >= n { break; }
            if format.byteAt(i) == u8(37) {
                ref out.writeByte(37);
                i += 1;
                continue;
            }
            var flags = StrBuf.new();
            while i < n && isFlag(format.byteAt(i)) {
                ref flags.writeByte(format.byteAt(i));
                i += 1;
            }
            let fl = flags.str();
            var width = 0;
            var prec = -1;
            if i < n && format.byteAt(i) == u8(42) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                width = eval.signed(ir.I32, a[ai] & 4294967295);
                ai += 1;
                i += 1;
            }
            while i < n && format.byteAt(i) >= u8(48) && format.byteAt(i) <= u8(57) {
                width = width * 10 + int(format.byteAt(i)) - 48;
                i += 1;
            }
            if i < n && format.byteAt(i) == u8(46) {
                i += 1;
                prec = 0;
                if i < n && format.byteAt(i) == u8(42) {
                    if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                    prec = eval.signed(ir.I32, a[ai] & 4294967295);
                    ai += 1;
                    i += 1;
                }
                while i < n && format.byteAt(i) >= u8(48) && format.byteAt(i) <= u8(57) {
                    prec = prec * 10 + int(format.byteAt(i)) - 48;
                    i += 1;
                }
            }
            var long = 0;
            while i < n && isLength(format.byteAt(i)) {
                let lc = format.byteAt(i);
                if lc == u8(104) {
                    if long == -1 { long = -2; } else { long = -1; }
                } else {
                    long = 2;
                }
                i += 1;
            }
            if i >= n { break; }
            let verb = format.byteAt(i);
            if verb == u8(100) || verb == u8(105) || verb == u8(117) || verb == u8(120) || verb == u8(88) || verb == u8(111) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                let x = a[ai];
                ai += 1;
                var sv = 0;
                var uv = 0;
                if long == 2 {
                    sv = x;
                    uv = x;
                } else if long == -1 {
                    sv = eval.signed(ir.I16, x & 65535);
                    uv = x & 65535;
                } else if long == -2 {
                    sv = eval.signed(ir.I8, x & 255);
                    uv = x & 255;
                } else {
                    sv = eval.signed(ir.I32, x & 4294967295);
                    uv = x & 4294967295;
                }
                var f = gofmt.noFlags();
                if prec >= 0 {
                    gofmt.flagChars(ref f, gofmt.withoutZero(fl));
                } else {
                    gofmt.flagChars(ref f, fl);
                }
                gofmt.widthText(ref f, width);
                if prec >= 0 {
                    f.prec = prec;
                    f.precPresent = true;
                }
                if verb == u8(100) || verb == u8(105) {
                    gofmt.fmtInteger(ref out, f, sv, 10, true, false);
                } else if verb == u8(117) {
                    gofmt.fmtInteger(ref out, f, uv, 10, false, false);
                } else if verb == u8(111) {
                    gofmt.fmtInteger(ref out, f, uv, 8, false, false);
                } else {
                    gofmt.fmtInteger(ref out, f, uv, 16, false, verb == u8(88));
                }
            } else if verb == u8(99) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                let x = a[ai];
                ai += 1;
                var f = gofmt.noFlags();
                gofmt.flagChars(ref f, fl);
                gofmt.widthText(ref f, width);
                gofmt.fmtC(ref out, f, x & 255);
            } else if verb == u8(115) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                let x = a[ai];
                ai += 1;
                var sv = "";
                if x == 0 {
                    sv = "(null)";
                } else if prec >= 0 {
                    var bb = StrBuf.new();
                    var k = 0;
                    while k < prec {
                        let ch = ref self.readInt(x + k, 1);
                        if self.failed { return ""; }
                        if ch == 0 { break; }
                        ref bb.writeByte(u8(ch));
                        k += 1;
                    }
                    sv = bb.str();
                } else {
                    sv = ref self.cStr(x);
                    if self.failed { return ""; }
                }
                var f = gofmt.noFlags();
                gofmt.flagChars(ref f, fl);
                gofmt.widthText(ref f, width);
                gofmt.pad(ref out, f, sv);
            } else if verb == u8(112) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                let x = a[ai];
                ai += 1;
                var sv = "(nil)";
                if x != 0 { sv = gofmt.hexU(x); }
                var f = gofmt.noFlags();
                gofmt.flagChars(ref f, fl);
                gofmt.widthText(ref f, width);
                gofmt.pad(ref out, f, sv);
            } else if verb == u8(102) || verb == u8(70) || verb == u8(101) || verb == u8(69) || verb == u8(103) || verb == u8(71) {
                if ai >= a.len() { ref self.ub("printf: missing argument"); return ""; }
                var x = a[ai];
                if t[ai] == ir.F32 { x = ir.f32BitsToF64Bits(x & 4294967295); }
                ai += 1;
                var v = verb;
                if v == u8(70) { v = u8(102); }
                cfloat(ref out, x, v, fl, width, prec);
            } else {
                ref out.writeByte(37);
                ref out.writeByte(verb);
            }
            i += 1;
        }
        out.str()
    }
}

// hiOf is the high half of a 16-byte vector value of fr (0 for others).
fn hiOf(view Frame fr, int v) : int { if fr.hi.len() == 0 { 0 } else { fr.hi[v] } }

// setHi sets it, making room for the halves (n values) on first use.
fn setHi(ref Frame fr, int n, int v, int x) {
    if fr.hi.len() == 0 {
        if x == 0 { return; }
        fr.hi = util.ints(n, 0);
    }
    fr.hi[v] = x;
}

fn isFlag(u8 c) : bool { c == u8(45) || c == u8(43) || c == u8(32) || c == u8(35) || c == u8(48) }

fn isLength(u8 c) : bool {
    c == u8(104) || c == u8(108) || c == u8(76) || c == u8(113) || c == u8(106) || c == u8(122) || c == u8(116)
}

// compareStr is strings.Compare.
fn compareStr(view str p, view str q) : int {
    var k = 0;
    while k < p.len() && k < q.len() {
        if p.byteAt(k) < q.byteAt(k) { return -1; }
        if p.byteAt(k) > q.byteAt(k) { return 1; }
        k += 1;
    }
    if p.len() < q.len() { return -1; }
    if p.len() > q.len() { return 1; }
    0
}

// cfloat formats a float conversion as Go's fmt.Sprintf does for the
// C flags, width and precision.
fn cfloat(ref StrBuf out, int x, u8 verb, view str flags, int width, int prec0) {
    var prec = prec0;
    let isNaN = (x & 9223372036854775807) > 9218868437227405312;
    let isInf = (x & 9223372036854775807) == 9218868437227405312;
    if isNaN || isInf {
        var s = "";
        if isNaN {
            s = "nan";
        } else if x > 0 {
            s = "inf";
            if flagHas(flags, 43) { s = "+inf"; }
        } else {
            s = "-inf";
        }
        if verb >= u8(65) && verb <= u8(90) { s = upper(s); }
        var f = gofmt.noFlags();
        gofmt.flagChars(ref f, gofmt.withoutZero(flags));
        gofmt.widthArg(ref f, width);
        gofmt.pad(ref out, f, s);
        return;
    }
    if prec < 0 { prec = 6; }
    if (verb == u8(103) || verb == u8(71)) && prec == 0 { prec = 1; }
    var f = gofmt.noFlags();
    gofmt.flagChars(ref f, flags);
    gofmt.widthArg(ref f, width);
    f.prec = prec;
    f.precPresent = true;
    gofmt.fmtFloat(ref out, f, x, verb, prec);
}

fn flagHas(view str s, int c) : bool {
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == c { return true; }
        i += 1;
    }
    false
}

fn upper(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c >= u8(97) && c <= u8(122) { ref b.writeByte(c - u8(32)); } else { ref b.writeByte(c); }
        i += 1;
    }
    b.str()
}

// externId maps an imported function's name to its extern (X_NONE if
// the interpreter does not model it); driver adds cmd/bic's overrides,
// which take precedence.
fn externId(view str name, bool driver) : int {
    if driver {
        if name == "isatty" || name == "pthread_mutex_lock" || name == "pthread_mutex_unlock" || name == "pthread_mutex_init"
            || name == "pthread_mutex_destroy" || name == "getenv" {
            return X_ZERO;
        }
        if name == "__errno_location" { return X_ERRNO; }
        if name == "snprintf" { return X_CSNPRINTF; }
        if name == "strtod" { return X_CSTRTOD; }
        if name == "powf" { return X_POWF; }
    }
    if name == "malloc" { return X_MALLOC; }
    if name == "calloc" { return X_CALLOC; }
    if name == "realloc" { return X_REALLOC; }
    if name == "free" { return X_FREE; }
    if name == "memcpy" { return X_MEMCPY; }
    if name == "memmove" { return X_MEMMOVE; }
    if name == "memset" { return X_MEMSET; }
    if name == "memcmp" { return X_MEMCMP; }
    if name == "strlen" { return X_STRLEN; }
    if name == "strcmp" { return X_STRCMP; }
    if name == "write" { return X_WRITE; }
    if name == "puts" { return X_PUTS; }
    if name == "putchar" { return X_PUTCHAR; }
    if name == "printf" { return X_PRINTF; }
    if name == "snprintf" { return X_SNPRINTF; }
    if name == "sprintf" { return X_SPRINTF; }
    if name == "strtod" { return X_STRTOD; }
    if name == "sysconf" { return X_SYSCONF; }
    if name == "isatty" { return X_ISATTY; }
    if name == "abort" { return X_ABORT; }
    if name == "exit" || name == "_exit" { return X_EXIT; }
    let m1 = gomath.math1Id(name);
    if m1 >= 0 { return X_MATH1 + m1; }
    let m2 = gomath.math2Id(name);
    if m2 >= 0 { return X_MATH2 + m2; }
    // the f32 forms (sinf, fmodf, ...), which programs reach through std's
    // f32 methods and f32 %
    if name.len() > 1 && name.endsWith("f") {
        let base = name.sub(0, name.len() - 1);
        let f1 = gomath.math1Id(base);
        if f1 >= 0 { return X_F32 + f1; }
        let f2 = gomath.math2Id(base);
        if f2 >= 0 { return X_F32_2 + f2; }
    }
    X_NONE
}

// cfmt implements the few printf conversions std uses (cmd/bic's
// snprintf): %.*g %.*f %.*e.
fn cfmt(view str f, view List<int> args) : str {
    var b = StrBuf.new();
    var ai = 0;
    var i = 0;
    while i < f.len() {
        if f.byteAt(i) != u8(37) {
            ref b.writeByte(f.byteAt(i));
            i += 1;
            continue;
        }
        i += 1;
        var prec = -1;
        if i + 1 < f.len() && f.byteAt(i) == u8(46) && f.byteAt(i + 1) == u8(42) {
            prec = eval.signed(ir.I32, args[ai] & 4294967295);
            ai += 1;
            i += 2;
        }
        let c = f.byteAt(i);
        let v = args[ai];
        ai += 1;
        if c == u8(103) {
            ref b.write(cG(v, prec));
        } else if c == u8(102) {
            ref b.write(gofmt.formatFloat(v, u8(102), prec));
        } else if c == u8(101) {
            ref b.write(gofmt.formatFloat(v, u8(101), prec));
        }
        i += 1;
    }
    b.str()
}

// cG is C's %.*g as cmd/bic's cG computes it.
fn cG(int v, int prec0) : str {
    var prec = prec0;
    if prec == 0 { prec = 1; }
    if prec < 0 { prec = 6; }
    var exp = 0;
    let finite = (v & 9223372036854775807) < 9218868437227405312;
    if (v & 9223372036854775807) != 0 {
        if finite {
            // the exponent of the %e form (Go corrects floor(log10|v|) with it)
            let s = gofmt.formatFloat(v, u8(101), prec - 1);
            var k = 0;
            while k < s.len() && s.byteAt(k) != u8(101) { k += 1; }
            exp = atoi(s.sub(k + 1, s.len()));
        } else {
            // int(math.Floor(math.Log10(+-Inf or NaN))) on amd64
            exp = -9223372036854775807 - 1;
        }
    }
    if exp < -4 || exp >= prec {
        let s = gofmt.formatFloat(v, u8(101), prec - 1);
        var k = 0;
        while k < s.len() && s.byteAt(k) != u8(101) { k += 1; }
        var mant = s.sub(0, k);
        let ex = if k < s.len() { s.sub(k + 1, s.len()) } else { "" };
        if flagHas(mant, 46) { mant = trimRight(trimRight(mant, 48), 46); }
        var e = atoi(ex);
        var sign = "+";
        if e < 0 {
            sign = "-";
            e = -e;
        }
        let es = if e < 10 { "0{e}" } else { "{e}" };
        return "{mant}e{sign}{es}";
    }
    var s = gofmt.formatFloat(v, u8(102), prec - 1 - exp);
    if flagHas(s, 46) { s = trimRight(trimRight(s, 48), 46); }
    s
}

fn trimRight(view str s, int c) : str {
    var e = s.len();
    while e > 0 && int(s.byteAt(e - 1)) == c { e -= 1; }
    s.sub(0, e)
}

// atoi is strconv.Atoi with errors giving 0.
fn atoi(view str s) : int {
    var i = 0;
    var neg = false;
    if s.len() == 0 { return 0; }
    if s.byteAt(0) == u8(43) || s.byteAt(0) == u8(45) {
        neg = s.byteAt(0) == u8(45);
        i = 1;
    }
    if i >= s.len() { return 0; }
    var n = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return 0; }
        n = n * 10 + c - 48;
        i += 1;
    }
    if neg { return -n; }
    n
}

// ---------------------------------------------------------------- Module.Interp

// Result is Module.Interp's result: the value, what was written to stdout
// and the error text ("" for none).
struct Result {
    int r;
    str out;
    str err;
}

// interp runs function fname with the given canonical-bit arguments
// (Go's Module.Interp).
fn interp(view ir.Module m, view str fname, view List<int> args) : Result {
    var it = newInterpreter(m);
    let r = ref it.call(m, fname, args);
    var err = "";
    if it.failed {
        err = it.msg;
    } else if it.rUnd != 0 {
        err = "result is undef";
    }
    Result { r: r, out: it.stdout.str(), err: err }
}

// ---------------------------------------------------------------- bic run --interp

// runInterp executes main in the IR interpreter (no native code needed),
// as `bic run --interp` does: it writes what the program wrote to stdout
// and stderr, then any error, and returns the exit code.
// cpuid is register k (0..3: eax, ebx, ecx, edx; 4: xgetbv's eax) of the
// interpreter's CPU for leaf (or extended control register) x: one with
// AVX2 and the OS support for it, as it runs I32X8 code (scalarized),
// SSSE3 (bit 9 of leaf 1's ecx), which every AVX2 CPU has, and AES-NI and
// PCLMULQDQ (bits 25 and 1), whose VOps it scalarizes too, and nothing
// else.
fn cpuid(int x, int k) : int {
    if k == 4 { return if x == 0 { 7 } else { 0 }; }
    if x == 0 && k == 0 { return 7; }
    if x == 1 && k == 2 { return (1 << 1) | (1 << 9) | (1 << 25) | (1 << 27) | (1 << 28); }
    if x == 7 && k == 1 { return 32; }
    0
}

fn runInterp(view ir.Module m, view List<str> args) : int {
    var it = newInterpreter(m);
    it.maxSteps = 2000000000;
    it.driverExterns = true;
    // main's argc and argv, as a native run gets them: args[0] is the
    // program, then its arguments; argv[argc] is null
    let argv = ref it.alloc(8 * (args.len() + 1));
    for i, a in args {
        let p = ref it.alloc(a.len() + 1);
        ref it.writeStr(p, a, true);
        ref it.writeInt(argv + 8 * i, 8, p);
    }
    var margs = List<int>();
    ref margs.push(args.len());
    ref margs.push(argv);
    let r = ref it.call(m, "main", margs);
    let out = it.stdout.str();
    let errOut = it.stderr.str();
    printRaw(out);
    core.flushStdout();
    writeStderr(errOut);
    if it.failed {
        writeStderr("interp: {it.msg}\n");
        return 1;
    }
    eval.signed(ir.I32, r & 4294967295)
}

fn writeStderr(view str s) {
    unsafe { core.writeAll(2, core.strData(s), core.strLen(s)); }
}
