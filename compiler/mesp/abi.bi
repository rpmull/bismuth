// mesp.abi: where arguments go, by the C ABIs of the two machines: ilp32
// on RV32 (a0..a7) and Xtensa's windowed ABI (a2..a7 of the callee). Calls
// between Bismuth functions use the same places.
//
// Both pass words of 32 bits. RV32 gives an i64 the next two words, in a
// register and on the stack if only one register is left (an even pair for
// a variadic argument), and passes a struct of more than 8 bytes as the
// address of a copy. Xtensa gives an i64 an even pair, passes any struct as
// its words, and puts an argument that does not fit in the registers left
// on the stack whole.

import mir.ir;
import mesp.ops as me;

// Loc is an argument's place: words 32-bit words from register reg (an
// index among the argument registers, -1 for none) and, past the last
// register, at off in the stack arguments.
struct Loc {
    int words;
    int reg;
    int off;
    // a C struct passed by value, of size bytes: as its words, or as the
    // address of a copy
    bool agg = false;
    bool byRef = false;
    int size = 0;
}

struct Layout {
    List<Loc> args;
    int nregs;
    int stack;
}

// classify places arguments of the given types. s gives the C structs among
// them; the arguments from nfixed on are variadic ones.
fn classify(int r32, view List<int> types, view ir.Sig s, int nfixed, bool variadic) : Layout {
    var out = Layout { args: List<Loc>(), nregs: if r32 == me.R32_RV { 8 } else { 6 }, stack: 0 };
    var n = 0;   // words so far
    for i, t in types {
        var l = Loc { words: if ir.size(t) == 8 && t != ir.PTR { 2 } else { 1 }, reg: -1, off: 0 };
        var al = l.words;
        if s.cabi && i < s.aiClass.len() && s.aiClass[i] != ir.ARG_SCALAR {
            l.size = s.aiSize[i];
            if r32 == me.R32_RV && l.size > 8 {
                l.byRef = true;
            } else {
                l.agg = true;
                l.words = (l.size + 3) / 4;
                al = if s.aiAlign[i] > 4 { 2 } else { 1 };
            }
        }
        if r32 == me.R32_RV {
            let even = al == 2 && (n >= out.nregs || (variadic && i >= nfixed));
            if even { n = (n + 1) & -2; }
        } else {
            if al == 2 { n = (n + 1) & -2; }
            if n < out.nregs && n + l.words > out.nregs { n = out.nregs; }
        }
        if n < out.nregs {
            l.reg = n;
        } else {
            l.off = 4 * (n - out.nregs);
        }
        n += l.words;
        ref out.args.push(l);
    }
    if n > out.nregs { out.stack = 4 * (n - out.nregs); }
    out
}
