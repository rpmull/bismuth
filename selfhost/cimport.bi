// cimport: C header imports (a port of cimport.go).
import checker;

fn importC(ref checker.Checker c, int imp, int m) : int {
    ref c.errf(imp, "import c is not supported yet");
    -1
}
fn cType(ref checker.Checker c, int cm, str name, int node) : int { -1 }
fn cModString(view checker.Checker c, int cm) : str { "C module" }
fn cNamedString(view checker.Checker c, int t) : str { "C type" }
fn cNamedSize(ref checker.Checker c, int t) : int { -1 }
fn cSymConst(ref checker.Checker c, int cs) : int { -1 }
fn cCall(ref checker.Checker c, int call, int m, int cm) : int {
    ref c.errf(call, "C modules are not supported yet");
    -1
}
fn cMember(ref checker.Checker c, int m, int cm, int want) : int {
    ref c.errf(m, "C modules are not supported yet");
    -1
}
