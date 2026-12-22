// mesp.stub: assembles the runtime's hand-written functions (mesp.rt) from
// text: one instruction a line, "name:" a label, "#" a comment, operands
// separated by commas.

import mesp.ops as me;
import mesp.asm32;
import mesp.rv32;
import mesp.xtensa as xt;

fn assemble(int r32, str name, view str text) : asm32.Code {
    var a = asm32.newAsm(r32);
    var names = List<str>();
    var labs = List<int>();
    for raw in text.lines() {
        var l = raw;
        let h = l.find("#");
        if h != null { l = l.sub(0, h); }
        l = l.trim();
        if l == "" { continue; }
        if l.endsWith(":") {
            ref a.bind(labelOf(ref a, ref names, ref labs, l.sub(0, l.len() - 1)));
            continue;
        }
        let sp = l.find(" ") ?? l.len();
        let m = l.sub(0, sp);
        var ops = List<str>();
        for o in l.sub(sp, l.len()).split(",") {
            if o.trim() != "" { ref ops.push(o.trim()); }
        }
        if m == "j" {
            ref a.jump(labelOf(ref a, ref names, ref labs, ops[0]));
            continue;
        }
        if m == ".space" {
            // up to this offset from the start, Xtensa's jumps (3 bytes, not
            // in buf yet) counted
            while a.buf.len() + 3 * a.brAt.len() < rv32.num(ops[0]) { ref a.buf.push(u8(0)); }
            continue;
        }
        if m == ".word" {
            ref a.reloc(asm32.R_ABS32, ops[0], 0);
            asm32.put(ref a.buf, 0, 4);
            continue;
        }
        var at = 0;
        let c = if r32 == me.R32_RV { rv32.cond(m, ops, ref at) } else { xt.cond(m, ops, ref at) };
        if c >= 0 {
            ref a.branch(c, labelOf(ref a, ref names, ref labs, ops[at]));
            continue;
        }
        let ok = if r32 == me.R32_RV { rv32.line(ref a, m, ops) } else { xt.line(ref a, m, ops) };
        if !ok { panic("esp stub {name}: unknown instruction: {l}"); }
    }
    for i, l in labs {
        if a.labAt[l] < 0 { panic("esp stub {name}: no label {names[i]}"); }
    }
    let c = ref a.finish(name);
    if a.err != "" { panic("esp stub {a.err}"); }
    c
}

fn labelOf(ref asm32.Asm a, ref List<str> names, ref List<int> labs, view str n) : int {
    for i, x in names {
        if x == n { return labs[i]; }
    }
    ref names.push(n);
    ref labs.push(ref a.newLabel());
    labs[labs.len() - 1]
}
