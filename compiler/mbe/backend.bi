// backend: compiles an ir.Module to an x86-64 executable (a port of
// compiler/backend/backend.go; ELF only so far: the PE, Mach-O and AArch64
// paths panic "not ported").
//
// Pipeline per function: instruction selection (isel.bi, isel_call.bi)
// produces MIR over virtual registers with physical-register constraints
// for the calling convention; phi nodes are eliminated with parallel
// copies on (split) edges; iterated register coalescing assigns registers
// (regalloc.bi); the emitter lays out the frame and blocks and encodes
// machine code with mx86 (emit.bi). melf links the result.

import trimmer;
import util;
import mir.ir;
import mir.verify;
import mx86.x86;
import mx86.asm;
import melf.elf;
import melf.objlink;
import mpe.pe;
import mpe.coff;
import mpe.rsrc;
import mmacho.macho;
import mmacho.machobj;
import mbe.dispatch;
import mbe.mir;
import mbe.isel;
import mbe.regalloc;
import mbe.emit;
import mbe.debug;
import mbe.debugvars;
import mbe.slots;
import mbe.arm64_emit;
import std.io.fs;

// Options controls code generation (see Go's backend.Options).
struct Options {
    int optLevel;
    bool size;
    bool debug;
    bool framePointer;
    str interp;
    List<str> runPath;
    str os;
    bool gui;
    str arch;
    str name;
    bool debugInfo;
    // freeBodies frees each function's values and blocks once its code is
    // emitted, for a caller done with the module (see releaseBody)
    bool freeBodies = false;
    str compDir;
    str pdbName;
    // resources are a Windows executable's manifest, icon and version
    // information (an empty manifest gets the default); pdbName is the PDB
    // a Windows executable with debugInfo names (by default name with .pdb
    // in place of .exe)
    rsrc.Resources resources;
    // dumpMIR collects each function's machine IR after allocation in
    // ModState.mirDump (Go's DumpMIR callback)
    bool dumpMIR;
    // staticFiles are C objects and archives to link in (melf/objlink on
    // Linux, mpe/coff on Windows, mmacho/machobj on macOS); a lazy one is
    // linked only when it defines a needed symbol, as an archive member is
    List<str> staticFiles;
    List<bool> staticLazy;
    // denseLiveWords: register allocation keeps liveness as a bit per
    // register in each block while blocks times words of registers is at
    // most this; above it, as lists of the registers live across blocks
    // (a function of 40000 blocks took gigabytes as bits). 0 always uses
    // lists, for tests.
    int denseLiveWords = 4194304;
    // library: a shared library (.so, .dll); false: an executable
    bool library = false;
}

fn defaultOptions() : Options {
    Options {
        optLevel: 2, size: false, debug: false, framePointer: false, interp: "", runPath: List<str>(), os: "", gui: false, arch: "",
        name: "", debugInfo: false, compDir: "", pdbName: "", resources: rsrc.newResources(), dumpMIR: false,
        staticFiles: List<str>(), staticLazy: List<bool>(),
    }
}

const POOL_SYM = "__bic.const";

// BATCH_VALUES bounds the IR values of the functions selected in one batch
// (bic building itself holds about 60 MB of machine code for 50000)
const BATCH_VALUES = 50000;

// ConstPool is the module's pool of float constants and masks.
struct ConstPool {
    List<u8> data;
    util.StrMap idx;
}

fn newConstPool() : ConstPool { ConstPool { data: List<u8>(), idx: util.StrMap.new() } }

impl ConstPool {
    fn add(ref self, view List<u8> b, int align, str key) : int {
        let have = self.idx.get(key);
        if have >= 0 { return have; }
        while self.data.len() % align != 0 { ref self.data.push(u8(0)); }
        let off = self.data.len();
        for x in b { ref self.data.push(x); }
        ref self.idx.put(key, off);
        off
    }

    fn add32(ref self, int x) : int {
        var b = List<u8>();
        pushLE(ref b, x, 4);
        ref self.add(b, 4, "4:{x}:0")
    }

    fn add64(ref self, int x) : int {
        var b = List<u8>();
        pushLE(ref b, x, 8);
        ref self.add(b, 8, "8:{x}:0")
    }

