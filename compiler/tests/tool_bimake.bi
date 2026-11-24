// tool_bimake: bimake (mbimake), the build tool for BiMakeLists.txt: its
// CMake language, the targets and import folders a project gives, the
// folders the language server takes from it, and a build with bic.

import tests.t;
import tests.toolutil;
import mbimake.lists;
import mbimake.eval;
import mbimake.make;
import mlsp.server;
import mlsp.pos;
import mlsp.rpc;
import stdpack;
import std.encoding.json;
import std.io.fs;
import std.os;
import std.os.process;

fn register(ref t.Suite s) {
    ref s.add("TestBimakeParse");
    ref s.add("TestBimakeLanguage");
    ref s.add("TestBimakeTargets");
    ref s.add("TestBimakeErrors");
    ref s.add("TestBimakeImportDirs");
    ref s.add("TestBimakeLanguageServer");
    ref s.add("TestBimakeBuild");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestBimakeParse" { TestBimakeParse(ref tt); return true; }
    if name == "TestBimakeLanguage" { TestBimakeLanguage(ref tt); return true; }
    if name == "TestBimakeTargets" { TestBimakeTargets(ref tt); return true; }
    if name == "TestBimakeErrors" { TestBimakeErrors(ref tt); return true; }
    if name == "TestBimakeImportDirs" { TestBimakeImportDirs(ref tt); return true; }
    if name == "TestBimakeLanguageServer" { TestBimakeLanguageServer(ref tt); return true; }
    if name == "TestBimakeBuild" { TestBimakeBuild(ref tt); return true; }
    false
}

fn slash(view str p) : str { eval.norm(p) }

// project writes a project's files (path, text pairs) into a new folder
fn project(ref t.T tt, view List<str> files) : str {
    let dir = slash(toolutil.tempDir());
    var i = 0;
    while i + 1 < files.len() {
        let p = "{dir}/{files[i]}";
        fs.makeDirAll(eval.dirOf(p)).or({});
        if toolutil.write(p, files[i + 1]) != "" { ref tt.errorf("cannot write {p}"); }
        i += 2;
    }
    dir
}

fn evalDir(view str dir) : eval.Project {
    eval.evaluate(eval.Options { srcDir: dir, binDir: "{dir}/build", quiet: true })
}

fn diagsText(view eval.Project p) : str { p.diags.map(d => d.text()).join("\n") }

