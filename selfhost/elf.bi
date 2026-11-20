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

fn build(view List<u8> code, view List<u8> data) : List<u8> {
    var out = List<u8>();
    let dOff = dataOffset(code.len());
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
    put(ref out, 0, 8);
    put(ref out, 0, 4);
    put(ref out, 64, 2);
    put(ref out, 56, 2);
    put(ref out, 2, 2);
    put(ref out, 64, 2);
    put(ref out, 0, 2);
    put(ref out, 0, 2);
    phdr(ref out, 5, 0, PAGE + code.len(), PAGE + code.len());
    phdr(ref out, 6, dOff, data.len(), data.len());
    while out.len() < PAGE { ref out.push(0); }
    for c in code { ref out.push(c); }
    while out.len() < dOff { ref out.push(0); }
    for c in data { ref out.push(c); }
    out
}
