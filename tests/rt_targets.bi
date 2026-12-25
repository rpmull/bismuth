// rt_targets: cross builds (tests/targets_test.go): every sample and test
// program must compile for Windows, macOS, arm64 Linux and the web, and the images
// must be well formed (read by rt_bin.bi, as Go's PE, Mach-O and ELF
// readers read them for the Go harness). Running them is CI's job, on
// Windows and macOS hosts; arm64 programs also run here under
// qemu-aarch64 or on an arm64 host.

import std.crypto;
import rt;
import rt_bin;
import rt_host;

// programs lists the samples and test programs for target OS goos (a test
// program named name_<os>.bi is for that OS only).
fn programs(view rt.Ctx c, ref rt.T t, str goos) : List<str> {
    let a = rt.glob("{c.root}/samples", ".bi");
    let b = rt.glob("{c.tests}/run", ".bi");
    var out = List<str>();
    if a.len() == 0 || b.len() == 0 {
        ref t.fatal("no programs found");
        return out;
    }
    for f in a {
        let o = rt.programOS(f);
        if o == "" || o == goos { ref out.push(f); }
    }
    for f in b {
        let o = rt.programOS(f);
        if o == "" || o == goos { ref out.push(f); }
    }
    out
}

// short is a program's path from the repository root, for messages.
fn short(view rt.Ctx c, view str f) : str {
    if f.startsWith(c.root) { return f.sub(c.root.len() + 1, f.len()); }
    f
}

fn testWindowsImages(ref rt.Ctx c, ref rt.T t) {
    for f in programs(c, ref t, "windows") {
        let name = short(c, f);
        let img = rt.crossBuild(ref c, ref t, f, "windows");
        if img == null {
            if rt.noCCompiler(ref c, ref t, name) { continue; }
            return;
        }
        let pf = rt_bin.parsePe(img);
        if pf.err != "" {
            ref t.fatal("{name}: {pf.err}");
            return;
        }
        if pf.magic != 0x20b || pf.machine != rt_bin.PE_MACHINE_AMD64 || pf.subsystem != rt_bin.PE_SUBSYSTEM_CUI {
            ref t.fatal("{name}: not an x64 console executable");
            return;
        }
        if pf.dllChars & rt_bin.PE_DYNAMIC_BASE == 0 { ref t.errorf("{name}: not relocatable"); }
        let m = manifestOf(ref t, img, pf);
        if m == null { return; }
        if !m.contains(">UTF-8</activeCodePage>") || m.contains("dpiAwareness") { ref t.errorf("{name}: console manifest:\n{m}"); }
        let syms = rt_bin.peImports(img, pf);
        // a program with its own @allocator (heap_tasks_windows) never
        // calls the C library's malloc
        let ownHeap = (rt.readText(f) ?? "").contains("@allocator");
        for want in ["exit:ucrtbase.dll", "_write:ucrtbase.dll", "malloc:ucrtbase.dll"] {
            if ownHeap && want == "malloc:ucrtbase.dll" { continue; }
            if !rt_bin.hasStr(syms, want) { ref t.errorf("{name}: missing import {want} (have {syms})"); }
        }
        for s in syms {
            if s == "write:ucrtbase.dll" || s == "pthread_create:ucrtbase.dll" || s == "__errno_location:ucrtbase.dll" {
                ref t.errorf("{name}: imports the POSIX {s}");
            }
        }
    }
}

fn testMacImages(ref rt.Ctx c, ref rt.T t) {
    for f in programs(c, ref t, "darwin") {
        let name = short(c, f);
        let img = rt.crossBuild(ref c, ref t, f, "darwin");
        if img == null {
            if rt.noCCompiler(ref c, ref t, name) { continue; }
            return;
        }
        let mf = rt_bin.parseMacho(img);
        if mf.err != "" {
            ref t.fatal("{name}: {mf.err}");
            return;
        }
        if mf.cpu != rt_bin.MACHO_CPU_AMD64 || mf.typ != rt_bin.MACHO_TYPE_EXEC || mf.flags & rt_bin.MACHO_FLAG_PIE == 0 {
            ref t.fatal("{name}: not an x86-64 PIE executable");
            return;
        }
        if mf.libs.len() != 1 || mf.libs[0] != "/usr/lib/libSystem.B.dylib" { ref t.errorf("{name}: libraries {mf.libs}"); }
        for want in ["_write", "_malloc", "_isatty"] {
            if !rt_bin.hasStr(mf.undef, want) { ref t.errorf("{name}: missing import {want}"); }
        }
        if rt_bin.hasStr(mf.undef, "___errno_location") { ref t.errorf("{name}: imports Linux's __errno_location"); }
        if !checkSignature(ref t, name, img) { return; }
    }
}

