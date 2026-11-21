// lcall: lowering of calls (a port of lower_call.go). Stubs.
import lower;
fn callFi(ref lower.Lower L, int fi, int sret, view List<int> args) : int { -1 }
fn callFiVals(ref lower.Lower L, int fi, view List<int> args) : lower.Lval { lower.lv(-1, false, false) }
fn genGlue(ref lower.Lower L, str kind, int t, int gf) {}
fn callGlue(ref lower.Lower L, str kind, int t, int p) {}
fn matchInto(ref lower.Lower L, int e, int dst) {}
fn externParams(ref lower.Lower L, int fi) : List<int> { List<int>() }