    fn add128(ref self, int lo, int hi) : int {
        var b = List<u8>();
        pushLE(ref b, lo, 8);
        pushLE(ref b, hi, 8);
        ref self.add(b, 16, "16:{lo}:{hi}")
    }

    // add256 adds 32 bytes, the little-endian words a, b, c, d.
    fn add256(ref self, int a, int b, int c, int d) : int {
        var bs = List<u8>();
        for x in [a, b, c, d] { pushLE(ref bs, x, 8); }
        ref self.add(bs, 32, "32:{a}:{b}:{c}:{d}")
    }
}

fn pushLE(ref List<u8> b, int x, int n) {
    var i = 0;
    while i < n {
        ref b.push(u8((x >> (8 * i)) & 255));
        i += 1;
    }
}

struct ModState {
    Options opts;
    asm.Asm asm;
    util.StrMap funcs;
    isel.FB fb;
    List<str> mirDump;
}

// compile translates the module to an executable image (Go's Compile);
// errors panic with Go's message.
fn compile(ref ir.Module m, view Options opts) : List<u8> {
    let r = compileDebug(ref m, opts);
    if r.err != "" { panic(r.err); }
    r.img
}

// Output is an executable image and the PDB of a Windows executable built
// with debugInfo (empty otherwise), which belongs beside the executable as
// pdbName; err, when not "", is why there is no image (linking static C
// code failed).
struct Output {
    List<u8> img;
    List<u8> pdb;
    str err;
}

