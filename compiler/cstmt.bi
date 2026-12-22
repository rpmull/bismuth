// cstmt: statement checking (a port of check_stmt.go): blocks and
// statements, loops, if and match, patterns, and the type joins of
// multi-branch expressions.

import checker;
import types;
import ast;
import util;
import lexer;
import parser;
import cexpr;
import ccall;
import cconst;
import cnarrow;
import ctask;

// ForStmt.How (nKind of an N_FORRANGE / N_FORIN)
const HOW_NONE = 0;
const HOW_RANGE = 1;
const HOW_INDEX = 2;
const HOW_ITER = 3;
const HOW_ARRAY = 4;
const HOW_ITER2 = 5;

// ---------------------------------------------------------------- package state
//
// Go keeps loopStack (one loopInfo{hasBreak, par} per enclosing loop),
// inDefer and parApproved in package variables. Checker has no fields for
// them yet, so the port keeps them in the universe scope's path map under
// keys no narrowed path can take (path keys start with a symbol id).

fn stateGet(view checker.Checker c, view str key) : int {
    let v = c.scPaths[c.universe].get(key);
    if v < 0 { 0 } else { v }
}

fn stateSet(ref checker.Checker c, str key, int v) {
    let u = c.universe;
    ref c.scPaths[u].put(key, v);
}

fn loopDepth(view checker.Checker c) : int { stateGet(c, "cstmt:loops") }

// pushLoop pushes a loopInfo and returns its index.
fn pushLoop(ref checker.Checker c, bool par) : int {
    let d = loopDepth(c);
    stateSet(ref c, "cstmt:loop{d}:brk", 0);
    stateSet(ref c, "cstmt:loop{d}:par", if par { 1 } else { 0 });
    stateSet(ref c, "cstmt:loops", d + 1);
    stateSet(ref c, "cstmt:loop{d}:start", nextSerial(ref c));
    d
}

fn popLoop(ref checker.Checker c) { stateSet(ref c, "cstmt:loops", loopDepth(c) - 1); }

fn loopHasBreak(view checker.Checker c, int li) : bool { stateGet(c, "cstmt:loop{li}:brk") != 0 }
fn loopPar(view checker.Checker c, int li) : bool { stateGet(c, "cstmt:loop{li}:par") != 0 }

fn inDefer(view checker.Checker c) : int { stateGet(c, "cstmt:inDefer") }
fn parApproved(view checker.Checker c) : bool { stateGet(c, "cstmt:parApproved") != 0 }

// ---------------------------------------------------------------- type helpers

fn kindOfT(view checker.Checker c, int t) : int { if t < 0 { -1 } else { c.ty.kind[t] } }
fn isNullableT(view checker.Checker c, int t) : bool { t >= 0 && c.ty.kind[t] == types.T_NULLABLE }
fn isResultT(view checker.Checker c, int t) : bool { t >= 0 && c.ty.isResult(t) }
fn underRangedT(view checker.Checker c, int t) : int { if t < 0 { t } else { c.ty.underRanged(t) } }
fn isIntT(view checker.Checker c, int t) : bool { t >= 0 && c.ty.isInt(t) }
fn isFloatT(view checker.Checker c, int t) : bool { t >= 0 && c.ty.isFloat(t) }
fn isNumericT(view checker.Checker c, int t) : bool { t >= 0 && c.ty.isNumeric(t) }

// ---------------------------------------------------------------- scopes

fn pushScope(ref checker.Checker c) : int {
    // outside a function (a constant's or a field default's ternary, if
    // or match) the new scope still sees the module's names
    c.scope = ref c.newScope(c.curScope());
    c.scope
}

fn declareLocal(ref checker.Checker c, str name, int t, bool mutable, int p) : int {
    let s = ref c.newSym(name, checker.S_VAR, t);
    c.syMutable[s] = mutable;
    c.syPos[s] = p;
    if name != "_" {
        let old = c.scopeGet(c.scope, name);
        if old >= 0 && !c.syIsParam[old] {
            // shadowing in the same scope is allowed but warned
            ref c.warnf(p, "{name} shadows an earlier binding in the same scope");
        }
        ref c.scopePut(c.scope, name, s);
    }
    s
}

// isStmtKind reports whether a node in a block's statement list is a
// statement; anything else is an expression statement (Go wraps those in
// ExprStmt).
fn isStmtKind(int k) : bool {
    k == ast.N_LET || k == ast.N_ASSIGN || k == ast.N_EXPRSTMT || k == ast.N_RETURN || k == ast.N_BREAK || k == ast.N_CONTINUE || k == ast.N_LABELED || k == ast.N_GOTO ||
        k == ast.N_DEFER || k == ast.N_WHILE || k == ast.N_FORRANGE || k == ast.N_FORIN || k == ast.N_ASSERT
}

// stmtExprOf is an expression statement's expression (ExprStmt.X), or -1.
fn stmtExprOf(view checker.Checker c, int s) : int {
    let k = c.tr.kind[s];
    if k == ast.N_EXPRSTMT { return c.tr.a[s]; }
    if isStmtKind(k) { return -1; }
    s
}

// forgetNarrowing undoes, for the code after a goto mark, the narrowing of
// the scopes from the current one up to (not including) base: a goto that
// lands there skipped the checks that made it (#799).
fn forgetNarrowing(ref checker.Checker c, int base) {
    var names = List<str>();
    var roots = List<int>();
    var seen = util.StrMap.new();
    var paths = List<str>();
    var seenP = util.StrMap.new();
    var sc = c.scope;
    while sc >= 0 && sc != base {
        let syms = c.scSyms[sc];
        var i = 0;
        while i <= syms.mask {
            if syms.used[i] && !seen.has(syms.keys[i]) {
                ref seen.put(syms.keys[i], 1);
                let sy = syms.vals[i];
                if sy >= 0 && c.syNarrowOf[sy] >= 0 {
                    ref names.push(syms.keys[i]);
                    ref roots.push(c.syNarrowOf[sy]);
                }
            }
            i += 1;
        }
        let ps = c.scPaths[sc];
        i = 0;
        while i <= ps.mask {
            if ps.used[i] && !seenP.has(ps.keys[i]) && !ps.keys[i].startsWith("cstmt:") && !ps.keys[i].startsWith("cnarrow:") {
                ref seenP.put(ps.keys[i], 1);
                ref paths.push(ps.keys[i]);
            }
            i += 1;
        }
        sc = c.scParent[sc];
    }
    if names.len() == 0 && paths.len() == 0 { return; }
    pushScope(ref c);
    var k = 0;
    while k < names.len() {
        ref c.scopePut(c.scope, names[k], roots[k]);
        k += 1;
    }
    for key in paths {
        c.scHasPaths[c.scope] = true;
        ref c.scPaths[c.scope].put(key, -2);
    }
}

// labelFor is the innermost labelled loop or block named name around the
// current point, -1 for none.
fn labelFor(view checker.Checker c, view str name) : int {
    var i = c.lblNames.len() - 1;
    while i >= 0 {
        if c.lblNames[i] == name { return i; }
        i -= 1;
    }
    -1
}

// checkLabeled checks `name: loop` or `name: { block }` (#799). It reports
// whether the statement diverges: not when a break name leaves it.
fn checkLabeled(ref checker.Checker c, int s) : bool {
    let inner = c.tr.a[s];
    if inner < 0 { return false; } // a goto mark: checkBlock handles it
    let name = c.tr.s[s];
    let prev = labelFor(c, name);
    if prev >= 0 && c.lblCtx[prev] == c.cur { ref c.errf(s, "label {name} is already used by an enclosing loop or block"); }
    let k = c.tr.kind[inner];
    let isLoop = k == ast.N_WHILE || k == ast.N_FORRANGE || k == ast.N_FORIN;
    let idx = c.lblNames.len();
    ref c.lblNames.push(name);
    ref c.lblLoop.push(if isLoop { loopDepth(c) } else { -1 });
    ref c.lblCtx.push(c.cur);
    ref c.lblDefer.push(inDefer(c));
    stateSet(ref c, "cstmt:lbl{idx}:brk", 0);
    var stops = false;
    if isLoop {
        stops = checkStmt(ref c, inner);
    } else {
        checkBlock(ref c, inner, types.K_VOID, false);
        discardTail(ref c, inner);
        stops = c.hasFlag(inner, checker.NF_DIVERGES) && stateGet(c, "cstmt:lbl{idx}:brk") == 0;
    }
    ref c.lblNames.truncate(idx);
    ref c.lblLoop.truncate(idx);
    ref c.lblCtx.truncate(idx);
    ref c.lblDefer.truncate(idx);
    stops
}

// checkLabelJump checks break name or continue name (s), and marks the
// loop or block it leaves as left by a break.
fn checkLabelJump(ref checker.Checker c, int s, bool isBreak) {
    let name = c.tr.s[s];
    let what = if isBreak { "break" } else { "continue" };
    let i = labelFor(c, name);
    if i < 0 {
        ref c.errf(s, "{what} {name}: no loop or block named {name} around it (label one with `{name}: for ...`)");
        return;
    }
    if c.lblCtx[i] != c.cur {
        ref c.errf(s, "{what} {name}: cannot leave a lambda, task or parallel for body");
        return;
    }
    if inDefer(c) > c.lblDefer[i] {
        ref c.errf(s, "{what} is not allowed inside defer");
        return;
    }
    let li = c.lblLoop[i];
    if !isBreak {
        if li < 0 { ref c.errf(s, "continue {name}: {name} is a block, not a loop (break {name} leaves it)"); }
        return;
    }
    if li >= 0 {
        stateSet(ref c, "cstmt:loop{li}:brk", 1);
    } else {
        stateSet(ref c, "cstmt:lbl{i}:brk", 1);
    }
}

// checkGoto checks goto name: a forward jump to a mark later in this block
// or an enclosing one, not past a let or var of that block (#799).
fn checkGoto(ref checker.Checker c, int s) {
    let name = c.tr.s[s];
    var g = c.gtNames.len() - 1;
    while g >= 0 && c.gtNames[g] != name { g -= 1; }
    if g < 0 {
        ref c.errf(s, "goto {name}: no label {name}: in this block or an enclosing one");
        return;
    }
    let d = c.gtDepth[g];
    let cur = c.blkIdx[d];
    let at = c.gtIdx[g];
    if at <= cur {
        ref c.errf(s, "goto {name}: goto only jumps forward; to go back, label a loop and continue it (`{name}: loop \{ ... continue {name}; ... \}`)");
        return;
    }
    if inDefer(c) > 0 { ref c.errf(s, "goto is not allowed inside defer"); }
    // a mark in a block outside the lambda, task or parallel for body
    if c.blkCtx[d] != c.cur {
        ref c.errf(s, "goto {name}: cannot leave a lambda, task or parallel for body");
        return;
    }
    let b = c.blkStack[d];
    var k = cur + 1;
    while k < at {
        let st = c.tr.kid(b, k);
        if c.tr.kind[st] == ast.N_LET {
            ref c.errf(s, "goto {name} jumps over a let or var (line {c.lineOf(st)}): declare it before the goto, or after the label");
            return;
        }
        k += 1;
    }
}

// checkBlock checks a block. want is the expected value type (-1 if any);
// it returns the block's type.
fn checkBlock(ref checker.Checker c, int b, int want, bool fnBody) : int {
    let saveScope = c.scope;
    pushScope(ref c);
    let baseScope = c.scope;
    var diverged = false;
    let n = c.tr.count(b);
    // the goto marks of this block, ahead of every statement in it (#799)
    let depth = c.blkStack.len();
    ref c.blkStack.push(b);
    ref c.blkIdx.push(0);
    ref c.blkCtx.push(c.cur);
    let gt0 = c.gtNames.len();
    var j0 = 0;
    while j0 < n {
        let s = c.tr.kid(b, j0);
        if c.tr.kind[s] == ast.N_LABELED {
            let nm = c.tr.s[s];
            var q = gt0;
            while q < c.gtNames.len() {
                if c.gtNames[q] == nm { ref c.errf(s, "label {nm} is already used in this block"); }
                q += 1;
            }
            ref c.gtNames.push(nm);
            ref c.gtDepth.push(depth);
            ref c.gtIdx.push(j0);
        }
        j0 += 1;
    }
    defer {
        ref c.gtNames.truncate(gt0);
        ref c.gtDepth.truncate(gt0);
        ref c.gtIdx.truncate(gt0);
        ref c.blkStack.truncate(depth);
        ref c.blkIdx.truncate(depth);
        ref c.blkCtx.truncate(depth);
    }
    var i = 0;
    while i < n {
        let s = c.tr.kid(b, i);
        c.blkIdx[depth] = i;
        if c.tr.kind[s] == ast.N_LABELED {
            // a goto may land here: it is reachable, and what was narrowed
            // after the goto may not hold on its path
            diverged = false;
            ref c.nFlags.set(b, c.nFlags.get(b) & ~checker.NF_DIVERGES);
            forgetNarrowing(ref c, baseScope);
        }
        if diverged {
            ref c.warnf(stmtPos(s), "unreachable code");
            diverged = false; // warn once
            ref c.setFlag(b, checker.NF_DIVERGES);
        }
        ref c.moveStmts.push(s);
        let stops = checkStmt(ref c, s);
        ref c.moveStmts.pop();
        if stops {
            diverged = true;
            ref c.setFlag(b, checker.NF_DIVERGES);
        }
        // flow narrowing: if x == null { <diverges> }  →  x is T afterwards
        let ie = stmtExprOf(c, s);
        if ie >= 0 && c.tr.kind[ie] == ast.N_IF && c.tr.c[ie] < 0 && c.hasFlag(c.tr.b[ie], checker.NF_DIVERGES) {
            let cond = c.tr.a[ie];
            let syms = nullChecks(ref c, cond, false);
            for sym in syms {
                pushScope(ref c);
                narrow(ref c, sym);
            }
            if cnarrow.nullCheckedPaths(c, cond, false).len() > 0 {
                pushScope(ref c);
                var region = List<int>();
                var j = i + 1;
                while j < n {
                    ref region.push(c.tr.kid(b, j));
                    j += 1;
                }
                ref region.push(c.tr.a[b]);
                cnarrow.narrowPaths(ref c, cond, false, region);
            }
        }
        i += 1;
    }
    let tail = c.tr.a[b];
    if tail >= 0 {
        ref c.moveStmts.push(tail);
        let t = cexpr.check(ref c, tail, want);
        ref c.moveStmts.pop();
        if t == types.K_NEVER { ref c.setFlag(b, checker.NF_DIVERGES); }
        if c.tr.kind[tail] == ast.N_IF && c.tr.c[tail] < 0 {
            ref c.setTy(b, types.K_VOID);
            c.scope = saveScope;
            return types.K_VOID;
        }
        if t == types.K_NEVER && c.hasFlag(b, checker.NF_DIVERGES) {
            ref c.setTy(b, types.K_NEVER);
            c.scope = saveScope;
            return types.K_NEVER;
        }
        ref c.setTy(b, t);
        c.scope = saveScope;
        return t;
    }
    c.scope = saveScope;
    if c.hasFlag(b, checker.NF_DIVERGES) {
        ref c.setTy(b, types.K_NEVER);
        return types.K_NEVER;
    }
    ref c.setTy(b, types.K_VOID);
    types.K_VOID
}

fn stmtPos(int s) : int { s }

