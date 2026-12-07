// mcpp.transpile: orchestrates C++ -> Bismuth project transpilation, CLI
// flag handling (`bic transpile` / `bic cpp2bi`), and MIGRATION_REPORT.md output.

import std.io.fs;
import std.os;
import minstall.fpath;
import srcfmt;
import mcpp.cppparse;
import mcpp.project;
import mcpp.opt;
import mcpp.emit;
import mcpp.cmake;
import mcpp.autofix;

const USAGE = "bic transpile — transpile a C++ project to optimized Bismuth

usage:
  bic transpile [flags] [dir]        transpile C++ project at dir (default: .)
  bic transpile [--file] in.cpp [-o out.bi]   transpile a single C++ file

flags:
  -o, --out path          output directory (default: <dir>/bismuth_out; or file with --file)
  --pkg prefix            prefix for Bismuth module paths (e.g. gm)
  --strip-prefix p        strip leading C++ folder prefix (default: src, include; repeatable)
  --exclude dir           directory name to skip (repeatable)
  --file path             transpile a single C++ source/header file
  --no-opt                disable Bismuth idiom & optimization passes
  --no-fmt                skip formatting generated files with bic fmt
  --no-check              skip in-process bic check + auto-fix loop
  --max-fix-passes n      max auto-fix iterations (default: 6)
  --report path           path for MIGRATION_REPORT.md (default: <out>/MIGRATION_REPORT.md)
  --no-report             do not write MIGRATION_REPORT.md
  -v, --verbose           print each generated file and diagnostic
  -h, --help              show this help
";

struct Options {
    str inputDir = ".";
    str outDir = "";
    str singleFile = "";
    str pkgPrefix = "";
    List<str> stripPrefixes = List<str>();
    List<str> excludes = List<str>();
    bool noCheck = false;
    bool noFmt = false;
    bool noOpt = false;
    bool noReport = false;
    str reportPath = "";
    int maxFixPasses = 6;
    bool verbose = false;
}

struct SingleResult {
    str source = "";
    List<str> notes = List<str>();
}

struct Report {
    int filesRead = 0;
    int modulesWritten = 0;
    int fixesApplied = 0;
    int checkPasses = 0;
    List<str> notes = List<str>();
    List<autofix.RemainDiag> remaining = List<autofix.RemainDiag>();
    str reportPath = "";
    str outDir = "";
    str err = "";
}

fn defaultOptions() : Options {
    var o = Options {};
    ref o.stripPrefixes.push("src");
    ref o.stripPrefixes.push("include");
    o
}

fn dirOfSlash(view str p) : str {
    let s = project.normSlash(p);
    let idx = s.rfind("/");
    if idx != null { return s.sub(0, idx); }
    "."
}

fn transpileSource(view str cppSrc, view str filename, view Options o) : SingleResult {
    let parsed = cppparse.parseCpp(cppSrc, filename);
    var u = project.ModuleUnit {
        modPath: "main",
        relOutPath: "main.bi",
        sourcePath: "{filename}",
        includes: parsed.includes,
        macros: parsed.macros,
        notes: parsed.notes,
    };
    var flat = List<int>();
    project.appendFlattenedDecls(ref u.tree, parsed.tree, parsed.rootDecls, false, ref flat);
    u.decls = flat;
    project.mergeModuleDecls(ref u);
    var mods = List<project.ModuleUnit>();
    ref mods.push(u);
    let sym = project.buildSymbolIndex(mods);
    let mo = opt.analyzeModule(mods[0], sym, !o.noOpt);
    let er = emit.emitModule(mods[0], sym, mo, !o.noOpt);
    var code = er.source;
    if !o.noFmt {
        let fr = srcfmt.source(code);
        if fr.ok { code = fr.out; }
    }
    var notes = List<str>();
    for n in u.notes { ref notes.push(n); }
    for n in er.notes { ref notes.push(n); }
    SingleResult { source: code, notes: notes }
}