// compileDebug is compile that also returns the PDB (Go's CompileDebug).
fn compileDebug(ref ir.Module m, view Options opts) : Output {
    let verr = verify.verifyModule(m);
    if verr != "" { panic("backend: invalid IR: {verr}"); }
    var ms = ModState { opts: opts, asm: asm.newAsm(), funcs: util.StrMap.new(), fb: isel.newFB(opts.os), mirDump: List<str>() };
    if opts.arch != "" && opts.arch != "amd64" {
        if opts.arch == "arm64" {
            var err = "";
            let img = arm64_emit.compileARM64(ref m, opts, ref err);
            if err != "" { return Output { img: List<u8>(), pdb: List<u8>(), err: err }; }
            return Output { img: img, pdb: List<u8>(), err: "" };
        }
        panic("backend: unknown target architecture \"{opts.arch}\"");
    }
    for g in m.globals {
        if ms.fb.globalLink.get(g.name) >= 0 { panic("backend: duplicate global {g.name}"); }
        ref ms.fb.globalLink.put(g.name, g.linkage);
    }
    var defined = List<int>();
    var i = 0;
    while i < m.funcs.len() {
        let name = m.funcs[i].name;
        ref ms.funcs.put(name, i);
        if m.funcs[i].linkage != ir.LINK_IMPORT {
            if ms.fb.globalLink.get(name) >= 0 { panic("backend: {name} is both a function and a global"); }
            ref ms.fb.funcLabel.put(name, ref ms.asm.newLabel());
            ref defined.push(i);
        }
        i += 1;
    }
    var entry = m.entry;
    if entry == "" { entry = "main"; }
    if ms.fb.funcLabel.get(entry) < 0 { panic("backend: entry function \"{entry}\" is not defined"); }
    let fp = opts.debug || opts.framePointer || opts.debugInfo;
    let nc = if shareSlots(opts) { slots.noCapture(m) } else { slots.noNoCapture() };
    var ends = List<int>();
    var dfs = List<debug.FnDebug>();
    // instruction selection and register allocation, on every core: the
    // functions are dealt to chunks, each with its own function builder and
    // constant pool (selectChunk); emission is in order below. The k-th
    // function of a batch goes to chunk k % nchunks. They are selected and
    // emitted a batch at a time, so only one batch's machine code is held
    // at once.
    var nchunks = 32;
    if defined.len() < nchunks { nchunks = defined.len(); }
    var chunks = List<Chunk>();
    var k = 0;
    while k < nchunks {
        var fb = isel.newFB(opts.os);
        fb.funcLabel = ms.fb.funcLabel;
        fb.globalLink = ms.fb.globalLink;
        ref chunks.push(Chunk { fis: List<int>(), fb: mem.take(fb), out: List<Selected>() });
        k += 1;
    }
    // 8 functions a chunk keep every core busy; a batch also ends before
    // its functions pass BATCH_VALUES IR values, which bounds the selected
    // machine code held at once (about 0.5 KB an instruction) when a run of
    // large functions comes together (#513). Its largest function is not
    // counted: alone in its batch, a huge one keeps one core busy and the
    // rest waiting
    let batch = nchunks * 8;
    var trim = trimmer.Trimmer {};
    var start = 0;
    while start < defined.len() {
        var stop = start;
        var vals = 0;
        var largest = 0;
        while stop < defined.len() && stop - start < batch {
            let n = m.funcs[defined[stop]].numValues();
            let big = max(largest, n);
            if stop > start && vals + n - big > BATCH_VALUES { break; }
            vals += n;
            largest = big;
            stop += 1;
        }
        var c = 0;
        while c < nchunks {
            chunks[c].fis = List<int>();
            chunks[c].out = List<Selected>();
            c += 1;
        }
        k = start;
        while k < stop {
            ref chunks[(k - start) % nchunks].fis.push(defined[k]);
            k += 1;
        }
        if nchunks > 1 && !opts.dumpMIR {
            parallel for ch in ref chunks {
                selectChunk(ref ch, m, opts, fp, nc);
            }
        } else {
            c = 0;
            while c < nchunks {
                selectChunk(ref chunks[c], m, opts, fp, nc);
                c += 1;
            }
        }
        // each chunk's pool offsets, for moving its constants to the module's pool
        var poolKeys = List<List<str>>();
        for ch in chunks { ref poolKeys.push(poolKeysOf(ch.fb.pool)); }
        k = start;
        while k < stop {
            let fi = defined[k];
            c = (k - start) % nchunks;
            var sel = mem.take(chunks[c].out[(k - start) / nchunks]);
            movePool(ref sel.mf, chunks[c].fb.pool, poolKeys[c], ref ms.fb.pool);
            if opts.dumpMIR { eprint(sel.mf.toString()); }
            var falign = 16;
            if opts.size { falign = 1; }
            var e = emit.newEmitter(sel.ffp, opts.os == "windows" || opts.os == "uefi" || opts.os == "osmx", falign);
            let fl = ms.fb.funcLabel.get(m.funcs[fi].name);
            if opts.debugInfo {
                e.dbg = debug.newFnDebug(fi, fl, sel.tracker);
                e.dbg.typeSize = m.dbgTypes.size;
            }
            emit.emitFunc(ref e, ref ms.asm, ref sel.mf, m.funcs[fi], fl, sel.used);
            // only debug information, or a second build of the module, reads
            // a function's body after this
            if opts.freeBodies && !opts.debugInfo { releaseBody(ref m.funcs[fi]); }
            let end = ref ms.asm.newLabel();
            ref ms.asm.bind(end);
            ref ends.push(end);
            if e.dbg.on {
                e.dbg.end = end;
                ref dfs.push(e.dbg);
            }
            k += 1;
        }
        start = stop;
        // the batch's machine code and the bodies emitted are free now
        ref trim.step();
    }
    ref ms.asm.finish();
    if ms.asm.err != "" { panic(ms.asm.err); }

    var p = elf.newProgram();
    p.text = ms.asm.buf;
    p.textRelocs = ms.asm.relocs;
    p.entry = entry;
    p.interp = opts.interp;
    p.library = opts.library;
    p.fini = m.fini;
    p.runPath = opts.runPath;
    if opts.debugInfo {
        p.hasDebug = true;
        p.debug = debug.debugInfo(dfs, ms.asm, m, opts.compDir, opts.name, ms.asm.buf.len());
        p.debug.types = m.dbgTypes;
    }
    i = 0;
    while i < defined.len() {
        // read in place: a let would copy the whole function
        let fi = defined[i];
        let start = ms.asm.labelOffset(ms.fb.funcLabel.get(m.funcs[fi].name));
        let end = ms.asm.labelOffset(ends[i]);
        ref p.addSymbol(m.funcs[fi].name, elf.TEXT, start, end - start, true, m.funcs[fi].linkage == ir.LINK_EXPORT);
        i += 1;
    }
    link(ref ms, m, ref p)
}

