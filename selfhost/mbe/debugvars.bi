// debugvars: variable locations for debug information (a port of
// compiler/backend/debugvars.go). The Bismuth frontend records no
// variables yet (ldebug.bi), so a function's tracker is always empty and
// these emission hooks do nothing.

import mx86.asm;
import mbe.mir;
import mbe.debug;

// prologueDone is called once the frame is laid out and the prologue
// emitted: variable homes in stack slots are known from here.
fn prologueDone(ref debug.FnDebug d, view mir.MFunc mf) {}

fn block(ref debug.FnDebug d, view mir.MBlock b) {}

fn inst(ref debug.FnDebug d, ref asm.Asm a, view mir.Inst x) {}

fn endBlock(ref debug.FnDebug d, ref asm.Asm a, view mir.MBlock b) {}
