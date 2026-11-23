// print: the IR's text format (a port of compiler/ir/print.go), which
// parse reads back:
//
//	global @name size=16 align=8 [ro] [import lib="libc.so.6"] data="\x01\x02" reloc=8:@sym+0
//	import func @puts(ptr) i32 cabi [lib="libc.so.6"] [variadic]
//	func @name(i64, ptr) i64 [export] [cabi] [noreturn] {
//	b0:
//	  v0:i64 = Param [0]
//	  If v3 -> b1 b2
//	b1: <- b0
//	  Ret v6
//	}

import util;
import mir.ir;

fn moduleString(view ir.Module m) : str {
    var b = StrBuf.new();
    if m.entry != "" { ref b.write("entry @{m.entry}\n"); }
    for l in m.libs { ref b.write("lib {quoteStr(l)}\n"); }
    for g in m.globals {
        ref b.write(globalString(g));
        ref b.write("\n");
    }
    for f in m.funcs {
        ref b.write(funcString(m, f));
        ref b.write("\n");
    }
    b.str()
}

fn quoteStr(view str s) : str {
    var bs = List<u8>.withCapacity(s.len());
    var i = 0;
    while i < s.len() {
        ref bs.push(s.byteAt(i));
        i += 1;
    }
    util.quoteBytes(bs)
}

fn globalString(view ir.Global g) : str {
    var b = StrBuf.new();
    ref b.write("global @{g.name} size={g.size} align={g.align}");
    if g.readOnly { ref b.write(" ro"); }
    if g.linkage == ir.LINK_IMPORT { ref b.write(" import lib={quoteStr(g.lib)}"); }
    if g.hasData { ref b.write(" data={util.quoteBytes(g.data)}"); }
    var i = 0;
    while i < g.relOff.len() {
        ref b.write(" reloc={g.relOff[i]}:@{g.relSym[i]}+{g.relAddend[i]}");
        i += 1;
    }
    b.str()
}

// hfaString formats an HFA as count x element type ("3xf32"), followed by
// the member offsets when they are not contiguous ("2xf32@0.8").
fn hfaString(int n, int elem, view List<int> offs, int base) : str {
    var r = "{n}x{ir.typeName(elem)}";
    if !ir.hfaContiguous(n, elem, offs, base) {
        var i = 0;
        while i < n {
            r = "{r}{if i == 0 { "@" } else { "." }}{offs[base + i]}";
            i += 1;
        }
    }
    r
}

fn sigSuffix(view ir.Sig s) : str {
    var parts = List<str>();
    if s.cabi { ref parts.push("cabi"); }
    if s.variadic { ref parts.push("variadic"); }
    if s.retStruct { ref parts.push("retstruct={s.retSize}:{s.retC0}{s.retC1}"); }
    if s.retMem && s.retSize > 0 { ref parts.push("retmem={s.retSize}"); } else if s.retMem { ref parts.push("retmem"); }
    if s.retHfaN > 0 { ref parts.push("rethfa={hfaString(s.retHfaN, s.retHfaElem, s.retHfaOff, 0)}"); }
    var i = 0;
    while i < s.aiClass.len() {
        let c = s.aiClass[i];
        if c == ir.ARG_STRUCTREGS { ref parts.push("arg{i}=regs:{s.aiSize[i]}:{s.aiC0[i]}{s.aiC1[i]}"); }
        if c == ir.ARG_STRUCTMEM { ref parts.push("arg{i}=mem:{s.aiSize[i]}"); }
        if c != ir.ARG_SCALAR && s.aiAlign[i] > 0 { ref parts.push("align{i}={s.aiAlign[i]}"); }
        if c != ir.ARG_SCALAR && s.aiHfaN[i] > 0 { ref parts.push("hfa{i}={hfaString(s.aiHfaN[i], s.aiHfaElem[i], s.aiHfaOff, 4 * i)}"); }
        i += 1;
    }
    if parts.len() == 0 { return ""; }
    var b = StrBuf.new();
    for p in parts {
        ref b.write(" ");
        ref b.write(p);
    }
    b.str()
}