fn TestBimakeParse(ref t.T tt) {
    let src = "# a comment
project(demo)  #[[ a bracket
comment ]] add_executable(app \"main file.bi\" [=[raw $\{x\}]=] a\\ b (nested) )
set(X \"line
two\")
";
    var diags = List<lists.Diag>();
    let cmds = lists.parse(src, "BiMakeLists.txt", ref diags);
    if diags.len() > 0 {
        ref tt.errorf("parse: {diags[0].text()}");
        return;
    }
    if cmds.len() != 3 {
        ref tt.errorf("{cmds.len()} commands, want 3");
        return;
    }
    let a = cmds[1];
    if a.name != "add_executable" || a.line != 3 { ref tt.errorf("second command {a.name} at line {a.line}"); }
    let List<str> want = ["app", "main file.bi", "raw $\{x\}", "a\\ b", "(", "nested", ")"];
    if a.args.len() != want.len() {
        ref tt.errorf("{a.args.len()} arguments, want {want.len()}: {a.args.map(x => x.text)}");
        return;
    }
    for i, w in want {
        if a.args[i].text != w { ref tt.errorf("argument {i}: {a.args[i].text:?}, want {w:?}"); }
    }
    if a.args[1].kind != .Quoted || a.args[2].kind != .Bracket { ref tt.errorf("argument kinds {a.args[1].kind} {a.args[2].kind}"); }
    var d2 = List<lists.Diag>();
    lists.parse("add_executable(app\n", "x.txt", ref d2);
    if d2.len() != 1 || !d2[0].text().startsWith("x.txt:1:1: error:") { ref tt.errorf("unclosed: {d2.map(d => d.text())}"); }
}

fn TestBimakeLanguage(ref t.T tt) {
    let dir = project(ref tt, [
        "BiMakeLists.txt", "project(lang VERSION 2.5.1)
set(A 1)
set(L a b c)
list(APPEND L d)
list(LENGTH L n)
list(GET L 0 -1 ends)
string(TOUPPER \"$\{PROJECT_NAME\}\" up)
math(EXPR m \"($\{n\} + 2) * 3 % 7\")
option(FEATURE \"a feature\" OFF)
if(A EQUAL 1 AND NOT FEATURE)
  set(branch one)
elseif(A)
  set(branch two)
else()
  set(branch three)
endif()
foreach(x IN LISTS L)
  if(x STREQUAL c)
    break()
  endif()
  string(APPEND seen $\{x\})
endforeach()
function(addone var)
  math(EXPR r \"$\{$\{var\}\} + 1\")
  set($\{var\} $\{r\} PARENT_SCOPE)
endfunction()
set(k 41)
addone(k)
if(\"$\{PROJECT_VERSION\}\" VERSION_GREATER 2.4 AND lang MATCHES \"^l.n\")
  set(ver new)
endif()
if(CMAKE_SYSTEM_NAME)
  set(sys $\{BIMAKE_SYSTEM_NAME\})
endif()
add_executable(app main.bi)
set_target_properties(app PROPERTIES OUTPUT_NAME \"n=$\{n\};e=$\{ends\};u=$\{up\};m=$\{m\};b=$\{branch\};s=$\{seen\};k=$\{k\};v=$\{ver\}\")
",
        "main.bi", "fn main() \{ \}\n",
    ]);
    defer toolutil.removeAll(dir);
    let p = evalDir(dir);
    if p.diags.len() > 0 { ref tt.errorf("diagnostics: {diagsText(p)}"); }
    let i = p.find("app");
    if i < 0 {
        ref tt.errorf("no target app");
        return;
    }
    let got = p.targets[i].prop("OUTPUT_NAME");
    let want = "n=4;e=a;d;u=LANG;m=4;b=one;s=ab;k=42;v=new";
    if got != want { ref tt.errorf("variables: {got}, want {want}"); }
    if p.name != "lang" || p.version != "2.5.1" { ref tt.errorf("project {p.name} {p.version}"); }
    if (p.cache.get("FEATURE") ?? "") != "OFF" { ref tt.errorf("option FEATURE in the cache: {p.cache.get("FEATURE") ?? "none"}"); }
    // -D wins over an option's default
    var defines = Map<str, str>();
    ref defines.set("FEATURE", "ON");
    let q = eval.evaluate(eval.Options { srcDir: dir, binDir: "{dir}/build", defines: defines, quiet: true });
    let qi = q.find("app");
    if qi < 0 || !q.targets[qi].prop("OUTPUT_NAME").contains("b=two") { ref tt.errorf("with FEATURE=ON: {qi < 0 ? "no app" : q.targets[qi].prop("OUTPUT_NAME")}"); }
}

fn TestBimakeTargets(ref t.T tt) {
    let dir = project(ref tt, [
        "BiMakeLists.txt", "cmake_minimum_required(VERSION 3.20)
project(demo)
include_directories(shared)
add_subdirectory(util)
add_subdirectory(mathlib)
add_executable(app WIN32 main.bi)
target_link_libraries(app PRIVATE util mathlib extra.a)
target_compile_options(app PRIVATE -O3)
add_test(NAME runs COMMAND app 3)
install(TARGETS app mathlib)
",
        "main.bi", "fn main() \{ \}\n",
        "util/BiMakeLists.txt", "add_library(util STATIC strs.bi)
target_include_directories(util PUBLIC $\{CMAKE_CURRENT_SOURCE_DIR\}/api)
target_compile_options(util INTERFACE --no-lint)
",
        "util/strs.bi", "fn shout(str s) : str \{ s.toUpper() \}\n",
        "mathlib/BiMakeLists.txt", "add_library(mathlib SHARED mathlib.bi)
target_link_libraries(mathlib PUBLIC util)
",
        "mathlib/mathlib.bi", "export c fn add2(i32 a) : i32 \{ a + 2 \}\n",
    ]);
    defer toolutil.removeAll(dir);
    let p = evalDir(dir);
    if p.diags.len() > 0 { ref tt.errorf("diagnostics: {diagsText(p)}"); }
    let app = p.find("app");
    let ml = p.find("mathlib");
    let ut = p.find("util");
    if app < 0 || ml < 0 || ut < 0 {
        ref tt.errorf("targets {p.targets.map(x => x.name)}");
        return;
    }
    if p.targets[ml].kind != .Shared || p.targets[ut].kind != .Static { ref tt.errorf("kinds {p.targets[ml].kind} {p.targets[ut].kind}"); }
    if p.targets[app].main() != "{dir}/main.bi" { ref tt.errorf("app's main {p.targets[app].main()}"); }
    let inc = p.includes(app);
    let List<str> want = ["{dir}/shared", "{dir}/util", "{dir}/util/api", "{dir}/mathlib"];
    for w in want {
        if !inc.contains(w) { ref tt.errorf("app's import folders {inc} lack {w}"); }
    }
    if inc.contains(dir) { ref tt.errorf("app's import folders {inc} hold its own folder"); }
    var libs = List<int>();
    var files = List<str>();
    p.linked(app, ref libs, ref files);
    if !files.contains("extra.a") { ref tt.errorf("app's link files {files}"); }
    var b = make.Builder { p: p, bic: "bic", goos: "linux" };
    var err = "";
    let pl = b.plan(app, ref err);
    if err != "" { ref tt.errorf("plan: {err}"); }
    let cmd = make.cmdLine(pl.argv);
    for part in ["bic build --debug", "-I {dir}/util/api", "--link-static {dir}/extra.a", "-O3", "--no-lint", "-o {dir}/build/app {dir}/main.bi"] {
        if !cmd.contains(part) { ref tt.errorf("app's command {cmd} lacks {part}"); }
    }
    if cmd.contains("--gui") { ref tt.errorf("WIN32 gave --gui on Linux: {cmd}"); }
    // the library is built first, and copied beside the program
    if !pl.deps.contains(ml) || !pl.deps.contains(ut) { ref tt.errorf("app's dependencies {pl.deps}"); }
    if !pl.copies.contains("{dir}/build/mathlib/libmathlib.so") { ref tt.errorf("app's copies {pl.copies}"); }
    let lp = b.plan(ml, ref err);
    if !make.cmdLine(lp.argv).contains("--library") || lp.output != "{dir}/build/mathlib/libmathlib.so" { ref tt.errorf("mathlib: {make.cmdLine(lp.argv)}"); }
    let up = b.plan(ut, ref err);
    if up.argv.len() < 2 || up.argv[1] != "check" { ref tt.errorf("util is checked, not built: {make.cmdLine(up.argv)}"); }
    b.goos = "windows";
    let wp = b.plan(app, ref err);
    let wcmd = make.cmdLine(wp.argv);
    if !wcmd.contains("--target windows") || !wcmd.contains("--gui") || !wcmd.contains("{dir}/build/app.exe") { ref tt.errorf("for Windows: {wcmd}"); }
    var order = "";
    let o = make.order(b, List<str>(), ref order);
    if order != "" || o.len() != 3 || o[o.len() - 1] != app { ref tt.errorf("build order {o} {order}"); }
    if p.tests.len() != 1 || p.tests[0].command[0] != "app" { ref tt.errorf("tests {p.tests.map(x => x.name)}"); }
}

fn TestBimakeErrors(ref t.T tt) {
    let dir = project(ref tt, [
        "BiMakeLists.txt", "project(bad)
add_executable(app main.bi)
target_link_libraries(app nosuch)
frobnicate(x)
",
        "main.bi", "fn main() \{ \}\n",
    ]);
    defer toolutil.removeAll(dir);
    let p = evalDir(dir);
    let text = diagsText(p);
    if !text.contains("{dir}/BiMakeLists.txt:4:1: error: frobnicate: unknown command") { ref tt.errorf("unknown command: {text}"); }
    if !p.fatal { ref tt.errorf("an unknown command does not stop the run"); }
    let d2 = project(ref tt, ["BiMakeLists.txt", "project(b2)\nadd_executable(app main.bi)\ntarget_link_libraries(app nosuch)\nmessage(FATAL_ERROR \"stop $\{PROJECT_NAME\}\")\nset(after 1)\n", "main.bi", "fn main() \{ \}\n"]);
    defer toolutil.removeAll(d2);
    let q = evalDir(d2);
    let qt = diagsText(q);
    if !qt.contains(":4:1: error: stop b2") || !q.fatal { ref tt.errorf("FATAL_ERROR: {qt}"); }
    if !qt.contains("app links nosuch") { ref tt.errorf("unknown link: {qt}"); }
}

fn TestBimakeImportDirs(ref t.T tt) {
    let dir = project(ref tt, [
        "BiMakeLists.txt", "project(demo)\nadd_subdirectory(lib)\nadd_executable(app src/main.bi)\ntarget_link_libraries(app lib)\n",
        "src/main.bi", "import shapes;\nfn main() \{ \}\n",
        "src/game/world.bi", "fn x() \{ \}\n",
        "lib/BiMakeLists.txt", "add_library(lib STATIC shapes.bi)\n",
        "lib/shapes.bi", "fn area() : int \{ 1 \}\n",
    ]);
    defer toolutil.removeAll(dir);
    if eval.projectRoot("{dir}/lib/shapes.bi") != dir { ref tt.errorf("root of lib/shapes.bi: {eval.projectRoot("{dir}/lib/shapes.bi")}"); }
    let main = eval.importDirs("{dir}/src/main.bi");
    if main.len() != 1 || main[0] != "{dir}/lib" { ref tt.errorf("main.bi's import folders: {main}"); }
    // a module in a folder under the main file's checks its imports from the main file's folder too
    let world = eval.importDirs("{dir}/src/game/world.bi");
    if !world.contains("{dir}/src") || !world.contains("{dir}/lib") { ref tt.errorf("game/world.bi's import folders: {world}"); }
    let outside = slash(toolutil.tempDir());
    defer toolutil.removeAll(outside);
    toolutil.write("{outside}/a.bi", "fn main() \{ \}\n");
    if eval.importDirs("{outside}/a.bi").len() != 0 || eval.projectRoot("{outside}/a.bi") != "" { ref tt.errorf("a file in no project has import folders"); }
}

// TestBimakeLanguageServer: bils checks a file of a bimake project with
// the project's import folders, so an import from a library's folder is
// no unknown module.
fn TestBimakeLanguageServer(ref t.T tt) {
    let dir = project(ref tt, [
        "BiMakeLists.txt", "project(demo)\nadd_subdirectory(lib)\nadd_executable(app main.bi)\ntarget_link_libraries(app lib)\n",
        "main.bi", "import shapes;\nfn main() \{ print(\"\{shapes.area()\}\"); \}\n",
        "lib/BiMakeLists.txt", "add_library(lib STATIC shapes.bi)\n",
        "lib/shapes.bi", "fn area() : int \{ 1 \}\n",
    ]);
    defer toolutil.removeAll(dir);
    var s = server.newServer(server.Options { delayMs: 10, logPath: "", stdDir: "{dir}/.cache", stdSrc: "", embPaths: List<str>(), embSrcs: List<str>() });
    var k = 0;
    while k < stdpack.count() {
        ref s.opt.embPaths.push(stdpack.path(k));
        ref s.opt.embSrcs.push(stdpack.source(k));
        k += 1;
    }
    var known = false;
    let init = json.parse("\{\"rootUri\":{rpc.jstr(pos.pathToURI(dir))},\"capabilities\":\{\}\}").or(json.Value.Null);
    ref s.handle("initialize", init, ref known);
    let uri = pos.pathToURI("{dir}/main.bi");
    let text = fs.readText("{dir}/main.bi").or("");
    let open = json.parse("\{\"textDocument\":\{\"uri\":{rpc.jstr(uri)},\"languageId\":\"bismuth\",\"version\":1,\"text\":{rpc.jstr(text)}\}\}").or(json.Value.Null);
    ref s.handle("textDocument/didOpen", open, ref known);
    var send = false;
    let params = ref s.publishParams(uri, ref send);
    if !send {
        ref tt.errorf("no diagnostics for main.bi");
        return;
    }
    let p = json.parse(params).or(json.Value.Null);
    let n = p["diagnostics"].len();
    if n != 0 { ref tt.errorf("main.bi has {n} diagnostics with the project's import folders: {params}"); }
}

// TestBimakeBuild builds a project with an executable, a module library
// and a shared library with the bic on PATH, runs it and its tests, and
// checks a second build is up to date.
fn TestBimakeBuild(ref t.T tt) {
    if toolutil.hostOS() != "linux" {
        ref tt.skip("builds with bic on Linux");
        return;
    }
    if eval.findOnPath("bic", "linux") == "" && (os.env("BIMAKE_BIC") ?? "") == "" {
        ref tt.skip("no bic on PATH");
        return;
    }
    let dir = project(ref tt, [
        "BiMakeLists.txt", "project(demo)\nadd_compile_options(--no-lint)\nadd_subdirectory(lib)\nadd_executable(app main.bi)\ntarget_link_libraries(app PRIVATE lib)\nenable_testing()\nadd_test(NAME prints COMMAND app)\n",
        "main.bi", "import shapes;\nimport mathapi;\nfn main() \{ print(\"\{shapes.area()\} \{mathapi.bm_add(2, 40)\}\"); \}\n",
        "lib/BiMakeLists.txt", "add_library(lib STATIC shapes.bi)\nadd_library(bm SHARED bm.bi)\ntarget_link_libraries(lib INTERFACE bm)\n",
        "lib/shapes.bi", "fn area() : int \{ 7 \}\n",
        "lib/bm.bi", "export c fn bm_add(i32 a, i32 b) : i32 \{ a + b \}\n",
        "lib/mathapi.bi", "@link(\"bm\") extern c fn bm_add(i32 a, i32 b) : i32;\n",
    ]);
    defer toolutil.removeAll(dir);
    var po = process.Options { cwd: dir, stdout: .pipe, stderr: .pipe };
    let cfg = make.bimakeMain(["-S", dir, "-B", "{dir}/build", "--quiet"]);
    if cfg != 0 {
        ref tt.errorf("configure exited with {cfg}");
        return;
    }
    let rc = make.bimakeMain(["--build", "{dir}/build", "--quiet"]);
    if rc != 0 {
        ref tt.errorf("build exited with {rc}");
        return;
    }
    match process.run(["{dir}/build/app"], po) {
        Ok(o) => { if o.stdout.trim() != "7 42" { ref tt.errorf("app printed {o.stdout:?} {o.stderr:?}"); } },
        Err(e) => { ref tt.errorf("running app: {e}"); },
    }
    if !fs.exists("{dir}/build/libbm.so") { ref tt.errorf("libbm.so was not put beside app"); }
    let stamp = fs.stat("{dir}/build/app").or(fs.FileInfo {}).mtimeNanos;
    let again = make.bimakeMain(["--build", "{dir}/build", "--quiet"]);
    let stamp2 = fs.stat("{dir}/build/app").or(fs.FileInfo {}).mtimeNanos;
    if again != 0 || stamp2 != stamp { ref tt.errorf("a second build rebuilt app ({again}, {stamp} -> {stamp2})"); }
    let tr = make.bimakeMain(["--test", "{dir}/build", "--quiet"]);
    if tr != 0 { ref tt.errorf("bimake --test exited with {tr}"); }
}
