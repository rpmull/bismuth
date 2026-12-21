// comp_cinterop: compiler/cinterop_test.go, against cimport, bindgen and
// the checker. The bindgen golden files are in tests/testdata/bindgen
// (copies of compiler/testdata/bindgen); BIC_UPDATE_GOLDEN=1 rewrites them.

import tests.t;
import tests.be_help as h;
import tests.comp_help as ch;
import util;
import ast;
import checker;
import cimport;
import bindgen;
import std.io.fs;
import std.os;

// parseC parses already-preprocessed C into a C module of a new checker
// for target, the way import c and bic bindgen do after running the
// preprocessor; it returns the module's id in c.cst.
fn parseC(ref checker.Checker c, view str src, str target) : int {
    let cm = ref cimport.newCModule(ref c.cst, "h", "h.h", ".", target);
    var p = cimport.newCParser(src);
    cimport.parse(ref p, ref c.cst.mods[cm]);
    cm
}

// C types take the target's sizes: Windows is LLP64 (long and unsigned
// long are 4 bytes, wchar_t is 2), Linux and macOS are LP64.
fn TestCTypeSizesPerTarget(ref t.T tt) {
    let src = "typedef int wchar_t; typedef long off_t;
		long l(void); unsigned long ul(void); long long ll(void); unsigned long long ull(void);
		int i(void); short s(void); char c(void); unsigned char uc(void); float f(void); double d(void);
		wchar_t w(void); off_t o(void); unsigned long *p(void);";
    let List<str> fns = ["l", "ul", "w", "o", "p", "ll", "ull", "i", "s", "c", "uc", "f", "d"];
    for target in ["linux", "darwin", "windows"] {
        var want = List<str>();
        if target == "windows" {
            for x in ["i32", "u32", "u16", "i32", "*u32"] { ref want.push(x); }
        } else {
            for x in ["i64", "u64", "i32", "i64", "*u64"] { ref want.push(x); }
        }
        for x in ["i64", "u64", "i32", "i16", "i8", "u8", "f32", "f64"] { ref want.push(x); }
        var c = checker.newChecker(ast.newAst(), "", target);
        let cm = parseC(ref c, src, target);
        var k = 0;
        while k < fns.len() {
            let d = c.cst.mods[cm].funcs.get(fns[k]);
            if d < 0 {
                ref tt.errorf("{target}: no function {fns[k]}");
            } else {
                let ft = c.cst.mods[cm].dT[d];
                let got = c.typeStr(cimport.mapCType(ref c, cm, c.cst.mods[cm].tRet[ft], 0));
                if got != want[k] { ref tt.errorf("{target}: {fns[k]}() returns {got}, want {want[k]}"); }
            }
            k += 1;
        }
    }
}

// Generated bindings spell the same sizes.
fn TestBindgenTypeSizesPerTarget(ref t.T tt) {
    let src = "long a; struct S \{ long t; unsigned long u; char c; \};";
    let List<str> targets = ["linux", "darwin", "windows"];
    let List<str> wants = ["i64 t;\n    u64 u;", "i64 t;\n    u64 u;", "i32 t;\n    u32 u;"];
    let List<int> wsize = [24, 24, 12];
    let List<int> walign = [8, 8, 4];
    var k = 0;
    while k < targets.len() {
        let target = targets[k];
        var c = checker.newChecker(ast.newAst(), "", target);
        let cm = parseC(ref c, src, target);
        var g = bindgen.Bindgen {
            cm: c.cst.mods[cm], lib: "", target: target, absDir: "", names: util.StrMap.new(), nameVals: List<str>(),
            emitted: util.StrMap.new(), consts: util.StrMap.new(), notes: List<str>(), b: StrBuf.new(), section: "", outAlign: 1,
        };
        ref g.names.put("struct S", 0);
        ref g.nameVals.push("S");
        let st = g.cm.tags.get("struct S");
        bindgen.emitStruct(ref g, "S", st);
        let out = g.b.str();
        if !out.contains(wants[k]) { ref tt.errorf("{target}:\n{out}\nwant {h.quote(wants[k])}"); }
        let size = bindgen.csize(ref g, st);
        let align = g.outAlign;
        if size != wsize[k] || align != walign[k] { ref tt.errorf("{target}: struct S is {size} bytes, align {align}; want {wsize[k]}"); }
        k += 1;
    }
}

