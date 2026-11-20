// elf: writes a static x86-64 Linux executable. The text segment (headers,
// then code from file offset 0x1000) is mapped read-execute at 0x400000;
// the data segment follows on the next page, read-write.

const BASE = 4194304;
const PAGE = 4096;

fn textAddr() : int { BASE + PAGE }

// dataOffset is the file offset (and, from BASE, the address) of the data.
fn dataOffset(int codeLen) : int { ((PAGE + codeLen) + PAGE - 1) / PAGE * PAGE }

fn put(ref List<u8> out, int v, int n) {
    var k = 0;
    while k < n {
        ref out.push(u8((v >> (k * 8)) & 255));
        k += 1;
    }
}

fn phdr(ref List<u8> out, int flags, int off, int filesz, int memsz) {
    put(ref out, 1, 4);
    put(ref out, flags, 4);
    put(ref out, off, 8);
    put(ref out, BASE + off, 8);
    put(ref out, BASE + off, 8);
    put(ref out, filesz, 8);
    put(ref out, memsz, 8);
    put(ref out, PAGE, 8);
}

// build lays out the executable. names, starts and sizes describe the
// functions (offsets into code) for the symbol table, which profilers and
// debuggers read; it sits after the data, outside any segment.
fn build(view List<u8> code, view List<u8> data, view List<str> names, view List<int> starts, view List<int> sizes) : List<u8> {
    var out = List<u8>();
    let dOff = dataOffset(code.len());
    // string tables
    var strtab = List<u8>();
    ref strtab.push(0);
    var nameOff = List<int>();
    for n in names {
        ref nameOff.push(strtab.len());
        var i = 0;
        while i < n.len() {
            ref strtab.push(n.byteAt(i));
            i += 1;
        }
        ref strtab.push(0);
    }
    var shstr = List<u8>();
    let shNames = ["", ".text", ".data", ".symtab", ".strtab", ".shstrtab"];
    var shNameOff = List<int>();
    for n in shNames {
        ref shNameOff.push(shstr.len());
        var i = 0;
        while i < n.len() {
            ref shstr.push(n.byteAt(i));
            i += 1;
        }
        ref shstr.push(0);
    }
    let symOff = (dOff + data.len() + 7) / 8 * 8;
    let nsyms = names.len() + 1;
    let strOff = symOff + nsyms * 24;
    let shstrOff = strOff + strtab.len();
    let shOff = (shstrOff + shstr.len() + 7) / 8 * 8;
    // ELF header
    put(ref out, 1179403647, 4);
    put(ref out, 2, 1);
    put(ref out, 1, 1);
    put(ref out, 1, 1);
    put(ref out, 0, 9);
    put(ref out, 2, 2);
    put(ref out, 62, 2);
    put(ref out, 1, 4);
    put(ref out, textAddr(), 8);
    put(ref out, 64, 8);
    put(ref out, shOff, 8);
    put(ref out, 0, 4);
    put(ref out, 64, 2);
    put(ref out, 56, 2);
    put(ref out, 2, 2);
    put(ref out, 64, 2);
    put(ref out, 6, 2);
    put(ref out, 5, 2);
    phdr(ref out, 5, 0, PAGE + code.len(), PAGE + code.len());
    phdr(ref out, 6, dOff, data.len(), data.len());
    while out.len() < PAGE { ref out.push(0); }
    for c in code { ref out.push(c); }
    while out.len() < dOff { ref out.push(0); }
    for c in data { ref out.push(c); }
    // symbols: a null entry, then one function symbol each
    while out.len() < symOff { ref out.push(0); }
    put(ref out, 0, 24);
    var k = 0;
    while k < names.len() {
        put(ref out, nameOff[k], 4);
        put(ref out, 18, 1);
        put(ref out, 0, 1);
        put(ref out, 1, 2);
        put(ref out, textAddr() + starts[k], 8);
        put(ref out, sizes[k], 8);
        k += 1;
    }
    for c in strtab { ref out.push(c); }
    for c in shstr { ref out.push(c); }
    while out.len() < shOff { ref out.push(0); }
    // section headers
    put(ref out, 0, 64);
    shdr(ref out, shNameOff[1], 1, 6, textAddr(), PAGE, code.len(), 0, 0, 16, 0);
    shdr(ref out, shNameOff[2], 1, 3, BASE + dOff, dOff, data.len(), 0, 0, 8, 0);
    shdr(ref out, shNameOff[3], 2, 0, 0, symOff, nsyms * 24, 4, 1, 8, 24);
    shdr(ref out, shNameOff[4], 3, 0, 0, strOff, strtab.len(), 0, 0, 1, 0);
    shdr(ref out, shNameOff[5], 3, 0, 0, shstrOff, shstr.len(), 0, 0, 1, 0);
    out
}

fn shdr(ref List<u8> out, int name, int kind, int flags, int addr, int off, int size, int link, int info, int align, int entsize) {
    put(ref out, name, 4);
    put(ref out, kind, 4);
    put(ref out, flags, 8);
    put(ref out, addr, 8);
    put(ref out, off, 8);
    put(ref out, size, 8);
    put(ref out, link, 4);
    put(ref out, info, 4);
    put(ref out, align, 8);
    put(ref out, entsize, 8);
}
