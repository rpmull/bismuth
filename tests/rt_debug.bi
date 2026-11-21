// rt_debug: debug information (#12, tests/debuginfo_test.go):
// tests/debug/game.bi built as --debug builds it (-Og, debug information)
// for each target. The DWARF line table is read with rt_dwarf.bi and
// compared with llvm-dwarfdump's and readelf's decoding; gdb and lldb
// (when installed) break on a source line and show the backtrace and
// variables; the PDB of a Windows build is checked with llvm-pdbutil
// (when installed).

import rt;
import rt_bin;
import rt_dwarf;
import rt_targets;

// Built is a debug build: the image (and, for Windows, the PDB) and where
// the executable is.
struct Built {
    List<u8> img = [];
    List<u8>? pdb = null;
    str exe = "";
    str dir = "";
}

// debugBuild compiles debug/game.bi as --debug does (with debug false:
// -Og without -g, which keeps the frame pointers).
fn debugBuild(ref rt.Ctx c, ref rt.T t, str target, str arch, bool debug, str name = "") : Built? {
    let dir = rt.tempDir(ref c);
    var exeName = name;
    if exeName == "" { exeName = target == "windows" ? "game.exe" : "game"; }
    let exe = "{dir}/{exeName}";
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.push("build");
    ref argv.push("--no-lint");
    ref argv.push(debug ? "--debug" : "-Og");
    ref argv.push("--target");
    ref argv.push(target == "darwin" ? "macos" : target);
    if arch != "" {
        ref argv.push("--arch");
        ref argv.push(arch);
    }
    ref argv.push("-o");
    ref argv.push(exe);
    ref argv.push("debug/game.bi");
    var cm = rt.cmd(argv);
    cm.dir = c.tests;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("{rt.describe(cm)}: {r.status()}\n{r.out}");
        return null;
    }
    let img = rt.readBytes(exe);
    if img == null {
        ref t.fatal("no image at {exe}");
        return null;
    }
    var b = Built { img: img, exe: exe, dir: dir };
    if target == "windows" { b.pdb = rt.readBytes("{dir}/game.pdb"); }
    b
}

fn elfDwarf(view List<u8> img, view rt_bin.Elf f) : rt_dwarf.Dwarf {
    var d = rt_dwarf.Dwarf {};
    let info = rt_bin.elfSection(f, ".debug_info");
    if info != null { d.info = rt_bin.elfSecData(img, info); }
    let ab = rt_bin.elfSection(f, ".debug_abbrev");
    if ab != null { d.abbrev = rt_bin.elfSecData(img, ab); }
    let line = rt_bin.elfSection(f, ".debug_line");
    if line != null { d.line = rt_bin.elfSecData(img, line); }
    let strs = rt_bin.elfSection(f, ".debug_str");
    if strs != null { d.strs = rt_bin.elfSecData(img, strs); }
    let ls = rt_bin.elfSection(f, ".debug_line_str");
    if ls != null { d.lineStrs = rt_bin.elfSecData(img, ls); }
    d
}

fn machoDwarf(view List<u8> img, view rt_bin.Macho m) : rt_dwarf.Dwarf {
    var d = rt_dwarf.Dwarf {};
    let info = rt_bin.machoSection(m, "__DWARF", "__debug_info");
    if info != null { d.info = rt_bin.slice(img, info.off, info.size); }
    let ab = rt_bin.machoSection(m, "__DWARF", "__debug_abbrev");
    if ab != null { d.abbrev = rt_bin.slice(img, ab.off, ab.size); }
    let line = rt_bin.machoSection(m, "__DWARF", "__debug_line");
    if line != null { d.line = rt_bin.slice(img, line.off, line.size); }
    let strs = rt_bin.machoSection(m, "__DWARF", "__debug_str");
    if strs != null { d.strs = rt_bin.slice(img, strs.off, strs.size); }
    d
}

// LineRow is a line table row of game.bi.
struct LineRow {
    int addr;
    int line;
}

// sourceRows returns the line table rows for game.bi; null after a fatal
// error.
fn sourceRows(ref rt.T t, view rt_dwarf.Dwarf d, view rt_dwarf.Info info) : List<LineRow>? {
    var rows = List<LineRow>();
    for e in info.dies {
        if e.depth != 0 || e.tag != rt_dwarf.TAG_COMPILE_UNIT { continue; }
        if e.stmtList < 0 {
            ref t.fatal("line table: a compile unit without one");
            return null;
        }
        let lt = rt_dwarf.readLines(d, e.stmtList, e.compDir);
        if lt.err != "" {
            ref t.fatal("line table: {lt.err}");
            return null;
        }
        for le in lt.rows {
            if !le.endSeq && le.file.endsWith("game.bi") && le.line > 0 { ref rows.push(LineRow { addr: le.addr, line: le.line }); }
        }
    }
    rows
}