// releaseBody frees the values and blocks of a function whose code has
// been emitted, keeping its name, signature and linkage, which linking
// reads, and which instruction selection reads of callees.
fn releaseBody(ref ir.Func f) {
    f.vOp = List<int>();
    f.vType = List<int>();
    f.vArgs = List<List<int>>();
    f.vBlock = List<int>();
    f.vAuxInt = List<int>();
    f.vAuxFloat = List<f64>();
    f.vAux2 = List<int>();
    f.vSym = List<str>();
    f.vSig = List<int>();
    f.vPos = List<int>();
    f.vUses = List<int>();
    f.bValues = List<List<int>>();
    f.bControls = List<List<int>>();
    f.bSuccs = List<List<int>>();
    f.bPreds = List<List<int>>();
    f.bSwitchVals = List<List<int>>();
}

// Chunk is a share of the functions for instruction selection and
// register allocation: the k-th function of a batch goes to chunk
// k % nchunks, its result to out in the same order.
struct Chunk {
    List<int> fis;
    isel.FB fb;
    List<Selected> out;
}

// Selected is a function's machine code before emission.
struct Selected {
    mir.MFunc mf;
    List<bool> used;
    bool ffp;
    debugvars.Tracker tracker;
}

// selectChunk selects instructions for and allocates registers in each
// function of ch.
fn selectChunk(ref Chunk ch, view ir.Module m, view Options opts, bool fp, view slots.NoCapture nc) {
    let share = shareSlots(opts);
    for fi in ch.fis {
        isel.reset(ref ch.fb, m.funcs[fi]);
        if share { ch.fb.plan = slots.share(m.funcs[fi], nc, opts.debugInfo); }
        isel.build(ref ch.fb, m.funcs[fi]);
        var tracker = debugvars.noTracker();
        if opts.debugInfo {
            tracker = debugvars.trackVars(ch.fb, m.funcs[fi]);
            ch.fb.mf.trackSpills = tracker.on;
        }
        ch.fb.mf.shareSpills = share && !slots.callsReturnsTwice(m.funcs[fi]);
        ch.fb.mf.denseLiveWords = opts.denseLiveWords;
        let ffp = fp || ch.fb.mf.maxAlign() > 16 || ch.fb.mf.dynStack;
        var colors = List<int>();
        let used = regalloc.allocate(ref ch.fb.mf, ffp, ref colors);
        if ch.fb.mf.shareSpills && !opts.size { dispatch.duplicate(ref ch.fb.mf); }
        if tracker.on { tracker.colors = colors; }
        ref ch.out.push(Selected { mf: mem.take(ch.fb.mf), used: used, ffp: ffp, tracker: tracker });
    }
}

// shareSlots reports whether allocas whose contents are never needed at
// the same time share frame slots (slots.bi), and spill slots of
// registers never live together likewise (regalloc.shareSpillSlots): at
// -O2, -O3 and -Os; -O0 and -O1 (-Og, --debug) keep a slot for each.
fn shareSlots(view Options opts) : bool { opts.optLevel >= 2 && !opts.debug }

// poolKeysOf lists each pool constant's key at its offset ("" elsewhere).
fn poolKeysOf(view ConstPool p) : List<str> {
    var r = List<str>.withCapacity(p.data.len());
    var i = 0;
    while i < p.data.len() {
        ref r.push("");
        i += 1;
    }
    i = 0;
    while i < p.idx.keys.len() {
        if p.idx.used[i] { r[p.idx.vals[i]] = p.idx.keys[i]; }
        i += 1;
    }
    r
}

// movePool adds the pool constants mf uses to the module's pool, in the
// order they appear in mf, and points mf's operands at them there.
fn movePool(ref mir.MFunc mf, view ConstPool from, view List<str> keys, ref ConstPool to) {
    var b = 0;
    while b < mf.bl.len() {
        var i = 0;
        while i < mf.bl[b].insts.len() {
            movePoolOp(ref mf.bl[b].insts[i].a, from, keys, ref to);
            movePoolOp(ref mf.bl[b].insts[i].b, from, keys, ref to);
            movePoolOp(ref mf.bl[b].insts[i].c, from, keys, ref to);
            movePoolOp(ref mf.bl[b].insts[i].d, from, keys, ref to);
            i += 1;
        }
        b += 1;
    }
}

