// alias: pointer analysis helpers (a port of compiler/opt/alias.go).
// Partial: ptrBaseOff only.

import mir.ir;

// ptrBaseOff strips PtrAdds by constants and copies from p and returns
// the base and the summed offset; ok is false (base = the first PtrAdd by
// a non-constant) when a step isn't constant.
fn ptrBaseOff(view ir.Func f, int p0, ref int off, ref bool ok) : int {
    var p = p0;
    off = 0;
    ok = true;
    while true {
        let op = f.vOp[p];
        if op == ir.OP_PTRADD {
            let k = f.vArgs[p][1];
            if f.vOp[k] != ir.OP_CONST {
                ok = false;
                return p;
            }
            off += f.constInt(k);
            p = f.vArgs[p][0];
            continue;
        }
        if op == ir.OP_COPY {
            p = f.vArgs[p][0];
            continue;
        }
        return p;
    }
    p
}
