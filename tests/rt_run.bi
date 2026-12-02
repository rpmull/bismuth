// rt_run: the language's own tests (a port of tests/bismuth_test.go):
//
//   tests/run/*.bi     programs whose output must match the .out file
//                      (name_windows.bi and the like run on that OS only;
//                      name.<os>.out replaces name.out on that OS)
//   tests/errors/*.bi  programs that must fail with the "// error:" text
//                      (bic check, or bic shader with "// run: bic shader")
//
// Programs run natively, or with BIC_INTERP=1 through the IR interpreter
// (then only the interpOnly list: the others need threads, files or
// sockets).

import rt;

fn interpOnly(view str name) : bool {
    for n in ["basics.bi", "features.bi", "voidresults.bi",
        "collections_set.bi", "collections_seq.bi", "collections_sorted.bi",
        "collections_drops.bi", "linq_ops.bi", "linq_sources.bi", "temps.bi",
        "fmtfill.bi", "refcall_try.bi", "result_nullable.bi", "core_fields.bi", "partial_typeargs.bi", "structlit_heads.bi", "narrowing.bi", "narrowpaths.bi",
        "nullable_result.bi", "safe_method_prop.bi", "drop_zero_values.bi", "simd_u32x4.bi", "simd_u32x8.bi", "simd_u64.bi", "simd_int.bi", "simd_shuffle.bi", "int_bits.bi", "f32_math.bi",
        "float_trunc.bi", "stable_sort.bi", "list_drain.bi", "shared_as_view.bi", "shared_ptr_eq.bi", "include_str.bi"] {
        if n == name { return true; }
    }
    false
}

fn testRun(ref rt.Ctx c, ref rt.T t) {
    for f in rt.glob("{c.tests}/run", ".bi") {
        let name = rt.base(f);
        let maybe = rt.sub(ref c, t, name);
        if maybe == null { continue; }
        var s = maybe;
        runProgram(ref c, ref s, f);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn runProgram(ref rt.Ctx c, ref rt.T t, str f) {
    // name.<os>.out, where the output differs on this OS
    let want = rt.readText("{rt.trimSuffix(f, ".bi")}.{c.goos}.out") ?? rt.readText("{rt.trimSuffix(f, ".bi")}.out");
    if want == null {
        ref t.skip("no .out file");
        return;
    }
    let o = rt.programOS(f);
    if o != "" && o != c.goos {
        ref t.skip("runs on {o} only");
        return;
    }
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.push("run");
    if c.interp {
        if !interpOnly(rt.base(f)) {
            ref t.skip("needs native code (threads, files or sockets)");
            return;
        }
        ref argv.push("--interp");
    }
    ref argv.push("--no-lint");
    ref argv.push(rt.base(f));
    var cm = rt.cmd(argv);
    cm.dir = rt.dirOf(f);
    let r = rt.combined(cm);
    if !r.ok() {
        ref t.fatal("{r.status()}\n{r.out}");
        return;
    }
    if r.out != want {
        ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}");
    }
}

fn testErrors(ref rt.Ctx c, ref rt.T t) {
    for f in rt.glob("{c.tests}/errors", ".bi") {
        let maybe = rt.sub(ref c, t, rt.base(f));
        if maybe == null { continue; }
        var s = maybe;
        checkError(ref c, ref s, f);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn checkError(ref rt.Ctx c, ref rt.T t, str f) {
    let src = rt.readText(f) ?? "";
    var wants = List<str>();
    for line in src.split("\n") {
        let i = line.find("// error:");
        if i != null { ref wants.push(line.sub(i + 9, line.len()).trim()); }
    }
    // a file with a "// run: bic shader" line is compiled by bic shader
    let List<str> argv = src.contains("// run: bic shader")
        ? [c.bic, "shader", "--no-lint", "-o", rt.tempDir(ref c), f]
        : [c.bic, "check", "--no-lint", f];
    let r = rt.combined(rt.cmd(argv));
    if !r.started {
        ref t.fatal(r.err);
        return;
    }
    if r.code == 0 {
        ref t.fatal("expected a compile error, got success");
        return;
    }
    for w in wants {
        if !r.out.contains(w) { ref t.errorf("missing error {rt.quote(w)} in:\n{r.out}"); }
    }
}