// A library named without its file links the target's file for it.
fn TestLibFilePerTarget(ref t.T tt) {
    let List<str> libs = ["gfx", "SDL2", "m", "libgfx.so", "/opt/x/libq.so.1"];
    let List<str> linux = ["libgfx.so", "libSDL2.so", "libm.so.6", "libgfx.so", "/opt/x/libq.so.1"];
    let List<str> windows = ["gfx.dll", "sdl2.dll", "ucrtbase.dll", "libgfx.so", "/opt/x/libq.so.1"];
    let List<str> darwin = ["libgfx.dylib", "libSDL2.dylib", "/usr/lib/libSystem.B.dylib", "libgfx.so", "/opt/x/libq.so.1"];
    var i = 0;
    while i < libs.len() {
        let l = cimport.libFile("linux", libs[i]);
        let w = cimport.libFile("windows", libs[i]);
        let d = cimport.libFile("darwin", libs[i]);
        if l != linux[i] { ref tt.errorf("libFile(linux, {h.quote(libs[i])}) = {h.quote(l)}, want {h.quote(linux[i])}"); }
        if w != windows[i] { ref tt.errorf("libFile(windows, {h.quote(libs[i])}) = {h.quote(w)}, want {h.quote(windows[i])}"); }
        if d != darwin[i] { ref tt.errorf("libFile(darwin, {h.quote(libs[i])}) = {h.quote(d)}, want {h.quote(darwin[i])}"); }
        i += 1;
    }
    let List<str> files = ["libgfx.so", "gfx.dll", "libgfx.dylib", "libz.so.1", "gfx"];
    let List<str> bases = ["gfx", "gfx", "gfx", "z", "gfx"];
    i = 0;
    while i < files.len() {
        let got = cimport.libBase(files[i]);
        if got != bases[i] { ref tt.errorf("libBase({h.quote(files[i])}) = {h.quote(got)}, want {h.quote(bases[i])}"); }
        i += 1;
    }
}

// link "..." accepts bare names everywhere and the target's own kind of
// file, and says what to write instead of another OS's file or an archive.
fn TestLinkNames(ref t.T tt) {
    let List<str> okLinks = ["gfx", "gfx", "-lgfx", "libgfx.so", "gfx.dll", "libgfx.dylib"];
    let List<str> okTargets = ["linux", "windows", "darwin", "linux", "windows", "darwin"];
    var i = 0;
    while i < okLinks.len() {
        var err = "";
        cimport.linkName(okLinks[i], ".", okTargets[i], ref err);
        if err != "" { ref tt.errorf("link {h.quote(okLinks[i])} for {okTargets[i]}: {err}"); }
        i += 1;
    }
    let List<str> badLinks = ["libgfx.so", "libgfx.so", "gfx.dll", "stb_image.o", "libfoo.a"];
    let List<str> badTargets = ["windows", "darwin", "linux", "linux", "linux"];
    let List<str> badWants = ["write link \"gfx\" to link gfx.dll", "write link \"gfx\" to link libgfx.dylib", "names a Windows library", "shared libraries only", "shared libraries only"];
    i = 0;
    while i < badLinks.len() {
        var err = "";
        cimport.linkName(badLinks[i], ".", badTargets[i], ref err);
        if !err.contains(badWants[i]) { ref tt.errorf("link {h.quote(badLinks[i])} for {badTargets[i]}: got {h.quote(err)}, want it to say {h.quote(badWants[i])}"); }
        i += 1;
    }
}