fn fmtRows(view List<LineRow> rows) : str {
    var b = StrBuf.new();
    ref b.write("[");
    var first = true;
    for r in rows {
        if !first { ref b.write(" "); }
        first = false;
        ref b.write("\{{r.addr} {r.line}\}");
    }
    ref b.write("]");
    ref b.take()
}

// checkDWARF checks the line table and the functions and variables and
// returns the rows; null after a fatal error.
fn checkDWARF(ref rt.T t, view rt_dwarf.Dwarf d) : List<LineRow>? {
    if d.info.len() == 0 || d.abbrev.len() == 0 || d.line.len() == 0 {
        ref t.fatal("no DWARF in the image (.debug_info {d.info.len()}, .debug_abbrev {d.abbrev.len()}, .debug_line {d.line.len()} bytes)");
        return null;
    }
    let info = rt_dwarf.readInfo(d);
    if info.err != "" {
        ref t.fatal(info.err);
        return null;
    }
    let maybeRows = sourceRows(ref t, d, info);
    if maybeRows == null { return null; }
    let rows = maybeRows;
    for want in [11, 12, 13, 18, 19, 21, 25, 26, 27, 29] {
        var found = false;
        for r in rows {
            if r.line == want { found = true; }
        }
        if !found { ref t.errorf("no line table row for game.bi:{want} (rows {fmtRows(rows)})"); }
    }
    var fnames = List<str>();
    var flo = List<int>();
    var fhi = List<int>();
    var vars = List<str>();
    var cur = "";
    for e in info.dies {
        if e.tag == rt_dwarf.TAG_SUBPROGRAM {
            cur = e.name;
            let hi = e.highIsOffset ? e.lowpc + e.highpc : (e.hasHigh ? e.highpc : e.lowpc);
            let i = fnames.indexOf(cur);
            if i != null {
                flo[i] = e.lowpc;
                fhi[i] = hi;
            } else {
                ref fnames.push(cur);
                ref flo.push(e.lowpc);
                ref fhi.push(hi);
            }
        } else if e.tag == rt_dwarf.TAG_VARIABLE || e.tag == rt_dwarf.TAG_FORMAL_PARAMETER {
            if e.hasLocation { ref vars.push("{cur}.{e.name}"); }
        }
    }
    for f in ["game.main", "game.sum", "game.damage"] {
        let i = fnames.indexOf(f);
        if i == null || fhi[i] <= flo[i] { ref t.errorf("no subprogram {f} with a code range"); }
    }
    for v in ["game.sum.n", "game.sum.total", "game.sum.i", "game.damage.p", "game.damage.amount",
            "game.damage.before", "game.main.p", "game.main.d", "game.main.s", "game.main.ratio"] {
        if !rt_bin.hasStr(vars, v) { ref t.errorf("no location for {v}"); }
    }
    // the rows of game.sum's loop body lie inside game.sum
    let si = fnames.indexOf("game.sum");
    var inside = false;
    if si != null {
        for r in rows {
            if r.line == 19 && r.addr >= flo[si] && r.addr < fhi[si] { inside = true; }
        }
    }
    if !inside { ref t.errorf("game.bi:19 is not inside game.sum"); }
    rows
}

fn sortRows(view List<LineRow> rows) : List<LineRow> {
    rows.sortBy((a, b) => a.addr < b.addr || (a.addr == b.addr && a.line < b.line))
}

fn sameRows(view List<LineRow> a, view List<LineRow> b) : bool {
    if a.len() != b.len() { return false; }
    let x = sortRows(a);
    let y = sortRows(b);
    for i in 0..x.len() {
        if x[i].addr != y[i].addr || x[i].line != y[i].line { return false; }
    }
    true
}

