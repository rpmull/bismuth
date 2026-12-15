import mc.lex;
import mc.parse;
import mc.emit;
import mc.ast;
import std.os;
import std.io.fs;
// mcdev in.i... : transpile C files (preprocessed) into one module on stdout, or $MC_OUT.
fn main() {
    let args = os.args();
    var prog = ast.newProg();
    var List<str> srcs = List<str>();
    for i in 1..args.len() {
        let src = fs.readText(args[i]).or("");
        let lx = lex.tokenize(src);
        var p = parse.newParserWith(lx, prog, i);
        parse.parseProgram(ref p);
        prog = p.prog;
        eprint("{args[i]}: {lx.toks.len()} tokens, {prog.nodes.len()} nodes, {prog.objs.len()} objs");
        for e in prog.errors { eprint("error: {e}"); }
        prog.errors = List<str>();
        ref srcs.push(args[i]);
    }
    var e = emit.newEmitter(prog, "c");
    if os.env("MC_CRT") != null { e.crtImport = os.env("MC_CRT") ?? ""; }
    let out = ref emit.emitProgram(ref e, srcs);
    for x in e.errors { eprint("emit error: {x}"); }
    for x in e.notes { eprint("note: {x}"); }
    let path = os.env("MC_OUT") ?? "";
    if path != "" { fs.write(path, out).expect("write"); } else { printRaw(out); }
}
