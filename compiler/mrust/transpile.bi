// mrust.transpile: Rust -> Bismuth (`bic rs2bi`, `bic transpile --lang
// rust`). A single .rs file, or a Cargo crate: its library and binaries
// become Bismuth modules, a BiMakeLists.txt and a MIGRATION_REPORT.md, then
// `bic check` runs over them with the automatic fixes (missing `ref`,
// `let` that needs `var`, explicit numeric conversions, std imports).

import std.io.fs;
import minstall.fpath;
import srcfmt;
import mcpp.autofix;
import mrust.rsast as ast;
import mrust.rsparser as parser;
import mrust.symbols as sy;
import mrust.rsemit as emit;
import mrust.crate;

const USAGE = "bic rs2bi — transpile a Rust crate or file to Bismuth

usage:
  bic rs2bi [flags] [dir]            transpile the Cargo crate at dir (default: .)
  bic rs2bi --file in.rs [-o out.bi] transpile a single Rust file
  bic transpile --lang rust ...      the same, through bic transpile

flags:
  -o, --out path          output directory (default: <dir>/bismuth_out; or file with --file)
  --pkg prefix            prefix for the library's Bismuth module paths
  --exclude dir           directory name to skip (repeatable)
  --file path             transpile a single Rust source file
  --no-opt                keep Rust's shapes (no idiom rewrites)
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
    str crateName = "";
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

fn format(view str code, bool noFmt) : str {
    if noFmt { return code; }
    let fr = srcfmt.source(code);
    fr.ok ? fr.out : code
}

// transpileSource translates one Rust file into one Bismuth module (its
// helpers included).
fn transpileSource(view str src, view str filename, view Options o) : SingleResult {
    let pr = parser.parseRust(src, filename);
    var mods = List<sy.ModUnit>();
    ref mods.push(sy.ModUnit { key: "crate", bpath: "main", relOut: "main.bi", file: filename, tree: pr.tree, items: pr.items, isEntry: true, crateRoot: "crate" });
    let syms = sy.collect(mods);
    let ctx = new emit.Ctx { mods: mods, syms: syms };
    let er = emit.emitModule(ctx, 0, false);
    var notes = List<str>();
    for n in pr.notes { ref notes.push(n); }
    for n in er.notes { ref notes.push(n); }
    SingleResult { source: format(er.source, o.noFmt), notes: notes }
}

