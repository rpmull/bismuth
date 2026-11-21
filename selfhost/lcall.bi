// lcall: lowering of calls (a port of lower_call.go). Stubs.
import lower;
fn callFi(ref lower.Lower L, int fi, int sret, view List<int> args) : int { -1 }
fn callFiVals(ref lower.Lower L, int fi, view List<int> args) : lower.Lval { lower.lv(-1, false, false) }
fn genGlue(ref lower.Lower L, str kind, int t, int gf) {}
fn callGlue(ref lower.Lower L, str kind, int t, int p) : int { -1 }
fn callGlue2(ref lower.Lower L, str kind, int t, int p, int q) : int { -1 }
fn callGlue3(ref lower.Lower L, str kind, int t, int p, int q, int r) : int { -1 }
fn matchInto(ref lower.Lower L, int e, int dst) {}
fn externParams(ref lower.Lower L, int fi) : List<int> { List<int>() }
fn callExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn tryExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn unwrapExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn lambdaExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn structLitExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn arrayLitExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn awaitExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn spawnExpr(ref lower.Lower L, int call, int t) : lower.Lval { lower.lv(-1, false, false) }
fn fnValue(ref lower.Lower L, int fi) : lower.Lval { lower.lv(-1, false, false) }
fn callMethodExprs(ref lower.Lower L, int fi, int recv, view List<int> args) : lower.Lval { lower.lv(-1, false, false) }