// nullChecks returns the symbols proven non-null when cond evaluates to
// `truth`. Handles `x != null`, `x == null`, `null != x`, `a && b`.
fn nullChecks(ref checker.Checker c, int cond, bool truth) : List<int> {
    var out = List<int>();
    if cond < 0 { return out; }
    let k = c.tr.kind[cond];
    if k == ast.N_PAREN { return nullChecks(ref c, c.tr.a[cond], truth); }
    if k == ast.N_BINARY {
        let op = c.tr.a[cond];
        let l = c.tr.b[cond];
        let r = c.tr.c[cond];
        if (op == lexer.P_ANDAND && truth) || (op == lexer.P_OROR && !truth) {
            // a check on the left holds only while the right side, which
            // runs after it, leaves the variable alone (#216)
            var mut = util.StrMap.new();
            cnarrow.mutatedNames(c, r, ref mut);
            for x in nullChecks(ref c, l, truth) {
                if !mut.has(c.syName[x]) { ref out.push(x); }
            }
            for x in nullChecks(ref c, r, truth) { ref out.push(x); }
            return out;
        }
        if op == lexer.P_NE || op == lexer.P_EQ {
            var x = -1;
            if c.tr.kind[r] == ast.N_NULL {
                x = l;
            } else if c.tr.kind[l] == ast.N_NULL {
                x = r;
            }
            if x < 0 { return out; }
            if (op == lexer.P_NE) != truth { return out; }
            if c.tr.kind[x] == ast.N_NAME {
                let s = c.nSym[x];
                if s >= 0 && c.syKind[s] == checker.S_VAR && isNullableT(c, c.syType[s]) { ref out.push(s); }
            }
        }
        return out;
    }
    if k == ast.N_UNARY && c.tr.a[cond] == lexer.P_BANG { return nullChecks(ref c, c.tr.b[cond], !truth); }
    out
}

fn narrow(ref checker.Checker c, int sym) {
    let n = c.ty.elem[c.syType[sym]];
    var root = sym;
    while c.syNarrowOf[root] >= 0 { root = c.syNarrowOf[root]; }
    if cnarrow.lambdaMutatedSym(ref c, root) {
        return; // a lambda call could null it between the check and a use
    }
    // Go's narrowed symbol also shares the root's ID; Checker keeps no
    // per-symbol ID, so syNarrowOf links it to the root instead
    let ns = ref c.addSym(c.syName[sym], checker.S_VAR);
    c.syType[ns] = n;
    c.syNarrowOf[ns] = root;
    c.syCtx[ns] = c.syCtx[root];
    c.syPos[ns] = c.syPos[sym];
    c.syIsParam[ns] = c.syIsParam[root];
    c.syMode[ns] = c.syMode[root];
    c.syNarrowCtx[ns] = c.cur;
    if c.cur >= 0 { c.syNarrowLoops[ns] = c.cxLoops[c.cur]; }
    // narrowed inside a defer: only a deeper defer runs after its body
    if inDefer(c) > 0 { stateSet(ref c, "cnarrow:defer{ns}", inDefer(c)); }
    ref c.scopePut(c.scope, c.syName[sym], ns);
}

fn checkStmt(ref checker.Checker c, int s) : bool {
    // a failed part of an earlier statement quiets nothing in this one
    let outer = c.pz;
    c.pz = false;
    c.pzDepth += 1;
    let stops = checkStmt1(ref c, s);
    c.pzDepth -= 1;
    c.pz = outer;
    stops
}

// paramMoves lets by-value parameter s of the body about to be checked
// move out at its last use, as a let of the body's own block does.
fn paramMoves(ref checker.Checker c, int s) {
    ref c.declLevel.put(s, c.moveStmts.len());
    ref c.declLoops.put(s, c.moveLoops);
}

fn checkStmt1(ref checker.Checker c, int s) : bool {
    let k = c.tr.kind[s];
    if k == ast.N_LET {
        checkLet(ref c, s);
        // for last-use moves: the block level and loops of a let local
        let sym = c.nSym[s];
        if sym >= 0 && c.moveStmts.len() > 0 && c.moveStmts[c.moveStmts.len() - 1] == s {
            ref c.declLevel.put(sym, c.moveStmts.len() - 1);
            ref c.declLoops.put(sym, c.moveLoops);
        }
        return false;
    }
    if k == ast.N_ASSIGN {
        checkAssign(ref c, s);
        return false;
    }
    if k == ast.N_RETURN {
        checkReturn(ref c, s);
        return true;
    }
    if k == ast.N_LABELED { return checkLabeled(ref c, s); }
    if k == ast.N_GOTO {
        checkGoto(ref c, s);
        return true;
    }
    if (k == ast.N_BREAK || k == ast.N_CONTINUE) && c.tr.s[s] != "" {
        checkLabelJump(ref c, s, k == ast.N_BREAK);
        if inDefer(c) > 0 && c.tr.s[s] == "" { ref c.errf(s, "break is not allowed inside defer"); }
        return true;
    }
    if k == ast.N_BREAK {
        let d = loopDepth(c);
        if d == 0 || c.cxLoops[c.cur] == 0 {
            ref c.errf(s, "break outside of a loop");
        } else if loopPar(c, d - 1) {
            ref c.errf(s, "break is not allowed in a parallel for body");
        } else {
            stateSet(ref c, "cstmt:loop{d - 1}:brk", 1);
        }
        if inDefer(c) > 0 { ref c.errf(s, "break is not allowed inside defer"); }
        return true;
    }
    if k == ast.N_CONTINUE {
        if loopDepth(c) == 0 || c.cxLoops[c.cur] == 0 { ref c.errf(s, "continue outside of a loop"); }
        if inDefer(c) > 0 { ref c.errf(s, "continue is not allowed inside defer"); }
        return true;
    }
    if k == ast.N_DEFER {
        stateSet(ref c, "cstmt:inDefer", inDefer(c) + 1);
        if c.tr.a[s] >= 0 { checkStmt(ref c, c.tr.a[s]); }
        stateSet(ref c, "cstmt:inDefer", inDefer(c) - 1);
        return false;
    }
    if k == ast.N_WHILE {
        c.moveLoops += 1;
        defer c.moveLoops -= 1;
        let cond = c.tr.a[s];
        let body = c.tr.b[s];
        cexpr.check(ref c, cond, types.K_BOOL);
        cexpr.coerce(ref c, cond, types.K_BOOL, false);
        let li = pushLoop(ref c, false);
        c.cxLoops[c.cur] += 1;
        let saveScope = c.scope;
        pushScope(ref c);
        let syms = nullChecks(ref c, cond, true);
        for sym in syms { narrow(ref c, sym); }
        var region = List<int>();
        ref region.push(body);
        cnarrow.narrowPaths(ref c, cond, true, region);
        checkBlock(ref c, body, types.K_VOID, false);
        discardTail(ref c, body);
        c.scope = saveScope;
        c.cxLoops[c.cur] -= 1;
        let hasBreak = loopHasBreak(c, li);
        popLoop(ref c);
        if c.tr.kind[cond] == ast.N_BOOL && c.tr.a[cond] == 1 && !hasBreak { return true; }
        return false;
    }
    if k == ast.N_FORRANGE || k == ast.N_FORIN {
        c.moveLoops += 1;
        checkFor(ref c, s);
        c.moveLoops -= 1;
        return false;
    }
    if k == ast.N_ASSERT {
        if c.tr.f[s] == 1 { cconst.checkComptimeAssert(ref c, s); }
        return false;
    }
    // an expression statement (N_EXPRSTMT, or a block-like expression
    // standing alone in the statement list)
    let x = stmtExprOf(c, s);
    let t = cexpr.check(ref c, x, -1);
    if isResultT(c, t) && c.tr.kind[x] != ast.N_SPAWN {
        ref c.errf(x, "unhandled result of type {c.typeStr(t)}: use ?, .or(...), .expect(...) or match");
    }
    if c.tr.kind[x] == ast.N_SPAWN {
        // unbound task: owned by the enclosing scope
        return false;
    }
    t == types.K_NEVER
}

// discardTail treats a block's tail expression as a statement (its value is unused).
fn discardTail(ref checker.Checker c, int b) {
    let tail = c.tr.a[b];
    if tail < 0 { return; }
    let r = c.tyOf(tail);
    if isResultT(c, r) { ref c.errf(tail, "unhandled result of type {c.typeStr(r)}"); }
}

fn checkLet(ref checker.Checker c, int v) {
    var want = -1;
    if c.tr.a[v] >= 0 { want = ref c.resolveType(c.tr.a[v]); }
    let name = c.tr.s[v];
    let isVar = c.tr.c[v] == 1;
    let x = c.tr.b[v];
    if x < 0 {
        if want < 0 {
            ref c.errf(v, "var {name} needs a type or an initial value");
            want = types.K_VOID;
        }
        c.nSym[v] = declareLocal(ref c, name, want, isVar, v);
        ref c.lintName(v, name, "var");
        return;
    }
    let errsBefore = c.errors;
    var t = cexpr.check(ref c, x, want);
    if want >= 0 {
        cexpr.coerce(ref c, x, want, false);
        t = want;
    } else {
        noteOwnedUse(ref c, x);
        t = defaultType(ref c, x, t);
    }
    // an initializer that failed to check is void too: one error
    if t == types.K_VOID && c.errors == errsBefore { ref c.errf(x, "cannot bind a value of type void"); }
    if t == types.K_NULL {
        ref c.errf(x, "cannot infer the type of null; write the type: let T? {name} = null;");
        t = types.K_VOID;
    }
    if kindOfT(c, t) == types.T_MODULE { ref c.errf(x, "a module is not a value"); }
    if kindOfT(c, t) == types.T_RANGE { ref c.errf(x, "a range is not a value: it can only be used in for loops, match patterns and slicing"); }
    if kindOfT(c, t) == types.T_TYPEVAL { ref c.errf(x, "a type is not a value"); }
    let nn = c.tr.count(v);
    if c.tr.f[v] == 1 && nn > 0 {
        var syms = List<int>();
        if kindOfT(c, t) != types.T_TUPLE || c.ty.ll[t] != nn {
            ref c.errf(v, "cannot unpack {c.typeStr(t)} into {nn} names");
            var i = 0;
            while i < nn {
                ref syms.push(declareLocal(ref c, c.tr.s[c.tr.kid(v, i)], types.K_VOID, isVar, v));
                i += 1;
            }
            ref c.setL1(v, syms);
            return;
        }
        var i = 0;
        while i < nn {
            let n = c.tr.s[c.tr.kid(v, i)];
            ref syms.push(declareLocal(ref c, n, c.ty.listAt(t, i), isVar, v));
            ref c.lintName(v, n, "var");
            i += 1;
        }
        ref c.setL1(v, syms);
        return;
    }
    c.nSym[v] = declareLocal(ref c, name, t, isVar, v);
    ref c.lintName(v, name, "var");
    checkTempView(ref c, x, t, name, v);
    if ccall.sliceElem(c, t) >= 0 {
        let sl = slicedList(c, x, 0);
        if sl >= 0 {
            trackSlice(ref c, c.nSym[v], sl);
            noMoveRoot(ref c, sl);
        }
    }
    // remembered for cexpr.escapeCheck: returning this local returns the
    // lambda, or what holds one (a task spawned with it, a value a call or
    // literal built around it, another local holding one, or a block, if,
    // ternary or match that gives one)
    let lx = cnarrow.unparen(c, x);
    if lamLinkable(c, lx) { stateSet(ref c, "cexpr:lamvar{c.nSym[v]}", lx + 1); }
}

// lamLinkable: e is an expression whose value can carry a lambda into the
// local it is stored in (the lambda itself, a task spawned with it, what a
// call or literal builds around it, another local, or a block, if, ternary
// or match that gives one).
fn lamLinkable(view checker.Checker c, int e) : bool {
    if e < 0 { return false; }
    let k = c.tr.kind[e];
    k == ast.N_LAMBDA || k == ast.N_SPAWN || k == ast.N_CALL || k == ast.N_STRUCTLIT || k == ast.N_LISTLIT || k == ast.N_REPEATLIT || k == ast.N_TUPLE ||
        k == ast.N_NAME || k == ast.N_BLOCK || k == ast.N_IF || k == ast.N_TERNARY || k == ast.N_MATCH
}

// addLamLink records that local s may also hold the value of e, stored
// after its declaration (s = e, ref s.push(e)), for cexpr.escapeCheck and
// storeCheck, which follow every value a local may hold (#215). Only
// values whose type can hold a function are recorded.
fn addLamLink(ref checker.Checker c, int s, int e0) {
    if s < 0 || c.syKind[s] != checker.S_VAR || c.cur < 0 || c.syCtx[s] != c.cur { return; }
    let e = cnarrow.unparen(c, e0);
    if !lamLinkable(c, e) || (c.tr.kind[e] != ast.N_SPAWN && !cexpr.holdsFunc(ref c, c.tyOf(e), 0)) { return; }
    let n = stateGet(c, "cexpr:lamvarN{s}");
    stateSet(ref c, "cexpr:lamvar{s}:{n}", e + 1);
    stateSet(ref c, "cexpr:lamvarN{s}", n + 1);
}

// lamLinks lists the expressions local s may hold a value of: its
// initializer, then what was stored into it later.
fn lamLinks(view checker.Checker c, int s) : List<int> {
    var r = List<int>();
    let l = stateGet(c, "cexpr:lamvar{s}");
    if l > 0 { ref r.push(l - 1); }
    let n = stateGet(c, "cexpr:lamvarN{s}");
    var i = 0;
    while i < n {
        ref r.push(stateGet(c, "cexpr:lamvar{s}:{i}") - 1);
        i += 1;
    }
    r
}

// defaultType turns literal types into concrete defaults (e may be -1).
fn defaultType(ref checker.Checker c, int e, int t) : int {
    if t == types.K_UINT {
        if e >= 0 {
            // a decimal literal above int's maximum would wrap (hex, octal
            // and binary ones are bit patterns, and may)
            let big = bigDecimalLit(c, e, 0);
            if big >= 0 {
                ref c.errf(big, "{c.tr.s2.get(big)} does not fit in int; give it a type, such as u64({c.tr.s2.get(big)})");
            }
            cexpr.setLitType(ref c, e, types.K_I64);
        }
        return types.K_I64;
    }
    if t == types.K_UFLOAT {
        if e >= 0 { cexpr.setLitType(ref c, e, types.K_F32); }
        return types.K_F32;
    }
    t
}

// bigDecimalLit finds a decimal integer literal above int's maximum in
// untyped constant expression e (through parentheses, operators and
// untyped constants), or returns -1. -9223372036854775808 fits.
fn bigDecimalLit(view checker.Checker c, int e, int depth) : int {
    if e < 0 || depth > 16 { return -1; }
    let k = c.tr.kind[e];
    if k == ast.N_INT {
        let t = c.tr.s2.get(e);
        if c.tr.a[e] >= 0 || t.startsWith("0x") || t.startsWith("0X") || t.startsWith("0b") || t.startsWith("0o") { return -1; }
        return e;
    }
    if k == ast.N_PAREN { return bigDecimalLit(c, c.tr.a[e], depth + 1); }
    if k == ast.N_UNARY {
        let x = c.tr.b[e];
        if c.tr.a[e] == lexer.P_MINUS && x >= 0 && c.tr.kind[x] == ast.N_INT && c.tr.a[x] == -9223372036854775807 - 1 { return -1; }
        return bigDecimalLit(c, x, depth + 1);
    }
    if k == ast.N_BINARY || k == ast.N_TERNARY {
        let l = bigDecimalLit(c, c.tr.b[e], depth + 1);
        if l >= 0 { return l; }
        return bigDecimalLit(c, c.tr.c[e], depth + 1);
    }
    if k == ast.N_NAME {
        let s = c.nSym[e];
        if s >= 0 && c.syKind[s] == checker.S_CONST && c.syUntyped[s] && c.syConstDecl[s] >= 0 {
            return bigDecimalLit(c, c.tr.b[c.syConstDecl[s]], depth + 1);
        }
    }
    -1
}

// assignBaseOp is the operator of a compound assignment (+ for +=).
fn assignBaseOp(int op) : int {
    if op >= lexer.P_PLUSEQ && op <= lexer.P_CARETEQ { return op - lexer.P_PLUSEQ + lexer.P_PLUS; }
    if op == lexer.P_SHLEQ { return lexer.P_SHL; }
    if op == parser.OP_SHREQ { return parser.OP_SHR; }
    op
}