// manifestOf finds the application manifest in an image's .rsrc section.
fn manifestOf(ref rt.T t, view List<u8> img, view rt_bin.Pe pf) : str? {
    let s = rt_bin.peSection(pf, ".rsrc");
    if s == null {
        ref t.fatal("no .rsrc section");
        return null;
    }
    let data = rt_bin.peSecData(img, s);
    let i = rt_bin.find(data, "<?xml");
    let j = rt_bin.find(data, "</assembly>");
    if i < 0 || j < i {
        ref t.fatal("no manifest in .rsrc");
        return null;
    }
    rt_bin.text(data, i, j + 11 - i)
}

// checkSignature recomputes the ad-hoc code signature's page hashes; false
// after a fatal error.
fn checkSignature(ref rt.T t, view str f, view List<u8> img) : bool {
    let ncmds = rt_bin.le32(img, 16);
    var off = 32;
    var sigOff = 0;
    var sigSize = 0;
    for i in 0..ncmds {
        let cmd = rt_bin.le32(img, off);
        let size = rt_bin.le32(img, off + 4);
        if cmd == rt_bin.LC_CODE_SIGNATURE {
            sigOff = rt_bin.le32(img, off + 8);
            sigSize = rt_bin.le32(img, off + 12);
        }
        if size <= 0 { break; }
        off += size;
    }
    if sigOff == 0 || sigOff + sigSize != img.len() {
        ref t.fatal("{f}: no code signature at the end of the file");
        return false;
    }
    if rt_bin.be32(img, sigOff) != 0xfade0cc0 {
        ref t.fatal("{f}: bad signature magic");
        return false;
    }
    let cd = sigOff + rt_bin.be32(img, sigOff + 16);
    let hashOff = rt_bin.be32(img, cd + 16);
    let nCode = rt_bin.be32(img, cd + 28);
    let limit = rt_bin.be32(img, cd + 32);
    if limit != sigOff {
        ref t.fatal("{f}: signature covers {limit} bytes, not {sigOff}");
        return false;
    }
    for i in 0..nCode {
        var end = (i + 1) * 4096;
        if end > limit { end = limit; }
        let sum = crypto.sha256(rt_bin.slice(img, i * 4096, end - i * 4096));
        let have = rt_bin.slice(img, cd + hashOff + 32 * i, 32);
        if !rt_bin.sameBytes(have, sum) {
            ref t.fatal("{f}: page {i} hash mismatch");
            return false;
        }
    }
    true
}

// examples/window and the window event tests build for every target; a
// --gui build is a GUI-subsystem image importing user32 for its window.
fn testWindowPrograms(ref rt.Ctx c, ref rt.T t) {
    let window = "{c.root}/examples/window/main.bi";
    for target in ["linux", "windows", "darwin"] {
        if rt.crossBuild(ref c, ref t, window, target) == null { return; }
    }
    if rt.crossBuild(ref c, ref t, "{c.tests}/gui/events_windows.bi", "windows") == null { return; }
    if rt.crossBuild(ref c, ref t, "{c.tests}/gui/events_wayland.bi", "linux") == null { return; }
    let dir = rt.tempDir(ref c);
    let out = "{dir}/window.exe";
    if !rt.build(c, ref t, ["--target", "windows", "--gui"], window, out) { return; }
    let img = rt.readBytes(out) ?? List<u8>();
    let pf = rt_bin.parsePe(img);
    if pf.err != "" {
        ref t.fatal(pf.err);
        return;
    }
    if pf.subsystem != rt_bin.PE_SUBSYSTEM_GUI { ref t.errorf("subsystem {pf.subsystem}, want GUI"); }
    let m = manifestOf(ref t, img, pf);
    if m == null { return; }
    if !m.contains(">PerMonitorV2</dpiAwareness>") || !m.contains("Microsoft.Windows.Common-Controls") {
        ref t.errorf("GUI manifest:\n{m}");
    }
    let syms = rt_bin.peImports(img, pf);
    if !rt_bin.hasStr(syms, "CreateWindowExW:user32.dll") { ref t.errorf("no CreateWindowExW import from user32.dll in {syms}"); }
}