fn movePoolOp(ref mir.Opnd o, view ConstPool from, view List<str> keys, ref ConstPool to) {
    if o.sym != POOL_SYM { return; }
    let key = if o.disp >= 0 && o.disp < keys.len() { keys[o.disp] } else { "" };
    if key == "" { panic("backend: pool offset {o.disp} has no constant"); }
    // the key is size:lo:hi (ConstPool.add32/add64/add128; add256's has
    // four words)
    var size = 16;
    if key.startsWith("4:") { size = 4; } else if key.startsWith("8:") { size = 8; } else if key.startsWith("32:") { size = 32; }
    var bytes = List<u8>();
    var j = 0;
    while j < size {
        ref bytes.push(from.data[o.disp + j]);
        j += 1;
    }
    o.disp = ref to.add(bytes, size, key);
}

// SecBuf is a data section being laid out.
struct SecBuf {
    List<u8> data;
    int align;
}

fn place(ref SecBuf s, view ir.Global g, int size, int align) : int {
    while s.data.len() % align != 0 { ref s.data.push(u8(0)); }
    let off = s.data.len();
    var i = 0;
    while i < size {
        if i < g.data.len() { ref s.data.push(g.data[i]); } else { ref s.data.push(u8(0)); }
        i += 1;
    }
    if align > s.align { s.align = align; }
    off
}

fn addLib(ref elf.Program p, ref util.StrMap seen, bool linux, str l0) {
    var l = l0;
    // a static library's code is linked in (objlink)
    if isStatic(l) { return; }
    if linux && l != "" && ir.libFile("linux", l) != l {
        // a library named without its file ("gfx"): libgfx.so, found
        // beside the executable as on Windows, else on the system path
        l = ir.libFile("linux", l);
        if p.runPath.len() == 0 { ref p.runPath.push("$ORIGIN"); }
    }
    if l != "" && seen.get(l) < 0 {
        ref seen.put(l, 1);
        ref p.needed.push(l);
    }
}

// isStatic reports whether an import's library is a static one
// (@link(static: ...)): its functions are linked in.
fn isStatic(view str lib) : bool { lib.startsWith("static:") }

// linkStatic merges the static C objects and archives into p (and, for
// Windows, what the PE writer takes beyond p into x); it returns "" or the
// error.
fn linkStatic(ref elf.Program p, ref pe.Extra x, view Options opts, view ir.Module m) : str {
    var ins = List<objlink.Input>();
    var i = 0;
    while i < opts.staticFiles.len() {
        let f = opts.staticFiles[i];
        match fs.read(f) {
            Ok(b) => { ref ins.push(objlink.Input { name: f, data: b, lazy: i < opts.staticLazy.len() && opts.staticLazy[i] }); },
            Err(e) => { return "cannot read {f}: {e}"; },
        }
        i += 1;
    }
    var have = false;
    for f in m.funcs {
        if f.linkage == ir.LINK_IMPORT && isStatic(f.lib) { have = true; }
    }
    if ins.len() == 0 {
        if have { return "static libraries were named but not built (bic links them for its own builds only)"; }
        return "";
    }
    let os = opts.os;
    if os == "windows" {
        let we = coff.link(ref p, ref x, ins);
        if we != "" { return "link: {we}"; }
        return "";
    }
    if os == "darwin" {
        // Mach-O objects (machobj); their libc calls bind to libSystem
        let me = machobj.link(ref p, ins);
        if me != "" { return "link: {me}"; }
        return "";
    }
    if os == "osmx" {
        // OSMX: ELF objects from the sysroot's C compiler (osmx-cc -c), merged
        // as on Linux; the image imports nothing, so every symbol they use must
        // be defined by Bismuth (std's C functions) or by an object or archive
        let oe = objlink.link(ref p, ins);
        if oe != "" { return "link: {oe}"; }
        return "";
    }
    if os == "uefi" { return "static C libraries ({ins[0].name}) are not linked into {os} binaries yet"; }
    if os != "" && os != "linux" { return "static C libraries ({ins[0].name}) are not linked into {os} executables"; }
    let e = objlink.link(ref p, ins);
    if e != "" { return "link: {e}"; }
    // C objects may call libm's functions (sqlite's log2), resolved at load
    var hasM = false;
    for l in p.needed { if l == "libm.so.6" { hasM = true; } }
    if !hasM { ref p.needed.push("libm.so.6"); }
    ""
}

