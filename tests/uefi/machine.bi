// machine: the UEFI runtime and std.uefi on a real (emulated) machine:
// the heap, panic traps (the entry stub's setjmp and longjmp), the CPU
// helpers, the firmware's memory map, framebuffer and ACPI pointer, and
// files on the boot volume and leaving the boot services. Prints "machine ok" and passes.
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
    // spans (2 MiB and more): taken, freed out of order, merged and cut again
    for round in 0..4 {
        var List<List<u8>> spans = [];
        for k in 0..5 {
            var List<u8> s = [];
            for i in 0..(k + 1) * 1100000 { ref s.push(u8.wrap(i * 7 + k + round)); }
            ref spans.push(s);
        }
        let a = ref spans.swapRemove(1);
        let b = ref spans.swapRemove(2);
        assert(a.len() == 2200000 && b.len() == 3300000, "span lengths");
        var List<u8> again = [];
        for i in 0..5000000 { ref again.push(u8.wrap(i + round)); }
        for k, s in spans {
            let n = s.len();
            assert(s[n - 1] == u8.wrap((n - 1) * 7 + n / 1100000 - 1 + round), "span kept");
        }
        assert(again[4999999] == u8.wrap(4999999 + round), "span again");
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
    let v = uefi.cpuid(0);
    var sb = StrBuf.new();
    for w in [v.ebx, v.edx, v.ecx] {
        for k in 0..4 { ref sb.writeChar(char(int((w >> u32(8 * k)) & u32(255)))); }
    }
    let vendor = sb.str();
    let t0 = uefi.rdtsc();
    let t1 = uefi.rdtsc();
    assert(t1 >= t0, "rdtsc goes forward");
    assert(vendor.len() == 12, "vendor {vendor}");
    let cr0 = unsafe { uefi.readCr0() };
    assert((cr0 & u64(1)) == u64(1) && (cr0 >> u64(31)) == u64(1), "protected mode and paging: {cr0:x}");
    let cr3 = unsafe { uefi.readCr3() };
    assert(cr3 != u64(0), "page tables");
    print("cpu ok (max leaf {v.eax})");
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
    let low = uefi.allocatePagesBelow(1, 1048575)?;
    assert(unsafe { core.bitcast<int>(low) } < 1048576, "below 1 MiB");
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
    let me = uefi.readFile("EFI/BOOT/BOOTX64.EFI")?;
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