fn writeMigrationReport(view Report r, view Options o) : str {
    var b = StrBuf.new();
    ref b.write("# Rust to Bismuth Migration Report\n\n");
    ref b.write("- **Source crate:** `{r.crateName}` (`{o.inputDir}`)\n");
    ref b.write("- **Output directory:** `{r.outDir}`\n");
    ref b.write("- **Rust files processed:** {r.filesRead}\n");
    ref b.write("- **Bismuth modules written:** {r.modulesWritten}\n");
    ref b.write("- **Auto-fixes applied:** {r.fixesApplied} ({r.checkPasses} checker pass(es))\n");
    ref b.write("- **Remaining compiler errors:** {r.remaining.len()}\n\n");
    ref b.write("## How Rust maps\n\n");
    ref b.write("- `&T` parameters are `view`, `&mut T` are `ref` (marked `ref` at the call); `String`/`&str` are `str`; `Vec`/slices/arrays are `List`; `HashMap` is `Map`; `HashSet`, `BTreeMap`, `VecDeque` come from `std.collections`.\n");
    ref b.write("- `Option<T>` is `T?` (`unwrap` is `!`, `unwrap_or` is `??`); `Result<T, E>` is `T ! E`: `Ok(v)` is the value, `Err(e)` the error, `?` stays `?`. Errors that are `String` or `Box<dyn Error>` become `str`.\n");
    ref b.write("- Traits used as `dyn` become a base struct with `virtual` methods that the implementing structs extend; other traits are duck-typed, their default methods copied into each impl. `Display`/`Debug` impls become `format(view self, ref StrBuf b, str spec)`; operator traits become `opAdd` ... `opCmp`.\n");
    ref b.write("- `Box`/`Rc`/`Arc` of a struct are `Shared<T>` (`new T \{..\}`); of anything else `Shared<Boxed<T>>` (`.v`). `Arc<Mutex<T>>` is `Mutex<T>`, atomics are `Atomic<T>`, mpsc channels are `Chan<T>` with `sender()`, `thread::spawn` is `spawn` (closures lifted into functions).\n");
    ref b.write("- Iterator chains run eagerly on lists; `match` on nested patterns becomes nested `if`/`match`; labeled `break`/`continue` use flag variables.\n\n");
    if r.notes.len() > 0 {
        ref b.write("## Not translated, or translated with a caveat ({r.notes.len()})\n\n");
        for n in r.notes { ref b.write("- {n}\n"); }
        ref b.write("\n");
    }
    ref b.write("## Always review\n\n");
    ref b.write("- Integer types: `i32`, `i64`, `isize` and `usize` all become `int` (64-bit, wrapping); overflow that panics in a Rust debug build wraps here.\n");
    ref b.write("- `HashMap`/`HashSet` iteration order differs from Rust's (which is random anyway).\n");
    ref b.write("- Values are copied on assignment: Rust code that mutates through a `&mut` alias kept in a local now mutates a copy.\n");
    ref b.write("- `#[cfg(test)]` modules and `#[test]` functions are not translated; macros other than the std formatting ones (`macro_rules!`, derive macros of external crates) are left as comments.\n\n");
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
    let inDir = crate.normSlash(o.inputDir == "" ? "." : o.inputDir);
    let outDir = crate.normSlash(o.outDir != "" ? o.outDir : "{inDir}/bismuth_out");
    var rep = Report { outDir: outDir };
    if !fs.exists(inDir) {
        rep.err = "input directory does not exist: {inDir}";
        return rep;
    }
    var c = crate.loadCrate(inDir, o.excludes);
    if c.err != "" {
        rep.err = c.err;
        return rep;
    }
    rep.crateName = c.name;
    rep.filesRead = c.filesRead;
    for n in c.notes { ref rep.notes.push(n); }
    // --pkg: put the library's modules under a prefix
    if o.pkgPrefix != "" {
        for i in 0..c.mods.len() {
            if c.mods[i].crateRoot == c.name || !c.mods[i].isEntry && c.mods[i].crateRoot != "crate" && !c.mods[i].crateRoot.startsWith("crate@") {
                c.mods[i].bpath = "{o.pkgPrefix}.{c.mods[i].bpath}";
                c.mods[i].relOut = "{o.pkgPrefix}/{c.mods[i].relOut}";
            }
        }
    }
    if fs.makeDirAll(outDir).isErr() {
        rep.err = "cannot create output directory: {outDir}";
        return rep;
    }
    let syms = sy.collect(c.mods);
    let ctx = new emit.Ctx { mods: c.mods, syms: syms };
    var helpers = List<str>();
    var checkRoots = List<str>();
    for i in 0..c.mods.len() {
        let m = c.mods[i];
        let er = emit.emitModule(ctx, i, true);
        for n in er.notes { ref rep.notes.push(n); }
        for h in er.helpers {
            if !helpers.contains(h) { ref helpers.push(h); }
        }
        let outPath = "{outDir}/{m.relOut}";
        let parent = crate.dirOf(outPath);
        if fs.makeDirAll(parent).isErr() {
            rep.err = "cannot create directory: {parent}";
            return rep;
        }
        if fs.write(outPath, format(er.source, o.noFmt)).isErr() {
            rep.err = "cannot write file: {outPath}";
            return rep;
        }
        rep.modulesWritten += 1;
        if o.verbose { print("wrote {outPath}"); }
        if m.isEntry || m.parentKey == "" { ref checkRoots.push(outPath); }
    }
    if helpers.len() > 0 {
        var hs = emit.helperSource(helpers, false);
        var head = "// rsrt: support code for Bismuth translated from Rust by bic rs2bi.\n\n";
        if hs.contains("collections.") { head = "{head}import std.collections;\n\n"; }
        let rtPath = "{outDir}/rsrt.bi";
        if fs.write(rtPath, format("{head}{hs}", o.noFmt)).isErr() {
            rep.err = "cannot write {rtPath}";
            return rep;
        }
        rep.modulesWritten += 1;
    }
    let bmk = "{outDir}/BiMakeLists.txt";
    if fs.write(bmk, crate.biMakeLists(c, helpers.len() > 0)).isErr() {
        rep.err = "cannot write {bmk}";
        return rep;
    }
    if !o.noCheck && checkRoots.len() > 0 {
        let fx = autofix.checkAndFixFiles(checkRoots, o.maxFixPasses, !o.noFmt);
        rep.fixesApplied = fx.fixesApplied;
        rep.checkPasses = fx.passesRun;
        rep.remaining = fx.remaining;
    }
    if !o.noReport {
        let rpath = o.reportPath != "" ? crate.normSlash(o.reportPath) : "{outDir}/MIGRATION_REPORT.md";
        if fs.write(rpath, writeMigrationReport(rep, o)).isOk() { rep.reportPath = rpath; }
    }
    rep
}

