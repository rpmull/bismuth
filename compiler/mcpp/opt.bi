// mcpp.opt: pre-emission Bismuth idiom & optimization analysis.
// Infers `let` vs `var`, `view self` vs `ref self`, `for i in a..b` / `for x in xs` / `loop`,
// `List<T>.withCapacity(n)`, implicit returns, string interpolation / stream chains,
// and function-like macro promotion.

import mcpp.cppast;
import mcpp.tokens;
import mcpp.cppparse;
import mcpp.project;

const LOOP_NONE = 0;
const LOOP_RANGE_EXCL = 1;
const LOOP_RANGE_INCL = 2;
const LOOP_ELEM = 3;
const LOOP_ELEM_REF = 4;
const LOOP_INDEX_ELEM = 5;
const LOOP_INF = 6;

struct LoopOpt {
    int kind = 0;
    str iterVar = "";
    str elemVar = "";
    int startExpr = -1;
    int endExpr = -1;
    int listExpr = -1;
}

struct FuncOptInfo {
    Map<str, int> mutatedVars = Map<str, int>();
    Map<int, int> reserveCapByStmt = Map<int, int>();
    Map<int, int> skipStmts = Map<int, int>();
    bool dropLastReturn = false;
}

struct ModuleOpt {
    Map<int, FuncOptInfo> funcOpts = Map<int, FuncOptInfo>();
    Map<int, LoopOpt> loopOpts = Map<int, LoopOpt>();
    Map<int, int> methodRefSelf = Map<int, int>(); // declId -> 1 (ref) or 0 (view)
}

fn isKnownMutatingCppMethod(view str m) : bool {
    if m == "push_back" || m == "emplace_back" || m == "pop_back" || m == "push_front" || m == "pop_front" { return true; }
    if m == "push" || m == "pop" || m == "emplace" || m == "insert" || m == "erase" || m == "clear" { return true; }
    if m == "resize" || m == "reserve" || m == "shrink_to_fit" || m == "assign" || m == "append" { return true; }
    if m == "sort" || m == "reverse" || m == "swap" || m == "str" && false { return true; }
    false
}

fn isKnownMutatingBiMethod(view str m) : bool {
    if m == "push" || m == "pop" || m == "set" || m == "insert" || m == "remove" || m == "swapRemove" { return true; }
    if m == "clear" || m == "truncate" || m == "append" || m == "reserve" || m == "drain" { return true; }
    if m == "reverse" || m == "sort" || m == "sortByInPlace" || m == "stableSort" || m == "stableSortByInPlace" { return true; }
    if m == "add" || m == "write" || m == "writeChar" || m == "writeByte" || m == "take" { return true; }
    false
}

