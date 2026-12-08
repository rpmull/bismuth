// mwasm.wmod: an optimized IR module to a WebAssembly (wasm32) module.
//
// Layout of linear memory: 0..1023 unused (a null pointer's neighbourhood),
// the globals from 1024, then the shadow stack (for allocas and varargs;
// __stack_pointer starts at its top and it grows down), then the heap,
// which the runtime grows page by page (__heap_base). C functions the IR
// imports become imports from module "env", which the JS runtime
// provides; memcpy, memset, memcmp, strlen and the C math functions wasm
// has instructions for are lowered in the module instead. A program that
// starts threads (it imports __bi_thread_spawn) imports a shared memory
// instead of defining one, with passive data that __wasm_init_memory copies
// in once (#796); global 2 is each instance's thread-local block. A function's
// address is its slot in the exported table (0 is null); a pointer stored
// in data is 8 bytes, the slot or address zero-extended. Vector values are
// v128 (simd128, mwasm.wsimd) in functions wsimd can lower whole; the rest
// are scalarized first (#806).

import util;
import mir.ir;
import mir.scalarize;
import mwasm.wbin as wb;
import mwasm.wfunc as wf;
import mwasm.wptr;
import mwasm.wloop;
import mwasm.wobj;
import mwasm.wsimd;

const DATA_BASE = 1024;
const PAGE = 65536;
const MAX_PAGES = 65536;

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
    int pages = 0;          // the memory's initial size
    bool threaded = false;  // shared (imported) memory and passive data
    str err = "";
}

fn alignUp(int x, int a) : int { (x + a - 1) / a * a }

fn isImport(view ir.Func f) : bool { f.linkage == ir.LINK_IMPORT || f.blocks.len() == 0 }