fn rustMain(view List<str> argv) : int {
    var o = Options {};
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
        } else if a == "--lang" && i + 1 < argv.len() {
            i += 1;
        } else if a.startsWith("-") {
            eprint("bic rs2bi: unknown flag {a}");
            return 2;
        } else {
            ref posArgs.push(a);
        }
        i += 1;
    }
    // a lone .rs argument is a single file
    if o.singleFile == "" && posArgs.len() == 1 && posArgs[0].endsWith(".rs") { o.singleFile = posArgs[0]; }
    if o.singleFile != "" {
        let srcRes = fs.readText(o.singleFile);
        if srcRes.isErr() {
            eprint("bic rs2bi: cannot read {o.singleFile}");
            return 1;
        }
        let sr = transpileSource(srcRes.or(""), o.singleFile, o);
        if o.verbose {
            for n in sr.notes { eprint("note: {n}"); }
        }
        if o.outDir == "" {
            printRaw(sr.source);
            return 0;
        }
        if fs.write(o.outDir, sr.source).isErr() {
            eprint("bic rs2bi: cannot write {o.outDir}");
            return 1;
        }
        print("wrote {o.outDir}");
        if !o.noCheck {
            let fx = autofix.checkAndFixFiles([o.outDir], o.maxFixPasses, !o.noFmt);
            var errs = 0;
            for d in fx.remaining {
                if !d.warn { errs += 1; }
            }
            print("checker: {fx.fixesApplied} auto-fix(es) applied across {fx.passesRun} pass(es); {errs} remaining error(s)");
            if o.verbose {
                for d in fx.remaining { eprint("{d.file}:{d.line}:{d.col}: {d.warn ? "warning" : "error"}: {d.msg}"); }
            }
        }
        return 0;
    }
    if posArgs.len() > 0 { o.inputDir = posArgs[0]; }
    let inClean = crate.normSlash(fpath.clean(o.inputDir));
    let outClean = o.outDir != "" ? crate.normSlash(fpath.clean(o.outDir)) : crate.normSlash(fpath.clean("{inClean}/bismuth_out"));
    if inClean == outClean {
        eprint("bic rs2bi: output directory cannot be the same as input directory ({inClean})");
        return 2;
    }
    o.inputDir = inClean;
    o.outDir = outClean;
    let rep = transpileProject(o);
    if rep.err != "" {
        eprint("bic rs2bi: {rep.err}");
        return 1;
    }
    print("transpiled {rep.filesRead} Rust file(s) into {rep.modulesWritten} Bismuth module(s) at {rep.outDir}");
    if !o.noCheck {
        var errs = 0;
        for d in rep.remaining {
            if !d.warn { errs += 1; }
        }
        print("checker: {rep.fixesApplied} auto-fix(es) applied across {rep.checkPasses} pass(es); {errs} remaining error(s)");
    }
    if o.verbose {
        for d in rep.remaining { eprint("{d.file}:{d.line}:{d.col}: {d.warn ? "warning" : "error"}: {d.msg}"); }
    }
    if rep.reportPath != "" { print("report: {rep.reportPath}"); }
    0
}
