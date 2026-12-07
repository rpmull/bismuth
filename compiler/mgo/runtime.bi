// mgo.runtime: picks the helpers of mgo/gort.bi a translated module uses.

const GORT = core.includeStr("gort.bi");

struct Helper {
    str name = "";
    List<str> deps = List<str>();
    str code = "";
}

fn helpers() : List<Helper> {
    var out = List<Helper>();
    let lines = GORT.lines();
    var cur = Helper {};
    var have = false;
    var body = StrBuf.new();
    for ln in lines {
        if ln.startsWith("// @helper ") {
            if have {
                cur.code = body.str().trimEnd();
                ref out.push(cur);
            }
            let parts = ln.sub(11, ln.len()).trim().split(" ");
            cur = Helper { name: parts[0] };
            var k = 1;
            while k < parts.len() {
                if parts[k] != "" { ref cur.deps.push(parts[k]); }
                k += 1;
            }
            body = StrBuf.new();
            have = true;
            continue;
        }
        if have {
            ref body.write(ln);
            ref body.write("\n");
        }
    }
    out
}

// codeFor returns the helpers named in used (and what they need), in file order.
fn codeFor(view List<str> used) : str {
    if used.len() == 0 { return ""; }
    let hs = helpers();
    var want = Map<str, bool>();
    var stack = List<str>();
    for u in used { ref stack.push(u); }
    while stack.len() > 0 {
        let n = ref stack.pop() ?? "";
        if want.has(n) { continue; }
        ref want.set(n, true);
        for h in hs {
            if h.name == n {
                for d in h.deps { ref stack.push(d); }
            }
        }
    }
    var b = StrBuf.new();
    for h in hs {
        if want.has(h.name) && h.name != "goEnd" {
            ref b.write("\n");
            ref b.write(h.code);
            ref b.write("\n");
        }
    }
    b.str()
}
