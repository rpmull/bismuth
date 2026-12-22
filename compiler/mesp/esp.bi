// mesp.esp: compiles a module for an ESP32 chip and links it: from
// optimized IR to an ELF file and the image the bootloader starts, or to
// an object for an ESP-IDF project.
//
// The functions reachable from the entry point are compiled in waves: a
// wave's code tells which functions, runtime helpers (mesp.rt) and globals
// it needs, and those not compiled yet are the next one. Nothing else is
// in the program.

import util;
import mir.ir;
import mir.analysis;
import mir.scalarize;
import mwasm.wptr;
import mopt.opt;
import mbe.regalloc;
import mbe.backend;
import mesp.ops as me;
import mesp.chip;
import mesp.legal;
import mesp.isel;
import mesp.asm32;
import mesp.rv32;
import mesp.emit;
import mesp.rt;
import mesp.elf32;
import mesp.image;

struct Options {
    chip.Chip chip;
    int level;
    // the program's name and version, in its image
    str name = "";
    str version = "";
    // an object with the module's exported C functions, for ESP-IDF
    bool object = false;
    // bytes of the main stack, 0: STACK
    int stack = 0;
    // print the machine IR
    bool dump = false;
}

struct Out {
    List<u8> elf = List<u8>();
    List<u8> image = List<u8>();
    str err = "";
    // bytes used, for the build's report
    int flash = 0;
    int iram = 0;
    int data = 0;
    int bss = 0;
    int ram = 0;
}

struct Job {
    int fi;
    ir.Func f;
    asm32.Code code;
    str err = "";
    str dump = "";
}

// inIram reports whether function name runs from internal memory: the
// runtime's own pieces and the functions of a module named iram.
fn inIram(view str name) : bool { name.contains(".iram.") || name.startsWith("iram.") || name == "memcpy" || name == "memmove" || name == "memset" || (name.startsWith("__bi_") && rtName(name)) }

fn rtName(view str n) : bool {
    n == "__bi_vectors" || n == "__bi_trap_entry" || n == "__bi_ctx_switch" || n == "__bi_ctx_entry" || n.startsWith("__bi_irq_") || n == "__bi_wait_irq" || n == "__bi_cas32" ||
        n == "__bi_cycles" || n == "__bi_timer_set" || n == "__bi_fence_i" || n == "__bi_simcall" || n == "__bi_setjmp" || n == "__bi_longjmp"
}

// SIZE_T are the C library functions std declares with 64-bit sizes
// (int): their size_t is 32 bits here.
fn libc(view str n) : bool {
    for x in ["malloc", "calloc", "realloc", "memcpy", "memmove", "memset", "memcmp", "memchr", "strlen", "read", "write"] {
        if n == x { return true; }
    }
    false
}

// sizeT makes f's calls of those functions pass and return 32-bit sizes,
// but for the ones std has itself (defined).
fn sizeT(ref ir.Func f, view util.StrMap defined) {
    let bs = f.blocks;
    for b in bs {
        let vs = f.bValues[b];
        for v in vs {
            if f.vOp[v] != ir.OP_CALL || !libc(f.vSym[v]) || defined.get(f.vSym[v]) >= 0 { continue; }
            var ps = List<int>();
            for i in 0..f.vArgs[v].len() {
                let a = f.vArgs[v][i];
                if f.vType[a] == ir.I64 {
                    let t = ref f.newValue1(ir.OP_TRUNC, ir.I32, a);
                    f.vPos[t] = f.vPos[v];
                    ref f.insertAt(b, f.index(v), t);
                    ref f.setArg(v, i, t);
                }
                ref ps.push(f.vType[f.vArgs[v][i]]);
            }
            var ret = f.vType[v];
            if ret == ir.I64 {
                ret = ir.I32;
                // the uses take the extended result
                let z = ref f.newValue1(ir.OP_SEXT, ir.I64, v);
                f.vPos[z] = f.vPos[v];
                analysis.replaceUses(ref f, v, z);
                ref f.setArg(z, 0, v);
                f.vType[v] = ir.I32;
                ref f.insertAt(b, f.index(v) + 1, z);
            }
            var s = ir.newSig(ps, ret);
            s.cabi = true;
            f.vSig[v] = ref f.addSig(s);
        }
    }
}

