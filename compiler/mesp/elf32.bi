// mesp.elf32: writes 32-bit little-endian ELF files: the linked program,
// for espflash and debuggers, and relocatable objects, for an ESP-IDF
// project's linker.

import mesp.ops as me;
import mesp.asm32;

const PROGBITS = 1;
const NOBITS = 8;
const F_WRITE = 1;
const F_ALLOC = 2;
const F_EXEC = 4;

struct Sec {
    str name;
    int kind = 1;
    int flags = 0;
    int addr = 0;
    List<u8> data = List<u8>();
    // the size in memory (more than data's for .bss)
    int size = 0;
    int align = 4;
    // relocations of an object: offset, symbol (an index in the symbol
    // table), type, addend
    List<int> rel = List<int>();
}

struct Sym {
    str name;
    int value;
    int size;
    // the section's index in secs, -1 for an address of its own, -2 for an
    // undefined symbol
    int sec;
    bool func;
    bool global;
    // an undefined symbol that may stay so: its address is then 0
    bool weak = false;
}

struct Strs {
    List<u8> buf = List<u8>();

    fn add(ref self, view str s) : int {
        if self.buf.len() == 0 { ref self.buf.push(u8(0)); }
        if s == "" { return 0; }
        let at = self.buf.len();
        for b in s.bytes() { ref self.buf.push(b); }
        ref self.buf.push(u8(0));
        at
    }
}

fn pad(ref List<u8> o, int a) {
    while o.len() % a != 0 { ref o.push(u8(0)); }
}

fn shdr(ref List<u8> o, int name, int kind, int flags, int addr, int off, int size, int link, int info, int align, int ent) {
    for x in [name, kind, flags, addr, off, size, link, info, align, ent] { asm32.put(ref o, x, 4); }
}

// write is the file: an executable that starts at entry, or, when object
// is set, a relocatable object. Local symbols go first, as ELF wants, and
// a relocation's symbol is an index in syms.
fn write(int r32, view List<Sec> secs, view List<Sym> syms, int entry, bool object) : List<u8> {
    var names = Strs {};
    var strs = Strs {};
    ref strs.add("");
    var o = List<u8>();
    var nseg = 0;
    if !object {
        for s in secs {
            if s.flags & F_ALLOC != 0 { nseg += 1; }
        }
    }
    for b in [0x7F, 69, 76, 70, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0] { ref o.push(u8(b)); }
    asm32.put(ref o, if object { 1 } else { 2 }, 2);
    asm32.put(ref o, if r32 == me.R32_RV { 243 } else { 94 }, 2);
    asm32.put(ref o, 1, 4);
    asm32.put(ref o, entry, 4);
    asm32.put(ref o, if object { 0 } else { 52 }, 4);
    let shoffAt = o.len();
    asm32.put(ref o, 0, 4);
    // RV32: compressed instructions, soft-float; Xtensa: as GCC's
    asm32.put(ref o, if r32 == me.R32_RV { 1 } else { 0x300 }, 4);
    asm32.put(ref o, 52, 2);
    asm32.put(ref o, if object { 0 } else { 32 }, 2);
    asm32.put(ref o, nseg, 2);
    asm32.put(ref o, 40, 2);
    var nrel = 0;
    for s in secs {
        if s.rel.len() > 0 { nrel += 1; }
    }
    let nsec = 1 + secs.len() + nrel + 3;
    asm32.put(ref o, nsec, 2);
    asm32.put(ref o, nsec - 1, 2);
    let ph = o.len();
    for i in 0..(32 * nseg) { ref o.push(u8(0)); }
    var off = List<int>();
    for s in secs {
        pad(ref o, 16);
        ref off.push(o.len());
        if s.kind != NOBITS {
            for b in s.data { ref o.push(b); }
        }
    }
    var k = ph;
    if !object {
        for i, s in secs {
            if s.flags & F_ALLOC == 0 { continue; }
            let fs = if s.kind == NOBITS { 0 } else { s.data.len() };
            let fl = 4 | (if s.flags & F_WRITE != 0 { 2 } else { 0 }) | (if s.flags & F_EXEC != 0 { 1 } else { 0 });
            for x in [1, off[i], s.addr, s.addr, fs, s.size, fl, 4] {
                asm32.set32(ref o, k, x);
                k += 4;
            }
        }
    }
    // the symbol table, locals first
    var order = List<int>();
    for i, s in syms { if !s.global { ref order.push(i); } }
    let nlocal = order.len();
    for i, s in syms { if s.global { ref order.push(i); } }
    var index = List<int>();
    for s in syms { ref index.push(0); }
    for i, x in order { index[x] = i + 1; }
    pad(ref o, 4);
    let symAt = o.len();
    asm32.put(ref o, 0, 16);
    for x in order {
        let s = syms[x];
        asm32.put(ref o, ref strs.add(s.name), 4);
        asm32.put(ref o, s.value, 4);
        asm32.put(ref o, s.size, 4);
        let kind = if s.sec == -2 || s.sec == -1 { 0 } else if s.func { 2 } else { 1 };
        ref o.push(u8((if s.weak { 32 } else if s.global { 16 } else { 0 }) | kind));
        ref o.push(u8(0));
        asm32.put(ref o, if s.sec == -2 { 0 } else if s.sec == -1 { 0xFFF1 } else { s.sec + 1 }, 2);
    }
    let symEnd = o.len();
    var relAt = List<int>();
    for s in secs {
        ref relAt.push(o.len());
        var i = 0;
        while i < s.rel.len() {
            asm32.put(ref o, s.rel[i], 4);
            asm32.put(ref o, (index[s.rel[i + 1]] << 8) | s.rel[i + 2], 4);
            asm32.put(ref o, s.rel[i + 3], 4);
            i += 4;
        }
    }
    let strAt = o.len();
    for b in strs.buf { ref o.push(b); }
    let symName = ref names.add(".symtab");
    let strName = ref names.add(".strtab");
    let shName = ref names.add(".shstrtab");
    var secName = List<int>();
    var relName = List<int>();
    for s in secs {
        ref secName.push(ref names.add(s.name));
        ref relName.push(if s.rel.len() > 0 { ref names.add(".rela{s.name}") } else { 0 });
    }
    let shAt = o.len();
    for b in names.buf { ref o.push(b); }
    let shEnd = o.len();
    pad(ref o, 4);
    asm32.set32(ref o, shoffAt, o.len());
    shdr(ref o, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
    for i, s in secs { shdr(ref o, secName[i], s.kind, s.flags, s.addr, off[i], s.size, 0, 0, s.align, 0); }
    let symSec = 1 + secs.len() + nrel;
    for i, s in secs {
        if s.rel.len() > 0 { shdr(ref o, relName[i], 4, 0x40, 0, relAt[i], s.rel.len() * 3, symSec, i + 1, 4, 12); }
    }
    shdr(ref o, symName, 2, 0, 0, symAt, symEnd - symAt, symSec + 1, nlocal + 1, 4, 16);
    shdr(ref o, strName, 3, 0, 0, strAt, shAt - strAt, 0, 0, 1, 0);
    shdr(ref o, shName, 3, 0, 0, shAt, shEnd - shAt, 0, 0, 1, 0);
    o
}