fn TestIsGenerated(ref t.T tt) {
    let List<str> srcs = [
        "// Code generated by bic bindgen from gfx.h; DO NOT EDIT.\nstruct X \{\}",
        "// Code generated by hand. DO NOT EDIT.\r\n",
        "// generated\n",
        "fn main() \{\}",
        "\n// Code generated by bic bindgen from gfx.h; DO NOT EDIT.\n",
    ];
    let List<bool> wants = [true, true, false, false, false];
    var i = 0;
    while i < srcs.len() {
        let got = checker.isGenerated(srcs[i]);
        if got != wants[i] { ref tt.errorf("isGenerated({h.quote(srcs[i])}) = {got}"); }
        i += 1;
    }
}

// Generated files are not linted (their names are C's); others are.
fn TestGeneratedFilesSkipLint(ref t.T tt) {
    let gen = "// Code generated by bic bindgen from gfx.h; DO NOT EDIT.\n\n@link(\"gfx\") extern c fn Init_Window(i32 w);\nconst maxFrames = 3;\n";
    let cut = gen.find("\n\n") ?? 0;
    let hand = gen.sub(cut, gen.len()).replace("Init_Window", "Other_Name");
    let dir = ch.writeFiles(tt, ["gfx.bi", "hand.bi", "main.bi"], [gen, hand, "import gfx;\nimport hand;\nfn main() \{ print(\"\{gfx.maxFrames\}\"); \}\n"]);
    let res = ch.compileFile("{dir}/main.bi", "linux", ch.config());
    h.cleanup(dir);
    let msg = res.diags();
    if res.hasErrors() {
        ref tt.errorf(msg);
        return;
    }
    if msg.contains("gfx.bi") { ref tt.errorf("generated file was linted:\n{msg}"); }
    if !msg.contains("hand.bi") || !msg.contains("Other_Name") { ref tt.errorf("hand-written file was not linted:\n{msg}"); }
}

// import m picks m.bi, else the target's m_<os>.bi (m_unix.bi for Linux and
// macOS), as bindgen writes them when bindings differ between targets.
fn TestPerTargetModuleFiles(ref t.T tt) {
    let dir = ch.writeFiles(tt, ["m_windows.bi", "m_unix.bi", "main.bi"], ["const WHO = \"windows\";\n", "const WHO = \"unix\";\n", "import m;\nfn main() \{ print(m.WHO); \}\n"]);
    let List<str> targets = ["linux", "darwin", "windows"];
    let List<str> wants = ["unix", "unix", "windows"];
    var i = 0;
    while i < targets.len() {
        let res = ch.compileFile("{dir}/main.bi", targets[i], ch.noLint());
        if res.hasErrors() {
            ref tt.errorf("{targets[i]}: {res.diags()}");
            break;
        }
        if !res.irText().contains(wants[i]) { ref tt.errorf("{targets[i]}: m_{wants[i]}.bi was not used"); }
        i += 1;
    }
    h.cleanup(dir);
}

// Without a C compiler, import c says how to build without one.
fn TestImportCWithoutCC(ref t.T tt) {
    let dir = ch.writeFiles(tt, ["gfx.h", "main.bi"], ["int f(void);\n", "import c \"gfx.h\" as g link \"gfx\";\nfn main() \{ print(\"\{g.f()\}\"); \}\n"]);
    var cfg = ch.config();
    cfg.cc = "{dir}/no-such-cc";
    let res = ch.compileFile("{dir}/main.bi", "linux", cfg);
    h.cleanup(dir);
    let msg = res.diags();
    for want in ["needs a C compiler", "bic bindgen gfx.h -o gfx.bi", "import gfx;"] {
        if !msg.contains(want) { ref tt.errorf("missing {h.quote(want)} in:\n{msg}"); }
    }
}