fn compileFunc(ref Job j, view opt.Ctx c, view Options o, view util.StrMap defined, bool far) {
    let ch = o.chip;
    if scalarize.hasVectors(j.f) { scalarize.scalarize(ref j.f); }
    sizeT(ref j.f, defined);
    wptr.widen(ref j.f);
    legal.legalize(ref j.f, !ch.fpu, ch.cas);
    j.f.cleanAt = List<int>();
    if o.level > 0 {
        for k in 0..2 {
            opt.run(c, ref j.f, opt.P_SIMPLIFYCFG);
            opt.run(c, ref j.f, opt.P_INSTCOMBINE);
            opt.run(c, ref j.f, opt.P_GVN);
            opt.run(c, ref j.f, opt.P_DCE);
        }
        opt.run(c, ref j.f, opt.P_LIKELY);
        opt.run(c, ref j.f, opt.P_PLACECONSTS);
        opt.run(c, ref j.f, opt.P_LAYOUT);
    }
    opt.run(c, ref j.f, opt.P_DCE);
    analysis.splitCriticalEdges(ref j.f);
    var mf = isel.build(j.f, ch.r32);
    if o.dump { j.dump = mf.toString(); }
    mf.shareSpills = o.level > 0;
    var colors = List<int>();
    let used = regalloc.allocate(ref mf, false, ref colors);
    if o.dump { j.dump = "{j.dump}\n--- allocated\n{mf.toString()}"; }
    var a = asm32.newAsm(ch.r32);
    let mine = inIram(j.f.name);
    let near = (str s) => !far && inIram(s) == mine;
    j.err = emit.emitFunc(ref a, ref mf, used, near);
    j.code = ref a.finish(j.f.name);
    if j.err == "" { j.err = a.err; }
    if mine { j.code.section = "iram"; }
}

fn compile(ref ir.Module m0, view Options o) : Out {
    var c = opt.newCtx(mem.take(m0), o.level, false);
    c.vectorize = false;
    var far = o.object;
    loop {
        var out = compileWith(ref c, o, far);
        if out.err == "far" {
            far = true;
            continue;
        }
        m0 = mem.take(c.m);
        return out;
    }
}

fn compileWith(ref opt.Ctx c, view Options o, bool far) : Out {
    var out = Out {};
    var fidx = util.StrMap.new();
    for i, f in c.m.funcs {
        if opt.defined(f) { ref fidx.put(f.name, i); }
    }
    var want = List<str>();
    if o.object {
        for f in c.m.funcs {
            if opt.defined(f) && f.linkage == ir.LINK_EXPORT && !own(f.name) { ref want.push(f.name); }
        }
    } else {
        for s in ["_start", "__bi_vectors", "__bi_start", "__bi_trap", "main", "exit"] { ref want.push(s); }
    }
    var seen = util.StrMap.new();
    for w in want { ref seen.put(w, 1); }
    var codes = List<asm32.Code>();
    var globals = List<int>();
    var missing = List<str>();
    while want.len() > 0 {
        var jobs = List<Job>();
        var next = List<str>();
        var refs = List<str>();
        for w in want {
            let fi = fidx.get(w);
            if fi >= 0 {
                ref jobs.push(Job { fi: fi, f: c.m.funcs[fi], code: asm32.noCode() });
                continue;
            }
            let gi = c.m.globalIdx.get(w);
            if gi >= 0 && c.m.globals[gi].linkage != ir.LINK_IMPORT {
                ref globals.push(gi);
                for s in c.m.globals[gi].relSym { ref refs.push(s); }
                continue;
            }
            if w.startsWith("__bi_bss_") || w == "__bi_layout" || w == "__bi_stack_top" { continue; }
            let k = rt.code(w, o.chip);
            if k != null {
                for s in k.relSym { ref refs.push(s); }
                ref codes.push(k);
                continue;
            }
            ref missing.push(w);
        }
        if o.dump {
            for j in ref jobs { compileFunc(ref j, c, o, fidx, far); }
        } else {
            parallel for j in ref jobs { compileFunc(ref j, c, o, fidx, far); }
        }
        for j in ref jobs {
            if j.err != "" && out.err == "" { out.err = j.err; }
            if j.dump != "" { eprint(j.dump); }
            for s in j.code.relSym { ref refs.push(s); }
            ref codes.push(mem.take(j.code));
        }
        for s in refs {
            if seen.get(s) < 0 {
                ref seen.put(s, 1);
                ref next.push(s);
            }
        }
        want = next;
    }
    if out.err != "" { return out; }
    if missing.len() > 0 && !o.object {
        out.err = "undefined C function{if missing.len() > 1 { "s" } else { "" }} {missing.join(", ")}: a program for the {o.chip.title} has no C library; build with --library to link it into an ESP-IDF project (docs/esp32.md)";
        return out;
    }
    if o.object { return object(c.m, o, codes, globals, missing); }
    link(c.m, o, codes, globals, far)
}