// TLS_CALLBACK is std's PE TLS callback (std/core/sys_windows.bi), which
// a program that uses BismuthAllocator defines: it hands the heap of a
// thread that ends back to the pool, as a pthread key's destructor does
// elsewhere (#435).
const TLS_CALLBACK = "bicTlsCallback";

// addTlsCallback lists TLS_CALLBACK in the image's TLS directory when the
// program defines it, after the callbacks of linked C objects. Without
// those, the directory is made for it: a zeroed template (pe.linkDebug)
// and a _tls_index for the loader to write.
fn addTlsCallback(ref elf.Program p, ref pe.Extra x) {
    var defined = false;
    var hasIndex = false;
    var i = 0;
    while i < p.symName.len() {
        if p.symName[i] == TLS_CALLBACK && p.symSection[i] == elf.TEXT { defined = true; }
        if p.symName[i] == "_tls_index" { hasIndex = true; }
        i += 1;
    }
    if !defined { return; }
    ref x.tlsCallbacks.push(TLS_CALLBACK);
    x.hasTls = true;
    x.tlsIndex = "_tls_index";
    if hasIndex { return; }
    while p.data.len() % 4 != 0 { ref p.data.push(u8(0)); }
    if p.dataAlign < 4 { p.dataAlign = 4; }
    ref p.addSymbol("_tls_index", elf.DATA, p.data.len(), 4, false, false);
    for k in 0..4 { ref p.data.push(u8(0)); }
}