fn testARM64LinuxImages(ref rt.Ctx c, ref rt.T t) {
    for f in programs(c, ref t, "linux") {
        let name = short(c, f);
        let img = rt.crossBuild(ref c, ref t, f, "linux", "arm64");
        if img == null { return; }
        let ef = rt_bin.parseElf(img);
        if ef.err != "" {
            ref t.fatal("{name}: {ef.err}");
            return;
        }
        if ef.machine != rt_bin.EM_AARCH64 || ef.typ != rt_bin.ET_DYN {
            ref t.fatal("{name}: not an AArch64 PIE ({ef.machine} {ef.typ})");
            return;
        }
        for p in ef.progs {
            if p.typ == rt_bin.PT_LOAD && p.align < 0x10000 { ref t.errorf("{name}: segment aligned to {p.align:x}, not 64 KB"); }
        }
        let want = rt.readText("{rt.trimSuffix(f, ".bi")}.out");
        if want == null { continue; }
        let dir = rt.tempDir(ref c);
        let exe = "{dir}/prog";
        if !rt.writeExe(ref t, exe, img) { return; }
        let maybeCmd = rt.arm64Command(c, exe, []);
        if maybeCmd == null { continue; }   // no arm64 host or qemu-aarch64 here
        var cm = maybeCmd;
        cm.dir = rt.dirOf(f);
        let r = rt.output(cm);
        rt.removeAll(dir);
        if !r.ok() || r.out != want { ref t.errorf("{name} on arm64: {r.ok() ? "<nil>" : r.status()}\n{r.out}"); }
    }
}

// testWebImages: every program builds for the web (bic build --target web)
// into a WebAssembly module (magic and version 1), its loader and its page.
// Running them is BIC_WEB=1's job (rt_run.bi).
fn testWebImages(ref rt.Ctx c, ref rt.T t) {
    for f in programs(c, ref t, "web") {
        let name = short(c, f);
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, ["--target", "web"], f, "{dir}/prog") { return; }
        let wasm = rt.readBytes("{dir}/prog.wasm");
        if wasm == null {
            ref t.fatal("{name}: no prog.wasm");
            return;
        }
        let List<u8> head = [0, 97, 115, 109, 1, 0, 0, 0];
        if wasm.len() < 8 || wasm.sub(0, 8).toList() != head { ref t.errorf("{name}: not a WebAssembly 1 module"); }
        let js = rt.readText("{dir}/prog.js") ?? "";
        if !js.contains("prog.wasm") { ref t.errorf("{name}: prog.js doesn't load prog.wasm"); }
        let page = rt.readText("{dir}/prog.html") ?? "";
        if !page.contains("prog.js") { ref t.errorf("{name}: prog.html doesn't load prog.js"); }
        rt.removeAll(dir);
    }
}

// testEspImages: std.esp's test program builds for each ESP32 chip as an
// application image: its header's magic and chip, the segments, the
// checksum and the SHA-256 of ESP-IDF's format; and samples/esp-idf with
// --library as a relocatable 32-bit ELF object that has app_main.
fn testEspImages(ref rt.Ctx c, ref rt.T t) {
    let List<(str, int, int)> chips = [("esp32", 0, 94), ("esp32s3", 9, 94), ("esp32c3", 5, 243), ("esp32c6", 13, 243), ("esp32h2", 16, 243)];
    for (name, id, machine) in chips {
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, ["--target", name], "{c.tests}/run/irq_esp.bi", "{dir}/prog") { return; }
        let b = rt.readBytes("{dir}/prog.bin") ?? List<u8>();
        let why = espImageFault(b, id);
        if why != "" { ref t.errorf("{name}: prog.bin: {why}"); }
        if !rt.build(c, ref t, ["-Os", "--library", "--target", name], "{c.tests}/../samples/esp-idf/main/app.bi", "{dir}/app.o") { return; }
        let o = rt.readBytes("{dir}/app.o") ?? List<u8>();
        // ELFCLASS32, ET_REL
        if o.len() < 52 || rt_bin.le32(o, 0) != 0x464C457F || o[4] != 1 || rt_bin.le16(o, 16) != 1 || rt_bin.le16(o, 18) != machine {
            ref t.errorf("{name}: app.o is not a relocatable object for machine {machine}");
        } else if rt_bin.find(o, "app_main") < 0 {
            ref t.errorf("{name}: app.o has no app_main");
        }
        rt.removeAll(dir);
    }
}

