// cexpr: expression checking (a port of check_expr.go).
import checker;
import types;

fn check(ref checker.Checker c, int e, int want) : int { types.K_VOID }
fn coerce(ref checker.Checker c, int e, int t, bool explicit) {}
fn hasEq(ref checker.Checker c, int t) : bool { true }
fn satisfiesStruct(ref checker.Checker c, int t, str bound) : int { -1 }