fn checkAssign(ref checker.Checker c, int v) {
    let op = c.tr.a[v];
    let l = c.tr.b[v];
    let r = c.tr.c[v];
    // s = ... gives a tracked slice a new view: not a use of the old one
    var ls = -1;
    let lx = cnarrow.unparen(c, l);
    if op == lexer.P_ASSIGN && lx >= 0 && c.tr.kind[lx] == ast.N_NAME && c.slices.len() > 0 {
        ls = c.lookupIn(c.curScope(), c.tr.s[lx]);
        if ls >= 0 && c.sySlice[ls] >= 0 { stateSet(ref c, "cstmt:sliceStale{ls}", 0); } else { ls = -1; }
    }
    let lt = cexpr.check(ref c, l, -1);
    let id = cnarrow.unparen(c, l);
    if id >= 0 && c.tr.kind[id] == ast.N_NAME && op == lexer.P_ASSIGN && c.nSym[id] >= 0 && c.syNarrowOf[c.nSym[id]] >= 0 {
        let root = c.syNarrowOf[c.nSym[id]];
        cnarrow.assignNarrowed(ref c, v, id);
        checkIterChange(ref c, l, v, true);
        cexpr.storeCheck(ref c, r, root, v, c.syType[root]);
        addLamLink(ref c, root, r);
        if ls >= 0 {
            c.sySlice[ls] = slicedList(c, r, 0);
            noMoveRoot(ref c, c.sySlice[ls]);
        }
        return;
    }
    requireMutable(ref c, l, v);
    checkIterChange(ref c, l, v, true);
    if op == lexer.P_ASSIGN {
        cexpr.check(ref c, r, lt);
        cexpr.coerce(ref c, r, lt, false);
        cexpr.storeCheck(ref c, r, rootSym(c, l), v, lt);
        addLamLink(ref c, pathRoot(c, l), r);
        if ls >= 0 {
            c.sySlice[ls] = slicedList(c, r, 0);
            noMoveRoot(ref c, c.sySlice[ls]);
        }
        return;
    }
    let bop = assignBaseOp(op);
    let rt = cexpr.check(ref c, r, arithWant(ref c, lt, bop));
    let res = cexpr.binaryResult(ref c, bop, l, r, lt, rt, v, -1);
    // into a ranged type, a result in its base type is checked on the way
    // in, as any value entering it is (hp += dmg)
    let rangedIn = kindOfT(c, lt) == types.T_RANGED && res == c.ty.underRanged(lt);
    if res >= 0 && !rangedIn && !cexpr.assignable(ref c, res, lt) && res != types.K_NEVER {
        ref c.errf(v, "{c.typeStr(lt)} {checker.opStr(bop)} {c.typeStr(rt)} produces {c.typeStr(res)}, which cannot be stored in {c.typeStr(lt)}");
    }
}

fn arithWant(ref checker.Checker c, int lt, int op) : int {
    if c.ty.isVec(lt) && (op == lexer.P_STAR || op == lexer.P_SLASH) { return -1; }
    if kindOfT(c, lt) == types.T_RANGED { return c.ty.elem[lt]; }
    lt
}

// rootSym finds the variable at the root of a place expression (-1 for none).
// noteOwnedParam notes that the body needs its own copy of local s0 when
// s0 is a by-value parameter: it changes it (or a part of it), passes it
// by ref, or hands the whole value on. The parameter then gets no
// "consider `view`" advice (checker.finishChecks).
fn noteOwnedParam(ref checker.Checker c, int s0) {
    var s = s0;
    while s >= 0 && c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    if s < 0 || c.syKind[s] != checker.S_VAR || !c.syIsParam[s] || c.syIsSelf[s] || c.syMode[s] != ast.M_VALUE { return; }
    if c.syPos[s] >= 0 { ref c.cwOwned.put(c.syPos[s], 1); }
}

// noteOwnedUse is noteOwnedParam for expression e when it names a local
// whole (x, (x)): the value is moved or copied into the place it goes.
fn noteOwnedUse(ref checker.Checker c, int e) {
    if e < 0 || c.cwViewArg { return; }
    let x = cnarrow.unparen(c, e);
    if x < 0 || c.tr.kind[x] != ast.N_NAME { return; }
    noteOwnedParam(ref c, c.nSym[x]);
}

fn rootSym(view checker.Checker c, int e) : int {
    if e < 0 { return -1; }
    let k = c.tr.kind[e];
    if k == ast.N_NAME || k == ast.N_SELF { return c.nSym[e]; }
    if k == ast.N_FIELD || k == ast.N_INDEX || k == ast.N_PAREN || k == ast.N_UNWRAP { return rootSym(c, c.tr.a[e]); }
    -1
}

// ---------------------------------------------------------------- place paths
//
// A place path is a variable followed by field and index steps (s.f,
// xs[i].f). Two paths overlap when one is a prefix of the other: changing
// the shorter one can free or move the storage the longer one is in.

// pathRoot is the variable a place path starts at (narrowed variables
// mapped to the variable they narrow), or -1 when e is not a place path.
// x! is the storage x holds (the value inside a T?, or the object its
// handle points to), so it is no step: w.q!.items is the path w.q.items.
fn pathRoot(view checker.Checker c, int e) : int {
    if e < 0 { return -1; }
    let k = c.tr.kind[e];
    var s = -1;
    if k == ast.N_NAME || k == ast.N_SELF {
        s = c.nSym[e];
    } else if k == ast.N_FIELD || k == ast.N_PAREN || k == ast.N_UNWRAP {
        s = pathRoot(c, c.tr.a[e]);
    } else if k == ast.N_INDEX && c.nStr.get(e) != "ptr" {
        s = pathRoot(c, c.tr.a[e]);
    }
    while s >= 0 && c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    s
}

// pathSteps lists the field and index nodes of a place path, root first.
fn pathSteps(view checker.Checker c, int e0) : List<int> {
    var r = List<int>();
    var e = e0;
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_FIELD || k == ast.N_INDEX {
            ref r.push(e);
        } else if k != ast.N_PAREN && k != ast.N_UNWRAP {
            break;
        }
        e = c.tr.a[e];
    }
    ref r.reverse();
    r
}

// stepsMayMatch: the same field, or indexes that may be equal (only two
// different integer literals are known to differ).
fn stepsMayMatch(view checker.Checker c, int a, int b) : bool {
    let k = c.tr.kind[a];
    if k != c.tr.kind[b] { return false; }
    if k == ast.N_FIELD { return c.tr.s[a] == c.tr.s[b]; }
    if indexCount(c, a) == 1 && indexCount(c, b) == 1 {
        let ia = cnarrow.unparen(c, indexAt(c, a, 0));
        let ib = cnarrow.unparen(c, indexAt(c, b, 0));
        if c.tr.kind[ia] == ast.N_INT && c.tr.kind[ib] == ast.N_INT && c.tr.a[ia] != c.tr.a[ib] { return false; }
    }
    true
}

// pathCovers reports whether place outer is inner or holds it (outer's
// path is a prefix of inner's).
fn pathCovers(view checker.Checker c, int outer, int inner) : bool {
    let r = pathRoot(c, outer);
    if r < 0 || r != pathRoot(c, inner) { return false; }
    let so = pathSteps(c, outer);
    let si = pathSteps(c, inner);
    if so.len() > si.len() { return false; }
    var i = 0;
    while i < so.len() {
        if !stepsMayMatch(c, so[i], si[i]) { return false; }
        i += 1;
    }
    true
}

// pathName spells a place path for diagnostics (xs[...].f).
fn pathName(view checker.Checker c, int e) : str {
    let k = c.tr.kind[e];
    if k == ast.N_NAME { return c.tr.s[e]; }
    if k == ast.N_SELF { return "self"; }
    if k == ast.N_PAREN { return pathName(c, c.tr.a[e]); }
    if k == ast.N_UNWRAP { return "{pathName(c, c.tr.a[e])}!"; }
    if k == ast.N_FIELD { return "{pathName(c, c.tr.a[e])}.{c.tr.s[e]}"; }
    if k == ast.N_INDEX { return "{pathName(c, c.tr.a[e])}[...]"; }
    "value"
}

// checkIterChange reports changing place e inside a for loop over e or
// over something e holds: the loop keeps the address of the collection's
// elements, which growing, shrinking or replacing it frees. Assigning e
// is checked whenever e holds the iterable (xs, s when looping over
// s.items); calling a ref method on e or passing it by ref (whole, true)
// only when e is the iterable or a collection it is an element of (xs
// when looping over xs[i]), since what a method of a struct that holds
// the iterable changes is not seen here.
fn checkIterChange(ref checker.Checker c, int e, int p, bool whole) {
    if c.slices.len() > 0 { sliceChange(ref c, e, p, whole); }
    let x = iterChangeHit(c, e, whole);
    if x < 0 { return; }
    let en = pathName(c, e);
    let xn = pathName(c, x);
    let over = if en == xn { "it" } else { xn };
    ref c.errf(p, "cannot change {en} inside a for loop over {over}: the loop holds its elements, which the change may free (collect the changes and apply them after the loop, or loop over a copy)");
}

// iterChangeHit is the iterable of an enclosing for loop that changing
// place e may free (see checkIterChange), or -1.
fn iterChangeHit(view checker.Checker c, int e, bool whole) : int {
    var i = c.iterating.len() - 1;
    while i >= 0 {
        let x = c.iterating[i];
        i -= 1;
        if !pathCovers(c, e, x) { continue; }
        if !whole {
            let ne = pathSteps(c, e).len();
            let sx = pathSteps(c, x);
            if ne < sx.len() && c.tr.kind[sx[ne]] != ast.N_INDEX { continue; }
        }
        return x;
    }
    -1
}

// checkIterChangeByRef is checkIterChange for place e passed by ref to
// call (slot -1: e is the receiver of a ref method). When e holds the
// iterable of an enclosing loop through a field (c when looping over
// c.ty.sFields[i]), the call is checked once what the callee may change
// through that parameter is known (#224).
fn checkIterChangeByRef(ref checker.Checker c, int e, int call, int slot, int p) {
    checkIterChange(ref c, e, p, false);
    var i = c.iterating.len() - 1;
    while i >= 0 {
        let x = c.iterating[i];
        i -= 1;
        if !pathCovers(c, e, x) { continue; }
        let ne = pathSteps(c, e).len();
        let sx = pathSteps(c, x);
        if ne < sx.len() && c.tr.kind[sx[ne]] != ast.N_INDEX {
            let en = pathName(c, e);
            let xn = pathName(c, x);
            notePending(ref c, call, slot, relPath(c, x, ne), en, "cannot pass {en} by ref inside a for loop over {xn}@W@: the loop holds its elements, which the change may free (collect the changes and apply them after the loop, or loop over a copy)");
            return;
        }
    }
}

// checkIterChangeByHandle is checkIterChangeByRef for a Shared<T> handle
// e passed by value to call (slot -1: the receiver of a ref method called
// through it) inside a for loop over a place in the object it points to
// (for x in h.l { wipe(h); }): checked once what the callee may change
// through the handle is known (#443).
fn checkIterChangeByHandle(ref checker.Checker c, int e, int call, int slot) {
    var i = c.iterating.len() - 1;
    while i >= 0 {
        let x = c.iterating[i];
        i -= 1;
        if !pathCovers(c, e, x) { continue; }
        let ne = pathSteps(c, e).len();
        if ne >= pathSteps(c, x).len() { continue; }
        let en = pathName(c, e);
        let xn = pathName(c, x);
        notePending(ref c, call, slot, relPath(c, x, ne), en, "cannot pass {en} inside a for loop over {xn}@W@: the loop holds its elements, which the change may free (collect the changes and apply them after the loop, or loop over a copy)");
        return;
    }
}

// checkHandleArgs handles the Shared<T> handles a call passes by value
// (places, once the callee instance is known): passing one on is noted as
// a change through it when it is a handle parameter of the function being
// checked, and the call is checked inside a for loop over a place in the
// object (checkIterChangeByHandle) and against the call's view arguments
// (checkViewHandleAliases).
fn checkHandleArgs(ref checker.Checker c, int call) {
    let slots = c.l1(call);
    let modes = c.l2(call);
    var handles = List<int>();
    var i = 0;
    while i < slots.len() && i < modes.len() {
        let a = slots[i];
        if a >= 0 && modes[i] == ast.M_VALUE && isSharedType(c, c.tyOf(a)) && pathRoot(c, a) >= 0 {
            ref handles.push(a);
            noteChange(ref c, a, call, i);
            if c.iterating.len() > 0 { checkIterChangeByHandle(ref c, a, call, i); }
        }
        i += 1;
    }
    if handles.len() > 0 { checkViewHandleAliases(ref c, call, ccall.viewPlaces(c, call), handles); }
}

// handlePass reports whether slot of call passes a Shared<T> handle by
// value: a callee that is not followed (std, extern, virtual) is taken to
// change nothing through it, as a std function is generic over T.
fn handlePass(view checker.Checker c, int call, int slot) : bool {
    if call < 0 || slot < 0 { return false; }
    let slots = c.l1(call);
    let modes = c.l2(call);
    slot < slots.len() && slot < modes.len() && modes[slot] == ast.M_VALUE && slots[slot] >= 0 && isSharedType(c, c.tyOf(slots[slot]))
}

// checkViewHandleAliases is checkViewRefAliases for Shared<T> handles a
// call gets by value (f(h.l[0], h)): through its copy of the handle the
// callee can change the object the view reads (#443).
fn checkViewHandleAliases(ref checker.Checker c, int call, view List<int> views, view List<int> handles) {
    if views.len() == 0 || handles.len() == 0 { return; }
    for v in views {
        for h in handles {
            if !pathCovers(c, h, v) { continue; }
            let hn = pathName(c, h);
            let vn = pathName(c, v);
            notePending(ref c, call, slotOf(c, call, h), relPath(c, v, pathSteps(c, h).len()), hn, "{vn} is passed by view and {hn} by value to one call@W@: through its copy of the handle the callee could free or move what the view reads (pass a copy of {vn})");
        }
    }
}

// ---------------------------------------------------------------- ref parameter changes
//
// While checking a function outside std, each change of a place reached
// through one of its ref parameters (or ref self) is noted, as a path of
// fields and [] relative to the parameter: changed in place (assigned,
// moved out of, iterated by ref, passed to a callee not followed) or
// passed by ref to a call. After every body is checked, checkRefChanges
// resolves the calls checkViewRefAliases and checkIterChangeByRef noted,
// following each through what its callee (and what that passes the
// parameter on to) changes.
// Calls to std, extern and virtual methods and through function values
// are taken to change all of what they are given.

const RW_DEPTH = 6;

// relPath spells place e's path after its first skip steps: field names
// and [] for an index, joined by '.', at most RW_DEPTH steps (a longer
// path is cut to its prefix, which covers it).
fn relPath(view checker.Checker c, int e, int skip) : str {
    let steps = pathSteps(c, e);
    var sb = StrBuf.new();
    var i = skip;
    var n = 0;
    while i < steps.len() && n < RW_DEPTH {
        if n > 0 { ref sb.write("."); }
        let st = steps[i];
        if c.tr.kind[st] == ast.N_FIELD { ref sb.write(c.tr.s[st]); } else { ref sb.write("[]"); }
        i += 1;
        n += 1;
    }
    sb.str()
}

// pathPrefix: changing place w frees or moves place v (both relative to
// one parameter): w is v or holds it.
fn pathPrefix(view str w, view str v) : bool {
    if w.len() == 0 || w == v { return true; }
    v.len() > w.len() && v.startsWith(w) && v.byteAt(w.len()) == 46
}

// isSharedType reports whether t is std's Shared<T>.
fn isSharedType(view checker.Checker c, int t) : bool {
    if t < 0 || c.ty.kind[t] != types.T_STRUCT || c.ty.ll[t] != 1 { return false; }
    let si = c.ty.info[t];
    let d = c.ty.sDecl[si];
    let m = c.ty.sMod[si];
    d >= 0 && m >= 0 && c.mIsStd[m] && c.tr.s[d] == "Shared"
}

