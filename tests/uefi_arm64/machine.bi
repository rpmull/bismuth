// machine: the UEFI runtime and std.uefi on an emulated AArch64 machine
// (QEMU virt, AAVMF): the heap, panic traps (the entry stub's setjmp and
// longjmp), the CPU helpers and system registers, the firmware's memory
// map, framebuffer (ramfb) and ACPI pointer, files on the boot volume and
// leaving the boot services, and std.crypto (SHA-256 and AES-GCM through
// their CPU checks, sha256hw_uefi_arm64.bi and aeshw_uefi_arm64.bi, with
// the CPU's instructions and without). Prints "machine ok" and passes.
import std.crypto;
import std.uefi;
import testio;

struct Item {
    str name;
    int n;
}

fn heap() {
    var List<Item> items = [];
    var m = Map<str, int>();
    for i in 0..5000 {
        ref items.push(Item { name: "item {i}", n: i * i });
        ref m.set("k{i % 97}", i);
    }
    var total = 0;
    for it in items { total += it.n % 1000; }
    // large blocks: freed and taken again
    for round in 0..20 {
        var List<u8> big = [];
        for i in 0..300000 { ref big.push(u8.wrap(i + round)); }
        assert(big[299999] == u8.wrap(299999 + round), "big list");
    }
    let shared = new Item { name: "shared", n: 1 };
    let other = shared;
    other.n = 2;
    assert(shared.n == 2, "shared handle");
    assert(items.len() == 5000 && m.len() == 97, "collections");
    assert((m.get("k5") ?? 0) == 4952, "map value");
    print("heap ok {total}");
}

fn traps() {
    let msg = core.panicTrap(() => {
        var List<int> xs = [1, 2, 3];
        let i = xs.len() + 2;
        print("unreachable {xs[i]}");
    });
    assert(msg != null && msg.contains("index"), "panic trapped: {msg ?? "none"}");
    let none = core.panicTrap(() => {});
    assert(none == null, "no panic");
    print("traps ok");
}

fn cpu() {
    let el = uefi.currentEl();
    assert(el == 1 || el == 2, "exception level {el}");
    let f = uefi.counterFrequency();
    assert(f > u64(0), "generic timer frequency");
    let t0 = uefi.physicalCount();
    let t1 = uefi.rdtsc();
    assert(t1 >= t0 || t1 > u64(0), "counters run");
    let sctlr = unsafe { uefi.readSctlr() };
    assert((sctlr & u64(1)) == u64(1), "MMU on: {sctlr:x}");
    assert(unsafe { uefi.readTtbr0() } != u64(0), "page tables");
    // interrupts masked and unmasked through DAIF
    let before = uefi.cpuRflags();
    unsafe { uefi.cli(); }
    let masked = uefi.cpuRflags();
    unsafe { if (before & u64(128)) == u64(0) { uefi.sti(); } }
    assert((masked & u64(192)) == u64(192), "IRQ and FIQ masked: {masked:x}");
    // the vector registers survive fxsave and fxrstor
    var [64]u64 area = [0; 64];
    let x = 1.25 * f64(el);
    unsafe {
        uefi.fxsave(mem.cast<u8>(&area[0]));
        uefi.fxrstor(mem.cast<u8>(&area[0]));
    }
    assert(x == 1.25 * f64(el), "vector state");
    let v = unsafe { uefi.hvc(u64(0x84000000), 0, 0, 0) };
    assert((v >> u64(16)) >= u64(1), "PSCI 1.0 or later: {v:x}");
    let id = uefi.cpuid(0);
    assert(id.eax == u32(0), "no cpuid");
    unsafe { uefi.outb(u16(1016), u8(65)); }
    assert(unsafe { uefi.inb(u16(1016)) } == u8(0), "no port I/O");
    print("cpu ok (EL{el}, {f / u64(1000000)} MHz timer, midr {uefi.midr():x})");
}

fn hexOf(view List<u8> d) : str {
    var b = StrBuf.new();
    for x in d { ref b.write("{x:02x}"); }
    b.str()
}