fn up(int x, int a) : int { (x + a - 1) & -a }

// Buf is a section being filled.
struct Buf {
    List<u8> data = List<u8>();
    int align = 4;
}

fn addGlobal(ref Buf b, view ir.Global g) : int {
    let al = max(g.align, 1);
    while b.data.len() % al != 0 { ref b.data.push(u8(0)); }
    if al > b.align { b.align = al; }
    let at = b.data.len();
    for x in g.data { ref b.data.push(x); }
    for i in g.data.len()..max(g.size, 1) { ref b.data.push(u8(0)); }
    at
}

fn addCode(ref Buf b, view asm32.Code k, bool xt) : int {
    // Xtensa's calls and literals want words; the vectors want their own
    let al = if k.name == "__bi_vectors" { 1024 } else { 4 };
    while (b.data.len() + k.entry) % al != 0 { ref b.data.push(u8(0)); }
    if al > b.align { b.align = al; }
    let at = b.data.len();
    for x in k.buf { ref b.data.push(x); }
    at
}

fn isConst(view ir.Global g) : bool { g.readOnly }
fn isBss(view ir.Global g) : bool { !g.hasData && g.relOff.len() == 0 }

// STACK is the main program's stack unless --stack says otherwise, below
// its data.
const STACK = 16384;