// rootVarOfExpr finds the leftmost identifier root of `x`, `x.f`, or `x[i]`.
fn rootVarOfExpr(view cppast.CppAst tree, int eid) : str {
    if eid < 0 || eid >= tree.exprs.len() { return ""; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_IDENT { return e.text; }
    if e.kind == cppast.EK_MEMBER || e.kind == cppast.EK_INDEX { return rootVarOfExpr(tree, e.lhs); }
    if e.kind == cppast.EK_PAREN { return rootVarOfExpr(tree, e.rhs); }
    ""
}

fn isMutatingAssignOp(view str op) : bool {
    op == "=" || op == "+=" || op == "-=" || op == "*=" || op == "/=" || op == "%=" ||
        op == "&=" || op == "|=" || op == "^=" || op == "<<=" || op == ">>="
}

fn scanExprMutations(view cppast.CppAst tree, int eid, view project.SymbolIndex sym, view Map<str, int> classFields, ref Map<str, int> mutVars, ref bool mutSelf) {
    if eid < 0 || eid >= tree.exprs.len() { return; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_BINARY {
        if isMutatingAssignOp(e.op) {
            let rv = rootVarOfExpr(tree, e.lhs);
            if rv == "self" || rv == "this" || classFields.has(rv) {
                mutSelf = true;
            } else if rv != "" {
                ref mutVars.set(rv, 1);
            }
        }
        scanExprMutations(tree, e.lhs, sym, classFields, ref mutVars, ref mutSelf);
        scanExprMutations(tree, e.rhs, sym, classFields, ref mutVars, ref mutSelf);
        return;
    }
    if e.kind == cppast.EK_UNARY {
        if e.op == "++" || e.op == "--" {
            let target = e.isPostfix ? e.lhs : e.rhs;
            let rv = rootVarOfExpr(tree, target);
            if rv == "self" || rv == "this" || classFields.has(rv) { mutSelf = true; } else if rv != "" { ref mutVars.set(rv, 1); }
        }
        scanExprMutations(tree, e.lhs, sym, classFields, ref mutVars, ref mutSelf);
        scanExprMutations(tree, e.rhs, sym, classFields, ref mutVars, ref mutSelf);
        return;
    }
    if e.kind == cppast.EK_CALL {
        if e.lhs >= 0 && e.lhs < tree.exprs.len() {
            let callee = tree.exprs[e.lhs];
            if callee.kind == cppast.EK_MEMBER {
                if isKnownMutatingCppMethod(callee.text) || isKnownMutatingBiMethod(callee.text) {
                    let rv = rootVarOfExpr(tree, callee.lhs);
                    if rv == "self" || rv == "this" || classFields.has(rv) { mutSelf = true; } else if rv != "" { ref mutVars.set(rv, 1); }
                }
            } else if callee.kind == cppast.EK_IDENT {
                let fOpt = sym.funcByCpp.get(callee.text);
                if fOpt != null {
                    let fe = sym.funcs[fOpt];
                    for ai, a in e.args {
                        if ai < fe.params.len() && fe.params[ai].isRef {
                            let rv = rootVarOfExpr(tree, a);
                            if rv == "self" || rv == "this" || classFields.has(rv) { mutSelf = true; } else if rv != "" { ref mutVars.set(rv, 1); }
                        }
                    }
                } else if callee.text == "std::sort" || callee.text == "std::reverse" || callee.text == "std::swap" {
                    for a in e.args {
                        let rv = rootVarOfExpr(tree, a);
                        if rv == "self" || rv == "this" || classFields.has(rv) { mutSelf = true; } else if rv != "" { ref mutVars.set(rv, 1); }
                    }
                }
            }
        }
        scanExprMutations(tree, e.lhs, sym, classFields, ref mutVars, ref mutSelf);
        for a in e.args { scanExprMutations(tree, a, sym, classFields, ref mutVars, ref mutSelf); }
        return;
    }
    if e.kind == cppast.EK_LAMBDA && e.lambdaBody >= 0 {
        scanStmtMutations(tree, e.lambdaBody, sym, classFields, ref mutVars, ref mutSelf);
        return;
    }
    scanExprMutations(tree, e.cond, sym, classFields, ref mutVars, ref mutSelf);
    scanExprMutations(tree, e.lhs, sym, classFields, ref mutVars, ref mutSelf);
    scanExprMutations(tree, e.rhs, sym, classFields, ref mutVars, ref mutSelf);
    for a in e.args { scanExprMutations(tree, a, sym, classFields, ref mutVars, ref mutSelf); }
}

fn scanStmtMutations(view cppast.CppAst tree, int sid, view project.SymbolIndex sym, view Map<str, int> classFields, ref Map<str, int> mutVars, ref bool mutSelf) {
    if sid < 0 || sid >= tree.stmts.len() { return; }
    let s = tree.stmts[sid];
    for ch in s.stmts { scanStmtMutations(tree, ch, sym, classFields, ref mutVars, ref mutSelf); }
    scanExprMutations(tree, s.expr, sym, classFields, ref mutVars, ref mutSelf);
    scanExprMutations(tree, s.cond, sym, classFields, ref mutVars, ref mutSelf);
    scanExprMutations(tree, s.step, sym, classFields, ref mutVars, ref mutSelf);
    scanStmtMutations(tree, s.initStmt, sym, classFields, ref mutVars, ref mutSelf);
    scanStmtMutations(tree, s.thenStmt, sym, classFields, ref mutVars, ref mutSelf);
    scanStmtMutations(tree, s.elseStmt, sym, classFields, ref mutVars, ref mutSelf);
    scanStmtMutations(tree, s.bodyStmt, sym, classFields, ref mutVars, ref mutSelf);
    scanStmtMutations(tree, s.catchBody, sym, classFields, ref mutVars, ref mutSelf);
    for c in s.cases {
        for cs in c.stmts { scanStmtMutations(tree, cs, sym, classFields, ref mutVars, ref mutSelf); }
    }
}

// countVarUses counts how many times `varName` appears in `sid`, and how many
// of those occurrences are direct `listExpr[varName]` indexings.
fn scanVarInExpr(view cppast.CppAst tree, int eid, view str varName, view str listName, ref int totalUses, ref int indexUses, ref bool mutatedElem) {
    if eid < 0 || eid >= tree.exprs.len() { return; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_IDENT && e.text == varName {
        totalUses += 1;
        return;
    }
    if e.kind == cppast.EK_BINARY && isMutatingAssignOp(e.op) && e.lhs >= 0 && e.lhs < tree.exprs.len() {
        let le = tree.exprs[e.lhs];
        if le.kind == cppast.EK_INDEX && rootVarOfExpr(tree, le.lhs) == listName &&
            le.rhs >= 0 && le.rhs < tree.exprs.len() && tree.exprs[le.rhs].kind == cppast.EK_IDENT && tree.exprs[le.rhs].text == varName {
            mutatedElem = true;
        }
    }
    if e.kind == cppast.EK_INDEX && rootVarOfExpr(tree, e.lhs) == listName &&
        e.rhs >= 0 && e.rhs < tree.exprs.len() && tree.exprs[e.rhs].kind == cppast.EK_IDENT && tree.exprs[e.rhs].text == varName {
        indexUses += 1;
    }
    scanVarInExpr(tree, e.cond, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInExpr(tree, e.lhs, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInExpr(tree, e.rhs, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    for a in e.args { scanVarInExpr(tree, a, varName, listName, ref totalUses, ref indexUses, ref mutatedElem); }
}

fn scanVarInStmt(view cppast.CppAst tree, int sid, view str varName, view str listName, ref int totalUses, ref int indexUses, ref bool mutatedElem) {
    if sid < 0 || sid >= tree.stmts.len() { return; }
    let s = tree.stmts[sid];
    for ch in s.stmts { scanVarInStmt(tree, ch, varName, listName, ref totalUses, ref indexUses, ref mutatedElem); }
    scanVarInExpr(tree, s.expr, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInExpr(tree, s.cond, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInExpr(tree, s.step, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInStmt(tree, s.initStmt, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInStmt(tree, s.thenStmt, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInStmt(tree, s.elseStmt, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    scanVarInStmt(tree, s.bodyStmt, varName, listName, ref totalUses, ref indexUses, ref mutatedElem);
    for c in s.cases {
        for cs in c.stmts { scanVarInStmt(tree, cs, varName, listName, ref totalUses, ref indexUses, ref mutatedElem); }
    }
}

fn isStepPlusOne(view cppast.CppAst tree, int eid, view str varName) : bool {
    if eid < 0 || eid >= tree.exprs.len() { return false; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_UNARY && e.op == "++" {
        let t = e.isPostfix ? e.lhs : e.rhs;
        return t >= 0 && t < tree.exprs.len() && tree.exprs[t].kind == cppast.EK_IDENT && tree.exprs[t].text == varName;
    }
    if e.kind == cppast.EK_BINARY && e.op == "+=" {
        let lOk = e.lhs >= 0 && e.lhs < tree.exprs.len() && tree.exprs[e.lhs].kind == cppast.EK_IDENT && tree.exprs[e.lhs].text == varName;
        let rOk = e.rhs >= 0 && e.rhs < tree.exprs.len() && tree.exprs[e.rhs].kind == cppast.EK_INT && tree.exprs[e.rhs].text == "1";
        return lOk && rOk;
    }
    false
}

fn analyzeLoopStmt(view cppast.CppAst tree, int sid, ref ModuleOpt mo) {
    if sid < 0 || sid >= tree.stmts.len() { return; }
    let s = tree.stmts[sid];
    for ch in s.stmts { analyzeLoopStmt(tree, ch, ref mo); }
    analyzeLoopStmt(tree, s.thenStmt, ref mo);
    analyzeLoopStmt(tree, s.elseStmt, ref mo);
    analyzeLoopStmt(tree, s.bodyStmt, ref mo);
    analyzeLoopStmt(tree, s.catchBody, ref mo);

    if s.kind == cppast.SK_WHILE {
        if s.cond >= 0 && s.cond < tree.exprs.len() {
            let ce = tree.exprs[s.cond];
            if (ce.kind == cppast.EK_BOOL && ce.text == "true") || (ce.kind == cppast.EK_INT && ce.text == "1") {
                ref mo.loopOpts.set(sid, LoopOpt { kind: LOOP_INF });
            }
        }
        return;
    }

    if s.kind != cppast.SK_FOR { return; }

    // `for (;;)` -> `loop`
    if s.initStmt < 0 && s.cond < 0 && s.step < 0 {
        ref mo.loopOpts.set(sid, LoopOpt { kind: LOOP_INF });
        return;
    }

    if s.initStmt < 0 || s.cond < 0 || s.step < 0 { return; }
    let initS = tree.stmts[s.initStmt];
    if initS.kind != cppast.SK_VAR || initS.varName == "" || initS.expr < 0 { return; }
    let vname = initS.varName;
    if !isStepPlusOne(tree, s.step, vname) { return; }

    let condE = tree.exprs[s.cond];
    if condE.kind != cppast.EK_BINARY || (condE.op != "<" && condE.op != "<=") { return; }
    if condE.lhs < 0 || condE.lhs >= tree.exprs.len() { return; }
    let lE = tree.exprs[condE.lhs];
    if lE.kind != cppast.EK_IDENT || lE.text != vname { return; }

    // Check if `0..xs.size()` can become `for elem in xs`
    if condE.op == "<" && initS.expr >= 0 && initS.expr < tree.exprs.len() {
        let startE = tree.exprs[initS.expr];
        if startE.kind == cppast.EK_INT && startE.text == "0" && condE.rhs >= 0 && condE.rhs < tree.exprs.len() {
            let endE = tree.exprs[condE.rhs];
            if endE.kind == cppast.EK_CALL && endE.args.len() == 0 && endE.lhs >= 0 && endE.lhs < tree.exprs.len() {
                let mem = tree.exprs[endE.lhs];
                if mem.kind == cppast.EK_MEMBER && (mem.text == "size" || mem.text == "length") {
                    let listName = rootVarOfExpr(tree, mem.lhs);
                    if listName != "" {
                        var totalUses = 0;
                        var indexUses = 0;
                        var mutatedElem = false;
                        scanVarInStmt(tree, s.bodyStmt, vname, listName, ref totalUses, ref indexUses, ref mutatedElem);
                        if indexUses >= 1 && indexUses == totalUses {
                            ref mo.loopOpts.set(sid, LoopOpt {
                                kind: mutatedElem ? LOOP_ELEM_REF : LOOP_ELEM,
                                iterVar: vname,
                                elemVar: "elem",
                                listExpr: mem.lhs,
                            });
                            return;
                        }
                    }
                }
            }
        }
    }

    ref mo.loopOpts.set(sid, LoopOpt {
        kind: condE.op == "<" ? LOOP_RANGE_EXCL : LOOP_RANGE_INCL,
        iterVar: vname,
        startExpr: initS.expr,
        endExpr: condE.rhs,
    });
}

// detectReservePattern finds `std::vector<T> v; v.reserve(cap);` pairs in a block.
fn detectReserveInStmt(view cppast.CppAst tree, int sid, ref FuncOptInfo fi) {
    if sid < 0 || sid >= tree.stmts.len() { return; }
    let s = tree.stmts[sid];
    if s.kind == cppast.SK_BLOCK {
        var i = 0;
        while i + 1 < s.stmts.len() {
            let s0 = tree.stmts[s.stmts[i]];
            let s1 = tree.stmts[s.stmts[i + 1]];
            if s0.kind == cppast.SK_VAR && s0.varName != "" && s0.expr < 0 && s0.varType >= 0 {
                let tn = tree.types[s0.varType].name;
                if (tn == "std::vector" || tn == "vector") && s1.kind == cppast.SK_EXPR && s1.expr >= 0 {
                    let callE = tree.exprs[s1.expr];
                    if callE.kind == cppast.EK_CALL && callE.args.len() == 1 && callE.lhs >= 0 {
                        let mem = tree.exprs[callE.lhs];
                        if mem.kind == cppast.EK_MEMBER && mem.text == "reserve" && rootVarOfExpr(tree, mem.lhs) == s0.varName {
                            ref fi.reserveCapByStmt.set(s.stmts[i], callE.args[0]);
                            ref fi.skipStmts.set(s.stmts[i + 1], 1);
                            i += 2;
                            continue;
                        }
                    }
                }
            }
            i += 1;
        }
    }
    for ch in s.stmts { detectReserveInStmt(tree, ch, ref fi); }
    detectReserveInStmt(tree, s.thenStmt, ref fi);
    detectReserveInStmt(tree, s.elseStmt, ref fi);
    detectReserveInStmt(tree, s.bodyStmt, ref fi);
}

fn analyzeFunc(view cppast.CppAst tree, int did, view project.SymbolIndex sym, view Map<str, int> classFields, ref ModuleOpt mo) {
    let d = tree.decls[did];
    if d.kind != cppast.DK_FUNC { return; }
    var fi = FuncOptInfo {};
    var mutSelf = false;
    if d.bodyStmt >= 0 {
        scanStmtMutations(tree, d.bodyStmt, sym, classFields, ref fi.mutatedVars, ref mutSelf);
        analyzeLoopStmt(tree, d.bodyStmt, ref mo);
        detectReserveInStmt(tree, d.bodyStmt, ref fi);
        // Check implicit return on last statement of block
        let bs = tree.stmts[d.bodyStmt];
        if bs.kind == cppast.SK_BLOCK && bs.stmts.len() > 0 {
            let last = tree.stmts[bs.stmts[bs.stmts.len() - 1]];
            if last.kind == cppast.SK_RETURN && last.expr >= 0 {
                fi.dropLastReturn = true;
            }
        }
    }
    let isMut = !d.isConst && !d.isStatic && !d.isCtor && !d.isDtor && mutSelf;
    ref mo.methodRefSelf.set(did, isMut ? 1 : 0);
    ref mo.funcOpts.set(did, fi);
}

fn analyzeModule(view project.ModuleUnit u, view project.SymbolIndex sym, bool enabled) : ModuleOpt {
    var mo = ModuleOpt {};
    if !enabled { return mo; }
    let emptyFields = Map<str, int>();
    for did in u.decls {
        let d = u.tree.decls[did];
        if d.kind == cppast.DK_FUNC {
            analyzeFunc(u.tree, did, sym, emptyFields, ref mo);
        } else if d.kind == cppast.DK_STRUCT || d.kind == cppast.DK_CLASS {
            var classFields = Map<str, int>();
            for ch in d.children {
                let cd = u.tree.decls[ch];
                if cd.kind == cppast.DK_VAR && cd.name != "" { ref classFields.set(cd.name, 1); }
            }
            for ch in d.children {
                if u.tree.decls[ch].kind == cppast.DK_FUNC {
                    analyzeFunc(u.tree, ch, sym, classFields, ref mo);
                }
            }
        }
    }
    mo
}

// collectStreamParts flattens `target << a << b << std::endl` into target + parts.
fn collectStreamParts(view cppast.CppAst tree, int eid, ref str target, ref List<int> parts) : bool {
    if eid < 0 || eid >= tree.exprs.len() { return false; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_BINARY && e.op == "<<" {
        if collectStreamParts(tree, e.lhs, ref target, ref parts) {
            ref parts.push(e.rhs);
            return true;
        }
        // Base of `<<` chain
        if e.lhs >= 0 && e.lhs < tree.exprs.len() && tree.exprs[e.lhs].kind == cppast.EK_IDENT {
            let nm = tree.exprs[e.lhs].text;
            if nm == "std::cout" || nm == "cout" || nm == "std::cerr" || nm == "cerr" {
                target = nm;
                ref parts.push(e.rhs);
                return true;
            }
        }
    }
    false
}

// collectStringPlusParts flattens `"a" + std::to_string(b) + c` when any term
// is a string literal or `std::to_string(...)`.
fn collectStringPlusParts(view cppast.CppAst tree, int eid, ref List<int> parts, ref bool hasStrEvidence) {
    if eid < 0 || eid >= tree.exprs.len() { return; }
    let e = tree.exprs[eid];
    if e.kind == cppast.EK_BINARY && e.op == "+" {
        collectStringPlusParts(tree, e.lhs, ref parts, ref hasStrEvidence);
        collectStringPlusParts(tree, e.rhs, ref parts, ref hasStrEvidence);
        return;
    }
    if e.kind == cppast.EK_STR || e.kind == cppast.EK_RAW_STR { hasStrEvidence = true; }
    if e.kind == cppast.EK_CALL && e.lhs >= 0 && e.lhs < tree.exprs.len() {
        let c = tree.exprs[e.lhs];
        if c.kind == cppast.EK_IDENT && (c.text == "std::to_string" || c.text == "to_string") {
            hasStrEvidence = true;
        }
    }
    ref parts.push(eid);
}
