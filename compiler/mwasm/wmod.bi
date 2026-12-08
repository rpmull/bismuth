// mwasm.wmod: an optimized IR module to a WebAssembly (wasm32) module.
//
// Layout of linear memory: 0..1023 unused (a null pointer's neighbourhood),
// the globals from 1024, then the shadow stack (for allocas and varargs;
// __stack_pointer starts at its top and it grows down), then the heap,
// which the runtime grows page by page (__heap_base). C functions the IR
// imports become imports from module "env", which the JS runtime
// provides; memcpy, memset, memcmp, strlen and the C math functions wasm
// has instructions for are lowered in the module instead. A function's
// address is its slot in the exported table (0 is null); a pointer stored
// in data is 8 bytes, the slot or address zero-extended.

import util;
import mir.ir;
import mir.scalarize;
import mwasm.wbin as wb;
import mwasm.wfunc as wf;
import mwasm.wptr;
import mwasm.wloop;

const DATA_BASE = 1024;
const PAGE = 65536;

struct Options {
    int stackSize = 4194304;    // 4 MiB shadow stack
    int initialHeap = 16777216; // pages committed at start past the stack
    bool names = true;          // a name section (stack traces name functions)
}

// Import is one function the JS runtime must provide.
struct Import {
    str name;
    List<int> params;   // wasm value types
    List<int> results;
    bool variadic;
}

struct Output {
    List<u8> wasm;
    List<Import> imports;
    List<str> exports;
    int heapBase = 0;
    int stackTop = 0;
    str err = "";
}

fn alignUp(int x, int a) : int { (x + a - 1) / a * a }

fn isImport(view ir.Func f) : bool { f.linkage == ir.LINK_IMPORT || f.blocks.len() == 0 }