fn link(view ir.Module m, view Options o, view List<asm32.Code> codes, view List<int> gs0, bool far) : Out {
    var out = Out {};
    let c = o.chip;
    let xt = c.r32 == me.R32_XT;
    // the largest alignment first
    let gs = gs0.stableSortBy((a, b) => m.globals[a].align > m.globals[b].align);
    var desc = image.appDesc(o.name, o.version);
    var ro = Buf {};
    var data = Buf { align: 16 };
    var iram = Buf {};
    var text = Buf {};
    var bss = 0;
    var gAt = List<int>();
    for gi in gs {
        let g = m.globals[gi];
        if isConst(g) {
            ref gAt.push(addGlobal(ref ro, g));
        } else if isBss(g) {
            bss = up(bss, max(g.align, 1));
            ref gAt.push(bss);
            bss += max(g.size, 1);
        } else {
            ref gAt.push(addGlobal(ref data, g));
        }
    }
    var cAt = List<int>();
    for k in codes { ref cAt.push(-1); }
    // the vectors stand at a multiple of 1024; Xtensa's have literals
    // before them, and the space up there takes functions that fit
    var room = 0;
    for k in codes {
        if k.name == "__bi_vectors" && k.entry > 0 { room = 1024 - k.entry; }
    }
    for pass in 0..3 {
        for i, k in codes {
            let mine = if k.name == "__bi_vectors" { 1 } else if k.section == "iram" && cAt[i] < 0 && (pass == 2 || iram.data.len() + k.buf.len() + 8 <= room) { pass } else if k.section != "iram" { 2 } else { -1 };
            if mine != pass { continue; }
            cAt[i] = if k.section == "iram" { addCode(ref iram, k, xt) } else { addCode(ref text, k, xt) };
        }
    }
    padTo(ref ro.data, 4);
    // the memory map __bi_start reads, filled in below
    let layoutAt = ro.data.len();
    for i in 0..32 { ref ro.data.push(u8(0)); }
    padTo(ref data.data, 16);
    padTo(ref iram.data, 16);
    padTo(ref text.data, 4);
    if !far && (text.data.len() > 500000 || iram.data.len() > 500000) {
        out.err = "far";
        return out;
    }
    let stack = if o.stack > 0 { up(o.stack, 16) } else if c.flat { 1048576 } else { STACK };
    // memory: the stack, the code that takes memory data could use, data
    // and what starts as zeros
    var iramAddr = c.iram;
    var sp = c.dram;
    var dataAddr = 0;
    if c.iramOwn > 0 {
        sp = c.dram + max(up(iram.data.len(), 16) - c.iramOwn, 0);
        if iram.data.len() > c.iramOwn && c.d2i == 0 {
            out.err = "the code in internal memory takes {iram.data.len()} bytes, more than the {c.title}'s {c.iramOwn}";
            return out;
        }
        dataAddr = sp + stack;
    } else {
        // the vectors' alignment
        iramAddr = up(c.dram + stack, 1024) + c.d2i;
        dataAddr = iramAddr - c.d2i + iram.data.len();
    }
    let stackTop = sp + stack;
    let bssAddr = up(dataAddr + data.data.len(), 16);
    let bssEnd = up(bssAddr + bss, 16);
    if bssEnd > c.dramEnd {
        out.err = "the program's variables take {bssEnd - dataAddr} bytes: the {c.title} has {c.dramEnd - dataAddr} for them";
        return out;
    }
    let descAddr = c.drom + 32;
    let roAddr = up(descAddr + desc.len(), ro.align);
    var textAddr = c.irom + 32;
    if c.irom == c.drom {
        // the next page, at the place its image offset has
        textAddr = up(roAddr + ro.data.len(), image.PAGE) + 32;
    }
    if c.flat { textAddr = up(roAddr + ro.data.len(), 16); }
    // text's functions are aligned to words from its own start
    var at = util.StrMap.new();
    var syms = List<elf32.Sym>();
    for i, k in codes {
        let ir1 = k.section == "iram";
        let a = (if ir1 { iramAddr } else { textAddr }) + cAt[i] + k.entry;
        ref at.put(k.name, a);
        ref syms.push(elf32.Sym { name: k.name, value: a, size: k.buf.len() - k.entry, sec: if ir1 { SEC_IRAM } else { SEC_TEXT }, func: true, global: k.name == "_start" });
    }
    for i, gi in gs {
        let g = m.globals[gi];
        let s = if isConst(g) { SEC_RO } else if isBss(g) { SEC_BSS } else { SEC_DATA };
        let a = (if s == SEC_RO { roAddr } else if s == SEC_BSS { bssAddr } else { dataAddr }) + gAt[i];
        ref at.put(g.name, a);
        ref syms.push(elf32.Sym { name: g.name, value: a, size: g.size, sec: s, func: false, global: false });
    }
    let layout = roAddr + layoutAt;
    for i, x in [stackTop, bssAddr, bssEnd, bssEnd, c.dramEnd, c.heap2, c.heap2End, sp] { asm32.set32(ref ro.data, layoutAt + 4 * i, x); }
    ref at.put("__bi_layout", layout);
    ref at.put("__bi_stack_top", stackTop);
    ref at.put("__bi_bss_start", bssAddr);
    ref at.put("__bi_bss_end", bssEnd);
    for i, gi in gs {
        let g = m.globals[gi];
        for k in 0..g.relOff.len() {
            let v = at.get(g.relSym[k]) + g.relAddend[k];
            let p = gAt[i] + g.relOff[k];
            if isConst(g) { asm32.set32(ref ro.data, p, v); } else { asm32.set32(ref data.data, p, v); }
        }
    }
    for i, k in codes {
        let e = if k.section == "iram" { patch(ref iram.data, cAt[i], iramAddr + cAt[i], k, at) } else { patch(ref text.data, cAt[i], textAddr + cAt[i], k, at) };
        if e != "" {
            out.err = e;
            return out;
        }
    }
    var secs = List<elf32.Sec>();
    ref secs.push(elf32.Sec { name: ".flash.appdesc", flags: elf32.F_ALLOC, addr: descAddr, size: desc.len(), data: desc });
    ref secs.push(elf32.Sec { name: ".flash.rodata", flags: elf32.F_ALLOC, addr: roAddr, size: ro.data.len(), data: ro.data, align: ro.align });
    ref secs.push(elf32.Sec { name: ".dram0.data", flags: elf32.F_ALLOC | elf32.F_WRITE, addr: dataAddr, size: data.data.len(), data: data.data, align: 16 });
    ref secs.push(elf32.Sec { name: ".dram0.bss", kind: elf32.NOBITS, flags: elf32.F_ALLOC | elf32.F_WRITE, addr: bssAddr, size: bssEnd - bssAddr, align: 16 });
    ref secs.push(elf32.Sec { name: ".iram0.text", flags: elf32.F_ALLOC | elf32.F_EXEC, addr: iramAddr, size: iram.data.len(), data: iram.data, align: 4 });
    ref secs.push(elf32.Sec { name: ".flash.text", flags: elf32.F_ALLOC | elf32.F_EXEC, addr: textAddr, size: text.data.len(), data: text.data, align: 4 });
    let entry = at.get("_start");
    out.elf = elf32.write(c.r32, secs, syms, entry, false);
    if !c.flat {
        var first = desc;
        while descAddr + first.len() < roAddr { ref first.push(u8(0)); }
        for b in ro.data { ref first.push(b); }
        padTo(ref first, 4);
        let List<image.Seg> segs = [
            image.Seg { addr: descAddr, data: first, flash: true },
            image.Seg { addr: dataAddr, data: data.data, flash: false },
            image.Seg { addr: iramAddr, data: iram.data, flash: false },
            image.Seg { addr: textAddr, data: text.data, flash: true },
        ];
        out.image = image.build(c, entry, segs);
    }
    out.flash = desc.len() + ro.data.len() + text.data.len();
    out.iram = iram.data.len();
    out.data = data.data.len();
    out.bss = bssEnd - bssAddr;
    out.ram = c.dramEnd - bssEnd;
    out
}

