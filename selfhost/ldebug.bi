// ldebug: source positions and debug variables (a port of
// lower_debug.go). The debugger type descriptions (dbgType) are not
// ported yet: debug builds record no variables.

import ast;
import checker;
import mir.ir;
import lower;

// irPos is the IR position of a node (0 when unknown).
fn irPos(ref lower.Lower L, int node) : int {
    if node < 0 { return 0; }
    let file = L.c.fileOf(node);
    if file != L.posFile || L.posIdx == 0 {
        L.posFile = file;
        L.posIdx = ref L.m.fileIndex(file);
    }
    ir.mkPos(L.posIdx, L.c.lineOf(node), L.c.colOf(node), 0)
}

// setPos makes node's position that of the values lowered next and
// returns the previous one.
fn setPos(ref lower.Lower L, int node) : int {
    let old = L.fs.pos;
    // lowering's own place nodes have no position (Go's placeExpr)
    if node >= 0 && L.c.tr.kind[node] != ast.N_PLACE { L.fs.pos = irPos(ref L, node); }
    old
}

// addVar records a source variable of the current function for debug
// information (only when it is requested).
fn addVar(ref lower.Lower L, int s, int t, int storage, bool isRef, int param) {
    if !L.debug || s < 0 || L.c.syName[s] == "" || L.c.syName[s] == "_" || storage < 0 { return; }
}

// attrArg is the string argument of attribute name on a declaration ("").
fn attrArg(view lower.Lower L, int fd, view str name) : str {
    var i = 0;
    while i < L.c.tr.count2(fd) {
        let a = L.c.tr.kid2(fd, i);
        if L.c.tr.s[a] == name && L.c.tr.count(a) > 0 {
            let x = L.c.tr.kid(a, L.c.tr.count(a) - 1);
            if L.c.tr.kind[x] == ast.N_STR { return L.c.tr.s[x]; }
        }
        i += 1;
    }
    ""
}

// cNameOf is an extern function's @cname("..."), libOf its @link("...").
fn cNameOf(ref lower.Lower L, int fd) : str { attrArg(L, fd, "cname") }
fn libOf(ref lower.Lower L, int fd) : str { attrArg(L, fd, "link") }