// checkWithTools decodes the line table with llvm-dwarfdump, which prints
// "address line column file ..." rows, and readelf, and compares them with
// rt_dwarf's.
fn checkWithTools(ref rt.T t, str exe, view List<LineRow> rows) {
    let dd = rt.lookPath("llvm-dwarfdump");
    if dd != null {
        let v = rt.combined(rt.cmd([dd, "--verify", exe]));
        if !v.ok() || !v.out.contains("No errors.") { ref t.errorf("llvm-dwarfdump --verify: {v.ok() ? "<nil>" : v.status()}\n{v.out}"); }
        let o = rt.output(rt.cmd([dd, "--debug-line", exe]));
        if !o.ok() {
            ref t.fatal("llvm-dwarfdump --debug-line: {o.status()}\n{o.err}");
            return;
        }
        // file 1 is game.bi (the program's own file comes first)
        var got = List<LineRow>();
        for line in o.out.split("\n") {
            if !line.startsWith("0x") { continue; }
            let f = rt.fields(line);
            if f.len() < 5 || !rt.isHex(f[0].sub(2, f[0].len())) || !rt.isDigits(f[1]) || !rt.isDigits(f[2]) || !rt.isDigits(f[3]) { continue; }
            let l = rt.atoi(f[1]);
            if f[3] == "1" && l > 0 { ref got.push(LineRow { addr: rt.parseHex(f[0].sub(2, f[0].len())), line: l }); }
        }
        if !sameRows(got, rows) { ref t.errorf("llvm-dwarfdump's line table differs from rt_dwarf's:\n{fmtRows(got)}\n{fmtRows(rows)}"); }
    } else {
        ref t.log("llvm-dwarfdump not installed");
    }
    let re = rt.lookPath("readelf");
    if re != null && !exe.endsWith(".macho") {
        let o = rt.combined(rt.cmd([re, "--debug-dump=decodedline", exe]));
        if !o.ok() {
            ref t.fatal("readelf: {o.status()}\n{o.out}");
            return;
        }
        // "game.bi   19   0x10a2   x" rows
        var got = List<LineRow>();
        for line in o.out.split("\n") {
            if line == "" || line.startsWith(" ") || line.startsWith("\t") { continue; }
            let f = rt.fields(line);
            if f.len() < 3 || !f[0].endsWith("game.bi") || !rt.isDigits(f[1]) || !f[2].startsWith("0x") { continue; }
            let hex = f[2].sub(2, f[2].len());
            if !rt.isHex(hex) { continue; }
            let l = rt.atoi(f[1]);
            if l > 0 { ref got.push(LineRow { addr: rt.parseHex(hex), line: l }); }
        }
        if !sameRows(got, rows) { ref t.errorf("readelf's line table differs from rt_dwarf's:\n{fmtRows(got)}\n{fmtRows(rows)}"); }
    }
}

fn testDebugInfoELF(ref rt.Ctx c, ref rt.T t) {
    let b = debugBuild(ref c, ref t, "linux", "", true);
    if b == null { return; }
    let f = rt_bin.parseElf(b.img);
    if f.err != "" {
        ref t.fatal(f.err);
        return;
    }
    for s in f.secs {
        if s.name.startsWith(".debug_") && s.flags & rt_bin.SHF_ALLOC != 0 { ref t.errorf("{s.name} is loaded at run time"); }
    }
    let rows = checkDWARF(ref t, elfDwarf(b.img, f));
    if rows == null { return; }
    checkWithTools(ref t, b.exe, rows);
}

fn testNoDebugInfoByDefault(ref rt.Ctx c, ref rt.T t) {
    let b = debugBuild(ref c, ref t, "linux", "", false);
    if b == null { return; }
    let f = rt_bin.parseElf(b.img);
    if f.err != "" {
        ref t.fatal(f.err);
        return;
    }
    for s in f.secs {
        if s.name.startsWith(".debug") { ref t.errorf("a build without -g has {s.name}"); }
    }
    // the code is the same with and without debug information
    let d = debugBuild(ref c, ref t, "linux", "", true);
    if d == null { return; }
    let df = rt_bin.parseElf(d.img);
    let ta = rt_bin.elfSection(f, ".text");
    let tb = rt_bin.elfSection(df, ".text");
    if ta == null || tb == null {
        ref t.fatal("no .text section");
        return;
    }
    if !rt_bin.sameBytes(rt_bin.elfSecData(b.img, ta), rt_bin.elfSecData(d.img, tb)) { ref t.errorf("debug information changed the code"); }
}

fn testDebugInfoARM64(ref rt.Ctx c, ref rt.T t) {
    let b = debugBuild(ref c, ref t, "linux", "arm64", true);
    if b == null { return; }
    let f = rt_bin.parseElf(b.img);
    if f.err != "" {
        ref t.fatal(f.err);
        return;
    }
    let rows = checkDWARF(ref t, elfDwarf(b.img, f));
    if rows == null { return; }
    checkWithTools(ref t, b.exe, rows);
}

