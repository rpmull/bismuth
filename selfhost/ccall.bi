// ccall: call checking and method lookup (a port of check_call.go).
import checker;

fn findMethod(ref checker.Checker c, int t, str name, int node) : int { -1 }
fn findMethodQuiet(ref checker.Checker c, int t, str name) : int { -1 }
