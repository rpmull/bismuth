// debug: debug information (a port of compiler/backend/debug.go).
// Instruction selection gives each MIR instruction the source position of
// the IR value it came from; the emitter calls line before each
// instruction, which binds a label wherever the source line changes. Once
// the code is final the labels give code offsets. Go's nil *fnDebug is a
// FnDebug with on false.

import mir.ir;
import mx86.asm;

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
}

fn noFnDebug() : FnDebug {
    FnDebug { on: false, fi: -1, rowLabel: List<int>(), rowPos: List<int>(), last: 0, start: 0, end: 0, frameSize: 0 }
}

fn newFnDebug(int fi, int start) : FnDebug {
    var d = noFnDebug();
    d.on = true;
    d.fi = fi;
    d.start = start;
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