const SEC_RO = 1;
const SEC_DATA = 2;
const SEC_BSS = 3;
const SEC_IRAM = 4;
const SEC_TEXT = 5;

fn padTo(ref List<u8> b, int a) {
    while b.len() % a != 0 { ref b.push(u8(0)); }
}

// patch fills in the addresses in function k, whose bytes are at p in b
// and run at address base.
fn patch(ref List<u8> b, int p, int base, view asm32.Code k, view util.StrMap at) : str {
    for i in 0..k.relAt.len() {
        let o = p + k.relAt[i];
        let pc = base + k.relAt[i];
        let s = at.get(k.relSym[i]);
        if s < 0 { return "{k.name}: undefined symbol {k.relSym[i]}"; }
        let v = s + k.relAdd[i];
        let w = if k.relKind[i] == asm32.R_CALL8 { 0 } else { asm32.get32(b, o) };
        match k.relKind[i] {
            0 => { asm32.set32(ref b, o, v); },
            1 => { asm32.set32(ref b, o, w | (rv32.hi20(v) << 12)); },
            2 => { asm32.set32(ref b, o, w | ((v & 0xFFF) << 20)); },
            3 => {
                asm32.set32(ref b, o, w | (rv32.hi20(v - pc) << 12));
                asm32.set32(ref b, o + 4, asm32.get32(b, o + 4) | (((v - pc) & 0xFFF) << 20));
            },
            4 => {
                let d = v - pc;
                if d < -1048576 || d >= 1048576 { return "far"; }
                asm32.set32(ref b, o, w | rv32.jImm(d));
            },
            _ => {
                let d = (v - (pc & -4) - 4) >> 2;
                if d < -131072 || d >= 131072 { return "far"; }
                let x = int(b[o]) | ((d & 0x3FFFF) << 6);
                for n in 0..3 { b[o + n] = u8.wrap(x >> (8 * n)); }
            },
        }
    }
    ""
}