// handleParam reports whether r is a parameter holding a Shared<T> handle
// by value: what it points to is the caller's object, changed through it
// as through a ref parameter (#443).
fn handleParam(view checker.Checker c, int r) : bool {
    r >= 0 && c.syIsParam[r] && c.syMode[r] == ast.M_VALUE && isSharedType(c, c.syType[r])
}

// refParamIndex is the index of ref parameter r of instance fi (or of a
// by-value Shared<T> parameter, see handleParam), -1 for ref self, or -2
// when r is not one.
fn refParamIndex(view checker.Checker c, int fi, int r) : int {
    if r < 0 || fi < 0 || !c.syIsParam[r] || (c.syMode[r] != ast.M_REF && !handleParam(c, r)) { return -2; }
    if c.fiSelfSym[fi] == r { return -1; }
    var i = 0;
    for s in c.fiParams[fi] {
        if s == r { return i; }
        i += 1;
    }
    -2
}

fn slotOf(view checker.Checker c, int call, int a) : int {
    var i = 0;
    for x in c.l1(call) {
        if x == a { return i; }
        i += 1;
    }
    -1
}

fn noting(view checker.Checker c) : bool { c.mod >= 0 && !c.mIsStd[c.mod] }

// noteChange notes that the function being checked changes place e, in
// place (call -1) or by passing it by ref to call in slot (-1: as the
// receiver), when e is reached through one of its ref parameters.
fn noteChange(ref checker.Checker c, int e, int call, int slot) {
    if c.checkingFi < 0 || !noting(c) { return; }
    let r = pathRoot(c, e);
    let k = refParamIndex(c, c.checkingFi, r);
    if k == -2 { return; }
    // assigning a handle parameter itself changes no object
    if call < 0 && c.syMode[r] == ast.M_VALUE && pathSteps(c, e).len() == 0 { return; }
    ref c.rwFi.push(c.checkingFi);
    ref c.rwParam.push(k);
    ref c.rwNode.push(e);
    ref c.rwCall.push(call);
    ref c.rwSlot.push(slot);
}

fn notePending(ref checker.Checker c, int call, int slot, str path, str base, str msg) {
    if !noting(c) { return; }
    ref c.pvBase.push(base);
    ref c.pvCall.push(call);
    ref c.pvSlot.push(slot);
    ref c.pvPath.push(path);
    ref c.pvMsg.push(msg);
}

// refCallee is the function instance a call runs whose changes are
// followed, or -1.
fn refCallee(view checker.Checker c, int call) : int {
    if call < 0 { return -1; }
    let k = c.nKind[call];
    if k != checker.CK_FUNC && k != checker.CK_METHOD { return -1; }
    if k == checker.CK_METHOD && c.nRef3.get(call) >= 0 { return -1; } // virtual
    let gi = c.nInst[call];
    if gi < 0 || !c.fiChecked[gi] { return -1; }
    let fd = c.fiDecl[gi];
    let m = c.modOf(fd);
    if m < 0 || c.mIsStd[m] || c.tr.b[fd] < 0 || c.tr.f[fd] & ast.FN_EXTERNC != 0 { return -1; }
    gi
}

// RefIndex answers, for the noted calls, whether a function may change a
// place through one of its ref parameters: the notes grouped by function
// and parameter (key fi * 4096 + parameter + 1), their paths spelled when
// first needed, and the questions already answered no.
struct RefIndex {
    util.IntMap bySrc;
    List<List<int>> notes;
    List<str> path;
    List<bool> spelled;
    util.StrMap no;
}

fn rwKey(int fi, int k) : int { fi * 4096 + k + 1 }

fn notePath(view checker.Checker c, ref RefIndex ix, int i) : str {
    if !ix.spelled[i] {
        ix.path[i] = relPath(c, c.rwNode[i], 0);
        ix.spelled[i] = true;
    }
    ix.path[i]
}

// mayChange reports whether the function and parameter of key may change
// place p (relative to the parameter) or what holds it, and sets wit to
// the place it changes, relative to p's frame. visited holds the
// questions on the way (a cycle answers no there; another path may say
// yes).
fn mayChange(view checker.Checker c, ref RefIndex ix, int key, str p, ref util.StrMap visited, ref List<str> asked, ref str wit) : bool {
    let q = "{key}|{p}";
    if visited.has(q) || ix.no.has(q) { return false; }
    ref visited.put(q, 1);
    ref asked.push(q);
    let li = ix.bySrc.get(key);
    if li < 0 { return false; }
    let ns = ix.notes[li].clone();
    for i in ns {
        let e = notePath(c, ref ix, i);
        if !pathPrefix(e, p) { continue; }
        let gi = refCallee(c, c.rwCall[i]);
        if gi < 0 {
            if handlePass(c, c.rwCall[i], c.rwSlot[i]) { continue; }
            wit = e;
            return true;
        }
        let rest = if e.len() == 0 { p } else if e.len() == p.len() { "" } else { p.sub(e.len() + 1, p.len()) };
        var w = "";
        if mayChange(c, ref ix, rwKey(gi, c.rwSlot[i]), rest, ref visited, ref asked, ref w) {
            wit = if e.len() == 0 { w } else if w.len() == 0 { e } else { "{e}.{w}" };
            return true;
        }
    }
    false
}

// checkRefChanges resolves the noted calls (see above), then drops the
// notes.
fn checkRefChanges(ref checker.Checker c) {
    if c.pvCall.len() > 0 || c.shViewAt.len() > 0 {
        var ix = RefIndex { bySrc: util.IntMap.new(), notes: List<List<int>>(), path: List<str>(), spelled: List<bool>(), no: util.StrMap.new() };
        var i = 0;
        while i < c.rwFi.len() {
            let key = rwKey(c.rwFi[i], c.rwParam[i]);
            var li = ix.bySrc.get(key);
            if li < 0 {
                li = ix.notes.len();
                ref ix.notes.push(List<int>());
                ref ix.bySrc.put(key, li);
            }
            ref ix.notes[li].push(i);
            ref ix.path.push("");
            ref ix.spelled.push(false);
            i += 1;
        }
        i = 0;
        while i < c.pvCall.len() {
            let call = c.pvCall[i];
            let gi = refCallee(c, call);
            if gi < 0 {
                if !handlePass(c, call, c.pvSlot[i]) { ref c.errf(call, c.pvMsg[i].replace("@W@", "")); }
            } else {
                var visited = util.StrMap.new();
                var asked = List<str>();
                var w = "";
                if mayChange(c, ref ix, rwKey(gi, c.pvSlot[i]), c.pvPath[i], ref visited, ref asked, ref w) {
                    let what = if w.len() == 0 { c.pvBase[i] } else { "{c.pvBase[i]}.{w}" };
                    ref c.errf(call, c.pvMsg[i].replace("@W@", ", and {c.tr.s[c.fiDecl[gi]]} can change {what.replace(".[]", "[...]")}"));
                } else {
                    // every question asked on the way was answered no
                    for q in asked { ref ix.no.put(q, 1); }
                }
            }
            i += 1;
        }        checkSharedViews(ref c, ref ix);
    }
    c.rwFi = List<int>();
    c.rwParam = List<int>();
    c.rwNode = List<int>();
    c.rwCall = List<int>();
    c.rwSlot = List<int>();
    c.pvCall = List<int>();
    c.pvSlot = List<int>();
    c.pvPath = List<str>();
    c.pvMsg = List<str>();
    c.pvBase = List<str>();
}

// checkLambdaCallChanges handles calling, or passing to a call, a local
// function value e that holds a lambda declared elsewhere: what the
// lambda changes was checked where its body is, not here, so the places
// it changes are checked as if changed at p: inside a for loop over one
// of them (#217), or while a slice of one is in use.
fn checkLambdaCallChanges(ref checker.Checker c, int e, int p) {
    if (c.iterating.len() == 0 && c.slices.len() == 0) || e < 0 { return; }
    let x = cnarrow.unparen(c, e);
    if x < 0 { return; }
    let xk = c.tr.kind[x];
    // a function value read from a field or element of a local (h.cb(),
    // fs[i]()) may be any lambda stored anywhere in that local (#223)
    let s = if xk == ast.N_NAME { c.nSym[x] } else if xk == ast.N_FIELD || xk == ast.N_INDEX { pathRoot(c, x) } else { -1 };
    if s < 0 || c.syKind[s] != checker.S_VAR { return; }
    let fname = if xk == ast.N_NAME { c.syName[s] } else { pathName(c, x) };
    var places = List<int>();
    var wholes = List<bool>();
    lambdaChanges(ref c, s, ref places, ref wholes, 0);
    var i = 0;
    while i < places.len() {
        let pl = places[i];
        let whole = wholes[i];
        i += 1;
        if c.slices.len() > 0 { sliceChange(ref c, pl, p, whole); }
        let it = iterChangeHit(c, pl, whole);
        if it >= 0 {
            ref c.errf(p, "cannot call {fname} inside a for loop over {pathName(c, it)}: it holds a lambda that changes {pathName(c, pl)}, which the change may free (collect the changes and apply them after the loop, or loop over a copy)");
            return;
        }
    }
}

// lambdaChanges adds the places the lambdas local s may hold can change:
// assignment targets (whole), ref arguments and ref method receivers, and
// what other local lambdas they call change.
fn lambdaChanges(ref checker.Checker c, int s0, ref List<int> places, ref List<bool> wholes, int depth) {
    var s = s0;
    while s >= 0 && c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    if s < 0 || depth > 8 || stateGet(c, "cexpr:lamseen{s}") != 0 { return; }
    stateSet(ref c, "cexpr:lamseen{s}", 1);
    for l in lamLinks(c, s) {
        let lx0 = cnarrow.unparen(c, l);
        if lx0 < 0 { continue; }
        if c.tr.kind[lx0] == ast.N_NAME {
            let t = c.nSym[lx0];
            if t >= 0 && c.syKind[t] == checker.S_VAR { lambdaChanges(ref c, t, ref places, ref wholes, depth + 1); }
            continue;
        }
        // a literal, call, block or branch that holds lambdas (H { cb: () =>
        // ... }, a lambda pushed into a list): every lambda in it, and every
        // local it names that holds one (#223)
        var lams = List<int>();
        if c.tr.kind[lx0] == ast.N_LAMBDA {
            ref lams.push(lx0);
        } else {
            for v in cnarrow.inspectAST(c, lx0) {
                let vk = c.tr.kind[v];
                if vk == ast.N_LAMBDA {
                    ref lams.push(v);
                } else if vk == ast.N_NAME {
                    let t = c.nSym[v];
                    if t >= 0 && t != s && c.syKind[t] == checker.S_VAR && lamLinks(c, t).len() > 0 { lambdaChanges(ref c, t, ref places, ref wholes, depth + 1); }
                }
            }
        }
        for lx in lams {
            for v in cnarrow.inspectAST(c, c.tr.a[lx]) {
                let k = c.tr.kind[v];
                if k == ast.N_ASSIGN {
                    let t = c.tr.b[v];
                    if isPlaceExpr(c, t) {
                        ref places.push(t);
                        ref wholes.push(true);
                    }
                } else if k == ast.N_CALL {
                    var i = 0;
                    while i < c.tr.count(v) {
                        let a = c.tr.kid(v, i);
                        i += 1;
                        if cnarrow.callArgRef(c, a) {
                            let ax = cnarrow.callArgX(c, a);
                            if isPlaceExpr(c, ax) {
                                ref places.push(ax);
                                ref wholes.push(false);
                            }
                        }
                    }
                    let m = c.tr.a[v];
                    if m >= 0 && c.tr.kind[m] == ast.N_FIELD && c.tr.f[v] & 1 != 0 && isPlaceExpr(c, c.tr.a[m]) {
                        ref places.push(c.tr.a[m]);
                        ref wholes.push(false);
                    }
                    if m >= 0 && c.tr.kind[m] == ast.N_NAME {
                        let t = c.nSym[m];
                        if t >= 0 && c.syKind[t] == checker.S_VAR { lambdaChanges(ref c, t, ref places, ref wholes, depth + 1); }
                    }
                }
            }
        }
    }
    stateSet(ref c, "cexpr:lamseen{s}", 0);
}

// ---------------------------------------------------------------- slices of lists
//
// A Slice is a pointer and a count into elements owned elsewhere. A local
// bound to a view of a List place (let s = xs.asSlice(), xs.sub(a, b),
// xs[a..b], or another such slice) points into the list's buffer, which
// growing, shrinking or replacing the list frees. Using the slice after
// such a change, changing the list in a loop that uses the slice, and
// returning a slice of a local list are errors. The same holds for a
// MutSlice (xs.asMutSlice()), the writable kind, which is only taken from
// a list that may itself be changed; a Slice is read-only.

// slicedList finds the List place that slice expression e views, or -1.
fn slicedList(view checker.Checker c, int e0, int depth) : int {
    let e = cnarrow.unparen(c, e0);
    if e < 0 || depth > 8 { return -1; }
    let k = c.tr.kind[e];
    if k == ast.N_NAME {
        let s = c.nSym[e];
        if s >= 0 && s < c.sySlice.len() && c.syKind[s] == checker.S_VAR { return c.sySlice[s]; }
        return -1;
    }
    var recv = -1;
    if k == ast.N_CALL {
        let f = c.tr.a[e];
        if f >= 0 && c.tr.kind[f] == ast.N_FIELD { recv = c.tr.a[f]; }
    } else if k == ast.N_INDEX {
        recv = c.tr.a[e];
    }
    if recv < 0 || ccall.sliceElem(c, c.tyOf(e)) < 0 { return -1; }
    let rt = c.tyOf(recv);
    if cexpr.isListT(c, rt) {
        if pathRoot(c, recv) >= 0 { return cnarrow.unparen(c, recv); }
        return -1;
    }
    if ccall.sliceElem(c, rt) >= 0 { return slicedList(c, recv, depth + 1); }
    -1
}

// viewedTemp finds a temporary that the value of e (a slice, or a struct
// a call built around a view of an argument) points into: the result of
// a call, freed at the end of the statement, given as the receiver of a
// method or to a view parameter. -1 when there is none.
// let xs = json.parse(text)!.get("a")!.items(); views the value get
// returned, which is gone before xs is first read (#325).
fn viewedTemp(view checker.Checker c, int e0, int depth) : int {
    let e = cnarrow.unparen(c, e0);
    if e < 0 || depth > 8 { return -1; }
    let k = c.tr.kind[e];
    if k == ast.N_INDEX {
        let recv = c.tr.a[e];
        if ccall.sliceElem(c, c.tyOf(e)) < 0 { return -1; }
        return viewedArg(c, recv, depth);
    }
    if k != ast.N_CALL { return -1; }
    // a method's receiver counts for a slice result only (a struct
    // result, like expect's or get's, is a copy out of it)
    var recv = -1;
    if c.nRecv.get(e) >= 0 {
        recv = c.nRecv.get(e);
    } else {
        let f = c.tr.a[e];
        if f >= 0 && c.tr.kind[f] == ast.N_FIELD && c.nKind[e] == checker.CK_METHOD { recv = c.tr.a[f]; }
    }
    if recv >= 0 && ccall.sliceElem(c, c.tyOf(e)) >= 0 && !c.typeStr(c.tyOf(recv)).startsWith("Result<") {
        let r = viewedArg(c, recv, depth);
        if r >= 0 { return r; }
    }
    let slots = c.l1(e);
    let modes = c.l2(e);
    var i = 0;
    while i < slots.len() && i < modes.len() {
        let a = slots[i];
        if a >= 0 && modes[i] == ast.M_VIEW {
            let r = viewedArg(c, a, depth);
            if r >= 0 { return r; }
        }
        i += 1;
    }
    -1
}

