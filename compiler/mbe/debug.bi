// debug: debug information (a port of compiler/backend/debug.go).
// Instruction selection gives each MIR instruction the source position of
// the IR value it came from; the emitter calls line before each
// instruction, which binds a label wherever the source line changes. Once
// the code is final the labels give code offsets. Go's nil *fnDebug is a
// FnDebug with on false.

import util;
import mir.ir;
import mx86.asm;
import mdbg.dbg;
import mbe.debugvars;

// FnDebug collects one function's debug information during emission.
struct FnDebug {
    bool on;
    int fi;
    // line rows: from label rowLabel[i] on, the code is rowPos[i]'s line
    List<int> rowLabel;
    List<int> rowPos;
    int last;
    // start and end label the function's code
    int start;
    int end;
    // frameSize: stack pointer to CFA distance after the prologue
    int frameSize;
    // vars tracks variable locations (off without variables); typeSize
    // gives the size of debugger types by id
    debugvars.Tracker vars;
    List<int> typeSize;
}

fn noFnDebug() : FnDebug {
    FnDebug { on: false, fi: -1, rowLabel: List<int>(), rowPos: List<int>(), last: 0, start: 0, end: 0, frameSize: 0, vars: debugvars.noTracker(), typeSize: List<int>() }
}

fn newFnDebug(int fi, int start, view debugvars.Tracker vars) : FnDebug {
    var d = noFnDebug();
    d.on = true;
    d.fi = fi;
    d.start = start;
    d.vars = vars;
    d
}

// The hooks work on either assembler (x86-64 or AArch64, Go's mark
// closure): both keep labels as a table of code offsets, so a hook takes
// that table and the current code position (the *At forms; the plain ones
// take the x86-64 assembler).

// mark binds a new label at the current code position.
fn mark(ref asm.Asm a) : int {
    let pos = a.buf.len();
    markAt(ref a.labels, pos)
}

// markAt binds a new label at code position pos of the label table.
fn markAt(ref List<int> labels, int pos) : int {
    ref labels.push(pos);
    labels.len() - 1
}

// line records that the code emitted next comes from p.
fn line(ref FnDebug d, ref asm.Asm a, int p) {
    let pos = a.buf.len();
    lineAt(ref d, ref a.labels, pos, p);
}

fn lineAt(ref FnDebug d, ref List<int> labels, int pos, int p) {
    if !d.on || !ir.posKnown(p) || ir.sameLine(p, d.last) { return; }
    d.last = p;
    ref d.rowLabel.push(markAt(ref labels, pos));
    ref d.rowPos.push(p);
}

fn isStdFile(view str name) : bool { name.len() > 4 && name.sub(0, 4) == "std/" }

// debugInfo describes the compiled functions for mdbg (labels are turned
// into final code offsets by the finished assembler).
fn debugInfo(view List<FnDebug> fns, view asm.Asm a, view ir.Module m, str compDir, str name, int codeSize) : dbg.Info {
    debugInfoAt(fns, a.labels, dbg.AMD64, m, compDir, name, codeSize)
}

// debugInfoAt is debugInfo for the label table of a finished assembler
// for arch (dbg.AMD64 or dbg.ARM64).
fn debugInfoAt(view List<FnDebug> fns, view List<int> labels, int arch, view ir.Module m, str compDir, str name, int codeSize) : dbg.Info {
    var info = dbg.newInfo();
    info.arch = arch;
    info.producer = "bic (Bismuth)";
    info.codeSize = codeSize;
    info.compDir = compDir;
    var fileIdx = util.IntMap.new();
    for d in fns {
        // the function by index, not copied
        let fi = d.fi;
        var df = dbg.Func {
            name: m.funcs[fi].name, file: dfile(ref info, ref fileIdx, m, ir.posFile(m.funcs[fi].pos)), line: ir.posLine(m.funcs[fi].pos),
            lo: labels[d.start], hi: labels[d.end], external: m.funcs[fi].linkage == ir.LINK_EXPORT, artificial: !ir.posKnown(m.funcs[fi].pos),
            lAddr: List<int>(), lFile: List<int>(), lLine: List<int>(), lCol: List<int>(), vars: List<dbg.Var>(), frameSize: d.frameSize & 4294967295,
        };
        if info.name == "" && ir.posKnown(m.funcs[fi].pos) && !isStdFile(m.fileName(ir.posFile(m.funcs[fi].pos))) { info.name = m.fileName(ir.posFile(m.funcs[fi].pos)); }
        var i = 0;
        while i < d.rowLabel.len() {
            let addr = labels[d.rowLabel[i]];
            let p = d.rowPos[i];
            let fl = dfile(ref info, ref fileIdx, m, ir.posFile(p));
            // stable insertion by address
            var j = df.lAddr.len();
            ref df.lAddr.push(addr);
            ref df.lFile.push(fl);
            ref df.lLine.push(ir.posLine(p));
            ref df.lCol.push(ir.posCol(p));
            while j > 0 && df.lAddr[j - 1] > addr {
                df.lAddr[j] = df.lAddr[j - 1];
                df.lFile[j] = df.lFile[j - 1];
                df.lLine[j] = df.lLine[j - 1];
                df.lCol[j] = df.lCol[j - 1];
                j -= 1;
            }
            df.lAddr[j] = addr;
            df.lFile[j] = fl;
            df.lLine[j] = ir.posLine(p);
            df.lCol[j] = ir.posCol(p);
            i += 1;
        }
        if d.vars.on && d.vars.resolved {
            var t = d.vars;
            debugvars.end(ref t, d.end);
            df.vars = debugvars.finish(t, labels, m.funcs[fi], ref info, ref fileIdx, m);
        }
        ref info.funcs.push(df);
    }
    if info.name == "" { info.name = name; }
    info
}

fn dfile(ref dbg.Info info, ref util.IntMap fileIdx, view ir.Module m, int i) : int {
    if i == 0 { return 0; }
    let k = fileIdx.get(i);
    if k >= 0 { return k; }
    ref info.files.push(m.fileName(i));
    ref fileIdx.put(i, info.files.len());
    info.files.len()
}