fn testDebugInfoMachO(ref rt.Ctx c, ref rt.T t) {
    let b = debugBuild(ref c, ref t, "darwin", "", true, "game.macho");
    if b == null { return; }
    let m = rt_bin.parseMacho(b.img);
    if m.err != "" {
        ref t.fatal(m.err);
        return;
    }
    var segs = List<str>();
    for s in m.segs {
        ref segs.push(s.name);
        if s.name == "__DWARF" && (s.prot != 0 || s.maxprot != 0) { ref t.errorf("__DWARF is mapped with protection {s.prot}/{s.maxprot}"); }
    }
    let got = segs.join(" ");
    if got != "__PAGEZERO __TEXT __DATA_CONST __DATA __DWARF __LINKEDIT" { ref t.errorf("segments: {got}"); }
    if !rt_targets.checkSignature(ref t, "debug/game.bi", b.img) { return; }
    let rows = checkDWARF(ref t, machoDwarf(b.img, m));
    if rows == null { return; }
    checkWithTools(ref t, b.exe, rows);
}

fn testDebugInfoPDB(ref rt.Ctx c, ref rt.T t) {
    let b = debugBuild(ref c, ref t, "windows", "", true);
    if b == null { return; }
    let maybePdb = b.pdb;
    if maybePdb == null {
        ref t.fatal("no PDB");
        return;
    }
    let pdb = maybePdb;
    if !rt_bin.hasPrefix(pdb, "Microsoft C/C++ MSF 7.00\r\n\x1aDS") {
        ref t.fatal("not an MSF 7.0 file");
        return;
    }
    let f = rt_bin.parsePe(b.img);
    if f.err != "" {
        ref t.fatal(f.err);
        return;
    }
    if f.ddVA.len() < 7 || f.ddSize[6] != 28 {
        ref t.fatal("debug directory: {f.ddVA.len() >= 7 ? f.ddSize[6] : -1} bytes");
        return;
    }
    let va = f.ddVA[6];
    var rsds = List<u8>();
    for s in f.secs {
        if va >= s.va && va < s.va + s.vsize {
            let e = s.rawOff + va - s.va;
            if rt_bin.le32(b.img, e + 12) != 2 {
                ref t.fatal("not a CodeView entry");
                return;
            }
            let raw = rt_bin.le32(b.img, e + 24);
            let n = rt_bin.le32(b.img, e + 16);
            rsds = rt_bin.slice(b.img, raw, n);
        }
    }
    if !rt_bin.hasPrefix(rsds, "RSDS") || !rt_bin.hasSuffix(rsds, "game.pdb\x00") {
        ref t.fatal("CodeView record {rt.quote(rt_bin.text(rsds, 0, rsds.len()))}");
        return;
    }
    let util = rt.lookPath("llvm-pdbutil");
    if util == null {
        ref t.skip("llvm-pdbutil not installed");
        return;
    }
    let r = rt.combined(rt.cmd([util, "dump", "--all", "{b.dir}/game.pdb"]));
    if !r.ok() || r.out.contains("rror") {
        ref t.fatal("llvm-pdbutil dump --all: {r.ok() ? "<nil>" : r.status()}\n{r.out}");
        return;
    }
    let s = r.out;
    let guid = rt_bin.slice(rsds, 4, 16);
    for w in ["S_LPROC32 [size = 48] `game.sum`", "S_LOCAL [size = 16] `total`", "S_DEFRANGE_REGISTER",
            "S_PUB32", "`game.damage`", "LF_STRUCTURE", "`Player`", "Age: 1", guidString(guid).toUpper()] {
        if !s.contains(w) { ref t.errorf("llvm-pdbutil dump --all has no {rt.quote(w)}"); }
    }
    // line tables: game.sum's loop body
    if !hasLineRow(s, "19") { ref t.errorf("no row for game.bi:19 in\n{s}"); }
}

fn isWordByte(u8 ch) : bool {
    (ch >= u8(48) && ch <= u8(57)) || (ch >= u8(65) && ch <= u8(90)) || (ch >= u8(97) && ch <= u8(122)) || ch == u8(95)
}

// hasLineRow looks for `\bLINE [0-9A-F]{8}\b`.
fn hasLineRow(view str s, view str line) : bool {
    let pat = "{line} ";
    var from = 0;
    loop {
        let i = s.find(pat, from) ?? -1;
        if i < 0 { return false; }
        from = i + 1;
        if i > 0 && isWordByte(s.byteAt(i - 1)) { continue; }
        let h = i + pat.len();
        if h + 8 > s.len() { continue; }
        var ok = true;
        for k in 0..8 {
            let ch = s.byteAt(h + k);
            if !((ch >= u8(48) && ch <= u8(57)) || (ch >= u8(65) && ch <= u8(70))) { ok = false; }
        }
        if !ok { continue; }
        if h + 8 < s.len() && isWordByte(s.byteAt(h + 8)) { continue; }
        return true;
    }
}