fn writeMigrationReport(view Report r, view Options o) : str {
    var b = StrBuf.new();
    ref b.write("# C++ to Bismuth Migration Report\n\n");
    ref b.write("- **Source project:** `{o.inputDir}`\n");
    ref b.write("- **Output directory:** `{r.outDir}`\n");
    ref b.write("- **C++ files processed:** {r.filesRead}\n");
    ref b.write("- **Bismuth modules written:** {r.modulesWritten}\n");
    ref b.write("- **Auto-fixes applied:** {r.fixesApplied} ({r.checkPasses} checker pass(es))\n");
    ref b.write("- **Remaining compiler errors:** {r.remaining.len()}\n\n");

    if r.notes.len() > 0 {
        ref b.write("## Transpiler Notes & Manual Review Items ({r.notes.len()})\n\n");
        for n in r.notes {
            ref b.write("- {n}\n");
        }
        ref b.write("\n");
    }

    if r.remaining.len() > 0 {
        ref b.write("## Remaining `bic check` Diagnostics ({r.remaining.len()})\n\n");
        for d in r.remaining {
            let kind = d.warn ? "warning" : "error";
            ref b.write("- `{d.file}:{d.line}:{d.col}` ({kind}): {d.msg}\n");
        }
        ref b.write("\n");
    } else if !o.noCheck {
        ref b.write("## Verification\n\nAll generated modules passed `bic check` with 0 errors.\n");
    }
    b.str()
}

fn transpileProject(view Options o) : Report {
    let inDir = project.normSlash(o.inputDir == "" ? "." : o.inputDir);
    let outDir = project.normSlash(o.outDir != "" ? o.outDir : "{inDir}/bismuth_out");
    var rep = Report { outDir: outDir };

    if !fs.exists(inDir) {
        rep.err = "input directory does not exist: {inDir}";
        return rep;
    }

    let strips = o.stripPrefixes.len() > 0 ? o.stripPrefixes : defaultOptions().stripPrefixes;
    let pm = project.loadProject(inDir, strips, o.pkgPrefix, o.excludes);
    for n in pm.notes { ref rep.notes.push(n); }

    let cm = cmake.parseCMakeFile(inDir);

    if fs.makeDirAll(outDir).isErr() {
        rep.err = "cannot create output directory: {outDir}";
        return rep;
    }

    var hasLibMods = false;
    var checkRoots = List<str>();

    for m in pm.modules {
        if m.headerPath != "" { rep.filesRead += 1; }
        if m.sourcePath != "" { rep.filesRead += 1; }
        for n in m.notes { ref rep.notes.push(n); }

        let mo = opt.analyzeModule(m, pm.sym, !o.noOpt);
        let er = emit.emitModule(m, pm.sym, mo, !o.noOpt);
        for n in er.notes { ref rep.notes.push(n); }

        var code = er.source;
        if !o.noFmt {
            let fr = srcfmt.source(code);
            if fr.ok { code = fr.out; }
        }

        let outPath = "{outDir}/{m.relOutPath}";
        let parent = dirOfSlash(outPath);
        if fs.makeDirAll(parent).isErr() {
            rep.err = "cannot create directory: {parent}";
            return rep;
        }
        if fs.write(outPath, code).isErr() {
            rep.err = "cannot write file: {outPath}";
            return rep;
        }
        rep.modulesWritten += 1;
        if o.verbose { print("wrote {outPath}"); }

        if m.isEntry {
            ref checkRoots.push(outPath);
        } else {
            hasLibMods = true;
        }
    }

    if hasLibMods {
        let allPath = "{outDir}/all.bi";
        let allSrc = cmake.generateAllBi(pm);
        if fs.write(allPath, allSrc).isErr() {
            rep.err = "cannot write {allPath}";
            return rep;
        }
        ref checkRoots.push(allPath);
    }

    let bmkPath = "{outDir}/BiMakeLists.txt";
    let bmkSrc = cmake.generateBiMakeLists(pm, cm, hasLibMods);
    if fs.write(bmkPath, bmkSrc).isErr() {
        rep.err = "cannot write {bmkPath}";
        return rep;
    }

    if !o.noCheck && checkRoots.len() > 0 {
        let fx = autofix.checkAndFixFiles(checkRoots, o.maxFixPasses, !o.noFmt);
        rep.fixesApplied = fx.fixesApplied;
        rep.checkPasses = fx.passesRun;
        rep.remaining = fx.remaining;
    }

    if !o.noReport {
        let rpath = o.reportPath != "" ? project.normSlash(o.reportPath) : "{outDir}/MIGRATION_REPORT.md";
        let rtext = writeMigrationReport(rep, o);
        if fs.write(rpath, rtext).isOk() {
            rep.reportPath = rpath;
        }
    }
    rep
}