// A struct literal of constants is a constant; anything else is not.
fn TestStructConsts(ref t.T tt) {
    let src = "struct C \{ u8 r; u8 a = 255; \}
const RED = C \{ r: 230 \};
fn f() : u8 \{ 1 \}
const BAD = C \{ r: f() \};
fn main() \{ print(\"\{RED.r\} \{BAD.r\}\"); \}
";
    let dir = ch.writeFiles(tt, ["main.bi"], [src]);
    let res = ch.compileFile("{dir}/main.bi", "linux", ch.noLint());
    h.cleanup(dir);
    let msg = res.diags();
    if !msg.contains("const BAD must be a compile-time constant") || msg.contains("const RED") { ref tt.errorf("got:\n{msg}"); }
}

// core.fnAddr hands C a function with C's convention: on the Win64
// targets (windows, uefi, osmx) a plain Bismuth function gets a wrapper
// with it; an export c fn has it already, and elsewhere the two agree.
fn TestFnAddrCConvention(ref t.T tt) {
    let src = "fn add(i64 a, i64 b) : i64 \{ a + b \}
export c fn twice(i64 a) : i64 \{ a * 2 \}
fn main() \{
    let p = core.fnAddr(add);
    let q = core.fnAddr(twice);
    print(\"\{core.bitcast<u64>(p) != 0\} \{core.bitcast<u64>(q) != 0\}\");
\}
";
    let dir = ch.writeFiles(tt, ["main.bi"], [src]);
    for target in ["linux", "darwin", "windows", "uefi", "osmx"] {
        let res = ch.compileFile("{dir}/main.bi", target, ch.noLint());
        if res.hasErrors() {
            ref tt.errorf("{target}: {res.diags()}");
            continue;
        }
        let ir = res.irText();
        let win = target == "windows" || target == "uefi" || target == "osmx";
        if win != ir.contains("@cabi.add") { ref tt.errorf("{target}: wrapper for add: want {win}, got:\n{ir}"); }
        if ir.contains("cabi.twice") { ref tt.errorf("{target}: an export c fn got a wrapper:\n{ir}"); }
    }
    h.cleanup(dir);
}

// core.stackAlloc is the backend's StackAlloc (stack memory released at
// return) on x86-64 Linux and OSMX, and a heap call elsewhere (#860).
fn TestStackAllocTargets(ref t.T tt) {
    let src = "fn f(int n) : int unsafe \{
    let p = mem.cast<int>(core.stackAlloc(n * 8));
    p[0] = n;
    p[0]
\}
fn main() \{ print(\"\{f(3)\}\"); \}
";
    let dir = ch.writeFiles(tt, ["main.bi"], [src]);
    for target in ["linux", "darwin", "windows", "uefi", "osmx"] {
        let res = ch.compileFile("{dir}/main.bi", target, ch.noLint());
        if res.hasErrors() {
            ref tt.errorf("{target}: {res.diags()}");
            continue;
        }
        let ir = res.irText();
        let at = ir.find("func @main.f(") ?? -1;
        if at < 0 {
            ref tt.errorf("{target}: no main.f in the IR");
            continue;
        }
        let rest = ir.sub(at, ir.len());
        let body = rest.sub(0, rest.find("\n\}") ?? rest.len());
        let stack = target == "linux" || target == "osmx";
        if stack != body.contains(" = StackAlloc ") { ref tt.errorf("{target}: StackAlloc: want {stack}, got:\n{body}"); }
    }
    h.cleanup(dir);
}

fn haveCC() : bool { h.lookPath(cimport.defaultCC()) != "" }

// bindgen translates macros that are integer expressions of other macros,
// <stdint.h>'s UINT64_C and function-like macros the preprocessor expands,
// typed by C's rules (#534).
fn TestBindgenMacroExpressions(ref t.T tt) {
    if !haveCC() {
        ref tt.skip("no C compiler");
        return;
    }
    let dir = h.tempDir(tt);
    h.writeFile("{dir}/m.h", "#include <stdint.h>
#define A 1
#define B 2
#define C1 (A | B)
#define C2 (0 | A | B)
#define BIG UINT64_C(0x8000000000000000)
#define D(x) ((x)<<4)
#define E (D(3))
#define LATER (C1 << LATER2)
#define LATER2 2
#define TOP ((uint32_t)1 << 31)
#define NEGU (-1u)
#define ALL (~(uint64_t)0 >> 4)
#define PICK (A > B ? 7 : 9)
#define NARROW ((uint16_t)-1)
#define DIVZ (1 / 0)
");
    var o = bindgen.newBindgenOptions();
    o.target = "linux";
    o.header = "{dir}/m.h";
    o.command = "bic bindgen m.h";
    var notes = List<str>();
    var err = "";
    let src = bindgen.bindgen(o, ref notes, ref err);
    h.cleanup(dir);
    if err != "" {
        ref tt.errorf(err);
        return;
    }
    let List<str> want = [
        "const A = 1;", "const B = 2;", "const C1 = 3;", "const C2 = 3;", "const u64 BIG = 9223372036854775808;", "const E = 48;",
        "const LATER = 12;", "const u32 TOP = 2147483648;", "const u32 NEGU = 4294967295;", "const u64 ALL = 1152921504606846975;",
        "const PICK = 9;", "const NARROW = 65535;",
    ];
    for w in want {
        if !src.contains("\n{w}\n") { ref tt.errorf("missing {w} in:\n{src}"); }
    }
    if src.contains("DIVZ") { ref tt.errorf("DIVZ (a division by zero) was translated:\n{src}"); }
    let msg = notes.join("\n");
    if !msg.contains("macro DIVZ") || notes.len() != 1 { ref tt.errorf("notes:\n{msg}"); }
}

// bic bindgen on tests/testdata/bindgen/widgets.h matches the golden files
// for each target, and the bindings compile.
fn TestBindgenGolden(ref t.T tt) {
    if !haveCC() {
        ref tt.skip("no C compiler");
        return;
    }
    let tdir = "tests/testdata/bindgen";
    let hdr = "{tdir}/widgets.h";
    let update = (os.env("BIC_UPDATE_GOLDEN") ?? "") != "";
    let List<str> targets = ["linux", "windows", "darwin"];
    let List<str> flags = ["linux", "windows", "macos"];
    var i = 0;
    while i < targets.len() {
        let target = targets[i];
        var o = bindgen.newBindgenOptions();
        o.target = target;
        o.header = hdr;
        o.command = "bic bindgen --target {flags[i]} widgets.h";
        var notes = List<str>();
        var err = "";
        let src = bindgen.bindgen(o, ref notes, ref err);
        if err != "" {
            ref tt.errorf(err);
            return;
        }
        let golden = "{tdir}/widgets_{target}.bi";
        if update { h.writeFile(golden, src); }
        let want = match fs.readText(golden) {
            Ok(s) => s,
            Err(_) => {
                ref tt.errorf("cannot read {golden}");
                return;
            },
        };
        if src != want { ref tt.errorf("{target}: bindings differ from {golden} (BIC_UPDATE_GOLDEN=1 rewrites it):\n{src}"); }
        i += 1;
    }
    // the bindings compile for each target and lay structs out as C does
    let dir = h.tempDir(tt);
    for f in ["widgets_linux.bi", "widgets_windows.bi", "widgets_darwin.bi"] { h.writeFile("{dir}/{f}", fs.readText("{tdir}/{f}").or("")); }
    let List<int> s0 = [64, 64, 56];
    let List<int> s1 = [56, 56, 48];
    let List<str> ctargets = ["linux", "darwin", "windows"];
    i = 0;
    while i < ctargets.len() {
        let main = "import widgets as w;\ncomptime assert sizeof(w.Info) == {s0[i]};\ncomptime assert offsetof(w.Info, label) == {s1[i]};\ncomptime assert sizeof(w.Value) == 8;\nfn main() \{ print(\"\{w.WIDGETS_VERSION\} \{w.FLAGS\} \{w.DEFAULT_SIZE.w\} \{w.SHAPE_LINE\}\"); unsafe \{ w.widget_free(w.widget_new(\"a\", w.SHAPE_BOX)); \} \}\n";
        h.writeFile("{dir}/main.bi", main);
        let res = ch.compileFile("{dir}/main.bi", ctargets[i], ch.config());
        let msg = res.diags();
        if msg != "" { ref tt.errorf("{ctargets[i]}:\n{msg}"); }
        i += 1;
    }
    h.cleanup(dir);
}