// viewedArg is viewedTemp's step into a receiver or view argument a: a
// slice is followed to what it views, a call result is the temporary.
fn viewedArg(view checker.Checker c, int a0, int depth) : int {
    var a = cnarrow.unparen(c, a0);
    while a >= 0 && (c.tr.kind[a] == ast.N_UNWRAP || c.tr.kind[a] == ast.N_TRY) { a = cnarrow.unparen(c, c.tr.a[a]); }
    if a < 0 { return -1; }
    let t = c.tyOf(a);
    if t < 0 { return -1; }
    if ccall.sliceElem(c, t) >= 0 { return viewedTemp(c, a, depth + 1); }
    if c.tr.kind[a] != ast.N_CALL || !ownsMemory(c, t) { return -1; }
    a
}

// ownsMemory reports whether a value of type t owns heap memory a view of
// it could point into: a list, map, string, or a struct or enum (not a
// Shared handle, whose object may outlive this copy, nor a pointer).
fn ownsMemory(view checker.Checker c, int t0) : bool {
    var t = t0;
    if t >= 0 && c.ty.isNullable(t) { t = c.ty.elem[t]; }
    if t < 0 { return false; }
    if t == types.K_STR { return true; }
    if cexpr.isListT(c, t) { return true; }
    let k = c.ty.kind[t];
    if k == types.T_ENUM { return true; }
    if k != types.T_STRUCT { return false; }
    let n = c.typeStr(t);
    !(n.startsWith("Shared<") || n.startsWith("Weak<"))
}

// holdsView reports whether a value of type t can point into another
// value: a slice, or a struct with a slice or raw pointer field
// (ssh.Reader.over(view List<u8>)). A Shared or Weak handle points at
// its own counted object, never into another value (#353).
fn holdsView(ref checker.Checker c, int t) : bool {
    if t < 0 { return false; }
    if ccall.sliceElem(c, t) >= 0 { return true; }
    if c.ty.kind[t] == types.T_STRUCT {
        let n = c.typeStr(t);
        if n.startsWith("Shared<") || n.startsWith("Weak<") { return false; }
    }
    if c.ty.kind[t] != types.T_STRUCT || ownsMemory(c, t) && ccall.findMethodQuiet(ref c, t, "drop") >= 0 { return false; }
    ref c.resolveStruct(t);
    for f in c.ty.sFields[c.ty.info[t]] {
        let ft = c.ty.fType[f];
        if ft >= 0 && (c.ty.kind[ft] == types.T_PTR || ccall.sliceElem(c, ft) >= 0) { return true; }
    }
    false
}

// checkTempView reports binding name (at v) to x when x views a temporary.
fn checkTempView(ref checker.Checker c, int x, int t, str name, int v) {
    if !holdsView(ref c, t) { return; }
    let tmp = viewedTemp(c, x, 0);
    if tmp < 0 { return; }
    ref c.errf(v, "{name} would point into the value of {callName(c, tmp)}, a temporary freed at the end of this statement; keep that value in a variable first (let v = ...;) and take {name} from it");
}

// callName names call e for a message: f(...), x.m(...).
fn callName(view checker.Checker c, int e) : str {
    let f = c.tr.a[e];
    if f >= 0 && c.tr.kind[f] == ast.N_NAME { return "{c.tr.s[f]}(...)"; }
    if f >= 0 && c.tr.kind[f] == ast.N_FIELD { return "{c.tr.s[f]}(...)"; }
    "a call"
}

// fixedPlace reports why place e may not be changed, as a clause ("xs is
// a view parameter"), or "" when it may (as checkMutablePlace decides,
// without reporting). A place it cannot follow (a temporary, a pointer)
// counts as changeable.
fn fixedPlace(view checker.Checker c, int e0) : str {
    let e = cnarrow.unparen(c, e0);
    if e < 0 { return ""; }
    let k = c.tr.kind[e];
    if k == ast.N_INDEX {
        if c.nStr.get(e) == "ptr" { return ""; }
        if ccall.readSliceElem(c, c.tyOf(c.tr.a[e])) >= 0 { return "{pathName(c, c.tr.a[e])} is a read-only Slice"; }
        return fixedPlace(c, c.tr.a[e]);
    }
    if k == ast.N_FIELD {
        let mk = c.nKind[e];
        if mk == checker.MK_RCFIELD || (mk == checker.MK_CFIELD && !isPlaceExpr(c, c.tr.a[e])) { return ""; }
        if isSharedType(c, c.tyOf(c.tr.a[e])) { return ""; } // the handle's object (#776)
        return fixedPlace(c, c.tr.a[e]);
    }
    if k != ast.N_NAME && k != ast.N_SELF { return ""; }
    var s = c.nSym[e];
    if s < 0 || c.syKind[s] != checker.S_VAR { return ""; }
    if c.syNarrowOf[s] >= 0 { s = c.syNarrowOf[s]; }
    if c.syMutable[s] { return ""; }
    let n = c.syName[s];
    if c.syBinding[s] { return "{n} is a read-only match or loop binding"; }
    if c.syIsSelf[s] { return "the method takes `{types.modePrefix(c.syMode[s])}self`"; }
    if c.syIsParam[s] && c.syMode[s] == ast.M_VIEW { return "{n} is a view parameter"; }
    if c.syIsParam[s] { return "{n} is a parameter"; }
    "{n} is a let binding"
}

// checkMutSliceSource reports xs.asMutSlice() (at call; x is xs) when xs
// may not be changed: a MutSlice writes the elements, so it is taken only
// from a list that could be written itself (a var, a ref or value
// parameter), not from a view parameter, a let binding, a loop or match
// binding or a field through view self.
fn checkMutSliceSource(ref checker.Checker c, int x, int call) {
    let why = fixedPlace(c, x);
    if why == "" { return; }
    ref c.errf(call, "cannot take a MutSlice of {pathName(c, cnarrow.unparen(c, x))}: {why}; read it through asSlice(), or change a copy (toList())");
}

// readOnlySlice reports writing (what: "assign to an element of", ...)
// through slice expression se, a Slice<T>, which is read-only.
fn readOnlySlice(ref checker.Checker c, int se, int p, str what) {
    let e = cnarrow.unparen(c, se);
    let nm = if isPlaceExpr(c, e) { pathName(c, e) } else { "a Slice" };
    ref c.errf(p, "cannot {what} {nm}: Slice<{c.typeStr(ccall.readSliceElem(c, c.tyOf(se)))}> is read-only; write through a MutSlice<T> (asMutSlice() on a list that may change)");
}

// noMoveRoot keeps the local at the root of place x (one a slice views)
// from being moved out at its last use: the slice still points into it.
fn noMoveRoot(ref checker.Checker c, int x) {
    if x < 0 { return; }
    var r = pathRoot(c, x);
    if r < 0 { return; }
    while c.syNarrowOf[r] >= 0 { r = c.syNarrowOf[r]; }
    ref c.useNoMove.put(r, 1);
}

// trackSlice remembers that local s views the elements of List place x.
fn trackSlice(ref checker.Checker c, int s, int x) {
    if s < 0 { return; }
    c.sySlice[s] = x;
    stateSet(ref c, "cstmt:sliceStale{s}", 0);
    stateSet(ref c, "cstmt:sliceDepth{s}", loopDepth(c));
    stateSet(ref c, "cstmt:sliceUse{s}", 0);
    if x >= 0 { ref c.slices.push(s); }
}

// nextSerial counts uses of tracked slices and loop starts, in order.
fn nextSerial(ref checker.Checker c) : int {
    let n = stateGet(c, "cstmt:serial") + 1;
    stateSet(ref c, "cstmt:serial", n);
    n
}

// sliceUsed checks a use (at node v) of s, a local viewing a list.
fn sliceUsed(ref checker.Checker c, int s, int v) {
    let st = stateGet(c, "cstmt:sliceStale{s}");
    if st > 0 {
        let ln = pathName(c, c.sySlice[s]);
        ref c.errf(v, "{c.syName[s]} is a slice of {ln}, which was changed after it was taken and may have freed the elements it views; take the slice again after the change, or copy it with toList()");
        stateSet(ref c, "cstmt:sliceStale{s}", 0);
    }
    stateSet(ref c, "cstmt:sliceUse{s}", nextSerial(ref c));
}

// sliceChange notes that place e is changed (at node p): the slices of
// lists e is or holds may now point into freed memory. whole is as for
// checkIterChange.
fn sliceChange(ref checker.Checker c, int e, int p, bool whole) {
    var i = 0;
    while i < c.slices.len() {
        let s = c.slices[i];
        i += 1;
        let x = c.sySlice[s];
        if x < 0 || !pathCovers(c, e, x) { continue; }
        if !whole {
            let ne = pathSteps(c, e).len();
            let sx = pathSteps(c, x);
            if ne < sx.len() && c.tr.kind[sx[ne]] != ast.N_INDEX { continue; }
        }
        stateSet(ref c, "cstmt:sliceStale{s}", p + 1);
        let d = stateGet(c, "cstmt:sliceDepth{s}");
        if loopDepth(c) > d && stateGet(c, "cstmt:sliceUse{s}") > stateGet(c, "cstmt:loop{d}:start") {
            let en = pathName(c, e);
            ref c.errf(p, "cannot change {en} in a loop that uses {c.syName[s]}, a slice of {pathName(c, x)}: the change may free the elements {c.syName[s]} views (take the slice inside the loop, or copy it with toList())");
            stateSet(ref c, "cstmt:sliceStale{s}", 0);
        }
    }
}

// sliceEscapes reports returning slice e (at node at) when it views a
// list owned by the function: a local or a parameter taken by value,
// freed when the function returns.
fn sliceEscapes(ref checker.Checker c, int e, int at) : bool {
    if ccall.sliceElem(c, c.tyOf(e)) < 0 { return false; }
    let x = slicedList(c, e, 0);
    if x < 0 { return false; }
    let r = pathRoot(c, x);
    if r < 0 || c.syKind[r] != checker.S_VAR || c.syCtx[r] != c.cur { return false; }
    if c.syBinding[r] || c.syParElem[r] || c.syReduce[r] { return false; }
    if c.syIsParam[r] && c.syMode[r] != ast.M_VALUE { return false; }
    let k = c.tr.kind[x];
    if k != ast.N_NAME && k != ast.N_FIELD && k != ast.N_INDEX { return false; }
    ref c.errf(at, "cannot return a slice of {pathName(c, x)}, which is freed when the function returns; return the list itself, or a copy with toList()");
    true
}

// checkRefAliases reports places passed by ref to one call (the receiver
// of a ref method among them) that overlap, one being the other or
// holding it (xs and xs[0], s and s.f): through one the callee could free
// or move the storage the other points into.
fn checkRefAliases(ref checker.Checker c, view List<int> places, int p) {
    var i = 0;
    while i < places.len() {
        var j = i + 1;
        while j < places.len() {
            let a = places[i];
            let b = places[j];
            if pathCovers(c, a, b) || pathCovers(c, b, a) {
                ref c.errf(p, "{pathName(c, a)} and {pathName(c, b)} overlap: one call cannot take both by ref (one could free or move the other)");
                return;
            }
            j += 1;
        }
        i += 1;
    }
}

// checkViewRefAliases notes each place passed to a view parameter that
// lies inside a place the same call takes by ref (f(xs[0], ref xs),
// ref s.wipe(s.l[0])): if the callee can change what holds the view's
// place through the ref, it could free or move the storage the view
// reads (#218). recv: refs is the receiver of a ref method.
fn checkViewRefAliases(ref checker.Checker c, int call, view List<int> views, view List<int> refs, bool recv) {
    if views.len() == 0 || refs.len() == 0 { return; }
    for v in views {
        for r in refs {
            if !pathCovers(c, r, v) { continue; }
            let slot = if recv { -1 } else { slotOf(c, call, r) };
            let vn = pathName(c, v);
            let rn = pathName(c, r);
            notePending(ref c, call, slot, relPath(c, v, pathSteps(c, r).len()), rn, "{vn} is passed by view and {rn} by ref to one call@W@: through the ref the callee could free or move what the view reads (pass a copy of {vn})");
        }
    }
}

// checkLambdaArgAliases rejects a call that passes by ref a place inside a
// variable (xs[0], h.n.data) together with a lambda that captures that
// variable and changes it: the callee can run the lambda, which may free
// or move the storage the ref points into, then write through the ref
// (#195). slots are the call's argument slots, places its ref places.
fn checkLambdaArgAliases(ref checker.Checker c, view List<int> slots, view List<int> places, int p, str mode) {
    if places.len() == 0 { return; }
    for a in slots {
        if a < 0 { continue; }
        var x = cnarrow.unparen(c, a);
        if x >= 0 && c.tr.kind[x] == ast.N_NAME {
            let s = c.nSym[x];
            let l = if s >= 0 && c.syKind[s] == checker.S_VAR { stateGet(c, "cexpr:lamvar{s}") } else { 0 };
            x = if l > 0 { cnarrow.unparen(c, l - 1) } else { -1 };
        }
        if x < 0 || c.tr.kind[x] != ast.N_LAMBDA { continue; }
        let ctx = c.nRef3.get(x);
        if ctx < 0 { continue; }
        var set = util.StrMap.new();
        cnarrow.mutatedNames(c, c.tr.a[x], ref set);
        for pl in places {
            if pathSteps(c, pl).len() == 0 { continue; }
            let root = pathRoot(c, pl);
            if root < 0 || !set.has(c.syName[root]) { continue; }
            for cs in c.cxCaptures[ctx] {
                var r = cs;
                while r >= 0 && c.syNarrowOf[r] >= 0 { r = c.syNarrowOf[r]; }
                if r == root {
                    let n = c.syName[root];
                    ref c.errf(p, "{pathName(c, pl)} is passed by {mode} to a call that is also given a lambda that changes {n}: the lambda could free or move what the {mode} points into (pass a copy, or change {n} after the call)");
                    return;
                }
            }
        }
    }
}

// checkClosureArgAliases rejects calling a function value held by a local
// (g(...), h.cb(...), fs[i](...)) with places by ref or view (mode) inside
// a variable that a lambda it may hold changes: the lambda could free or
// move the storage they point into before using them (#232).
fn checkClosureArgAliases(ref checker.Checker c, int call, view List<int> places, str mode) {
    if places.len() == 0 || c.nKind[call] != checker.CK_CLOSURE { return; }
    let x = cnarrow.unparen(c, c.nRef3.get(call));
    if x < 0 { return; }
    let xk = c.tr.kind[x];
    let s = if xk == ast.N_NAME { c.nSym[x] } else if xk == ast.N_FIELD || xk == ast.N_INDEX { pathRoot(c, x) } else { -1 };
    if s < 0 || c.syKind[s] != checker.S_VAR { return; }
    var changed = List<int>();
    var wholes = List<bool>();
    lambdaChanges(ref c, s, ref changed, ref wholes, 0);
    for a in places {
        let na = pathSteps(c, a).len();
        if na == 0 { continue; }
        for pl in changed {
            if pathCovers(c, pl, a) && pathSteps(c, pl).len() < na {
                let fname = if xk == ast.N_NAME { c.syName[s] } else { pathName(c, x) };
                ref c.errf(call, "{pathName(c, a)} is passed by {mode} to {fname}, which holds a lambda that changes {pathName(c, pl)}: the lambda could free or move what the {mode} points into (pass a copy, or change {pathName(c, pl)} after the call)");
                return;
            }
        }
    }
}

// safeMember finds a ?. member access on the way to a place (x?.f, x?.f.g)
fn safeMember(view checker.Checker c, int e0) : int {
    var e = e0;
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_PAREN {
            e = c.tr.a[e];
        } else if k == ast.N_FIELD {
            if cnarrow.memberSafe(c, e) { return e; }
            e = c.tr.a[e];
        } else if k == ast.N_INDEX {
            e = c.tr.a[e];
        } else {
            return -1;
        }
    }
    -1
}