// digest: SHA-256 of "abc" (FIPS 180-2's first example) and AES-128-GCM's
// second test case (McGrew and Viega: a zero key, nonce and block), each
// with the CPU's instructions where ID_AA64ISAR0_EL1 says it has them, and
// with the software
fn digest() : void ! crypto.CryptoError {
    let isar0 = uefi.isar0();
    let sha2 = (isar0 >> 12) & 15 >= 1;
    let aes = (isar0 >> 4) & 15 >= 2;
    for hw in [true, false] {
        let shaOn = unsafe { crypto.useShaInstructions(hw) };
        let aesOn = unsafe { crypto.useAesInstructions(hw) };
        assert(shaOn == (hw && sha2), "SHA instructions {shaOn}, ISAR0 {isar0:x}");
        assert(aesOn == (hw && aes), "AES instructions {aesOn}, ISAR0 {isar0:x}");
        let d = hexOf(crypto.sha256("abc".bytes()));
        assert(d == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sha256 abc ({shaOn}): {d}");
        var List<u8> zero = [];
        for i in 0..16 { ref zero.push(0); }
        var List<u8> nonce = [];
        for i in 0..12 { ref nonce.push(0); }
        let sealed = (crypto.AesGcm.new(zero)?).seal(nonce, zero, [])?;
        let s = hexOf(sealed);
        assert(s == "0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf", "aes-128-gcm ({aesOn}): {s}");
        let opened = (crypto.AesGcm.new(zero)?).open(nonce, sealed, [])?;
        assert(hexOf(opened) == hexOf(zero), "aes-128-gcm open ({aesOn})");
    }
    unsafe {
        crypto.useShaInstructions(true);
        crypto.useAesInstructions(true);
    }
    print("sha256 and aes-gcm ok (ISAR0 {isar0:x}: SHA2 {sha2}, AES+PMULL {aes})");
}

fn firmware() : void ! uefi.EfiError {
    assert(uefi.hasBootServices(), "boot services");
    let map = uefi.memoryMap()?;
    var free = 0;
    for e in map.entries {
        if e.kind == uefi.CONVENTIONAL { free += e.pages * 4096; }
    }
    assert(free > 100 * 1024 * 1024, "free memory {free}");
    let p = uefi.allocatePages(4)?;
    unsafe {
        p[0] = u8(7);
        p[16383] = u8(9);
    }
    uefi.freePages(p, 4)?;
    let low = uefi.allocatePagesBelow(1, 4294967295)?;
    assert(unsafe { core.bitcast<int>(low) } < 4294967296, "below 4 GiB");
    let fb = uefi.framebuffer()?;
    assert(fb.width > 0 && fb.height > 0 && fb.stride >= fb.width, "framebuffer {fb.width}x{fb.height}");
    unsafe {
        let px = mem.cast<u32>(fb.base);
        for i in 0..fb.width { px[i] = u32(16711935); }
    }
    let rsdp = unsafe { uefi.acpiRsdp() };
    assert(rsdp != null, "ACPI 2.0 table");
    let sig = unsafe { mem.cast<u8>(rsdp!) };
    assert(unsafe { sig[0] == u8(82) && sig[1] == u8(83) && sig[2] == u8(68) }, "RSD PTR");
    let img = uefi.loadedImage()?;
    assert(img.size > 4096, "loaded image size {img.size}");
    let me = uefi.readFile("EFI/BOOT/BOOTAA64.EFI")?;
    assert(me.len() > 1024 && me[0] == u8(77) && me[1] == u8(90), "own image from the ESP");
    let missing = uefi.readFile("EFI/BOOT/NO_SUCH_FILE");
    match missing {
        Ok(_) => { assert(false, "missing file read"); },
        Err(_) => {},
    }
    print("firmware ok {fb.width}x{fb.height}");
}

fn leave() : void ! uefi.EfiError {
    let map = uefi.exitBootServices()?;
    assert(!uefi.hasBootServices(), "boot services gone");
    assert(map.entries.len() > 3, "memory map");
    // the heap still works on what it holds
    var List<str> words = [];
    for i in 0..200 { ref words.push("w{i}"); }
    print("after exit {words.len()} {words[199]} {1.0 / 7.0}");
}

fn main() {
    unsafe { testio.begin(); }
    heap();
    traps();
    cpu();
    match digest() {
        Ok(_) => {},
        Err(e) => { print("crypto failed: {e}"); unsafe { testio.finish(false); } },
    }
    match firmware() {
        Ok(_) => {},
        Err(e) => { print("firmware failed: {e}"); unsafe { testio.finish(false); } },
    }
    match leave() {
        Ok(_) => {},
        Err(e) => { print("exit boot services failed: {e}"); unsafe { testio.finish(false); } },
    }
    print("machine ok");
    unsafe { testio.finish(true); }
}