fn hex2(view List<u8> b) : str {
    let digits = "0123456789abcdef";
    var sb = StrBuf.new();
    for x in b {
        ref sb.writeByte(digits.byteAt(int(x >> 4)));
        ref sb.writeByte(digits.byteAt(int(x & u8(15))));
    }
    ref sb.take()
}

// guidString formats a GUID as {XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}, as
// the Go harness did (the first group without leading zeros).
fn guidString(view List<u8> g) : str {
    let first = rt_bin.le32(g, 0);
    var b = StrBuf.new();
    ref b.write("\{");
    ref b.write("{first:08x}");
    ref b.write("-");
    ref b.write(hex2([g[5], g[4]]));
    ref b.write("-");
    ref b.write(hex2([g[7], g[6]]));
    ref b.write("-");
    ref b.write(hex2(rt_bin.slice(g, 8, 2)));
    ref b.write("-");
    ref b.write(hex2(rt_bin.slice(g, 10, 6)));
    ref b.write("\}");
    ref b.take()
}

// testDebugLLDB does what testDebugGDB does in lldb, stepping over a line.
fn testDebugLLDB(ref rt.Ctx c, ref rt.T t) {
    if c.goos != "linux" || c.goarch != "amd64" {
        ref t.skip("runs x86-64 Linux executables");
        return;
    }
    let lldb = rt.lookPath("lldb");
    if lldb == null {
        ref t.skip("lldb not installed");
        return;
    }
    let b = debugBuild(ref c, ref t, "linux", "", true);
    if b == null { return; }
    var cm = rt.cmd([lldb, "--no-lldbinit", "--batch", "-o", "breakpoint set -f game.bi -l 19", "-o", "run",
        "-o", "frame variable", "-o", "thread step-over", "-o", "thread step-over", "-o", "frame variable",
        "-o", "process kill", b.exe]);
    cm.dir = b.dir;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("lldb: {r.status()}\n{r.out}");
        return;
    }
    for want in ["game.sum(n=10) at game.bi:19", "total = 0\n(long) i = 0",
            "game.sum(n=10) at game.bi:18",   // stepped to the loop's back edge
            "total = 0\n(long) i = 1"] {
        if !r.out.contains(want) { ref t.errorf("lldb output has no {rt.quote(want)}:\n{r.out}"); }
    }
}

// testDebugGDB breaks on a source line in gdb and checks the backtrace and
// the variables.
fn testDebugGDB(ref rt.Ctx c, ref rt.T t) {
    if c.goos != "linux" || c.goarch != "amd64" {
        ref t.skip("runs x86-64 Linux executables");
        return;
    }
    let gdb = rt.lookPath("gdb");
    if gdb == null {
        ref t.skip("gdb not installed");
        return;
    }
    let b = debugBuild(ref c, ref t, "linux", "", true);
    if b == null { return; }
    var cm = rt.cmd([gdb, "-nx", "-batch",
        "-ex", "break game.bi:19", "-ex", "run", "-ex", "bt", "-ex", "info args", "-ex", "info locals",
        "-ex", "continue", "-ex", "continue", "-ex", "print total", "-ex", "print i",
        "-ex", "break game.bi:12", "-ex", "delete 1", "-ex", "run", "-ex", "print p.hp", "-ex", "print amount",
        "-ex", "next", "-ex", "print p.hp", "-ex", "print before",
        "-ex", "break game.bi:29", "-ex", "continue", "-ex", "info locals", "-ex", "kill", b.exe]);
    cm.dir = b.dir;
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("gdb: {r.status()}\n{r.out}");
        return;
    }
    for want in ["Breakpoint 1, game.sum (n=10) at ",
            "game.bi:19",
            "#1  0x", "in game.main () at ",
            "n = 10", "total = 0\ni = 0",
            "$1 = 2\n$2 = 2",   // third time round: total = 0 + 0 + 2
            "game.damage (p=..., amount=30) at ",
            "$3 = 100\n$4 = 30",
            "13\t    return before - p.hp;",
            "$5 = 70\n$6 = 100",
            "d = 30\ns = 90\nratio = 0.25"] {
        if !r.out.contains(want) { ref t.errorf("gdb output has no {rt.quote(want)}:\n{r.out}"); }
    }
}
