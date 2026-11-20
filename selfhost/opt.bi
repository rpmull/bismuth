// opt: IR optimizations (filled in below) and an IR printer.

import ir;

fn optimize(ref ir.Program p) {
}

fn opName(int o) : str {
    match o {
        0 => "nop",
        1 => "const",
        2 => "mov",
        3 => "add",
        4 => "sub",
        5 => "mul",
        6 => "div",
        7 => "rem",
        8 => "and",
        9 => "or",
        10 => "xor",
        11 => "shl",
        12 => "shr",
        13 => "neg",
        14 => "not",
        15 => "cmp",
        16 => "load",
        17 => "store",
        18 => "gaddr",
        19 => "call",
        20 => "syscall",
        21 => "jmp",
        22 => "br",
        23 => "brcmp",
        24 => "ret",
        _ => "slot",
    }
}

fn dumpFunc(ref StrBuf sb, view ir.Func f, int index) {
    ref sb.write("fn #{index} {f.name} params={f.nparams} regs={f.nvregs} slots={f.nslots}\n");
    var b = 0;
    while b < f.blocks.len() {
        ref sb.write("  b{b}:\n");
        for i in f.blocks[b] {
            ref sb.write("    {opName(f.op[i])} d={f.dst[i]} a={f.a[i]} b={f.b[i]} c={f.c[i]} d2={f.d[i]} imm={f.imm[i]}");
            if f.op[i] == ir.O_CALL || f.op[i] == ir.O_SYSCALL {
                ref sb.write(" args=");
                var k = 0;
                while k < f.b[i] {
                    ref sb.write(" {f.args[f.a[i] + k]}");
                    k += 1;
                }
            }
            ref sb.write("\n");
        }
        b += 1;
    }
}

fn dump(view ir.Program p) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < p.funcs.len() {
        dumpFunc(ref sb, p.funcs[i], i);
        i += 1;
    }
    sb.str()
}