fn compileModule(ref ir.Module m, view Options o) : Output {
    var out = Output { wasm: List<u8>(), imports: List<Import>(), exports: List<str>() };
    // no SIMD lowering yet: vectors become scalars
    scalarize.scalarizeModule(ref m);
    // the hot loops of main and what only it runs, as functions of their
    // own that V8 can tier up (#780)
    wloop.outlineLoops(ref m);

    var md = wf.newMod();
    for n in wf.builtinNames() { ref md.builtin.put(n, 1); }

    // function index space: imports, then the module's functions, then helpers
    var importFuncs = List<int>();
    var definedFuncs = List<int>();
    for i, f in m.funcs {
        if isImport(f) {
            if md.builtin.has(f.name) { continue; }
            ref importFuncs.push(i);
        } else {
            ref definedFuncs.push(i);
        }
    }
    var idx = 0;
    for i in importFuncs {
        let f = m.funcs[i];
        ref md.funcIdx.put(f.name, idx);
        ref md.funcVariadic.push(f.sig.variadic);
        ref md.funcFixed.push(f.sig.params.len());
        idx += 1;
    }
    for i in definedFuncs {
        ref md.funcIdx.put(m.funcs[i].name, idx);
        ref md.funcVariadic.push(false);
        ref md.funcFixed.push(m.funcs[i].params.len());
        idx += 1;
    }
    // helpers
    md.hMemcmp = idx;
    md.hStrlen = idx + 1;
    md.hUmulh = idx + 2;
    md.hBswap32 = idx + 3;
    md.hBswap64 = idx + 4;
    md.hRound64 = idx + 5;
    md.hRound32 = idx + 6;
    let nHelpers = 7;

    // table: functions whose address is taken (slot 0 is null)
    var tableFuncs = List<str>();
    ref tableFuncs.push("");
    for f in m.funcs {
        if isImport(f) { continue; }
        for b in f.blocks {
            for v in f.bValues[b] {
                if f.vOp[v] == ir.OP_FUNCADDR && !md.tableIdx.has(f.vSym[v]) {
                    ref md.tableIdx.put(f.vSym[v], tableFuncs.len());
                    ref tableFuncs.push(f.vSym[v]);
                }
            }
        }
    }
    for g in m.globals {
        for s in g.relSym {
            if m.funcIndex(s) >= 0 && !md.tableIdx.has(s) {
                ref md.tableIdx.put(s, tableFuncs.len());
                ref tableFuncs.push(s);
            }
        }
    }

    // data layout
    var addr = DATA_BASE;
    for g in m.globals {
        var al = g.align;
        if al < 1 { al = 1; }
        addr = alignUp(addr, al);
        ref md.globalAddr.put(g.name, addr);
        var sz = g.size;
        if sz < g.data.len() { sz = g.data.len(); }
        if sz < 1 { sz = 1; }
        addr += sz;
    }
    let dataEnd = alignUp(addr, 16);
    let stackTop = alignUp(dataEnd + o.stackSize, 16);
    let heapBase = alignUp(stackTop, PAGE);
    out.heapBase = heapBase;
    out.stackTop = stackTop;
    md.spGlobal = 0;

    // types of the imports and functions
    var importTypes = List<int>();
    for i in importFuncs {
        let f = m.funcs[i];
        if f.sig.hasArgInfo() || f.sig.retStruct {
            var structs = false;
            for c in f.sig.aiClass { if c != ir.ARG_SCALAR { structs = true; } }
            if structs || f.sig.retStruct {
                ref md.errors.push("{f.name}: C structs by value can't cross into JavaScript (wasm32)");
            }
        }
        ref importTypes.push(ref md.sigType(f.sig));
        var imp = Import { name: f.name, params: List<int>(), results: List<int>(), variadic: f.sig.variadic };
        for p in f.sig.params { ref imp.params.push(wf.wt(p)); }
        if f.sig.variadic { ref imp.params.push(wb.T_I32); }
        if f.sig.ret != ir.VOID { ref imp.results.push(wf.wt(f.sig.ret)); }
        ref out.imports.push(imp);
    }
    var funcTypes = List<int>();
    for i in definedFuncs { ref funcTypes.push(ref md.sigType(m.funcs[i].sig)); }
    let tI64I64 = ref md.typeOf([wb.T_I64, wb.T_I64], [wb.T_I64]);
    let List<int> helperTypes = [
        ref md.typeOf([wb.T_I32, wb.T_I32, wb.T_I64], [wb.T_I32]),
        ref md.typeOf([wb.T_I32], [wb.T_I64]),
        tI64I64,
        ref md.typeOf([wb.T_I32], [wb.T_I32]),
        ref md.typeOf([wb.T_I64], [wb.T_I64]),
        ref md.typeOf([wb.T_F64], [wb.T_F64]),
        ref md.typeOf([wb.T_F32], [wb.T_F32]),
    ];

    // code (compiling may intern more types, for call_indirect)
    var code = wb.Buf.new();
    ref code.u32(definedFuncs.len() + nHelpers);
    for i in definedFuncs {
        wptr.widen(ref m.funcs[i]);
        let r = wf.compileFunc(m.funcs[i], ref md);
        if r.err != "" { ref md.errors.push(r.err); }
        ref code.u32(r.body.len());
        ref code.append(r.body);
    }
    for h in helperBodies() {
        ref code.u32(h.len());
        ref code.append(h);
    }
    if md.errors.len() > 0 {
        var b = StrBuf.new();
        for i, e in md.errors {
            if i >= 20 {
                ref b.write("\n... and {md.errors.len() - 20} more");
                break;
            }
            if i > 0 { ref b.write("\n"); }
            ref b.write("wasm32: {e}");
        }
        out.err = b.str();
        return out;
    }

    // ---------------------------------------------------------------- sections
    var w = wb.Buf.new();
    ref w.bytes([0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]);

    var sec = wb.Buf.new();
    ref sec.u32(md.types.len());
    for t in md.types { ref sec.append(t); }
    ref w.section(wb.SEC_TYPE, sec);

    sec = wb.Buf.new();
    ref sec.u32(importFuncs.len());
    for k, i in importFuncs {
        ref sec.name("env");
        ref sec.name(m.funcs[i].name);
        ref sec.byte(0);
        ref sec.u32(importTypes[k]);
    }
    ref w.section(wb.SEC_IMPORT, sec);

    sec = wb.Buf.new();
    ref sec.u32(funcTypes.len() + nHelpers);
    for t in funcTypes { ref sec.u32(t); }
    for t in helperTypes { ref sec.u32(t); }
    ref w.section(wb.SEC_FUNCTION, sec);

    sec = wb.Buf.new();
    ref sec.u32(1);
    ref sec.byte(wb.T_FUNCREF);
    ref sec.byte(0);
    ref sec.u32(tableFuncs.len());
    ref w.section(wb.SEC_TABLE, sec);

    sec = wb.Buf.new();
    ref sec.u32(1);
    ref sec.byte(0);
    ref sec.u32((heapBase + o.initialHeap) / PAGE);
    ref w.section(wb.SEC_MEMORY, sec);

    sec = wb.Buf.new();
    ref sec.u32(2);
    ref sec.byte(wb.T_I32);
    ref sec.byte(1);
    ref sec.byte(wb.OP_I32_CONST);
    ref sec.s64(stackTop);
    ref sec.byte(wb.OP_END);
    ref sec.byte(wb.T_I32);
    ref sec.byte(0);
    ref sec.byte(wb.OP_I32_CONST);
    ref sec.s64(heapBase);
    ref sec.byte(wb.OP_END);
    ref w.section(wb.SEC_GLOBAL, sec);

    // exports: memory, table, the globals, main and every export function
    sec = wb.Buf.new();
    var exps = wb.Buf.new();
    var nexp = 0;
    ref exps.name("memory");
    ref exps.byte(2);
    ref exps.u32(0);
    nexp += 1;
    ref exps.name("__indirect_function_table");
    ref exps.byte(1);
    ref exps.u32(0);
    nexp += 1;
    ref exps.name("__stack_pointer");
    ref exps.byte(3);
    ref exps.u32(0);
    nexp += 1;
    ref exps.name("__heap_base");
    ref exps.byte(3);
    ref exps.u32(1);
    nexp += 1;
    for i in definedFuncs {
        let f = m.funcs[i];
        if f.linkage == ir.LINK_EXPORT || f.name == m.entry {
            ref exps.name(f.name);
            ref exps.byte(0);
            ref exps.u32(md.funcIdx.get(f.name));
            ref out.exports.push(f.name);
            nexp += 1;
        }
    }
    ref sec.u32(nexp);
    ref sec.append(exps);
    ref w.section(wb.SEC_EXPORT, sec);

    // element: the table's functions from slot 1
    if tableFuncs.len() > 1 {
        sec = wb.Buf.new();
        ref sec.u32(1);
        ref sec.u32(0);
        ref sec.byte(wb.OP_I32_CONST);
        ref sec.s64(1);
        ref sec.byte(wb.OP_END);
        ref sec.u32(tableFuncs.len() - 1);
        var k = 1;
        while k < tableFuncs.len() {
            let fi = md.funcIdx.get(tableFuncs[k]);
            if fi < 0 {
                out.err = "wasm32: the address of {tableFuncs[k]} is taken, which this module cannot provide";
                return out;
            }
            ref sec.u32(fi);
            k += 1;
        }
        ref w.section(wb.SEC_ELEMENT, sec);
    }

    // data count (bulk memory needs it with memory.init; harmless otherwise)
    var segs = List<int>();
    for gi, g in m.globals {
        if g.data.len() > 0 || g.relOff.len() > 0 { ref segs.push(gi); }
    }
    sec = wb.Buf.new();
    ref sec.u32(segs.len());
    ref w.section(wb.SEC_DATACOUNT, sec);

    ref w.section(wb.SEC_CODE, code);

    sec = wb.Buf.new();
    ref sec.u32(segs.len());
    for gi in segs {
        let g = m.globals[gi];
        var bytes = List<u8>();
        var sz = g.size;
        if sz < g.data.len() { sz = g.data.len(); }
        for i in 0..sz { ref bytes.push(if i < g.data.len() { g.data[i] } else { 0 }); }
        for k, off in g.relOff {
            let s = g.relSym[k];
            var val = md.globalAddr.get(s);
            if val < 0 { val = md.tableIdx.get(s); }
            if val < 0 {
                out.err = "wasm32: {g.name} refers to unknown symbol {s}";
                return out;
            }
            val += g.relAddend[k];
            var j = 0;
            while j < 8 {
                if off + j < bytes.len() { bytes[off + j] = u8.wrap(val >> (8 * j)); }
                j += 1;
            }
        }
        ref sec.u32(0);
        ref sec.byte(wb.OP_I32_CONST);
        ref sec.s64(md.globalAddr.get(g.name));
        ref sec.byte(wb.OP_END);
        ref sec.u32(bytes.len());
        ref sec.bytes(bytes);
    }
    ref w.section(wb.SEC_DATA, sec);

    if o.names {
        // the name section's function names
        var sub = wb.Buf.new();
        let total = importFuncs.len() + definedFuncs.len() + nHelpers;
        ref sub.u32(total);
        var k = 0;
        for i in importFuncs {
            ref sub.u32(k);
            ref sub.name(m.funcs[i].name);
            k += 1;
        }
        for i in definedFuncs {
            ref sub.u32(k);
            ref sub.name(m.funcs[i].name);
            k += 1;
        }
        for n in ["__bi_memcmp", "__bi_strlen", "__bi_umulh", "__bi_bswap32", "__bi_bswap64", "__bi_round", "__bi_roundf"] {
            ref sub.u32(k);
            ref sub.name(n);
            k += 1;
        }
        var ns = wb.Buf.new();
        ref ns.name("name");
        ref ns.byte(1);
        ref ns.u32(sub.len());
        ref ns.append(sub);
        ref w.section(wb.SEC_CUSTOM, ns);
    }
    out.wasm = w.b;
    out
}