// ---------------------------------------------------------------- objects

// own reports an exported function of the compiler's or std's own: the
// arithmetic of numbers the CPU has no instructions for, which a library
// keeps to itself (the project has the C compiler's), and the entries a
// loader would call.
fn own(view str name) : bool { name.startsWith("__") }

// object is a relocatable file with the exported functions and what they
// use, each in a section of the ESP-IDF's kind: .literal and .text go to
// flash, .iram1 to internal memory.
fn object(view ir.Module m, view Options o, view List<asm32.Code> codes, view List<int> gs, view List<str> missing) : Out {
    var out = Out {};
    let c = o.chip;
    let xt = c.r32 == me.R32_XT;
    var secs = List<elf32.Sec>();
    var syms = List<elf32.Sym>();
    var index = util.StrMap.new();
    var codeSec = List<int>();
    for i, k in codes {
        let f = m.funcIdx.get(k.name);
        let exported = f >= 0 && m.funcs[f].linkage == ir.LINK_EXPORT && !own(k.name);
        let sn = if k.section == "iram" { ".iram1.{k.name}" } else { ".text.{k.name}" };
        ref codeSec.push(secs.len());
        ref index.put(k.name, syms.len());
        ref syms.push(elf32.Sym { name: k.name, value: k.entry, size: k.buf.len() - k.entry, sec: secs.len(), func: true, global: exported });
        ref secs.push(elf32.Sec { name: sn, flags: elf32.F_ALLOC | elf32.F_EXEC, data: k.buf, size: k.buf.len(), align: 4 });
    }
    var gSec = List<int>();
    for gi in gs {
        let g = m.globals[gi];
        let n = max(g.size, max(g.data.len(), 1));
        ref gSec.push(secs.len());
        ref index.put(g.name, syms.len());
        ref syms.push(elf32.Sym { name: g.name, value: 0, size: n, sec: secs.len(), func: false, global: g.linkage == ir.LINK_EXPORT });
        if isBss(g) {
            ref secs.push(elf32.Sec { name: ".bss.{g.name}", kind: elf32.NOBITS, flags: elf32.F_ALLOC | elf32.F_WRITE, size: n, align: max(g.align, 1) });
        } else {
            var b = Buf {};
            addGlobal(ref b, g);
            let ro = isConst(g);
            ref secs.push(elf32.Sec {
                name: if ro { ".rodata.{g.name}" } else { ".data.{g.name}" }, flags: elf32.F_ALLOC | (if ro { 0 } else { elf32.F_WRITE }), size: b.data.len(),
                data: b.data, align: max(g.align, 1),
            });
        }
    }
    for s in missing {
        ref index.put(s, syms.len());
        // @cname("weak:x"): x, or address 0 in a program that has no x
        let weak = s.startsWith("weak:");
        ref syms.push(elf32.Sym { name: if weak { s.sub(5, s.len()) } else { s }, value: 0, size: 0, sec: -2, func: false, global: true, weak: weak });
    }
    for i, k in codes {
        for r in 0..k.relAt.len() {
            let t = match k.relKind[r] {
                0 => 1,       // R_XTENSA_32 and R_RISCV_32
                1 => 26,      // R_RISCV_HI20
                2 => 27,      // R_RISCV_LO12_I
                3 => 19,      // R_RISCV_CALL_PLT
                4 => 17,      // R_RISCV_JAL
                _ => 20,      // R_XTENSA_SLOT0_OP
            };
            for x in [k.relAt[r], index.get(k.relSym[r]), t, k.relAdd[r]] { ref secs[codeSec[i]].rel.push(x); }
        }
    }
    for i, gi in gs {
        let g = m.globals[gi];
        for k in 0..g.relOff.len() {
            for x in [g.relOff[k], index.get(g.relSym[k]), 1, g.relAddend[k]] { ref secs[gSec[i]].rel.push(x); }
        }
    }
    out.elf = elf32.write(c.r32, secs, syms, 0, true);
    out
}
