// tool_transpile: unit tests for mcpp (C++ to optimized Bismuth transpiler).

import tests.t;
import tests.toolutil;
import mcpp.tokens;
import mcpp.cppast;
import mcpp.cppparse;
import mcpp.typemap;
import mcpp.project;
import mcpp.opt;
import mcpp.emit;
import mcpp.autofix;
import mcpp.transpile;
import std.io.fs;

fn register(ref t.Suite s) {
    ref s.add("TestCppLexer");
    ref s.add("TestCppParser");
    ref s.add("TestCppTypeMapAndOpt");
    ref s.add("TestCppHeaderSourceMerge");
    ref s.add("TestCppAutofix");
    ref s.add("TestCppEndToEndCompile");
    ref s.add("TestCppPrintf");
    ref s.add("TestCppOutOfLineTemplateMembers");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestCppLexer" { TestCppLexer(ref tt); return true; }
    if name == "TestCppParser" { TestCppParser(ref tt); return true; }
    if name == "TestCppTypeMapAndOpt" { TestCppTypeMapAndOpt(ref tt); return true; }
    if name == "TestCppHeaderSourceMerge" { TestCppHeaderSourceMerge(ref tt); return true; }
    if name == "TestCppAutofix" { TestCppAutofix(ref tt); return true; }
    if name == "TestCppEndToEndCompile" { TestCppEndToEndCompile(ref tt); return true; }
    if name == "TestCppPrintf" { TestCppPrintf(ref tt); return true; }
    if name == "TestCppOutOfLineTemplateMembers" { TestCppOutOfLineTemplateMembers(ref tt); return true; }
    false
}