// ---------------------------------------------------------------- helpers

fn op(ref wb.Buf b, int o) { ref b.byte(o); }
fn lget(ref wb.Buf b, int l) { ref b.byte(wb.OP_LOCAL_GET); ref b.u32(l); }
fn lset(ref wb.Buf b, int l) { ref b.byte(wb.OP_LOCAL_SET); ref b.u32(l); }
fn ltee(ref wb.Buf b, int l) { ref b.byte(wb.OP_LOCAL_TEE); ref b.u32(l); }
fn i32c(ref wb.Buf b, int x) { ref b.byte(wb.OP_I32_CONST); ref b.s64(x); }
fn i64c(ref wb.Buf b, int x) { ref b.byte(wb.OP_I64_CONST); ref b.s64(x); }

fn locals(ref wb.Buf b, view List<(int, int)> runs) {
    ref b.u32(runs.len());
    for r in runs {
        ref b.u32(r.0);
        ref b.byte(r.1);
    }
}

fn helperBodies() : List<wb.Buf> {
    var hs = List<wb.Buf>();

    // memcmp(a i32, b i32, n i64) i32: 8 bytes at a time while they match,
    // then bytes
    var b = wb.Buf.new();
    locals(ref b, [(2, wb.T_I32)]);   // 3: end, 4: x
    // end = a + wrap(n)
    lget(ref b, 0);
    lget(ref b, 2);
    op(ref b, wb.OP_I32_WRAP_I64);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 3);
    // while end - a >= 8 && load64(a) == load64(b): a += 8, b += 8
    op(ref b, wb.OP_BLOCK);
    ref b.byte(wb.T_EMPTY);
    op(ref b, wb.OP_LOOP);
    ref b.byte(wb.T_EMPTY);
    lget(ref b, 3);
    lget(ref b, 0);
    op(ref b, wb.OP_I32_SUB);
    i32c(ref b, 8);
    op(ref b, wb.OP_I32_LT_U);
    op(ref b, wb.OP_BR_IF);
    ref b.u32(1);
    lget(ref b, 0);
    ref b.byte(wb.OP_I64_LOAD);
    ref b.memarg(0, 0);
    lget(ref b, 1);
    ref b.byte(wb.OP_I64_LOAD);
    ref b.memarg(0, 0);
    op(ref b, wb.OP_I64_NE);
    op(ref b, wb.OP_BR_IF);
    ref b.u32(1);
    lget(ref b, 0);
    i32c(ref b, 8);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 0);
    lget(ref b, 1);
    i32c(ref b, 8);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 1);
    op(ref b, wb.OP_BR);
    ref b.u32(0);
    op(ref b, wb.OP_END);
    op(ref b, wb.OP_END);
    // bytes: while a < end
    op(ref b, wb.OP_BLOCK);
    ref b.byte(wb.T_EMPTY);
    op(ref b, wb.OP_LOOP);
    ref b.byte(wb.T_EMPTY);
    lget(ref b, 0);
    lget(ref b, 3);
    op(ref b, wb.OP_I32_GE_U);
    op(ref b, wb.OP_BR_IF);
    ref b.u32(1);
    lget(ref b, 0);
    ref b.byte(wb.OP_I32_LOAD8_U);
    ref b.memarg(0, 0);
    lget(ref b, 1);
    ref b.byte(wb.OP_I32_LOAD8_U);
    ref b.memarg(0, 0);
    op(ref b, wb.OP_I32_SUB);
    ltee(ref b, 4);
    op(ref b, wb.OP_IF);
    ref b.byte(wb.T_EMPTY);
    lget(ref b, 4);
    op(ref b, wb.OP_RETURN);
    op(ref b, wb.OP_END);
    lget(ref b, 0);
    i32c(ref b, 1);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 0);
    lget(ref b, 1);
    i32c(ref b, 1);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 1);
    op(ref b, wb.OP_BR);
    ref b.u32(0);
    op(ref b, wb.OP_END);
    op(ref b, wb.OP_END);
    i32c(ref b, 0);
    op(ref b, wb.OP_END);
    ref hs.push(b);

    // strlen(p i32) i64
    b = wb.Buf.new();
    locals(ref b, [(1, wb.T_I32)]);   // 1: q
    lget(ref b, 0);
    lset(ref b, 1);
    op(ref b, wb.OP_BLOCK);
    ref b.byte(wb.T_EMPTY);
    op(ref b, wb.OP_LOOP);
    ref b.byte(wb.T_EMPTY);
    lget(ref b, 1);
    ref b.byte(wb.OP_I32_LOAD8_U);
    ref b.memarg(0, 0);
    op(ref b, wb.OP_I32_EQZ);
    op(ref b, wb.OP_BR_IF);
    ref b.u32(1);
    lget(ref b, 1);
    i32c(ref b, 1);
    op(ref b, wb.OP_I32_ADD);
    lset(ref b, 1);
    op(ref b, wb.OP_BR);
    ref b.u32(0);
    op(ref b, wb.OP_END);
    op(ref b, wb.OP_END);
    lget(ref b, 1);
    lget(ref b, 0);
    op(ref b, wb.OP_I32_SUB);
    op(ref b, wb.OP_I64_EXTEND_I32_U);
    op(ref b, wb.OP_END);
    ref hs.push(b);

    // umulh(x i64, y i64) i64: from 32-bit halves
    b = wb.Buf.new();
    locals(ref b, [(7, wb.T_I64)]);  // 2 x0, 3 x1, 4 y0, 5 y1, 6 p00, 7 p01, 8 p10
    let mask32 = 4294967295;
    lget(ref b, 0);
    i64c(ref b, mask32);
    op(ref b, wb.OP_I64_AND);
    lset(ref b, 2);
    lget(ref b, 0);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    lset(ref b, 3);
    lget(ref b, 1);
    i64c(ref b, mask32);
    op(ref b, wb.OP_I64_AND);
    lset(ref b, 4);
    lget(ref b, 1);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    lset(ref b, 5);
    lget(ref b, 2);
    lget(ref b, 4);
    op(ref b, wb.OP_I64_MUL);
    lset(ref b, 6);
    lget(ref b, 2);
    lget(ref b, 5);
    op(ref b, wb.OP_I64_MUL);
    lset(ref b, 7);
    lget(ref b, 3);
    lget(ref b, 4);
    op(ref b, wb.OP_I64_MUL);
    lset(ref b, 8);
    // x1*y1 + (p01 >> 32) + (p10 >> 32) + (((p00 >> 32) + (p01 & m) + (p10 & m)) >> 32)
    lget(ref b, 3);
    lget(ref b, 5);
    op(ref b, wb.OP_I64_MUL);
    lget(ref b, 7);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    op(ref b, wb.OP_I64_ADD);
    lget(ref b, 8);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    op(ref b, wb.OP_I64_ADD);
    lget(ref b, 6);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    lget(ref b, 7);
    i64c(ref b, mask32);
    op(ref b, wb.OP_I64_AND);
    op(ref b, wb.OP_I64_ADD);
    lget(ref b, 8);
    i64c(ref b, mask32);
    op(ref b, wb.OP_I64_AND);
    op(ref b, wb.OP_I64_ADD);
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_SHR_U);
    op(ref b, wb.OP_I64_ADD);
    op(ref b, wb.OP_END);
    ref hs.push(b);

    // bswap32(x i32) i32: rotl(x & 0x00FF00FF, 24) | rotl(x & 0xFF00FF00, 8)
    b = wb.Buf.new();
    locals(ref b, List<(int, int)>());
    lget(ref b, 0);
    i32c(ref b, 0x00FF00FF);
    op(ref b, wb.OP_I32_AND);
    i32c(ref b, 24);
    op(ref b, wb.OP_I32_ROTL);
    lget(ref b, 0);
    i32c(ref b, ir.normInt(ir.I32, 0xFF00FF00));
    op(ref b, wb.OP_I32_AND);
    i32c(ref b, 8);
    op(ref b, wb.OP_I32_ROTL);
    op(ref b, wb.OP_I32_OR);
    op(ref b, wb.OP_END);
    ref hs.push(b);

    // bswap64(x i64) i64
    b = wb.Buf.new();
    locals(ref b, [(1, wb.T_I64)]);
    // swap bytes within 16-bit halves, then 16-bit halves within 32, then 32 halves
    // x = ((x >> 8) & 0x00FF00FF00FF00FF) | ((x & 0x00FF00FF00FF00FF) << 8)
    lget(ref b, 0);
    i64c(ref b, 8);
    op(ref b, wb.OP_I64_SHR_U);
    i64c(ref b, 0x00FF00FF00FF00FF);
    op(ref b, wb.OP_I64_AND);
    lget(ref b, 0);
    i64c(ref b, 0x00FF00FF00FF00FF);
    op(ref b, wb.OP_I64_AND);
    i64c(ref b, 8);
    op(ref b, wb.OP_I64_SHL);
    op(ref b, wb.OP_I64_OR);
    lset(ref b, 1);
    // x = ((x >> 16) & 0x0000FFFF0000FFFF) | ((x & 0x0000FFFF0000FFFF) << 16)
    lget(ref b, 1);
    i64c(ref b, 16);
    op(ref b, wb.OP_I64_SHR_U);
    i64c(ref b, 0x0000FFFF0000FFFF);
    op(ref b, wb.OP_I64_AND);
    lget(ref b, 1);
    i64c(ref b, 0x0000FFFF0000FFFF);
    op(ref b, wb.OP_I64_AND);
    i64c(ref b, 16);
    op(ref b, wb.OP_I64_SHL);
    op(ref b, wb.OP_I64_OR);
    // rotate by 32
    i64c(ref b, 32);
    op(ref b, wb.OP_I64_ROTL);
    op(ref b, wb.OP_END);
    ref hs.push(b);

    // round(x f64) f64 / roundf(x f32) f32: half away from zero
    for d in [true, false] {
        b = wb.Buf.new();
        let ft = if d { wb.T_F64 } else { wb.T_F32 };
        locals(ref b, [(1, ft)]);  // 1: t
        lget(ref b, 0);
        op(ref b, if d { wb.OP_F64_TRUNC } else { wb.OP_F32_TRUNC });
        lset(ref b, 1);
        // abs(x - t) >= 0.5 ? t + copysign(1, x) : t
        lget(ref b, 1);
        if d {
            ref b.byte(wb.OP_F64_CONST);
            ref b.f64bits(ir.float64Bits(1.0));
        } else {
            ref b.byte(wb.OP_F32_CONST);
            ref b.f32bits(ir.float32Bits(1.0));
        }
        lget(ref b, 0);
        op(ref b, if d { wb.OP_F64_COPYSIGN } else { wb.OP_F32_COPYSIGN });
        op(ref b, if d { wb.OP_F64_ADD } else { wb.OP_F32_ADD });
        lget(ref b, 1);
        lget(ref b, 0);
        lget(ref b, 1);
        op(ref b, if d { wb.OP_F64_SUB } else { wb.OP_F32_SUB });
        op(ref b, if d { wb.OP_F64_ABS } else { wb.OP_F32_ABS });
        if d {
            ref b.byte(wb.OP_F64_CONST);
            ref b.f64bits(ir.float64Bits(0.5));
            op(ref b, wb.OP_F64_GE);
        } else {
            ref b.byte(wb.OP_F32_CONST);
            ref b.f32bits(ir.float32Bits(0.5));
            op(ref b, wb.OP_F32_GE);
        }
        op(ref b, wb.OP_SELECT);
        op(ref b, wb.OP_END);
        ref hs.push(b);
    }
    hs
}