// espImageFault is what is wrong with an application image, or "".
fn espImageFault(view List<u8> b, int id) : str {
    if b.len() < 24 || b[0] != 0xE9 { return "no image header"; }
    if rt_bin.le16(b, 12) != id { return "for chip {rt_bin.le16(b, 12)}, not {id}"; }
    var at = 24;
    var sum = 0xEF;
    for i in 0..int(b[1]) {
        if at + 8 > b.len() { return "segment {i} is not there"; }
        let n = rt_bin.le32(b, at + 4);
        if i == 0 && rt_bin.le32(b, at + 8) != 0xABCD5432 { return "no application description at the start"; }
        at += 8;
        if at + n > b.len() { return "segment {i} is cut short"; }
        for k in at..at + n { sum = sum ^ int(b[k]); }
        at += n;
    }
    at |= 15;
    if at + 33 != b.len() { return "{b.len()} bytes, its segments end at {at}"; }
    if int(b[at]) != sum { return "checksum {b[at]}, not {sum}"; }
    if crypto.sha256(b.sub(0, at + 1).toList()) != b.sub(at + 1, b.len()).toList() { return "its SHA-256 is another"; }
    ""
}

// uefiPrograms are tests/uefi's programs for --target uefi: each one but
// the modules they import (testio, floatcases, libm*) and floats.bi (the host's
// half of floats_efi.bi).
fn uefiPrograms(view rt.Ctx c) : List<str> {
    var out = List<str>();
    for f in rt.glob("{c.tests}/uefi", ".bi") {
        let b = rt.base(f);
        if b == "testio.bi" || b == "floatcases.bi" || b == "floats.bi" || b == "libmcases.bi" || b == "libmhashes.bi" { continue; }
        ref out.push(f);
    }
    out
}

// testUefiImages: tests/uefi's programs build for UEFI as EFI applications
// (PE32+, x64, subsystem 10) that import nothing and are relocatable.
fn testUefiImages(ref rt.Ctx c, ref rt.T t) {
    let progs = uefiPrograms(c);
    if progs.len() == 0 {
        ref t.fatal("no programs in tests/uefi");
        return;
    }
    for f in progs {
        let name = short(c, f);
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, ["--target", "uefi"], f, "{dir}/prog.efi") { return; }
        let img = rt.readBytes("{dir}/prog.efi");
        if img == null {
            ref t.fatal("{name}: no prog.efi");
            return;
        }
        let pf = rt_bin.parsePe(img);
        if pf.err != "" {
            ref t.fatal("{name}: {pf.err}");
            return;
        }
        if pf.magic != 0x20b || pf.machine != rt_bin.PE_MACHINE_AMD64 || pf.subsystem != 10 {
            ref t.errorf("{name}: not an x64 EFI application (magic {pf.magic:x}, machine {pf.machine:x}, subsystem {pf.subsystem})");
        }
        if pf.ddVA.len() > 5 && pf.ddSize[5] == 0 { ref t.errorf("{name}: no base relocations"); }
        let syms = rt_bin.peImports(img, pf);
        if syms.len() > 0 { ref t.errorf("{name}: imports {syms}"); }
        rt.removeAll(dir);
    }
}

// uefiArm64Programs are tests/uefi_arm64's programs, built with
// --target uefi --arch arm64 and -I tests/uefi (floats_efi takes
// floatcases from there): each one but testio.
fn uefiArm64Programs(view rt.Ctx c) : List<str> {
    var out = List<str>();
    for f in rt.glob("{c.tests}/uefi_arm64", ".bi") {
        if rt.base(f) == "testio.bi" { continue; }
        ref out.push(f);
    }
    out
}

fn uefiArm64Flags(view rt.Ctx c) : List<str> { ["--target", "uefi", "--arch", "arm64", "-I", "{c.tests}/uefi"] }

