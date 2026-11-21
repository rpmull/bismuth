// lvirt: virtual methods (a port of lower_virtual.go). Stubs.
import lower;
fn genRequiredStub(ref lower.Lower L, int fi, str name) {}
fn setVtable(ref lower.Lower L, int p, int t) {}
fn typeTestExpr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn methodCallV(ref lower.Lower L, int fi, int recv, int call, view List<int> via, int slot, int vrecv) : lower.Lval { lower.lv(-1, false, false) }
fn recvVal(ref lower.Lower L, int fi, int recv, view List<int> via) : int { -1 }
fn genDropExact(ref lower.Lower L, int t, int p) {}
fn genDropVirtual(ref lower.Lower L, int t, int p) {}