fn isPlaceExpr(view checker.Checker c, int e) : bool {
    if e < 0 { return false; }
    let k = c.tr.kind[e];
    if k == ast.N_NAME { return c.nSym[e] >= 0 && c.syKind[c.nSym[e]] == checker.S_VAR; }
    if k == ast.N_SELF { return true; }
    if k == ast.N_FIELD {
        if cnarrow.memberSafe(c, e) {
            return false; // x?.f is a value, null when x is: nothing to write to
        }
        let mk = c.nKind[e];
        if mk == checker.MK_FIELD || mk == checker.MK_TUPLEFIELD || mk == checker.MK_SWIZZLE || mk == checker.MK_RCFIELD || mk == checker.MK_CFIELD {
            if mk == checker.MK_RCFIELD { return true; }
            if mk == checker.MK_SWIZZLE && c.tr.s[e].len() != 1 { return false; }
            return isPlaceExpr(c, c.tr.a[e]) || mk == checker.MK_RCFIELD;
        }
        return false;
    }
    if k == ast.N_INDEX {
        let bi = c.nStr.get(e);
        return bi == "ptr" || bi == "array" || c.nInst[e] >= 0 || bi == "slice";
    }
    if k == ast.N_UNARY { return c.tr.a[e] == lexer.P_STAR; }
    if k == ast.N_UNWRAP {
        // x! of a nullable place is the storage x holds: the value inside
        // the T?, checked against null where it is used (#774). A result's
        // value is taken out of it, so r! is a value.
        let t = c.tyOf(c.tr.a[e]);
        return t >= 0 && c.ty.isNullable(t) && isPlaceExpr(c, c.tr.a[e]);
    }
    false
}

// requireMutable checks that e is an assignable place and records
// parallel-for write rules.
fn requireMutable(ref checker.Checker c, int e, int p) {
    let m = safeMember(c, e);
    if m >= 0 {
        let x = cexpr.exprName(c, c.tr.a[m]);
        ref c.errf(p, "cannot assign through ?.: check {x} against null first (if {x} != null \{ {x}.{c.tr.s[m]} = ... \})");
        return;
    }
    if !isPlaceExpr(c, e) {
        ref c.errf(p, "cannot assign to this expression");
        return;
    }
    checkMutablePlace(ref c, e, p, "assign to");
    noteChange(ref c, e, -1, -1);
}

fn checkMutablePlace(ref checker.Checker c, int e, int p, str what) {
    let k = c.tr.kind[e];
    if k == ast.N_PAREN || k == ast.N_UNWRAP {
        checkMutablePlace(ref c, c.tr.a[e], p, what);
        return;
    }
    if k == ast.N_UNARY { // *ptr
        if c.unsafeN == 0 { ref c.errf(p, "dereferencing a raw pointer requires unsafe"); }
        return;
    }
    if k == ast.N_INDEX {
        if c.nStr.get(e) == "ptr" {
            if c.unsafeN == 0 { ref c.errf(p, "indexing a raw pointer requires unsafe"); }
            return;
        }
        let approved = checkParWrite(ref c, e, p);
        let saved = stateGet(c, "cstmt:parApproved");
        if approved { stateSet(ref c, "cstmt:parApproved", 1); }
        // a Slice is read-only; a MutSlice is a view handle: writing
        // elements needs a mutable binding, as for any other indexed place
        if ccall.readSliceElem(c, c.tyOf(c.tr.a[e])) >= 0 {
            readOnlySlice(ref c, c.tr.a[e], p, "{what} an element of");
        } else {
            checkMutablePlace(ref c, c.tr.a[e], p, what);
        }
        if approved { stateSet(ref c, "cstmt:parApproved", saved); }
        return;
    }
    if k == ast.N_FIELD {
        if c.nKind[e] == checker.MK_RCFIELD {
            checkParWrite(ref c, e, p);
            return;
        }
        if c.nKind[e] == checker.MK_CFIELD && !isPlaceExpr(c, c.tr.a[e]) { return; }
        // a field of a Shared<T>'s object: the handle is what a let
        // binding or a view fixes, not the object it points to, which a
        // ref method call could already change (#776)
        if isSharedType(c, c.tyOf(c.tr.a[e])) {
            checkParWrite(ref c, e, p);
            return;
        }
        checkMutablePlace(ref c, c.tr.a[e], p, what);
        return;
    }
    var s = rootSym(c, e);
    if s < 0 {
        ref c.errf(p, "cannot {what} this expression");
        return;
    }
    if c.syNarrowOf[s] >= 0 {
        // writes through a narrowed variable keep it non-null; whole-value
        // replacements are checked by the callers (assignNarrowed,
        // narrowedWhole)
        s = c.syNarrowOf[s];
    }
    if c.syBinding[s] && !c.syMutable[s] {
        ref c.errf(p, "cannot {what} {c.syName[s]}: match and loop bindings are read-only (use `for x in ref xs`)");
        return;
    }
    noteOwnedParam(ref c, s);
    if !c.syMutable[s] {
        if c.syIsSelf[s] {
            ref c.errf(p, "cannot {what} self: the method takes `{types.modePrefix(c.syMode[s])}self`; declare it `ref self`");
        } else if c.syIsParam[s] && c.syMode[s] == ast.M_VIEW {
            ref c.errf(p, "cannot {what} {c.syName[s]}: it is a view parameter");
        } else {
            ref c.errf(p, "cannot {what} {c.syName[s]}: it is a let binding (use var)");
        }
        return;
    }
    checkParWrite(ref c, e, p);
}

// indexCount and indexAt walk an N_INDEX's indices (Index.Idx).
// an N_INDEX lists all its indices (b is the first one too)
fn indexCount(view checker.Checker c, int ix) : int { c.tr.count(ix) }

fn indexAt(view checker.Checker c, int ix, int i) : int { c.tr.kid(ix, i) }

// checkParWrite enforces that a parallel-for body writes only to its own
// element. It reports whether e is an approved per-element write.
fn checkParWrite(ref checker.Checker c, int e, int p) : bool {
    let ctx = c.cur;
    if ctx < 0 || parApproved(c) { return false; }
    var par = -1;
    var k = ctx;
    while k >= 0 {
        if c.cxKind[k] == checker.CX_PAR {
            par = k;
            break;
        }
        if c.cxKind[k] == checker.CX_FN { break; }
        k = c.cxParent[k];
    }
    if par < 0 { return false; }
    let s = rootSym(c, e);
    if s < 0 { return false; }
    var root = s;
    while c.syNarrowOf[root] >= 0 { root = c.syNarrowOf[root]; }
    // symbols defined inside the parallel body are fine
    if ctxWithin(ref c, c.syCtx[root], par) { return false; }
    // captured: allowed only as base[loopvars...]
    if c.tr.kind[e] == ast.N_INDEX {
        let x = c.tr.a[e];
        let fv = c.cxPar[par];
        let ni = indexCount(c, e);
        if c.tr.kind[x] == ast.N_NAME && c.nSym[x] == s && ni == iterCount(c, fv) {
            var okIdx = true;
            var i = 0;
            while i < ni {
                let ie = indexAt(c, e, i);
                if c.tr.kind[ie] != ast.N_NAME || c.nSym[ie] < 0 || c.nSym[ie] != c.nSym[iterNode(c, fv, i)] { okIdx = false; }
                i += 1;
            }
            if okIdx { return true; }
        }
    }
    ref c.errf(p, "parallel for: iterations may only write to their own element; {c.syName[s]} is shared (use reduce, Atomic<T>, Mutex<T> or Chan<T>)");
    false
}

fn ctxWithin(ref checker.Checker c, int k0, int anc) : bool {
    var k = k0;
    while k >= 0 {
        if k == anc { return true; }
        k = c.cxParent[k];
    }
    false
}

fn checkReturn(ref checker.Checker c, int v) {
    if inDefer(c) > 0 { ref c.errf(v, "return is not allowed inside defer"); }
    if c.cxKind[c.cur] == checker.CX_PAR {
        ref c.errf(v, "return is not allowed in a parallel for body (use continue)");
        return;
    }
    let ret = c.cxRet[c.cur];
    let x = c.tr.a[v];
    if c.cxKind[c.cur] == checker.CX_LAMBDA && ret < 0 {
        // inferred lambda return type
        if x < 0 {
            c.cxRet[c.cur] = types.K_VOID;
            return;
        }
        let t = defaultType(ref c, x, cexpr.check(ref c, x, -1));
        c.cxRet[c.cur] = t;
        return;
    }
    if x < 0 {
        if ret == types.K_VOID { return; }
        if isResultT(c, ret) && c.ty.resultOk(ret) == types.K_VOID { return; }
        ref c.errf(v, "missing return value of type {c.typeStr(ret)}");
        return;
    }
    cexpr.check(ref c, x, ret);
    if ret == types.K_VOID {
        // A function without a return type returns nothing: `return v;`
        // there is an error, unless v is itself void (`return f();` for
        // a void f) or never returns. (A body's tail expression is
        // different: its value is discarded, as for a statement.)
        let et = c.nT[x];
        if et >= 0 && et != types.K_VOID && et != types.K_NEVER {
            let what = if c.cxKind[c.cur] == checker.CX_LAMBDA { "lambda" } else { "function" };
            ref c.errf(x, "cannot return a value of type {c.typeStr(et)} from a {what} with no return type");
            return;
        }
    }
    cexpr.coerceReturn(ref c, x, ret);
}

// coerceReturn forwards to cexpr.coerceReturn (Go's lives in
// check_expr.go); it stays only while checker.checkBody calls it here.
fn coerceReturn(ref checker.Checker c, int e, int ret) { cexpr.coerceReturn(ref c, e, ret); }

// ---------------------------------------------------------------- for loops
//
// Go's ForStmt.Iters: the first iterator is the for node itself (its name
// in s, its value in a for N_FORIN or the range a..b for N_FORRANGE, its
// Sym in nSym); the others are the N_FORITER nodes of its list.

fn iterCount(view checker.Checker c, int v) : int { 1 + c.tr.count(v) }

// iterNode is the node that holds iterator i's name and Sym.
fn iterNode(view checker.Checker c, int v, int i) : int { if i == 0 { v } else { c.tr.kid(v, i - 1) } }

fn iterName(view checker.Checker c, int v, int i) : str { c.tr.s[iterNode(c, v, i)] }

fn forBody(view checker.Checker c, int v) : int { if c.tr.kind[v] == ast.N_FORRANGE { c.tr.c[v] } else { c.tr.b[v] } }

// iterX is iterator i's iterable (ForIter.X). A range loop's first
// iterable gets an N_RANGE node over its bounds (Go's RangeExpr, at the
// range operator: the parser keeps its position in e, negated).
fn iterX(ref checker.Checker c, int v, int i) : int {
    if i > 0 { return c.tr.a[c.tr.kid(v, i - 1)]; }
    if c.tr.kind[v] == ast.N_FORIN { return c.tr.a[v]; }
    let lo = c.tr.a[v];
    var rp = c.tr.pos[lo];
    if c.tr.e.get(v) < -1 { rp = -c.tr.e.get(v) - 2; }
    let r = ref c.tr.node(ast.N_RANGE, rp);
    c.tr.a[r] = lo;
    c.tr.b[r] = c.tr.b[v];
    c.tr.c[r] = c.tr.d.get(v);
    ref c.grow();
    r
}

fn checkFor(ref checker.Checker c, int v) {
    let saveScope = c.scope;
    var par = -1;
    let outerCur = c.cur;
    let fl = c.tr.f[v];
    let parallel = fl & ast.FOR_PARALLEL != 0;
    let isRef = fl & ast.FOR_REF != 0;
    let isAwait = fl & ast.FOR_AWAIT != 0;
    let nIters = iterCount(c, v);
    if parallel {
        if nIters > 2 { ref c.errf(v, "parallel for supports at most two dimensions"); }
        if isAwait { ref c.errf(v, "parallel for cannot be combined with await"); }
        var i = 0;
        while i < c.tr.count2(v) {
            let o = c.tr.kid2(v, i);
            i += 1;
            if c.tr.kind[o] != ast.N_FIELDINIT { continue; }
            let name = c.tr.s[o];
            if name == "chunk" {
                // ForStmt.Chunk is the option's value
                cexpr.check(ref c, c.tr.a[o], types.K_I64);
                cexpr.coerce(ref c, c.tr.a[o], types.K_I64, false);
            } else if name == "tile" {
                var w = 0;
                var h = 0;
                let x = c.tr.a[o];
                if x >= 0 && c.tr.kind[x] == ast.N_STR {
                    w = scanTileW(c.tr.s[x]);
                    h = scanTileH(c.tr.s[x]);
                }
                if w <= 0 || h <= 0 { ref c.errf(o, "tile must look like 16x16"); }
                // ForStmt.TileW, TileH: on the tile option node
                c.nRef[o] = w;
                ref c.nRef2.set(o, h);
            } else {
                ref c.errf(o, "unknown parallel option {name} (chunk, tile)");
            }
        }
    }
    // iterables are evaluated in the enclosing context
    var i = 0;
    while i < nIters {
        let x = iterX(ref c, v, i);
        var t = cexpr.check(ref c, x, -1);
        t = defaultType(ref c, x, t);
        classifyIter(ref c, v, x, t, i);
        i += 1;
    }
    i = 0;
    while i < c.tr.count2(v) {
        let r = c.tr.kid2(v, i);
        i += 1;
        if c.tr.kind[r] != ast.N_REDUCE { continue; }
        var t = cexpr.check(ref c, c.tr.b[r], -1);
        t = defaultType(ref c, c.tr.b[r], t);
        if !parallel { ref c.errf(v, "reduce is only valid on parallel for"); }
        let op = c.tr.s2.get(r);
        if op == "+" || op == "*" {
            if !isNumericT(c, t) && !c.ty.isVec(t) { ref c.errf(v, "reduce ({op}) needs a numeric value"); }
        } else if op == "min" || op == "max" {
            if !isNumericT(c, t) { ref c.errf(v, "reduce ({op}) needs a numeric value"); }
        } else if op == "&&" || op == "||" {
            if t != types.K_BOOL { ref c.errf(v, "reduce ({op}) needs bool"); }
        } else if op == "&" || op == "|" || op == "^" {
            if !isIntT(c, t) { ref c.errf(v, "reduce ({op}) needs an integer"); }
        } else {
            ref c.errf(v, "unknown reduce operator {op}");
        }
        // outer result var, declared after the loop
        let rs = ref c.newSym(c.tr.s[r], checker.S_VAR, t);
        c.syMutable[rs] = true;
        c.nSym[r] = rs;
    }
    pushScope(ref c);
    if parallel {
        par = ref c.newCtx(checker.CX_PAR, c.cur, types.K_VOID);
        c.cxPar[par] = v;
        c.cxUnsafe[par] = c.cxUnsafe[c.cur];
        ref c.nRef3.set(v, par);
        c.cur = par;
        ref c.parFors.push(v);
    }
    i = 0;
    while i < nIters {
        let name = iterName(c, v, i);
        let s = ref c.newSym(name, checker.S_VAR, iterElem(c, v, i));
        c.syPos[s] = v;
        let how = c.nKind[v];
        if how == HOW_RANGE {
            c.syMutable[s] = false;
        } else if how == HOW_ITER {
            c.syMutable[s] = false;
        } else {
            c.syBinding[s] = true;
            c.syMutable[s] = isRef;
            if parallel && isRef { c.syParElem[s] = true; }
        }
        c.nSym[iterNode(c, v, i)] = s;
        if name != "_" { ref c.scopePut(c.scope, name, s); }
        i += 1;
    }
    let index = c.tr.s2.get(v);
    if index != "" {
        // for i, x in xs  or  for k, v in pairs
        let elem = c.nRef[v];
        if kindOfT(c, elem) == types.T_TUPLE && c.ty.ll[elem] == 2 && c.nKind[v] == HOW_ITER {
            c.nKind[v] = HOW_ITER2;
            let ks = ref c.newSym(index, checker.S_VAR, c.ty.listAt(elem, 0));
            let vs = ref c.newSym(iterName(c, v, 0), checker.S_VAR, c.ty.listAt(elem, 1));
            ref c.nSym2.set(v, ks);
            c.nSym[v] = vs;
            ref c.scopePut(c.scope, index, ks);
            ref c.scopePut(c.scope, iterName(c, v, 0), vs);
        } else {
            if c.nKind[v] == HOW_RANGE || c.nKind[v] == HOW_ITER { ref c.errf(v, "for i, x needs an indexable collection"); }
            let is = ref c.newSym(index, checker.S_VAR, types.K_I64);
            ref c.nSym2.set(v, is);
            ref c.scopePut(c.scope, index, is);
        }
    }
    i = 0;
    while i < c.tr.count2(v) {
        let r = c.tr.kid2(v, i);
        i += 1;
        if c.tr.kind[r] != ast.N_REDUCE { continue; }
        let rs = c.nSym[r];
        let inner = ref c.newSym(c.tr.s[r], checker.S_VAR, c.syType[rs]);
        c.syMutable[inner] = true;
        c.syReduce[inner] = true;
        ref c.scopePut(c.scope, c.tr.s[r], inner);
        c.syBinding[rs] = false;
        c.syUsed[rs] = true;
        // reduceInner: the per-job accumulator, in nSym2 of the N_REDUCE
        ref c.nSym2.set(r, inner);
    }
    pushLoop(ref c, parallel);
    c.cxLoops[c.cur] += 1;
    let nIterating = c.iterating.len();
    if holdsElems(c, v) {
        ref c.iterating.push(c.tr.a[v]);
        noteSharedView(ref c, v, c.tr.a[v]);
    }
    let body = forBody(c, v);
    checkBlock(ref c, body, types.K_VOID, false);
    discardTail(ref c, body);
    ref c.iterating.truncate(nIterating);
    c.cxLoops[c.cur] -= 1;
    popLoop(ref c);
    c.cur = outerCur;
    c.scope = saveScope;
    // reduce results are visible after the loop
    i = 0;
    while i < c.tr.count2(v) {
        let r = c.tr.kid2(v, i);
        i += 1;
        if c.tr.kind[r] != ast.N_REDUCE { continue; }
        let rs = c.nSym[r];
        c.syCtx[rs] = c.cur;
        ref c.scopePut(c.scope, c.tr.s[r], rs);
    }
}

