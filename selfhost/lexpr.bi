// lexpr: lowering of expressions (a port of lower_expr.go). Stubs.
import lower;
fn formatToStr(ref lower.Lower L, int t, int p) : int { -1 }
fn dropAt(ref lower.Lower L, int p, int t) {}
fn discard(ref lower.Lower L, int e) {}
fn storeMoveLocal(ref lower.Lower L, int dst, int e) {}
fn storeMove(ref lower.Lower L, int dst, int e) {}
fn scalar(ref lower.Lower L, int e) : int { -1 }
fn ownedPtr(ref lower.Lower L, int e) : int { -1 }
fn addrOf(ref lower.Lower L, int e) : int { -1 }
fn copyValue(ref lower.Lower L, int p, int t) : int { -1 }
fn argVal(ref lower.Lower L, int e, int mode, int t) : int { -1 }
fn arith(ref lower.Lower L, int op, int t, int a, int b, int pos) : int { -1 }
fn rangedCheck(ref lower.Lower L, int rt, int v, int base) : int { -1 }
fn expr(ref lower.Lower L, int e) : lower.Lval { lower.lv(-1, false, false) }
fn placeOfLval(ref lower.Lower L, lower.Lval lv, int t) : int { -1 }
fn placePtr(ref lower.Lower L, int e) : int { -1 }
fn recvFromPtr(ref lower.Lower L, int fi, int p) : int { -1 }
fn moveInto(ref lower.Lower L, int dst, lower.Lval v, int t) {}
fn symAddr(ref lower.Lower L, int s) : int { -1 }