fn compileModule(ref ir.Module m, view Options o, view List<str> objFiles) : Output {
    var out = Output { wasm: List<u8>(), imports: List<Import>(), exports: List<str>() };
    // vectors stay v128 where wsimd selects all of a function's; the rest
    // become scalars (#806)
    var fi = 0;
    while fi < m.funcs.len() {
        if !isImport(m.funcs[fi]) && scalarize.hasVectors(m.funcs[fi]) && !wsimd.lowerable(m.funcs[fi]) { scalarize.scalarize(ref m.funcs[fi]); }
        fi += 1;
    }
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
    // C objects (#797): what they define replaces the module's imports of
    // it; what nothing defines they import from the runtime's env too
    var objs = List<wobj.Obj>();
    var defs = wobj.newDefs();
    var byObj = List<int>();          // the module's imports the objects define
    var objImpName = List<str>();     // the objects' imports from env
    var objImpType = List<(int, int)>();
    var shims = List<str>();
    if objFiles.len() > 0 {
        let le = wobj.loadFiles(objFiles, ref objs);
        if le != "" {
            out.err = "wasm32: {le}";
            return out;
        }
        var needed = List<str>();
        for i in importFuncs { ref needed.push(m.funcs[i].name); }
        var moduleDefs = util.StrMap.new();
        for i in definedFuncs { ref moduleDefs.put(m.funcs[i].name, 1); }
        for g in m.globals {
            if g.linkage == ir.LINK_IMPORT { ref needed.push(g.name); } else { ref moduleDefs.put(g.name, 1); }
        }
        let se = wobj.select(ref objs, needed, moduleDefs, ref defs);
        if se != "" {
            out.err = "wasm32: {se}";
            return out;
        }
        var keep = List<int>();
        for i in importFuncs {
            if defs.fnObj.get(m.funcs[i].name) >= 0 { ref byObj.push(i); } else { ref keep.push(i); }
        }
        importFuncs = keep;
        var seenImp = util.StrMap.new();
        for i in importFuncs { ref seenImp.put(m.funcs[i].name, 1); }
        for oi, ob in objs {
            if !ob.linked { continue; }
            for sy in 0..ob.sKind.len() {
                if ob.sKind[sy] != wobj.SYM_FUNCTION || ob.defined(sy) { continue; }
                let nm = ob.sName[sy];
                if defs.fnObj.get(nm) >= 0 || moduleDefs.has(nm) || seenImp.has(nm) { continue; }
                ref seenImp.put(nm, 1);
                if wobj.libcShims().contains(nm) {
                    ref shims.push(nm);
                } else {
                    ref objImpName.push(nm);
                    ref objImpType.push((oi, ob.fImpType[ob.sIndex[sy]]));
                }
            }
        }
    }
    var fnNames = List<str>();
    var idx = 0;
    for i in importFuncs {
        let f = m.funcs[i];
        ref md.funcIdx.put(f.name, idx);
        ref md.funcVariadic.push(f.sig.variadic);
        ref md.funcFixed.push(f.sig.params.len());
        ref fnNames.push(f.name);
        idx += 1;
    }
    for n in objImpName {
        ref md.funcIdx.put(n, idx);
        ref md.funcVariadic.push(false);
        ref md.funcFixed.push(0);
        ref fnNames.push(n);
        idx += 1;
    }
    let nImports = idx;
    for i in definedFuncs {
        ref md.funcIdx.put(m.funcs[i].name, idx);
        ref md.funcVariadic.push(false);
        ref md.funcFixed.push(m.funcs[i].params.len());
        ref fnNames.push(m.funcs[i].name);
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
    for n in ["__bi_memcmp", "__bi_strlen", "__bi_umulh", "__bi_bswap32", "__bi_bswap64", "__bi_round", "__bi_roundf"] { ref fnNames.push(n); }
    idx += nHelpers;
    // the C library functions objects call that bic writes, the objects'
    // functions, and the function that runs their constructors
    for n in shims {
        ref md.funcIdx.put(n, idx);
        ref fnNames.push(n);
        idx += 1;
    }
    var lay = wobj.newLayout(objs.len());
    var objFnTypes = List<int>();
    for oi, ob in objs {
        var tm = List<int>();
        if ob.linked {
            for ti in 0..ob.tParams.len() { ref tm.push(ref md.typeOf(ob.tParams[ti], ob.tResults[ti])); }
            lay.fnBase[oi] = idx;
            for k, ft in ob.fType {
                ref objFnTypes.push(tm[ft]);
                ref fnNames.push(objFnName(ob, k));
                idx += 1;
            }
        }
        ref lay.typeMap.push(tm);
    }
    for oi, ob in objs {
        if !ob.linked { continue; }
        for sy in 0..ob.sKind.len() {
            if ob.sKind[sy] == wobj.SYM_FUNCTION && ob.defined(sy) {
                let key = wobj.funcKey(objs, oi, sy);
                if !md.funcIdx.has(key) { ref md.funcIdx.put(key, wobj.funcOf(objs, defs, lay, md.funcIdx, oi, sy)); }
            }
        }
    }
    // the module's imports the objects define: checked against their types
    for i in byObj {
        let f = m.funcs[i];
        let fx = md.funcIdx.get(f.name);
        let want = ref md.sigType(f.sig);
        let d = defs.fnObj.get(f.name);
        let ds = defs.fnSym.get(f.name);
        let have = lay.typeMap[d][objs[d].fType[objs[d].sIndex[ds] - objs[d].nFuncImports()]];
        if want != have {
            out.err = "wasm32: extern c fn {f.name}: the Bismuth declaration's parameters or result differ from {objs[d].file}'s (on wasm32 a C int, long and size_t are i32, a pointer is a *T, long long is i64)";
            return out;
        }
        while md.funcVariadic.len() <= fx {
            ref md.funcVariadic.push(false);
            ref md.funcFixed.push(0);
        }
        md.funcVariadic[fx] = f.sig.variadic;
        md.funcFixed[fx] = f.sig.params.len();
    }
    var ctors = List<int>();
    var ctorPrio = List<int>();
    for oi, ob in objs {
        if !ob.linked { continue; }
        for k, sy in ob.initSym {
            ref ctors.push(wobj.funcOf(objs, defs, lay, md.funcIdx, oi, sy));
            ref ctorPrio.push(ob.initPrio[k]);
        }
    }
    let ctorIdx = if ctors.len() > 0 { idx } else { -1 };
    if ctorIdx >= 0 {
        ref fnNames.push("__wasm_call_ctors");
        idx += 1;
    }
    // a program that starts threads (#796) has a shared memory, which it
    // imports so that each thread's instance uses it, and fills it once,
    // on its first thread (__wasm_init_memory: the data is passive)
    var threaded = false;
    for i in importFuncs {
        if m.funcs[i].name == "__bi_thread_spawn" { threaded = true; }
    }
    out.threaded = threaded;
    let initMemIdx = if threaded { idx } else { -1 };
    if threaded {
        ref fnNames.push("__wasm_init_memory");
        idx += 1;
    }
    let nExtra = (if ctorIdx >= 0 { 1 } else { 0 }) + (if threaded { 1 } else { 0 });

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
    for oi, ob in objs {
        var sa = List<int>();
        if ob.linked {
            for k in 0..ob.segStart.len() {
                if ob.segName[k].startsWith(".tdata") || ob.segName[k].startsWith(".tbss") {
                    out.err = "wasm32: {ob.file}: thread-local variables ({ob.segName[k]}) are not supported";
                    return out;
                }
                addr = alignUp(addr, 1 << ob.segAlign[k]);
                ref sa.push(addr);
                addr += ob.segLen[k];
            }
        }
        ref lay.segAddr.push(sa);
    }
    // the objects' globals follow __stack_pointer, __heap_base and
    // __bi_tls_base
    var objGlobals = 0;
    for oi, ob in objs {
        if !ob.linked { continue; }
        lay.gBase[oi] = 3 + objGlobals;
        objGlobals += ob.gType.len();
    }
    let dataEnd = alignUp(addr, 16);
    let stackTop = alignUp(dataEnd + o.stackSize, 16);
    let heapBase = alignUp(stackTop, PAGE);
    out.heapBase = heapBase;
    out.stackTop = stackTop;
    out.pages = (heapBase + o.initialHeap) / PAGE;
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
    for k, n in objImpName {
        let (oi, ti) = objImpType[k];
        ref importTypes.push(lay.typeMap[oi][ti]);
        var imp = Import { name: n, params: List<int>(), results: List<int>(), variadic: false };
        for p in objs[oi].tParams[ti] { ref imp.params.push(p); }
        for r in objs[oi].tResults[ti] { ref imp.results.push(r); }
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

    // table: functions whose address is taken (slot 0 is null); the objects'
    // function addresses extend it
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

    // code (compiling may intern more types, for call_indirect)
    var code = wb.Buf.new();
    ref code.u32(definedFuncs.len() + nHelpers + shims.len() + objFnTypes.len() + nExtra);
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
    if objs.len() > 0 {
        let re = wobj.relocate(ref objs, defs, lay, md.funcIdx, md.globalAddr, ref tableFuncs, ref md.tableIdx);
        if re != "" { ref md.errors.push(re); }
    }
    for n in shims {
        let h = shimBody(n, md.hMemcmp, md.hStrlen);
        ref code.u32(h.len());
        ref code.append(h);
    }
    for ob in objs {
        if !ob.linked { continue; }
        for k in 0..ob.fType.len() {
            let n = ob.bodyEnd[k] - ob.bodyStart[k];
            ref code.u32(n);
            var j = ob.bodyStart[k];
            while j < ob.bodyEnd[k] {
                ref code.byte(int(ob.code[j]));
                j += 1;
            }
        }
    }
    if ctorIdx >= 0 {
        var h = wb.Buf.new();
        ref h.u32(0);
        // by priority, then in link order
        var order = List<int>();
        for k in 0..ctors.len() { ref order.push(k); }
        order = order.sortBy((a, b) => ctorPrio[a] * 65536 + a < ctorPrio[b] * 65536 + b);
        for k in order {
            op(ref h, wb.OP_CALL);
            ref h.u32(ctors[k]);
        }
        op(ref h, wb.OP_END);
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
    ref sec.u32(importFuncs.len() + objImpName.len() + (if threaded { 1 } else { 0 }));
    if threaded {
        // memory 0: shared, up to 4 GiB
        ref sec.name("env");
        ref sec.name("memory");
        ref sec.byte(2);
        ref sec.byte(3);
        ref sec.u32(out.pages);
        ref sec.u32(MAX_PAGES);
    }
    for k, i in importFuncs {
        ref sec.name("env");
        ref sec.name(m.funcs[i].name);
        ref sec.byte(0);
        ref sec.u32(importTypes[k]);
    }
    for k, n in objImpName {
        ref sec.name("env");
        ref sec.name(n);
        ref sec.byte(0);
        ref sec.u32(importTypes[importFuncs.len() + k]);
    }
    ref w.section(wb.SEC_IMPORT, sec);

    sec = wb.Buf.new();
    ref sec.u32(funcTypes.len() + nHelpers + shims.len() + objFnTypes.len() + nExtra);
    for t in funcTypes { ref sec.u32(t); }
    for t in helperTypes { ref sec.u32(t); }
    for n in shims { ref sec.u32(ref md.typeOf(shimParams(n), [wb.T_I32])); }
    for t in objFnTypes { ref sec.u32(t); }
    if ctorIdx >= 0 { ref sec.u32(ref md.typeOf(List<int>(), List<int>())); }
    if threaded { ref sec.u32(ref md.typeOf(List<int>(), List<int>())); }
    ref w.section(wb.SEC_FUNCTION, sec);

    sec = wb.Buf.new();
    ref sec.u32(1);
    ref sec.byte(wb.T_FUNCREF);
    ref sec.byte(0);
    ref sec.u32(tableFuncs.len());
    ref w.section(wb.SEC_TABLE, sec);

    if !threaded {
        sec = wb.Buf.new();
        ref sec.u32(1);
        ref sec.byte(0);
        ref sec.u32(out.pages);
        ref w.section(wb.SEC_MEMORY, sec);
    }

    sec = wb.Buf.new();
    ref sec.u32(3 + objGlobals);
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
    ref sec.byte(wb.T_I32);
    ref sec.byte(1);
    ref sec.byte(wb.OP_I32_CONST);
    ref sec.s64(0);
    ref sec.byte(wb.OP_END);
    for ob in objs {
        if !ob.linked { continue; }
        for k, t in ob.gType {
            ref sec.byte(t);
            ref sec.byte(if ob.gMut[k] { 1 } else { 0 });
            ref sec.bytes(ob.gInit[k]);
        }
    }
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
    if ctorIdx >= 0 {
        ref exps.name("__wasm_call_ctors");
        ref exps.byte(0);
        ref exps.u32(ctorIdx);
        nexp += 1;
    }
    if threaded {
        ref exps.name("__wasm_init_memory");
        ref exps.byte(0);
        ref exps.u32(initMemIdx);
        nexp += 1;
    }
    ref exps.name("__bi_tls_base");
    ref exps.byte(3);
    ref exps.u32(wf.TLS_GLOBAL);
    nexp += 1;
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
    // the segments: the objects', then the globals'
    var segAt = List<int>();
    var segBytes = List<List<u8>>();
    for oi, ob in objs {
        if !ob.linked { continue; }
        for k in 0..ob.segStart.len() {
            ref segAt.push(lay.segAddr[oi][k]);
            ref segBytes.push(wobj.sliceOf(ob.data, ob.segStart[k], ob.segStart[k] + ob.segLen[k]));
        }
    }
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
        ref segAt.push(md.globalAddr.get(g.name));
        ref segBytes.push(bytes);
    }
    if threaded {
        // __wasm_init_memory: memory.init and data.drop each segment
        var h = wb.Buf.new();
        ref h.u32(0);
        for k, a in segAt {
            ref h.byte(wb.OP_I32_CONST);
            ref h.s64(a);
            ref h.byte(wb.OP_I32_CONST);
            ref h.s64(0);
            ref h.byte(wb.OP_I32_CONST);
            ref h.s64(segBytes[k].len());
            ref h.fc(8);
            ref h.u32(k);
            ref h.byte(0);
            ref h.fc(9);
            ref h.u32(k);
        }
        op(ref h, wb.OP_END);
        ref code.u32(h.len());
        ref code.append(h);
    }

    sec = wb.Buf.new();
    ref sec.u32(segAt.len());
    ref w.section(wb.SEC_DATACOUNT, sec);

    ref w.section(wb.SEC_CODE, code);

    sec = wb.Buf.new();
    ref sec.u32(segAt.len());
    for k, a in segAt {
        if threaded {
            ref sec.u32(1);
        } else {
            ref sec.u32(0);
            ref sec.byte(wb.OP_I32_CONST);
            ref sec.s64(a);
            ref sec.byte(wb.OP_END);
        }
        ref sec.u32(segBytes[k].len());
        ref sec.bytes(segBytes[k]);
    }
    ref w.section(wb.SEC_DATA, sec);

    if o.names {
        // the name section's function names
        var sub = wb.Buf.new();
        ref sub.u32(fnNames.len());
        for k, n in fnNames {
            ref sub.u32(k);
            ref sub.name(n);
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

// objFnName is the name of an object's k-th defined function: its
// symbol's, or the object's file and k.
fn objFnName(view wobj.Obj ob, int k) : str {
    let fi = k + ob.nFuncImports();
    for sy in 0..ob.sKind.len() {
        if ob.sKind[sy] == wobj.SYM_FUNCTION && ob.defined(sy) && ob.sIndex[sy] == fi { return ob.sName[sy]; }
    }
    "{ob.file}#{k}"
}

fn shimParams(view str n) : List<int> {
    if n == "strlen" { return [wb.T_I32]; }
    [wb.T_I32, wb.T_I32, wb.T_I32]
}

// shimBody is a C library function an object calls: memcpy and memmove
// are memory.copy, memset memory.fill, memcmp and strlen bic's helpers.
fn shimBody(view str n, int hMemcmp, int hStrlen) : wb.Buf {
    var b = wb.Buf.new();
    locals(ref b, List<(int, int)>());
    if n == "memcpy" || n == "memmove" {
        lget(ref b, 0);
        lget(ref b, 1);
        lget(ref b, 2);
        ref b.byte(0xFC);
        ref b.u32(10);
        ref b.byte(0);
        ref b.byte(0);
        lget(ref b, 0);
    } else if n == "memset" {
        lget(ref b, 0);
        lget(ref b, 1);
        lget(ref b, 2);
        ref b.byte(0xFC);
        ref b.u32(11);
        ref b.byte(0);
        lget(ref b, 0);
    } else if n == "memcmp" {
        lget(ref b, 0);
        lget(ref b, 1);
        lget(ref b, 2);
        op(ref b, wb.OP_I64_EXTEND_I32_U);
        op(ref b, wb.OP_CALL);
        ref b.u32(hMemcmp);
    } else {
        lget(ref b, 0);
        op(ref b, wb.OP_CALL);
        ref b.u32(hStrlen);
        op(ref b, wb.OP_I32_WRAP_I64);
    }
    op(ref b, wb.OP_END);
    b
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