// link lays out the module's data and constant pool around the generated
// code and writes the executable for the target OS.
fn link(ref ModState ms, view ir.Module m, ref elf.Program p) : Output {
    let opts = ms.opts;
    var ro = SecBuf { data: List<u8>(), align: 0 };
    var relro = SecBuf { data: List<u8>(), align: 0 };
    var data = SecBuf { data: List<u8>(), align: 0 };
    var bssSize = 0;
    var bssAlign = 1;
    // globals by decreasing alignment (a stable sort)
    var order = List<int>();
    var i = 0;
    while i < m.globals.len() {
        var j = order.len();
        ref order.push(i);
        while j > 0 && m.globals[order[j - 1]].align < m.globals[i].align {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    for gi in order {
        let g = m.globals[gi];
        if g.linkage == ir.LINK_IMPORT {
            ref p.importData.put(g.name, 1);
            continue;
        }
        var size = g.size;
        if g.data.len() > size { size = g.data.len(); }
        var align = g.align;
        if align < 1 { align = 1; }
        var sec = 0;
        var off = 0;
        if g.relOff.len() > 0 && g.readOnly {
            sec = elf.RELRO;
            off = place(ref relro, g, size, align);
        } else if g.readOnly {
            sec = elf.RODATA;
            off = place(ref ro, g, size, align);
        } else if g.hasData || g.relOff.len() > 0 {
            sec = elf.DATA;
            off = place(ref data, g, size, align);
        } else {
            while bssSize % align != 0 { bssSize += 1; }
            off = bssSize;
            bssSize += size;
            if align > bssAlign { bssAlign = align; }
            sec = elf.BSS;
        }
        ref p.addSymbol(g.name, sec, off, size, false, g.linkage == ir.LINK_EXPORT);
        var k = 0;
        while k < g.relOff.len() {
            let roff = g.relOff[k];
            let rsym = g.relSym[k];
            if roff < 0 || roff + 8 > size { panic("backend: relocation in {g.name} at {roff} out of range"); }
            if sec != elf.RELRO && sec != elf.DATA { panic("backend: relocation in {g.name}"); }
            if ms.funcs.get(rsym) < 0 && ms.fb.globalLink.get(rsym) < 0 { panic("backend: relocation in {g.name} against unknown symbol {rsym}"); }
            ref p.addDataReloc(sec, off + roff, rsym, g.relAddend[k]);
            k += 1;
        }
    }
    if ms.fb.pool.data.len() > 0 {
        // 16-byte aligned, or 32 for a ymm constant (ConstPool.add256)
        var pa = 16;
        var i = 0;
        while i < ms.fb.pool.idx.keys.len() {
            if ms.fb.pool.idx.used[i] && ms.fb.pool.idx.keys[i].startsWith("32:") { pa = 32; }
            i += 1;
        }
        while ro.data.len() % pa != 0 { ref ro.data.push(u8(0)); }
        ref p.addSymbol(POOL_SYM, elf.RODATA, ro.data.len(), ms.fb.pool.data.len(), false, false);
        for b in ms.fb.pool.data { ref ro.data.push(b); }
        if ro.align < pa { ro.align = pa; }
    }
    p.rodata = ro.data;
    p.rodataAlign = ro.align;
    p.relro = relro.data;
    p.relroAlign = relro.align;
    p.data = data.data;
    p.dataAlign = data.align;
    p.bssSize = bssSize;
    p.bssAlign = bssAlign;

    // Libraries.
    var seen = util.StrMap.new();
    let linux = opts.os == "" || opts.os == "linux";
    addLib(ref p, ref seen, linux, "libc.so.6");
    // libm only when something imports from it (m.libs or a function's lib)
    for l in m.libs { addLib(ref p, ref seen, linux, l); }
    // an imported function's library only when the code calls it or takes
    // its address: an uncalled @link function adds no DT_NEEDED (#369).
    // Linked C objects may call any import, so with them all are kept.
    let filter = linux && opts.staticFiles.len() == 0;
    var refd = util.StrMap.new();
    if filter {
        for r in p.textRelocs { ref refd.put(r.sym, 1); }
        for s in p.drSym { ref refd.put(s, 1); }
    }
    for f in m.funcs {
        if f.linkage == ir.LINK_IMPORT && (!filter || refd.get(f.name) >= 0) { addLib(ref p, ref seen, linux, f.lib); }
    }
    for g in m.globals {
        if g.linkage == ir.LINK_IMPORT { addLib(ref p, ref seen, linux, g.lib); }
    }
    var extra = pe.newExtra();
    let se = linkStatic(ref p, ref extra, opts, m);
    if se != "" { return Output { img: List<u8>(), pdb: List<u8>(), err: se }; }
    if linux { return Output { img: elf.link(ref p), pdb: List<u8>(), err: "" }; }
    if opts.os == "windows" {
        addTlsCallback(ref p, ref extra);
        var libIdx = util.StrMap.new();
        var libs = List<str>();
        for f in m.funcs {
            if f.linkage == ir.LINK_IMPORT {
                ref libIdx.put(f.name, libs.len());
                ref libs.push(f.lib);
            }
        }
        var name = opts.pdbName;
        if name == "" {
            var n = opts.name;
            if n.len() >= 4 && n.sub(n.len() - 4, n.len()) == ".exe" { n = n.sub(0, n.len() - 4); }
            name = "{n}.pdb";
        }
        var cfg = pe.newConfig();
        cfg.gui = opts.gui;
        cfg.resources = opts.resources;
        cfg.pdbName = name;
        cfg.extra = extra;
        cfg.library = opts.library;
        cfg.dllName = opts.name;
        let l = pe.linkDebug(ref p, libIdx, libs, cfg);
        return Output { img: l.img, pdb: l.pdb, err: l.err };
    }
    if opts.os == "uefi" || opts.os == "osmx" {
        var cfg = pe.newConfig();
        cfg.efi = true;
        cfg.extra = extra;
        let l = pe.linkDebug(ref p, util.StrMap.new(), List<str>(), cfg);
        return Output { img: l.img, pdb: List<u8>(), err: l.err };
    }
    if opts.os == "darwin" {
        var libIdx = util.StrMap.new();
        var libs = List<str>();
        for f in m.funcs {
            if f.linkage == ir.LINK_IMPORT {
                ref libIdx.put(f.name, libs.len());
                ref libs.push(f.lib);
            }
        }
        let needed = p.needed;
        return Output { img: macho.link(ref p, libIdx, libs, needed, opts.name), pdb: List<u8>(), err: "" };
    }
    panic("backend: unknown target OS \"{opts.os}\"");
    Output { img: List<u8>(), pdb: List<u8>(), err: "" }
}