fn transpileMain(view List<str> argv) : int {
    var o = defaultOptions();
    var customStrips = List<str>();
    var posArgs = List<str>();

    var i = 0;
    while i < argv.len() {
        let a = argv[i];
        if a == "-h" || a == "--help" {
            printRaw(USAGE);
            return 0;
        } else if (a == "-o" || a == "--out") && i + 1 < argv.len() {
            i += 1;
            o.outDir = argv[i];
        } else if a == "--pkg" && i + 1 < argv.len() {
            i += 1;
            o.pkgPrefix = argv[i];
        } else if a == "--strip-prefix" && i + 1 < argv.len() {
            i += 1;
            ref customStrips.push(argv[i]);
        } else if a == "--exclude" && i + 1 < argv.len() {
            i += 1;
            ref o.excludes.push(argv[i]);
        } else if a == "--file" && i + 1 < argv.len() {
            i += 1;
            o.singleFile = argv[i];
        } else if a == "--report" && i + 1 < argv.len() {
            i += 1;
            o.reportPath = argv[i];
        } else if a == "--max-fix-passes" && i + 1 < argv.len() {
            i += 1;
            o.maxFixPasses = argv[i].parseInt().or(6);
        } else if a == "--no-check" {
            o.noCheck = true;
        } else if a == "--no-fmt" {
            o.noFmt = true;
        } else if a == "--no-opt" {
            o.noOpt = true;
        } else if a == "--no-report" {
            o.noReport = true;
        } else if a == "-v" || a == "--verbose" {
            o.verbose = true;
        } else if a.startsWith("-") {
            eprint("bic transpile: unknown flag {a}");
            return 2;
        } else {
            ref posArgs.push(a);
        }
        i += 1;
    }

    if customStrips.len() > 0 { o.stripPrefixes = customStrips; }
    // a file given where the project directory goes is --file
    if o.singleFile == "" && posArgs.len() > 0 && fs.exists(posArgs[0]) && !fs.isDirPath(posArgs[0]) {
        o.singleFile = posArgs[0];
    }

    if o.singleFile != "" {
        let srcRes = fs.readText(o.singleFile);
        if srcRes.isErr() {
            eprint("bic transpile: cannot read {o.singleFile}");
            return 1;
        }
        let sr = transpileSource(srcRes.or(""), o.singleFile, o);
        if o.outDir != "" {
            if fs.write(o.outDir, sr.source).isErr() {
                eprint("bic transpile: cannot write {o.outDir}");
                return 1;
            }
            print("wrote {o.outDir}");
        } else {
            printRaw(sr.source);
        }
        return 0;
    }

    if posArgs.len() > 0 { o.inputDir = posArgs[0]; }
    let inClean = project.normSlash(fpath.clean(o.inputDir));
    let outClean = o.outDir != "" ? project.normSlash(fpath.clean(o.outDir)) : project.normSlash(fpath.clean("{inClean}/bismuth_out"));
    if inClean == outClean {
        eprint("bic transpile: output directory cannot be the same as input directory ({inClean})");
        return 2;
    }
    o.inputDir = inClean;
    o.outDir = outClean;

    let rep = transpileProject(o);
    if rep.err != "" {
        eprint("bic transpile: {rep.err}");
        return 1;
    }

    print("transpiled {rep.filesRead} C++ file(s) into {rep.modulesWritten} Bismuth module(s) at {rep.outDir}");
    if !o.noCheck {
        print("checker: {rep.fixesApplied} auto-fix(es) applied across {rep.checkPasses} pass(es); {rep.remaining.len()} remaining error(s)");
    }
    if o.verbose && rep.remaining.len() > 0 {
        for d in rep.remaining {
            eprint("{d.file}:{d.line}:{d.col}: error: {d.msg}");
        }
    }
    if rep.reportPath != "" {
        print("report: {rep.reportPath}");
    }
    0
}
