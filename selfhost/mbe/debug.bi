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

fn newFnDebug(int fi, int start, debugvars.Tracker vars) : FnDebug {
    var d = noFnDebug();
    d.on = true;
    d.fi = fi;
    d.start = start;
    d.vars = vars;
    d
}

// mark binds a new label at the current code position.
fn mark(ref asm.Asm a) : int {
    let l = ref a.newLabel();
    ref a.bind(l);
    l
}

// line records that the code emitted next comes from p.
fn line(ref FnDebug d, ref asm.Asm a, int p) {
    if !d.on || !ir.posKnown(p) || ir.sameLine(p, d.last) { return; }
    d.last = p;
    ref d.rowLabel.push(mark(ref a));
    ref d.rowPos.push(p);
}

fn isStdFile(view str name) : bool { name.len() > 4 && name.sub(0, 4) == "std/" }

// debugInfo describes the compiled functions for mdbg (labels are turned
// into final code offsets by the finished assembler).
fn debugInfo(view List<FnDebug> fns, view asm.Asm a, view ir.Module m, str compDir, str name, int codeSize) : dbg.Info {
    var info = dbg.newInfo();
    info.producer = "bic (Bismuth)";
    info.codeSize = codeSize;
    info.compDir = compDir;
    var fileIdx = util.IntMap.new();
    for d in fns {
        let f = m.funcs[d.fi];
        var df = dbg.Func {
            name: f.name, file: dfile(ref info, ref fileIdx, m, ir.posFile(f.pos)), line: ir.posLine(f.pos),
            lo: a.labelOffset(d.start), hi: a.labelOffset(d.end), external: f.linkage == ir.LINK_EXPORT, artificial: !ir.posKnown(f.pos),
            lAddr: List<int>(), lFile: List<int>(), lLine: List<int>(), lCol: List<int>(), vars: List<dbg.Var>(), frameSize: d.frameSize & 4294967295,
        };
        if info.name == "" && ir.posKnown(f.pos) && !isStdFile(m.fileName(ir.posFile(f.pos))) { info.name = m.fileName(ir.posFile(f.pos)); }
        var i = 0;
        while i < d.rowLabel.len() {
            let addr = a.labelOffset(d.rowLabel[i]);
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
            df.vars = debugvars.finish(t, a, f, ref info, ref fileIdx, m);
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