// holdsElems reports whether for loop v keeps pointers into a collection
// that is a place (xs, s.items): it indexes it with slot() or walks it
// with an iterator from iter(). Ranges, fixed arrays (their storage never
// moves) and iterators advanced in place or copied hold nothing of it.
fn holdsElems(view checker.Checker c, int v) : bool {
    if c.tr.kind[v] != ast.N_FORIN || pathRoot(c, c.tr.a[v]) < 0 { return false; }
    let how = c.nKind[v];
    if how == HOW_INDEX { return true; }
    if how == HOW_ITER || how == HOW_ITER2 {
        let fns = c.l3(v);
        return fns.len() > 1 && fns[1] >= 0;
    }
    false
}

fn scanTileW(view str s) : int {
    let w = scanIntAt(s, 0);
    if scanIntEnd(s, 0) == 0 { return 0; }
    w
}

fn scanTileH(view str s) : int {
    let n = scanIntEnd(s, 0);
    if n == 0 { return 0; }
    if n >= s.len() || s.byteAt(n) != 120 { return 0; }
    if scanIntEnd(s, n + 1) == 0 { return 0; }
    scanIntAt(s, n + 1)
}

// scanIntAt reads a decimal integer (with an optional sign) at i, as %d.
fn scanIntAt(view str s, int i0) : int {
    var i = i0;
    var neg = false;
    if i < s.len() && (s.byteAt(i) == 45 || s.byteAt(i) == 43) {
        neg = s.byteAt(i) == 45;
        i += 1;
    }
    var v = 0;
    while i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 {
        v = v * 10 + int(s.byteAt(i)) - 48;
        i += 1;
    }
    if neg { -v } else { v }
}

// scanIntEnd is where the integer scanIntAt reads ends (0 when there is none).
fn scanIntEnd(view str s, int i0) : int {
    var i = i0;
    if i < s.len() && (s.byteAt(i) == 45 || s.byteAt(i) == 43) { i += 1; }
    let start = i;
    while i < s.len() && s.byteAt(i) >= 48 && s.byteAt(i) <= 57 { i += 1; }
    if i == start { return 0; }
    i
}

fn iterElem(view checker.Checker c, int v, int i) : int {
    if i == 0 { return c.nRef[v]; }
    c.nRef2.get(v)
}

// setIter records how iterator i iterates (the classifyIter closure set).
fn setIter(ref checker.Checker c, int v, int x, int i, int how, int elem) {
    if i == 0 {
        c.nKind[v] = how;
        c.nRef[v] = elem;
    } else {
        if how != HOW_RANGE || c.nKind[v] != HOW_RANGE { ref c.errf(x, "multi-dimensional parallel for needs ranges"); }
        ref c.nRef2.set(v, elem);
    }
}

// setNextIter records ForStmt.Next and, when setIterFn, ForStmt.IterFn
// (l3 holds [Next, IterFn]).
fn setNextIter(ref checker.Checker c, int v, int next, int iterFn, bool setIterFn) {
    var fns = List<int>();
    ref fns.push(next);
    var old = -1;
    if c.lCount(v, 2) == 2 { old = c.pool[c.lStart(v, 2) + 1]; }
    ref fns.push(if setIterFn { iterFn } else { old });
    ref c.setL3(v, fns);
}

// classifyIter decides how iterator i (its iterable x, of type t) is
// iterated. Go passes the ForIter; the port passes its X.
fn classifyIter(ref checker.Checker c, int v, int x, int t, int i) {
    let isRef = c.tr.f[v] & ast.FOR_REF != 0;
    let parallel = c.tr.f[v] & ast.FOR_PARALLEL != 0;
    if c.tr.kind[x] == ast.N_RANGE {
        let re = if kindOfT(c, t) == types.T_RANGE { c.ty.elem[t] } else { t };
        setIter(ref c, v, x, i, HOW_RANGE, re);
        if isRef { ref c.errf(x, "cannot iterate a range by ref"); }
        return;
    }
    // (for await x in stream: iterator protocol)
    if kindOfT(c, t) == types.T_ARRAY {
        setIter(ref c, v, x, i, HOW_ARRAY, c.ty.elem[t]);
        if isRef { requireMutable(ref c, x, x); }
        return;
    }
    // index protocol: len + slot
    let lenF = ccall.findMethodQuiet(ref c, t, "len");
    let slotF = ccall.findIndexSlot(ref c, t);
    if lenF >= 0 && slotF >= 0 {
        let r = c.fiRet[slotF];
        if kindOfT(c, r) == types.T_PTR {
            c.nInst[v] = lenF;
            ref c.nInst2.set(v, slotF);
            setIter(ref c, v, x, i, HOW_INDEX, c.ty.elem[r]);
            if isRef {
                if ccall.readSliceElem(c, t) >= 0 {
                    readOnlySlice(ref c, x, x, "iterate by ref over");
                } else {
                    checkMutablePlace(ref c, x, x, "iterate by ref over");
                }
                noteChange(ref c, x, -1, -1);
            }
            return;
        }
    }
    let nextF = ccall.findMethodQuiet(ref c, t, "next");
    if nextF >= 0 {
        let r = c.fiRet[nextF];
        if isNullableT(c, r) && c.tr.c[c.fiDecl[nextF]] == ast.M_REF {
            setNextIter(ref c, v, nextF, -1, false);
            setIter(ref c, v, x, i, HOW_ITER, c.ty.elem[r]);
            // for x in it over a var (or ref parameter) advances that
            // iterator, so what it records while running is seen after the
            // loop, and an iterator with a drop but no clone can be looped over
            let ix = cnarrow.unparen(c, x);
            if i == 0 && ix >= 0 && c.tr.kind[ix] == ast.N_NAME && c.nSym[ix] >= 0 {
                let s = c.nSym[ix];
                if c.syKind[s] == checker.S_VAR && c.syMutable[s] && c.syNarrowOf[s] < 0 && !c.syBinding[s] {
                    ref c.setFlag(v, checker.NF_INPLACE);
                }
            }
            if parallel { ref c.errf(x, "parallel for needs a range or an indexable collection, not an iterator"); }
            if isRef { ref c.errf(x, "cannot iterate an iterator by ref"); }
            return;
        }
    }
    // iterate via .iter()
    let iterF = ccall.findMethodQuiet(ref c, t, "iter");
    if iterF >= 0 && c.fiPTypes[iterF].len() == 0 {
        let nextF2 = ccall.findMethodQuiet(ref c, c.fiRet[iterF], "next");
        if nextF2 >= 0 {
            let r = c.fiRet[nextF2];
            if isNullableT(c, r) {
                setNextIter(ref c, v, nextF2, iterF, true);
                setIter(ref c, v, x, i, HOW_ITER, c.ty.elem[r]);
                return;
            }
        }
    }
    if kindOfT(c, t) == types.T_RANGE {
        // ranges are not values: only a range written in the loop iterates
        ref c.errf(x, "a range can only be iterated where it is written: for i in lo..hi");
    } else {
        ref c.errf(x, "cannot iterate over {c.typeStr(t)} (needs a range, an array, len()+slot(), or next())");
    }
    setIter(ref c, v, x, i, HOW_RANGE, types.K_I64);
}

// ---------------------------------------------------------------- if / match

fn checkIf(ref checker.Checker c, int e, int want) : int {
    let cond = c.tr.a[e];
    let thenB = c.tr.b[e];
    let els = c.tr.c[e];
    cexpr.check(ref c, cond, types.K_BOOL);
    cexpr.coerce(ref c, cond, types.K_BOOL, false);
    let saveScope = c.scope;
    pushScope(ref c);
    let syms = nullChecks(ref c, cond, true);
    for s in syms { narrow(ref c, s); }
    var region = List<int>();
    ref region.push(thenB);
    cnarrow.narrowPaths(ref c, cond, true, region);
    if els < 0 {
        checkBlock(ref c, thenB, -1, false);
        discardTail(ref c, thenB);
        c.scope = saveScope;
        ref c.setTy(e, types.K_VOID);
        return types.K_VOID;
    }
    let tt1 = checkBlock(ref c, thenB, want, false);
    c.scope = saveScope;
    pushScope(ref c);
    let syms2 = nullChecks(ref c, cond, false);
    for s in syms2 { narrow(ref c, s); }
    var region2 = List<int>();
    ref region2.push(els);
    cnarrow.narrowPaths(ref c, cond, false, region2);
    var tt2 = -1;
    if c.tr.kind[els] == ast.N_BLOCK {
        tt2 = checkBlock(ref c, els, want, false);
    } else if c.tr.kind[els] == ast.N_IF {
        tt2 = checkIf(ref c, els, want);
    }
    c.scope = saveScope;
    var es = List<int>();
    ref es.push(blockValue(c, thenB));
    ref es.push(elseValue(c, els));
    var ts = List<int>();
    ref ts.push(tt1);
    ref ts.push(tt2);
    let t = joinTypes(ref c, es, ts, want, e);
    ref c.setTy(e, t);
    t
}

fn blockValue(view checker.Checker c, int b) : int {
    if c.tr.a[b] >= 0 { return c.tr.a[b]; }
    b
}

fn elseValue(view checker.Checker c, int e) : int {
    if c.tr.kind[e] == ast.N_BLOCK { return blockValue(c, e); }
    e
}

// joinTypes computes the type of a multi-branch expression.
fn joinTypes(ref checker.Checker c, view List<int> es, view List<int> ts, int want, int p) : int {
    if want >= 0 && want != types.K_VOID {
        let isRes = isResultT(c, want);
        var i = 0;
        while i < ts.len() {
            if ts[i] != types.K_NEVER { cexpr.coerce(ref c, es[i], want, isRes); }
            i += 1;
        }
        return want;
    }
    var res = -1;
    for t in ts {
        if t == types.K_NEVER { continue; }
        if t == types.K_UINT || t == types.K_UFLOAT || t == types.K_NULL { continue; }
        res = t;
        break;
    }
    if res < 0 {
        for t in ts {
            if t != types.K_NEVER {
                if t == types.K_NULL { continue; }
                res = defaultType(ref c, -1, t);
                break;
            }
        }
    }
    if res < 0 {
        var allNever = true;
        for t in ts {
            if t != types.K_NEVER { allNever = false; }
        }
        if allNever { return types.K_NEVER; }
        ref c.errf(p, "cannot infer the type of null here");
        return types.K_VOID;
    }
    // a null branch, or a branch that is a nullable res, makes the result
    // nullable: c ? "a" : maybe() is a str? whichever branch comes first
    for t in ts {
        if c.ty.isNullable(res) { break; }
        if t == types.K_NULL {
            res = ref c.ty.mkNullable(res);
        } else if t >= 0 && c.ty.isNullable(t) && c.ty.elem[t] == res {
            res = t;
        }
    }
    var i = 0;
    while i < ts.len() {
        let t = ts[i];
        if t != types.K_NEVER && t != res { cexpr.coerce(ref c, es[i], res, false); }
        i += 1;
    }
    res
}

fn checkMatch(ref checker.Checker c, int e, int want) : int {
    let x = c.tr.a[e];
    var st = cexpr.check(ref c, x, -1);
    st = defaultType(ref c, x, st);
    var ts = List<int>();
    var es = List<int>();
    var covered = util.IntMap.new();
    var catchAll = false;
    var nullCovered = false;
    var trueC = false;
    var falseC = false;
    let saveScope = c.scope;
    let nArms = c.tr.count(e);
    var ai = 0;
    while ai < nArms {
        let arm = c.tr.kid(e, ai);
        ai += 1;
        c.scope = saveScope;
        pushScope(ref c);
        var armCatch = false;
        let guard = c.tr.e.get(arm);
        let np = c.tr.count(arm);
        var pi = 0;
        while pi < np {
            let pt = c.tr.kid(arm, pi);
            pi += 1;
            if np > 1 {
                if c.tr.kind[pt] == ast.N_PNAME && c.tr.count(pt) > 0 { ref c.errf(pt, "alternative patterns cannot bind names"); }
            }
            let ca = checkPattern(ref c, pt, st);
            let vidx = c.out1;
            let isNull = c.outOk;
            let bv = c.out2;
            if ca { armCatch = true; }
            if guard < 0 {
                if vidx >= 0 { ref covered.put(vidx, 1); }
                if isNull { nullCovered = true; }
                if bv == 1 {
                    trueC = true;
                } else if bv == 0 {
                    falseC = true;
                }
            }
        }
        if guard >= 0 {
            cexpr.check(ref c, guard, types.K_BOOL);
            cexpr.coerce(ref c, guard, types.K_BOOL, false);
        } else if armCatch {
            if catchAll { ref c.warnf(arm, "unreachable match arm"); }
            catchAll = true;
        }
        let body = c.tr.a[arm];
        var t = cexpr.check(ref c, body, want);
        if c.tr.kind[body] == ast.N_BLOCK && c.tr.a[body] < 0 && t != types.K_NEVER { t = types.K_VOID; }
        ref ts.push(t);
        ref es.push(body);
    }
    c.scope = saveScope;
    // exhaustiveness
    if !catchAll {
        let sk = kindOfT(c, st);
        if sk == types.T_ENUM {
            ref c.resolveEnum(st);
            var missing = List<str>();
            for v in c.ty.enumVariants(st) {
                if covered.get(c.ty.vIndex[v]) < 0 { ref missing.push(c.ty.vName[v]); }
            }
            if missing.len() > 0 {
                ref c.errf(e, "match on {c.typeStr(st)} is not exhaustive: missing [{checker.joinStrs(missing, " ")}] (add the arms or `_ =>`)");
            }
        } else if sk == types.T_NULLABLE {
            if !nullCovered || covered.get(1) < 0 {
                ref c.errf(e, "match on {c.typeStr(st)} is not exhaustive: cover null and the value (or use _)");
            }
        } else {
            if st == types.K_BOOL {
                if !(trueC && falseC) { ref c.errf(e, "match on bool is not exhaustive"); }
            } else {
                ref c.errf(e, "match on {c.typeStr(st)} is not exhaustive: add a `_ =>` arm");
            }
        }
    }
    if nArms == 0 {
        ref c.setTy(e, types.K_NEVER);
        return types.K_NEVER;
    }
    // statement-like match (all void) or value
    var allVoid = true;
    for t in ts {
        if t != types.K_VOID && t != types.K_NEVER { allVoid = false; }
    }
    if allVoid && (want < 0 || want == types.K_VOID) {
        var allNever = true;
        for t in ts {
            if t != types.K_NEVER { allNever = false; }
        }
        if allNever {
            ref c.setTy(e, types.K_NEVER);
            return types.K_NEVER;
        }
        ref c.setTy(e, types.K_VOID);
        return types.K_VOID;
    }
    let t = joinTypes(ref c, es, ts, want, e);
    ref c.setTy(e, t);
    t
}

