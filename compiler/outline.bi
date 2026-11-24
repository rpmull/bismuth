// outline: the declarations of a file, for document symbols and
// workspace symbol search (a port of compiler/outline.go).

import eanalysis;
import ast;
import parser;
import util;

// Outline is a tree of OutlineItems: one entry per item, children by
// index lists.
struct Outline {
    List<str> name;
    List<int> kind;
    List<str> typeKind;     // for ETYPE: struct, enum, type, distinct, impl
    List<str> detail;
    // start and end span the whole declaration; sel is its name
    List<eanalysis.Loc> start;
    List<eanalysis.Loc> end;
    List<eanalysis.Loc> sel;
    List<List<int>> children;
    List<int> top;          // the top-level items, in order
}

fn newOutline() : Outline {
    Outline {
        name: List<str>(), kind: List<int>(), typeKind: List<str>(), detail: List<str>(), start: List<eanalysis.Loc>(), end: List<eanalysis.Loc>(),
        sel: List<eanalysis.Loc>(), children: List<List<int>>(), top: List<int>(),
    }
}

// OutlineCtx is what building an outline reads: the tree and the file.
struct OutlineCtx {
    ast.Ast tr;
    eanalysis.SrcFile f;
}

impl OutlineCtx {
    fn loc(view self, int n) : eanalysis.Loc {
        let p = self.tr.pos[n];
        let off = p % 4294967296;
        if off >= ast.REL_POS { return eanalysis.mkLoc(self.f.path, (off - ast.REL_POS) / 65536 + 1, (off - ast.REL_POS) % 65536 + 1); }
        if off >= ast.VIRTUAL_POS { return eanalysis.mkLoc(self.f.path, 1, off - ast.VIRTUAL_POS + 1); }
        self.f.locAt(off)
    }

    fn fnDetail(view self, int fd) : str {
        var stops = List<str>();
        ref stops.push("->");
        ref stops.push(";");
        ref stops.push("\{");
        let sel = self.f.nameAfter(self.loc(fd), self.tr.s[fd]);
        eanalysis.trimSuffix(eanalysis.collapse(self.f.textUntil(self.f.declStart(sel), stops)), " unsafe")
    }
}

fn item(ref Outline o, view OutlineCtx x, str name, int k, int node, str detail) : int {
    let p = x.loc(node);
    let sel = x.f.nameAfter(p, name);
    var st = x.f.declStart(sel);
    if eanalysis.locLess(p, st) { st = p; }
    var end = eanalysis.noLoc();
    let start = x.f.declExtent(st, ref end);
    let id = o.name.len();
    ref o.name.push(name);
    ref o.kind.push(k);
    ref o.typeKind.push("");
    ref o.detail.push(detail);
    ref o.start.push(start);
    ref o.end.push(end);
    ref o.sel.push(sel);
    ref o.children.push(List<int>());
    id
}

