// rt_ts: bic ts, TypeScript declarations for a program's @ts types:
//
//   tests/ts/NAME.bi with NAME.d.ts   bic ts must write exactly the .d.ts
//   tests/ts/NAME.bi without one      bic ts must fail with the "// error:" texts
//
// TestTsTypeCheck checks the declarations with tsc (skipped without one
// in PATH): each must type-check, and each line "Type = json" its program
// prints (values as std.encoding.json writes them, as a server sends
// them) must be a Type, so the declarations match what is sent.

import rt;

fn testTs(ref rt.Ctx c, ref rt.T t) {
    for f in rt.glob("{c.tests}/ts", ".bi") {
        let maybe = rt.sub(ref c, t, rt.base(f));
        if maybe == null { continue; }
        var s = maybe;
        checkDecls(ref c, ref s, f);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn tsCmd(view rt.Ctx c, str f, str out = "") : rt.Cmd {
    var cm = rt.cmd([c.bic, "ts", "--no-lint", rt.base(f)]);
    if out != "" { cm = rt.cmd([c.bic, "ts", "--no-lint", "-o", out, rt.base(f)]); }
    cm.dir = rt.dirOf(f);
    cm
}

fn checkDecls(ref rt.Ctx c, ref rt.T t, str f) {
    let want = rt.readText("{rt.trimSuffix(f, ".bi")}.d.ts");
    if want == null {
        // an error test
        let src = rt.readText(f) ?? "";
        var wants = List<str>();
        for line in src.split("\n") {
            let i = line.find("// error:");
            if i != null { ref wants.push(line.sub(i + 9, line.len()).trim()); }
        }
        let r = rt.combined(tsCmd(c, f));
        if !r.started {
            ref t.fatal(r.err);
            return;
        }
        if r.code == 0 {
            ref t.fatal("expected bic ts to fail, got success");
            return;
        }
        for w in wants {
            if !r.out.contains(w) { ref t.errorf("missing error {rt.quote(w)} in:\n{r.out}"); }
        }
        return;
    }
    let r = rt.output(tsCmd(c, f));
    if !r.ok() {
        ref t.fatal("{r.status()}\n{r.err}");
        return;
    }
    if r.out != want { ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}"); }
}

fn testTsTypeCheck(ref rt.Ctx c, ref rt.T t) {
    let tsc = rt.lookPath("tsc");
    if tsc == null {
        ref t.skip("no tsc in PATH (npm install -g typescript)");
        return;
    }
    for f in rt.glob("{c.tests}/ts", ".bi") {
        if rt.readText("{rt.trimSuffix(f, ".bi")}.d.ts") == null { continue; }
        let maybe = rt.sub(ref c, t, rt.base(f));
        if maybe == null { continue; }
        var s = maybe;
        typeCheck(ref c, ref s, f, tsc);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn typeCheck(ref rt.Ctx c, ref rt.T t, str f, str tsc) {
    let dir = rt.tempDir(ref c);
    let name = rt.trimSuffix(rt.base(f), ".bi");
    let g = rt.combined(tsCmd(c, f, "{dir}/{name}.d.ts"));
    if !g.ok() {
        ref t.fatal("bic ts: {g.status()}\n{g.out}");
        return;
    }
    var run = rt.cmd([c.bic, "run", "--no-lint", rt.base(f)]);
    run.dir = rt.dirOf(f);
    let r = rt.output(run);
    if !r.ok() {
        ref t.fatal("bic run: {r.status()}\n{r.out}{r.err}");
        return;
    }
    let decls = rt.readText("{dir}/{name}.d.ts") ?? "";
    var names = List<str>();
    for line in decls.split("\n") {
        var rest = "";
        if line.startsWith("export interface ") { rest = line.sub(17, line.len()); }
        if line.startsWith("export type ") { rest = line.sub(12, line.len()); }
        var i = 0;
        while i < rest.len() && rest.byteAt(i) != 32 && rest.byteAt(i) != 60 { i += 1; }
        if i > 0 { ref names.push(rest.sub(0, i)); }
    }
    var b = StrBuf.new();
    ref b.write("import type \{ {names.join(", ")} } from \"./{name}\";\n");
    var n = 0;
    for line in r.out.split("\n") {
        let eq = line.find(" = ");
        if eq == null { continue; }
        ref b.write("export const v{n}: {line.sub(0, eq)} = {line.sub(eq + 3, line.len())};\n");
        n += 1;
    }
    if !rt.writeText(ref t, "{dir}/check.ts", b.str()) { return; }
    var cm = rt.cmd([tsc, "--noEmit", "--strict", "check.ts", "{name}.d.ts"]);
    cm.dir = dir;
    let x = rt.combined(cm);
    if !x.ok() { ref t.errorf("tsc: {x.status()}\n{x.out}\n--- check.ts\n{b.str()}"); }
}