fn sigTypes(view ir.Sig s) : str {
    var b = StrBuf.new();
    ref b.write("(");
    var i = 0;
    while i < s.params.len() {
        if i > 0 { ref b.write(", "); }
        ref b.write(ir.typeName(s.params[i]));
        i += 1;
    }
    ref b.write(") ");
    ref b.write(ir.typeName(s.ret));
    b.str()
}

fn funcString(view ir.Module m, view ir.Func f) : str {
    var b = StrBuf.new();
    if f.linkage == ir.LINK_IMPORT {
        ref b.write("import func @{f.name}{sigTypes(f.sig)}{sigSuffix(f.sig)}");
        if f.lib != "" { ref b.write(" lib={quoteStr(f.lib)}"); }
        if f.noReturn { ref b.write(" noreturn"); }
        return b.str();
    }
    ref b.write("func @{f.name}{sigTypes(f.sig)}{sigSuffix(f.sig)}");
    if f.linkage == ir.LINK_EXPORT { ref b.write(" export"); }
    if f.noReturn { ref b.write(" noreturn"); }
    if f.inlineHint { ref b.write(" inline"); }
    if f.noInline { ref b.write(" noinline"); }
    ref b.write(" \{\n");
    for bl in f.blocks { ref b.write(blockString(m, f, bl)); }
    ref b.write("}");
    b.str()
}

fn blockString(view ir.Module m, view ir.Func f, int bl) : str {
    var b = StrBuf.new();
    ref b.write("b{bl}:");
    if f.bPreds[bl].len() > 0 {
        ref b.write(" <-");
        for p in f.bPreds[bl] { ref b.write(" b{p}"); }
    }
    ref b.write("\n");
    for v in f.bValues[bl] {
        ref b.write("  ");
        ref b.write(valueString(m, f, v));
        ref b.write("\n");
    }
    ref b.write("  ");
    ref b.write(ir.blockKindName(f.bKind[bl]));
    for c in f.bControls[bl] { ref b.write(" v{c}"); }
    if f.bKind[bl] == ir.BLOCK_SWITCH {
        for sv in f.bSwitchVals[bl] { ref b.write(" [{sv}]"); }
    }
    if f.bSuccs[bl].len() > 0 {
        ref b.write(" ->");
        for s in f.bSuccs[bl] { ref b.write(" b{s}"); }
    }
    if f.bLikely[bl] != 0 { ref b.write(" likely={f.bLikely[bl]}"); }
    ref b.write("\n");
    b.str()
}

fn valueString(view ir.Module m, view ir.Func f, int v) : str {
    var b = StrBuf.new();
    let op = f.vOp[v];
    ref b.write("v{v}:{ir.typeName(f.vType[v])} = {ir.opName(op)}");
    if op == ir.OP_CONST {
        if ir.isFloat(f.vType[v]) { ref b.write(" [{util.formatFloatG(ir.float64Bits(f.vAuxFloat[v]))}]"); } else { ref b.write(" [{f.vAuxInt[v]}]"); }
    } else if op == ir.OP_PARAM || op == ir.OP_VEXTRACT || op == ir.OP_VSHUFFLE || op == ir.OP_CPUID || op == ir.OP_VOP {
        ref b.write(" [{f.vAuxInt[v]}]");
    } else if op == ir.OP_ICMP || op == ir.OP_FCMP {
        ref b.write(" [{ir.predName(f.vAuxInt[v])}]");
    } else if op == ir.OP_ALLOCA {
        ref b.write(" [{f.vAuxInt[v]}, {f.vAux2[v]}]");
    } else if op == ir.OP_GLOBALADDR || op == ir.OP_FUNCADDR {
        ref b.write(" @{f.vSym[v]}");
    } else if op == ir.OP_CALL {
        let s = f.vSig[v];
        ref b.write(" @{f.vSym[v]} {sigTypes(f.sigs[s])}{sigSuffix(f.sigs[s])}");
    } else if op == ir.OP_CALLIND {
        let s = f.vSig[v];
        ref b.write(" {sigTypes(f.sigs[s])}{sigSuffix(f.sigs[s])}");
    }
    for a in f.vArgs[v] { ref b.write(" v{a}"); }
    let ps = m.posString(f.vPos[v]);
    if ps != "" { ref b.write(" ; {ps}"); }
    b.str()
}