// testUefiArm64Images: tests/uefi_arm64's programs build as AArch64 EFI
// applications (PE32+, machine 0xaa64, subsystem 10) that import nothing
// and are relocatable.
fn testUefiArm64Images(ref rt.Ctx c, ref rt.T t) {
    let progs = uefiArm64Programs(c);
    if progs.len() == 0 {
        ref t.fatal("no programs in tests/uefi_arm64");
        return;
    }
    for f in progs {
        let name = short(c, f);
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, uefiArm64Flags(c), f, "{dir}/prog.efi") { return; }
        let img = rt.readBytes("{dir}/prog.efi");
        if img == null {
            ref t.fatal("{name}: no prog.efi");
            return;
        }
        let pf = rt_bin.parsePe(img);
        if pf.err != "" {
            ref t.fatal("{name}: {pf.err}");
            return;
        }
        if pf.magic != 0x20b || pf.machine != rt_bin.PE_MACHINE_ARM64 || pf.subsystem != 10 {
            ref t.errorf("{name}: not an AArch64 EFI application (magic {pf.magic:x}, machine {pf.machine:x}, subsystem {pf.subsystem})");
        }
        if pf.ddVA.len() > 5 && pf.ddSize[5] == 0 { ref t.errorf("{name}: no base relocations"); }
        let syms = rt_bin.peImports(img, pf);
        if syms.len() > 0 { ref t.errorf("{name}: imports {syms}"); }
        rt.removeAll(dir);
    }
}

// testUefiArm64Boot boots tests/uefi_arm64's programs on QEMU's virt
// machine with AAVMF (tools/uefi/qemu-boot-arm64.sh) when the host has
// them: each must pass, and floats_efi must print what floats.bi prints
// on the host.
fn testUefiArm64Boot(ref rt.Ctx c, ref rt.T t) {
    if rt_host.hostOS() != "linux" || rt.lookPath("qemu-system-aarch64") == null {
        ref t.skip("needs qemu-system-aarch64 (and AAVMF) on Linux");
        return;
    }
    let boot = "{c.root}/tools/uefi/qemu-boot-arm64.sh";
    let host = rt.combined(rt.cmd([c.bic, "run", "--no-lint", "{c.tests}/uefi/floats.bi"]));
    if !host.ok() {
        ref t.fatal("floats.bi on the host: {host.status()}\n{host.out}");
        return;
    }
    for f in uefiArm64Programs(c) {
        let name = short(c, f);
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, uefiArm64Flags(c), f, "{dir}/prog.efi") { return; }
        let r = rt.output(rt.cmd([boot, "{dir}/prog.efi", "300"]));
        if r.code == 2 {
            ref t.skip("no AAVMF firmware: {r.err.trim()}");
            return;
        }
        if r.code != 1 {
            ref t.errorf("{name}: QEMU ended with status {r.code} (1 is a pass)\n{r.out}\n{r.err}");
            continue;
        }
        if rt.base(f) == "floats_efi.bi" {
            let at = r.out.find(host.out.sub(0, host.out.find("\n") ?? 0));
            let got = if at == null { r.out } else { r.out.sub(at, r.out.len()) };
            if got != host.out { ref t.errorf("{name} printed\n{got}\nbut on the host floats.bi printed\n{host.out}"); }
        }
        rt.removeAll(dir);
    }
}

// testUefiBoot boots tests/uefi's programs under QEMU with OVMF
// (tools/uefi/qemu-boot.sh) when the host has them: each must pass
// (isa-debug-exit status 1), and floats_efi must print what floats.bi
// prints on the host.
fn testUefiBoot(ref rt.Ctx c, ref rt.T t) {
    if rt_host.hostOS() != "linux" || rt.lookPath("qemu-system-x86_64") == null {
        ref t.skip("needs qemu-system-x86_64 (and OVMF) on Linux");
        return;
    }
    let boot = "{c.root}/tools/uefi/qemu-boot.sh";
    let host = rt.combined(rt.cmd([c.bic, "run", "--no-lint", "{c.tests}/uefi/floats.bi"]));
    if !host.ok() {
        ref t.fatal("floats.bi on the host: {host.status()}\n{host.out}");
        return;
    }
    for f in uefiPrograms(c) {
        let name = short(c, f);
        let dir = rt.tempDir(ref c);
        if !rt.build(c, ref t, ["--target", "uefi"], f, "{dir}/prog.efi") { return; }
        let r = rt.output(rt.cmd([boot, "{dir}/prog.efi", "300"]));
        if r.code == 2 {
            ref t.skip("no OVMF firmware: {r.err.trim()}");
            return;
        }
        if r.code != 1 {
            ref t.errorf("{name}: QEMU ended with status {r.code} (1 is a pass)\n{r.out}\n{r.err}");
            continue;
        }
        if rt.base(f) == "floats_efi.bi" {
            let at = r.out.find(host.out.sub(0, host.out.find("\n") ?? 0));
            let got = if at == null { r.out } else { r.out.sub(at, r.out.len()) };
            if got != host.out { ref t.errorf("{name} printed\n{got}\nbut on the host floats.bi printed\n{host.out}"); }
        }
        rt.removeAll(dir);
    }
}