// outlineOf lists the declarations of a parsed file (the N_MODULE node m
// of tr) whose text is f.
fn outlineOf(view ast.Ast tr, int m, view eanalysis.SrcFile f) : Outline {
    var o = newOutline();
    if m < 0 { return o; }
    let x = OutlineCtx { tr: tr, f: f };
    var items = List<int>();
    var decls = List<int>();
    var i = 0;
    while i < tr.count(m) {
        ref decls.push(tr.kid(m, i));
        i += 1;
    }
    for sd in decls {
        if tr.kind[sd] != ast.N_STRUCT { continue; }
        let it = item(ref o, x, tr.s[sd], eanalysis.ETYPE, sd, "struct");
        o.typeKind[it] = "struct";
        var j = 0;
        while j < tr.count(sd) {
            let fd = tr.kid(sd, j);
            j += 1;
            if tr.kind[fd] != ast.N_FIELDDECL || tr.s[fd] == "" { continue; }
            let c = item(ref o, x, tr.s[fd], eanalysis.EFIELD, fd, eanalysis.typeExprText(tr, tr.a[fd]));
            ref o.children[it].push(c);
        }
        ref items.push(it);
    }
    for ed in decls {
        if tr.kind[ed] != ast.N_ENUM { continue; }
        let it = item(ref o, x, tr.s[ed], eanalysis.ETYPE, ed, "enum");
        o.typeKind[it] = "enum";
        var j = 0;
        while j < tr.count(ed) {
            let vd = tr.kid(ed, j);
            j += 1;
            let c = item(ref o, x, tr.s[vd], eanalysis.EVARIANT, vd, "");
            let sl = o.sel[c];
            o.start[c] = sl;
            o.end[c] = eanalysis.mkLoc(sl.file, sl.line, sl.col + tr.s[vd].len());
            ref o.children[it].push(c);
        }
        ref items.push(it);
    }
    for td in decls {
        if tr.kind[td] != ast.N_TYPEDECL { continue; }
        let it = item(ref o, x, tr.s[td], eanalysis.ETYPE, td, eanalysis.typeExprText(tr, tr.a[td]));
        o.typeKind[it] = "type";
        if tr.f[td] == 1 { o.typeKind[it] = "distinct"; }
        ref items.push(it);
    }
    for cd in decls {
        if tr.kind[cd] != ast.N_CONST { continue; }
        ref items.push(item(ref o, x, tr.s[cd], eanalysis.ECONST, cd, eanalysis.typeExprText(tr, tr.a[cd])));
    }
    for fd in decls {
        if tr.kind[fd] != ast.N_FN { continue; }
        ref items.push(item(ref o, x, tr.s[fd], eanalysis.EFUNC, fd, x.fnDetail(fd)));
    }
    for id in decls {
        let k = tr.kind[id];
        var fns = List<int>();
        var target = "";
        if k == ast.N_IMPL {
            target = eanalysis.typeExprText(tr, tr.a[id]);
            var j = 0;
            while j < tr.count(id) {
                ref fns.push(tr.kid(id, j));
                j += 1;
            }
        } else if k == ast.N_STRUCT {
            var j = 0;
            while j < tr.count(id) {
                let mf = tr.kid(id, j);
                if tr.kind[mf] == ast.N_FN { ref fns.push(mf); }
                j += 1;
            }
            if fns.len() == 0 { continue; }
            // a struct's own methods: an impl of the struct itself
            target = tr.s[id];
            let h = tr.e.get(id);
            if h >= 0 && tr.count(h) > 0 {
                var tps = List<str>();
                var t = 0;
                while t < tr.count(h) {
                    ref tps.push(tr.s[tr.kid(h, t)]);
                    t += 1;
                }
                target = "{target}<{eanalysis.joinStrs(tps, ", ")}>";
            }
        } else {
            continue;
        }
        var end = eanalysis.noLoc();
        let start = f.declExtent(x.loc(id), ref end);
        let it = o.name.len();
        ref o.name.push("impl {target}");
        ref o.kind.push(eanalysis.ETYPE);
        ref o.typeKind.push("impl");
        ref o.detail.push("");
        ref o.start.push(start);
        ref o.end.push(end);
        ref o.sel.push(start);
        ref o.children.push(List<int>());
        for fd in fns {
            let c = item(ref o, x, tr.s[fd], eanalysis.EMETHOD, fd, x.fnDetail(fd));
            ref o.children[it].push(c);
        }
        ref items.push(it);
    }
    // stable sort by start
    var a = 1;
    while a < items.len() {
        var b = a;
        while b > 0 && eanalysis.locLess(o.start[items[b]], o.start[items[b - 1]]) {
            let t = items[b - 1];
            items[b - 1] = items[b];
            items[b] = t;
            b -= 1;
        }
        a += 1;
    }
    o.top = items;
    o
}

// parseOutline parses src on its own (no checking) and returns its
// outline, for workspace-wide symbol search.
fn parseOutline(str path, str src) : Outline {
    let f = eanalysis.newSrcFile(path, src);
    var tr = ast.newAst();
    var pe = parser.newParseErrors();
    let m = parser.parseFileE(ref tr, "main", path, src, false, true, ref pe);
    outlineOf(tr, m, f)
}
