// cexpr: expression checking (a port of check_expr.go).
import checker;
import types;

fn check(ref checker.Checker c, int e, int want) : int { types.K_VOID }
fn coerce(ref checker.Checker c, int e, int t, bool explicit) {}
fn hasEq(ref checker.Checker c, int t) : bool { true }
fn builtinTypeConst(ref checker.Checker c, int m) : int { -1 }
fn exprName(ref checker.Checker c, int e) : str { "" }
fn rcOf(ref checker.Checker c, int t, int node) : int { t }