// patResult returns checkPattern's results: catchAll, and in c.out1 the
// variant index (or -1), in c.outOk isNull, in c.out2 the bool value
// (-1, 0 or 1).
fn patResult(ref checker.Checker c, bool catchAll, int vidx, bool isNull, int bv) : bool {
    c.out1 = vidx;
    c.outOk = isNull;
    c.out2 = bv;
    catchAll
}

// patLitExpr is the literal expression of a PLit (Go's PLit.X): the
// N_PLIT's float literal, or a new N_INT, N_CHAR, N_BOOL or N_STR node for
// the value an N_PINT or N_PSTR holds.
fn patLitExpr(ref checker.Checker c, int p) : int {
    let k = c.tr.kind[p];
    if k == ast.N_PLIT { return c.tr.a[p]; }
    if k == ast.N_PINT && c.tr.e.get(p) >= 0 { return c.tr.e.get(p); }
    var x = -1;
    if k == ast.N_PSTR {
        x = ref c.tr.node(ast.N_STR, c.tr.pos[p]);
        c.tr.s[x] = c.tr.s[p];
    } else if c.tr.b[p] == 1 {
        x = ref c.tr.node(ast.N_BOOL, c.tr.pos[p]);
        c.tr.a[x] = c.tr.a[p];
    } else if c.tr.f[p] == 1 {
        x = ref c.tr.node(ast.N_CHAR, c.tr.pos[p]);
        c.tr.a[x] = c.tr.a[p];
    } else {
        x = intNode(ref c, c.tr.pos[p], c.tr.a[p]);
    }
    ref c.grow();
    x
}

// intNode makes an integer literal node for value v at pos; a negative
// value is a negated literal, as Go parses it.
fn intNode(ref checker.Checker c, int pos, int v) : int {
    let n = ref c.tr.node(ast.N_INT, pos);
    if v < 0 && v != -9223372036854775807 - 1 {
        c.tr.a[n] = -v;
        ref c.tr.s2.set(n, "{-v}");
        let u = ref c.tr.node(ast.N_UNARY, pos);
        c.tr.a[u] = lexer.P_MINUS;
        c.tr.b[u] = n;
        return u;
    }
    c.tr.a[n] = v;
    ref c.tr.s2.set(n, "{v}");
    n
}

// patBoundExpr is a new N_INT or N_CHAR node for a range pattern bound
// (Go's PRange.Lo / Hi).
fn patBoundExpr(ref checker.Checker c, int p, int v) : int {
    var x = -1;
    if c.tr.f[p] == 1 {
        x = ref c.tr.node(ast.N_CHAR, c.tr.pos[p]);
        c.tr.a[x] = v;
    } else {
        x = intNode(ref c, c.tr.pos[p], v);
    }
    ref c.grow();
    x
}

// pvQual and pvName split an N_PNAME's Qual.Name.
fn pvQual(view checker.Checker c, int p) : str {
    if c.tr.s2.get(p) != "" { return c.tr.s2.get(p); }
    let dot = util.lastByte(c.tr.s[p], 46);
    if dot < 0 { "" } else { c.tr.s[p].sub(0, dot) }
}

fn pvName(view checker.Checker c, int p) : str {
    let s = c.tr.s[p];
    if c.tr.s2.get(p) != "" { return s; }
    let dot = util.lastByte(s, 46);
    if dot < 0 { s } else { s.sub(dot + 1, s.len()) }
}

// checkPattern returns catchAll and leaves the variant index or -1 in
// c.out1, isNull in c.outOk and the bool value (-1/0/1) in c.out2.
fn checkPattern(ref checker.Checker c, int p, int st) : bool {
    let k = c.tr.kind[p];
    if k == ast.N_PWILD { return patResult(ref c, true, -1, false, -1); }
    if k == ast.N_PNULL {
        if !isNullableT(c, st) { ref c.errf(p, "null pattern on non-nullable type {c.typeStr(st)}"); }
        return patResult(ref c, false, 0, true, -1);
    }
    if k == ast.N_PINT || k == ast.N_PSTR || k == ast.N_PLIT {
        var lt = underRangedT(c, st);
        if kindOfT(c, st) == types.T_DISTINCT { lt = st; }
        let x = patLitExpr(ref c, p);
        c.nRef[p] = x;
        cexpr.check(ref c, x, lt);
        cexpr.coerce(ref c, x, lt, false);
        if cconst.constEval(ref c, x) < 0 { ref c.errf(p, "match patterns must be constants"); }
        if c.tr.kind[x] == ast.N_BOOL {
            if c.tr.a[x] != 0 { return patResult(ref c, false, -1, false, 1); }
            return patResult(ref c, false, -1, false, 0);
        }
        return patResult(ref c, false, -1, false, -1);
    }
    if k == ast.N_PRANGE {
        let lt = underRangedT(c, st);
        if !isIntT(c, lt) && lt != types.K_CHAR && !isFloatT(c, lt) {
            ref c.errf(p, "range patterns need a numeric or char scrutinee, not {c.typeStr(st)}");
        }
        let lo = if c.tr.d.get(p) >= 0 { c.tr.d.get(p) } else { patBoundExpr(ref c, p, c.tr.a[p]) };
        let hi = if c.tr.e.get(p) >= 0 { c.tr.e.get(p) } else { patBoundExpr(ref c, p, c.tr.b[p]) };
        c.nRef[p] = lo;
        ref c.nRef2.set(p, hi);
        cexpr.check(ref c, lo, lt);
        cexpr.coerce(ref c, lo, lt, false);
        cexpr.check(ref c, hi, lt);
        cexpr.coerce(ref c, hi, lt, false);
        return patResult(ref c, false, -1, false, -1);
    }
    if k == ast.N_PNAME {
        let qual = pvQual(c, p);
        let name = pvName(c, p);
        let hasParens = c.tr.f[p] == 1;
        let nb = c.tr.count(p);
        let sk = kindOfT(c, st);
        if sk == types.T_ENUM {
            ref c.resolveEnum(st);
            let vr = c.ty.variant(st, name);
            let decl = c.ty.eDecl[c.ty.info[st]];
            let declName = if decl >= 0 { c.tr.s[decl] } else { "" };
            if qual != "" && qual != declName { ref c.errf(p, "pattern type {qual} does not match {c.typeStr(st)}"); }
            if vr < 0 {
                if qual == "" && !hasParens && isLowerStart(name) {
                    ref c.nSym2.set(p, bindPattern(ref c, name, st, p));
                    return patResult(ref c, true, -1, false, -1);
                }
                ref c.errf(p, "{c.typeStr(st)} has no variant {name}");
                return patResult(ref c, false, -1, false, -1);
            }
            c.nRef[p] = vr;
            let vidx = c.ty.vIndex[vr];
            if hasParens {
                // A field whose type is void in this instance (Ok of
                // `void ! E`) is not stored, but a pattern may still
                // name it, as Result's generic methods do with Ok(v).
                let nf = c.ty.vFields[vr].len();
                var syms = List<int>();
                if nf == 0 && c.ty.vFrom[vr] < 0 && decl >= 0 && vidx < c.tr.count(decl) && nb == c.tr.count(c.tr.kid(decl, vidx)) {
                    var i = 0;
                    while i < nb {
                        ref syms.push(bindPattern(ref c, c.tr.s[c.tr.kid(p, i)], types.K_VOID, p));
                        i += 1;
                    }
                    ref c.setL1(p, syms);
                    return patResult(ref c, false, vidx, false, -1);
                }
                if nb != nf { ref c.errf(p, "variant {c.ty.vName[vr]} has {nf} field(s), pattern binds {nb}"); }
                var i = 0;
                while i < nb {
                    var ft = types.K_VOID;
                    if i < nf { ft = c.ty.fType[c.ty.vFields[vr][i]]; }
                    ref syms.push(bindPattern(ref c, c.tr.s[c.tr.kid(p, i)], ft, p));
                    i += 1;
                }
                ref c.setL1(p, syms);
            }
            return patResult(ref c, false, vidx, false, -1);
        }
        if sk == types.T_NULLABLE {
            // a named constant compares, here as for a plain scrutinee
            if !hasParens && nb == 0 && constPattern(ref c, p, qual, name) { return checkPattern(ref c, p, st); }
            if hasParens || qual != "" { ref c.errf(p, "use a plain name to bind the non-null value of {c.typeStr(st)}"); }
            ref c.nSym2.set(p, bindPattern(ref c, name, c.ty.elem[st], p));
            return patResult(ref c, false, 1, false, -1);
        }
        // a named constant compares against its value, as a literal does
        if !hasParens && nb == 0 && constPattern(ref c, p, qual, name) { return checkPattern(ref c, p, st); }
        if hasParens || qual != "" {
            ref c.errf(p, "{c.typeStr(st)} is not an enum");
            return patResult(ref c, false, -1, false, -1);
        }
        ref c.nSym2.set(p, bindPattern(ref c, name, st, p));
        return patResult(ref c, true, -1, false, -1);
    }
    patResult(ref c, false, -1, false, -1)
}

// constPattern turns the name pattern p into a literal pattern when it
// names a constant (NAME, or mod.NAME for an imported module's), so it
// compares instead of binding every value.
fn constPattern(ref checker.Checker c, int p, view str qual, view str name) : bool {
    let pos = c.tr.pos[p];
    var x = -1;
    if qual == "" {
        let s = c.lookupIn(c.curScope(), name);
        if s < 0 || c.syKind[s] != checker.S_CONST { return false; }
        x = ref c.tr.node(ast.N_NAME, pos);
        c.tr.s[x] = name;
    } else {
        if util.lastByte(qual, 46) >= 0 { return false; }
        let m = c.lookupIn(c.curScope(), qual);
        if m < 0 || c.syKind[m] != checker.S_MODULE { return false; }
        let q = ref c.tr.node(ast.N_NAME, pos);
        c.tr.s[q] = qual;
        x = ref c.tr.node(ast.N_FIELD, pos);
        c.tr.a[x] = q;
        c.tr.s[x] = name;
    }
    c.tr.kind[p] = ast.N_PLIT;
    c.tr.a[p] = x;
    ref c.grow();
    true
}

fn isLowerStart(view str s) : bool { s.len() > 0 && s.byteAt(0) >= 97 && s.byteAt(0) <= 122 }

fn bindPattern(ref checker.Checker c, str name, int t, int p) : int {
    let s = ref c.newSym(name, checker.S_VAR, t);
    c.syBinding[s] = true;
    c.syPos[s] = p;
    if name != "_" { ref c.scopePut(c.scope, name, s); }
    s
}

// ---------------------------------------------------------------- views into Shared objects
//
// The alias checks above compare paths, but two Shared<T> handles to one
// object have different paths (w.h, w.q). A place read by view inside an
// object held by a handle (g(w.q.items[0], ref w), for x in w.q.items) is
// checked, once every body is, against every change the call (or the
// loop's body) can make through a handle to any object of that type at
// that place or one holding it: such a change could free what the view
// reads (#785). The argument is then passed as a copy, and the loop runs
// over a copy; a for ref loop, which writes through its elements, is
// refused. A view of a whole object (a Shared<T> passed as a view T)
// needs nothing: the handle keeps the object alive.

// noteSharedView notes place v, read by view by call or loop at, when it
// lies in an object held by a smart pointer and owns heap storage.
fn noteSharedView(ref checker.Checker c, int at, int v) {
    if !noting(c) || v < 0 || ctask.sharedPlaceNode(c, v) < 0 { return; }
    if c.viewDeref.get(v) >= 0 || c.viewOptDeref.get(v) >= 0 { return; }
    let t = c.tyOf(v);
    if t < 0 || !ref c.needsDrop(t) { return; }
    if c.tr.kind[at] == ast.N_CALL && c.conv(v) >= 0 && c.conv(v) != t { return; }
    ref c.shViewAt.push(at);
    ref c.shViewArg.push(v);
}

// sharedSteps lists the objects behind smart pointers view place v reads
// in: their types and the path read inside each.
fn sharedSteps(view checker.Checker c, int v, ref List<int> ts, ref List<str> fs) {
    var e = v;
    while e >= 0 {
        let k = c.tr.kind[e];
        if k == ast.N_FIELD {
            let t = ctask.derefElem(c, c.nInst2.get(e));
            if t >= 0 {
                ref ts.push(t);
                ref fs.push(ctask.subPath(c, v, e));
            }
        } else if k != ast.N_PAREN && k != ast.N_INDEX && k != ast.N_UNWRAP {
            return;
        }
        e = c.tr.a[e];
    }
}

// wholeMayChange reports whether a write of a whole object passed on to
// call in slot (-1: none) may change place p in it: what the callee may
// change through that parameter, when it is followed.
fn wholeMayChange(view checker.Checker c, ref RefIndex ix, int call, int slot, str p, ref str wit) : bool {
    if call < 0 { return true; }
    let gi = refCallee(c, call);
    if gi < 0 { return true; }
    var visited = util.StrMap.new();
    var asked = List<str>();
    if mayChange(c, ref ix, rwKey(gi, slot), p, ref visited, ref asked, ref wit) { return true; }
    for q in asked { ref ix.no.put(q, 1); }
    false
}

fn checkSharedViews(ref checker.Checker c, ref RefIndex ix) {
    if c.shViewAt.len() == 0 { return; }
    var cache = ctask.newWCache();
    var i = 0;
    while i < c.shViewAt.len() {
        let at = c.shViewAt[i];
        let v = c.shViewArg[i];
        i += 1;
        var ts = List<int>();
        var fs = List<str>();
        sharedSteps(c, v, ref ts, ref fs);
        if ts.len() == 0 { continue; }
        let isCall = c.tr.kind[at] == ast.N_CALL;
        let w = if isCall { ctask.reachWrites(ref c, ref cache, at, "the call", -1) } else { ctask.reachWrites(ref c, ref cache, forBody(c, at), "the loop body", -1) };
        var j = 0;
        var hit = -1;
        var wit = "";
        while j < w.wt.len() && hit < 0 {
            var k = 0;
            while k < ts.len() && hit < 0 {
                let same = w.wt[j] == ts[k] || c.typeStr(w.wt[j]) == c.typeStr(ts[k]);
                if same && pathPrefix(w.wf[j], fs[k]) && wholeMayChange(c, ref ix, w.wcall[j], w.wslot[j], fs[k], ref wit) { hit = j; }
                k += 1;
            }
            j += 1;
        }
        if hit < 0 { continue; }
        let how = c.nKind[at];
        if isCall || (c.tr.f[at] & ast.FOR_REF == 0 && (how == HOW_INDEX || how == HOW_ARRAY)) {
            ref c.viewCopy.put(v, 1);
            continue;
        }
        let tn = c.typeStr(w.wt[hit]);
        let wf = if w.wf[hit] == "" { wit } else { w.wf[hit] };
        let what = if wf == "" { "a whole {tn}" } else { "{tn}.{wf.replace(".[]", "[...]")}" };
        let p = w.wpos[hit];
        let vn = pathName(c, v);
        ref c.errf(at, "the loop over {vn}, inside an object behind a Shared handle, can change {what} through a handle (in {w.wfn[hit]}, {ctask.shortFile(c.fileOf(p))}:{c.lineOf(p)}), which may be the same object: the change could free the elements the loop holds (loop over a copy of {vn}, or apply the changes after the loop)");
    }
}