fn TestCppLexer(ref t.T tt) {
    let src = "#pragma once
#ifndef TEST_H
#define TEST_H
#include <vector>
#include \"core/Math.h\"
#define MAX_COUNT 1'000ULL
#if 0
this should be skipped \{ \{ unbalanced
#endif
/// Doc comment
const float PI_VAL = 3.14159f;
const char* RAW = R\"raw(\{\"ok\": true\})raw\";
#endif
";
    let res = tokens.lexCpp(src, "test.h");
    if res.includes.len() != 2 {
        ref tt.errorf("includes len = {res.includes.len()}, want 2");
        return;
    }
    if !res.includes[0].isSystem || res.includes[0].path != "vector" {
        ref tt.errorf("include[0] = {res.includes[0].path}");
    }
    if res.includes[1].isSystem || res.includes[1].path != "core/Math.h" {
        ref tt.errorf("include[1] = {res.includes[1].path}");
    }
    if res.macros.len() != 1 || res.macros[0].name != "MAX_COUNT" {
        ref tt.errorf("macros = {res.macros.len()}");
    }
    var foundFloat = false;
    var foundRaw = false;
    for tok in res.tokens {
        if tok.kind == tokens.TK_FLOAT && tok.text == "3.14159" { foundFloat = true; }
        if tok.kind == tokens.TK_RAW_STR && tok.text == "\{\"ok\": true\}" { foundRaw = true; }
    }
    if !foundFloat { ref tt.errorf("did not normalize float literal 3.14159f"); }
    if !foundRaw { ref tt.errorf("did not decode raw string literal"); }
}

fn TestCppParser(ref t.T tt) {
    let src = "
namespace cm \{
enum class Mode : uint8_t \{ Fast = 0, Safe \};

class Counter : public Base \{
public:
    Counter(int start) : m_Count(start) \{\}
    virtual void Step(int delta) override \{ m_Count += delta; \}
    int Value() const \{ return m_Count; \}
private:
    int m_Count = 0;
\};

template <typename T>
T ClampVal(T x, T lo, T hi) \{
    for (const auto& [k, v] : items) \{
        if (k > 0) break;
    \}
    switch (mode) \{
        case 1: return x;
        default: return lo;
    \}
\}
\}
";
    let unit = cppparse.parseCpp(src, "counter.h");
    if unit.notes.len() > 0 {
        ref tt.errorf("unexpected parse notes: {unit.notes[0]}");
    }
    if unit.rootDecls.len() != 1 {
        ref tt.errorf("rootDecls = {unit.rootDecls.len()}, want 1 (namespace)");
        return;
    }
    let ns = unit.tree.decls[unit.rootDecls[0]];
    if ns.kind != cppast.DK_NAMESPACE || ns.children.len() != 3 {
        ref tt.errorf("namespace children = {ns.children.len()}, want 3");
    }
}

fn TestCppTypeMapAndOpt(ref t.T tt) {
    let cpp = "
#include <vector>
#include <string>
#include <optional>
#include <variant>
#include <glm/glm.hpp>

struct Box \{
    std::vector<int> items;
    std::optional<std::string> label;
    std::variant<int, std::string> payload;

    int SumPositive() const \{
        int acc = 0;
        for (size_t i = 0; i < items.size(); ++i) \{
            if (items[i] > 0) acc += items[i];
        \}
        return acc;
    \}

    void Fill(int n) \{
        std::vector<int> tmp;
        tmp.reserve(n);
        for (int i = 0; i < n; ++i) \{
            tmp.push_back(i);
        \}
        items = tmp;
    \}
\};

std::string Describe(const std::string& name, int hp) \{
    return \"\{\" + name + \": \" + std::to_string(hp) + \"\}\";
\}
";
    let sr = transpile.transpileSource(cpp, "box.cpp", transpile.defaultOptions());
    let out = sr.source;
    if !out.contains("List<int> items") { ref tt.errorf("missing List<int> mapping:\n{out}"); }
    if !out.contains("str? label") { ref tt.errorf("missing str? mapping:\n{out}"); }
    if !out.contains("enum VariantIntText") { ref tt.errorf("missing std::variant enum:\n{out}"); }
    if !out.contains("fn sumPositive(view self) : int") { ref tt.errorf("missing view self:\n{out}"); }
    if !out.contains("fn fill(ref self, int n)") { ref tt.errorf("missing ref self:\n{out}"); }
    if !out.contains("List<int>.withCapacity(n)") { ref tt.errorf("missing withCapacity opt:\n{out}"); }
    if !out.contains("for i in 0..n") { ref tt.errorf("missing 0..n range loop opt:\n{out}"); }
    if !out.contains("for elem in self.items") { ref tt.errorf("missing element loop opt:\n{out}"); }
    if !out.contains("ref tmp.push(i)") { ref tt.errorf("missing ref on push:\n{out}"); }
    if !out.contains("\\\{") || !out.contains("\\\}") { ref tt.errorf("missing escaped braces in string interpolation:\n{out}"); }
}

fn TestCppHeaderSourceMerge(ref t.T tt) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let hPath = "{dir}/src/calc/vec_ops.h";
    let cPath = "{dir}/src/calc/vec_ops.cpp";
    fs.makeDirAll("{dir}/src/calc").or({});
    toolutil.write(hPath, "#pragma once
namespace calc \{
struct Accum \{
    int total = 0;
    void Add(int v = 1);
    int Get() const;
\};
int DoubleVal(int x);
\}
");
    toolutil.write(cPath, "#include \"calc/vec_ops.h\"
namespace calc \{
void Accum::Add(int v) \{ total += v; \}
int Accum::Get() const \{ return total; \}
int DoubleVal(int x) \{ return x * 2; \}
\}
");
    let opts = transpile.defaultOptions();
    let pm = project.loadProject(dir, opts.stripPrefixes, "", List<str>());
    if pm.modules.len() != 1 {
        ref tt.errorf("modules = {pm.modules.len()}, want 1 merged module");
        return;
    }
    let m = pm.modules[0];
    let mo = opt.analyzeModule(m, pm.sym, true);
    let er = emit.emitModule(m, pm.sym, mo, true);
    if !er.source.contains("fn add(ref self, int v = 1)") {
        ref tt.errorf("out-of-line method or default arg did not merge:\n{er.source}");
    }
    if !er.source.contains("fn get(view self) : int") {
        ref tt.errorf("const out-of-line method missing:\n{er.source}");
    }
    if !er.source.contains("fn doubleVal(int x) : int") {
        ref tt.errorf("free function missing:\n{er.source}");
    }
}

fn TestCppAutofix(ref t.T tt) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let f = "{dir}/broken.bi";
    toolutil.write(f, "fn main() \{
    let xs = List<int>();
    xs.push(42);
    let bool ok = fs.exists(\".\");
    let int n = 3;
    let f32 half = f32(n) / 2.0;
    print(\"\{xs\} \{ok\} \{half\}\");
\}
");
    var roots = List<str>();
    ref roots.push(f);
    let fx = autofix.checkAndFixFiles(roots, 6, true);
    if fx.remaining.len() != 0 {
        for r in fx.remaining {
            ref tt.errorf("remaining error: {r.file}:{r.line}:{r.col}: {r.msg}");
        }
    }
    if fx.fixesApplied < 3 {
        ref tt.errorf("expected >= 3 autofixes, got {fx.fixesApplied}");
    }
}

fn TestCppEndToEndCompile(ref t.T tt) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let inDir = "{dir}/cpp_proj";
    let outDir = "{dir}/bi_proj";
    fs.makeDirAll("{inDir}/src/math").or({});

    toolutil.write("{inDir}/CMakeLists.txt", r"cmake_minimum_required(VERSION 3.20)
project(demo VERSION 1.2.0)
add_library(demolib STATIC src/math/accum.cpp)
add_executable(demo_app src/main.cpp)
target_link_libraries(demo_app PRIVATE demolib)
");
    toolutil.write("{inDir}/src/math/accum.h", "#pragma once
#include <vector>

namespace math \{
struct Accum \{
    std::vector<int> values;
    void Add(int x);
    int Sum() const;
\};
\}
");
    toolutil.write("{inDir}/src/math/accum.cpp", "#include \"math/accum.h\"

namespace math \{
void Accum::Add(int x) \{
    values.push_back(x);
\}
int Accum::Sum() const \{
    int total = 0;
    for (size_t i = 0; i < values.size(); ++i) \{
        total += values[i];
    \}
    return total;
\}
\}
");
    toolutil.write("{inDir}/src/main.cpp", "#include <iostream>
#include \"math/accum.h\"

int main() \{
    math::Accum acc;
    for (int i = 1; i <= 4; ++i) \{
        acc.Add(i * 10);
    \}
    std::cout << \"sum=\" << acc.Sum() << std::endl;
    return 0;
\}
");

    var opts = transpile.defaultOptions();
    opts.inputDir = inDir;
    opts.outDir = outDir;
    let rep = transpile.transpileProject(opts);
    if rep.err != "" {
        ref tt.errorf("transpileProject error: {rep.err}");
        return;
    }
    if rep.remaining.len() != 0 {
        for r in rep.remaining {
            ref tt.errorf("remaining diag: {r.file}:{r.line}:{r.col}: {r.msg}");
        }
        return;
    }
    if !toolutil.isFile("{outDir}/BiMakeLists.txt") {
        ref tt.errorf("missing BiMakeLists.txt");
    }
    if !toolutil.isFile("{outDir}/all.bi") {
        ref tt.errorf("missing all.bi");
    }
    if !toolutil.isFile("{outDir}/MIGRATION_REPORT.md") {
        ref tt.errorf("missing MIGRATION_REPORT.md");
    }
    var diags = "";
    toolutil.compileFile("{outDir}/main.bi", toolutil.hostOS(), ref diags);
    if diags != "" {
        ref tt.errorf("compileFile failed on transpiled main.bi:\n{diags}");
    }
}

// printf, fprintf and puts with a literal format become print, printRaw
// and eprint of the interpolated string C would print.
fn TestCppPrintf(ref t.T tt) {
    let cpp = "#include <cstdio>
#include <string>
int main() \{
    int n = 42; double d = 3.5; std::string s = \"bi\";
    printf(\"[%5d] [%-5d] [%05d] [%x] \{%.2f\}\\n\", n, n, n, 255, d);
    printf(\"%s=%f %c%%\", s.c_str(), d, 'z');
    printf(\"%s\\n\", n > 3 ? \"big\" : \"small\");
    fprintf(stderr, \"err %ld\\n\", (long)n);
    puts(\"done\");
    return 0;
\}
";
    let sr = transpile.transpileSource(cpp, "fmt.cpp", transpile.defaultOptions());
    let out = sr.source;
    for want in ["print(\"[\{n:>5\}] [\{n:<5\}] [\{n:05\}] [\{255:x\}] \\\{\{d:.2\}\\\}\")",
        "printRaw(\"\{s\}=\{d:.6\} \{('z')\}%\")", "print(\"\{(n > 3 ? \"big\" : \"small\")\}\")", "eprint(\"err ", "print(\"done\")"] {
        if !out.contains(want) { ref tt.errorf("missing {want}:\n{out}"); }
    }
}

// DXVK defines the members of its class templates out of line, with a
// Windows calling convention between the result and the name.
fn TestCppOutOfLineTemplateMembers(ref t.T tt) {
    let src = "
template<typename ContextType>
HRESULT STDMETHODCALLTYPE D3D11CommonContext<ContextType>::QueryInterface(REFIID riid, void** ppvObject) \{
    return 0;
\}
template<typename A, typename B>
UINT WINAPI Outer<A, B>::Count() \{ return 1; \}
int __stdcall Plain(int x) \{ return x; \}
";
    let unit = cppparse.parseCpp(src, "ctx.cpp");
    if unit.notes.len() > 0 { ref tt.errorf("parse notes: {unit.notes}"); }
    var List<str> got = List<str>();
    for d in unit.rootDecls {
        let decl = unit.tree.decls[d];
        ref got.push("{decl.ownerClass}.{decl.name}");
    }
    let List<str> want = ["D3D11CommonContext.QueryInterface", "Outer.Count", ".Plain"];
    if got != want { ref tt.errorf("declarations {got}, want {want}"); }
}
