// files: placing files atomically and the install record (a port of
// install/files.go).

import minstall.layout;
import minstall.osys;
import minstall.fpath;
import std.crypto;
import std.encoding.json;

// What placeFile did (Go's placed).
const PLACED_NEW = 0;        // there was no file before
const PLACED_UPDATED = 1;    // a different file was replaced
const PLACED_UNCHANGED = 2;  // the same bytes were already there
const PLACED_SELF = 3;       // src is dst (an installed bic installing itself)

// placeFile puts a copy of src at dst atomically: the bytes go to a
// temporary file in dst's directory, which is then renamed over dst, so
// dst is always either the old file or the whole new one. On Windows a
// running executable can't be replaced or deleted, but it can be renamed:
// the old dst is moved aside to dst.old first (removed on the next
// install, once nothing runs it).
fn placeFile(view str src, view str dst, view str goos, ref str err) : int {
    var si = osys.newInfo();
    let se = osys.stat(src, ref si);
    if se != "" {
        err = se;
        return 0;
    }
    var di = osys.newInfo();
    if osys.stat(dst, ref di) == "" && osys.sameFile(si, di) { return PLACED_SELF; }
    var li = osys.newInfo();
    let existed = osys.lstat(dst, ref li) == "";
    if existed && sameContent(src, dst) { return PLACED_UNCHANGED; }
    let tmp = copyTemp(src, fpath.dir(dst), ".{fpath.base(dst)}.new-", ref err);
    if err != "" { return 0; }
    if goos == "windows" && existed {
        let aside = moveAside(dst, ref err);
        if err != "" {
            osys.remove(tmp);
            return 0;
        }
        let re = osys.rename(tmp, dst);
        if re != "" {
            osys.rename(aside, dst);
            osys.remove(tmp);
            err = re;
            return 0;
        }
        osys.remove(aside);  // fails while it runs; cleanAside gets it later
    } else {
        let re = osys.rename(tmp, dst);
        if re != "" {
            osys.remove(tmp);
            err = re;
            return 0;
        }
    }
    if existed { return PLACED_UPDATED; }
    PLACED_NEW
}

// copyTemp copies src into a new executable file in dir and syncs it.
fn copyTemp(view str src, view str dir, view str pattern, ref str err) : str {
    let data = osys.readFile(src, ref err);
    if err != "" { return ""; }
    var name = "";
    err = osys.writeTemp(dir, pattern, data, 493, ref name);
    if err != "" { return ""; }
    name
}

// moveAside renames p to p.old (or p.old-N when an earlier p.old is still
// running and can't be removed) and returns the new name.
fn moveAside(view str p, ref str err) : str {
    var i = 0;
    while i < 100 {
        var aside = "{p}.old";
        if i > 0 { aside = "{p}.old-{i}"; }
        var fi = osys.newInfo();
        if osys.lstat(aside, ref fi) == "" {
            if osys.remove(aside) != "" {
                i += 1;
                continue;
            }
        }
        let re = osys.rename(p, aside);
        if re != "" {
            err = re;
            return "";
        }
        return aside;
    }
    err = "can't move {p} aside";
    ""
}

// cleanAside removes what moveAside and interrupted copies left in dir,
// skipping files still in use.
fn cleanAside(view str dir) {
    var ents = List<str>();
    if osys.readDir(dir, ref ents) != "" { return; }
    for n in ents {
        for t in layout.tools() {
            var exes = List<str>();
            ref exes.push(t);
            ref exes.push("{t}.exe");
            for e in exes {
                if n.startsWith("{e}.old") || n.startsWith(".{e}.new-") { osys.remove(fpath.join(dir, n)); }
            }
        }
    }
}

fn sameContent(view str a, view str b) : bool {
    var err = "";
    let ha = hashFile(a, ref err);
    if err != "" { return false; }
    let hb = hashFile(b, ref err);
    err == "" && ha == hb
}

// hashFile is the SHA-256 of a file's bytes, in hex.
fn hashFile(view str p, ref str err) : str {
    let data = osys.readFile(p, ref err);
    if err != "" { return ""; }
    sha256Hex(data)
}

fn sha256Hex(view str data) : str {
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    ref h.updateStr(data);
    let d = h.finish();
    hexStr(d)
}

fn hexStr(view List<u8> d) : str {
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    for c in d {
        ref b.writeByte(digits.byteAt(int(c) >> 4));
        ref b.writeByte(digits.byteAt(int(c) & 15));
    }
    b.str()
}

// writeFileAtomic writes data to p through a temporary file and a rename.
// It reports whether p changed.
fn writeFileAtomic(view str p, view str data, int perm, ref str err) : bool {
    var re = "";
    let old = osys.readFile(p, ref re);
    if re == "" && old == data { return false; }
    let me = osys.mkdirAll(fpath.dir(p), 493);
    if me != "" {
        err = me;
        return false;
    }
    var name = "";
    let we = osys.writeTemp(fpath.dir(p), ".{fpath.base(p)}.new-", data, perm, ref name);
    if we != "" {
        err = we;
        return false;
    }
    let rn = osys.rename(name, p);
    if rn != "" {
        osys.remove(name);
        err = rn;
        return false;
    }
    true
}

// removeFile removes p and reports whether it was there.
fn removeFile(view str p, ref str err) : bool {
    let e = osys.remove(p);
    if e == "" { return true; }
    if osys.isNotExist(e) { return false; }
    err = e;
    false
}

// removeEmptyDir removes dir if it is empty.
fn removeEmptyDir(view str dir) {
    var ents = List<str>();
    if osys.readDir(dir, ref ents) == "" && ents.len() == 0 { osys.remove(dir); }
}

// Manifest is what install.json records about an install.
struct Manifest {
    str version;
    str bin;
    List<str> tools;
    bool toolsNull;     // Go's nil slice: "tools": null
    str installed;      // RFC 3339, UTC
    str claudeSkill = "";   // the Claude Code skill folder install put in place, "" for none
    str thirdParty = "";    // the third_party folder install put in place, "" for none
}

fn emptyManifest() : Manifest {
    Manifest { version: "", bin: "", tools: List<str>(), toolsNull: true, installed: "0001-01-01T00:00:00Z" }
}

fn manifestPath(view layout.Layout l) : str { fpath.join(l.state, "install.json") }

// readManifest returns the install recorded in the layout; ok is false
// when there is none (Go's nil).
fn readManifest(view layout.Layout l, ref bool ok) : Manifest {
    ok = false;
    var err = "";
    let b = osys.readFile(manifestPath(l), ref err);
    if err != "" { return emptyManifest(); }
    var m = emptyManifest();
    if !unmarshalManifest(b, ref m) { return emptyManifest(); }
    ok = true;
    m
}

// unmarshalManifest is json.Unmarshal into a Manifest: keys match without
// case, a value of the wrong type is an error.
fn unmarshalManifest(view str text, ref Manifest m) : bool {
    match json.parse(text) {
        Ok(v) => {
            if v.isNull() { return true; }
            if !v.isObject() { return false; }
            var good = true;
            for mb in v.members() {
                let k = mb.key.toLower();
                let x = mb.value;
                if k == "claudeskill" {
                    if x.isStr() {
                        m.claudeSkill = x.str() ?? "";
                    } else if !x.isNull() {
                        good = false;
                    }
                } else if k == "thirdparty" {
                    if x.isStr() {
                        m.thirdParty = x.str() ?? "";
                    } else if !x.isNull() {
                        good = false;
                    }
                } else if k == "version" || k == "bin" {
                    var s = "";
                    if x.isStr() {
                        s = x.str() ?? "";
                    } else if !x.isNull() {
                        good = false;
                        continue;
                    } else if k == "version" {
                        s = m.version;
                    } else {
                        s = m.bin;
                    }
                    if k == "version" { m.version = s; } else { m.bin = s; }
                } else if k == "tools" {
                    if x.isNull() {
                        m.tools = List<str>();
                        m.toolsNull = true;
                    } else if x.isArray() {
                        var ts = List<str>();
                        for t in x.items() {
                            if t.isStr() {
                                ref ts.push(t.str() ?? "");
                            } else if t.isNull() {
                                ref ts.push("");
                            } else {
                                good = false;
                            }
                        }
                        m.tools = ts;
                        m.toolsNull = false;
                    } else {
                        good = false;
                    }
                } else if k == "installed" {
                    if x.isStr() {
                        let s = x.str() ?? "";
                        if !looksRFC3339(s) { return false; }
                        m.installed = s;
                    } else if !x.isNull() {
                        good = false;
                    }
                }
            }
            good
        },
        Err(e) => false,
    }
}

// looksRFC3339 checks the shape of a time.Time's JSON text:
// 2006-01-02T15:04:05[.frac](Z|±hh:mm).
fn looksRFC3339(view str s) : bool {
    if s.len() < 20 { return false; }
    let shape = "dddd-dd-ddTdd:dd:dd";
    var i = 0;
    while i < 19 {
        let c = s.byteAt(i);
        let want = shape.byteAt(i);
        if want == 100 {
            if c < 48 || c > 57 { return false; }
        } else if c != want {
            return false;
        }
        i += 1;
    }
    true
}

fn writeManifest(view layout.Layout l, view Manifest m) : str {
    var b = StrBuf.new();
    ref b.write("\{\n");
    ref b.write("  \"version\": {jsonQuote(m.version)},\n");
    ref b.write("  \"bin\": {jsonQuote(m.bin)},\n");
    if m.toolsNull {
        ref b.write("  \"tools\": null,\n");
    } else if m.tools.len() == 0 {
        ref b.write("  \"tools\": [],\n");
    } else {
        ref b.write("  \"tools\": [\n");
        var i = 0;
        while i < m.tools.len() {
            ref b.write("    {jsonQuote(m.tools[i])}");
            if i + 1 < m.tools.len() { ref b.write(","); }
            ref b.write("\n");
            i += 1;
        }
        ref b.write("  ],\n");
    }
    if m.claudeSkill != "" { ref b.write("  \"claudeSkill\": {jsonQuote(m.claudeSkill)},\n"); }
    if m.thirdParty != "" { ref b.write("  \"thirdParty\": {jsonQuote(m.thirdParty)},\n"); }
    ref b.write("  \"installed\": {jsonQuote(m.installed)}\n");
    ref b.write("}\n");
    var err = "";
    writeFileAtomic(manifestPath(l), b.str(), 420, ref err);
    err
}

// jsonQuote is how encoding/json writes a string: HTML-safe, with \u
// escapes for control characters.
fn jsonQuote(view str s) : str {
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    ref b.writeByte(34);
    var i = 0;
    let n = s.len();
    while i < n {
        let c = s.byteAt(i);
        if c == 34 || c == 92 {
            ref b.writeByte(92);
            ref b.writeByte(c);
        } else if c == 10 {
            ref b.write("\\n");
        } else if c == 13 {
            ref b.write("\\r");
        } else if c == 9 {
            ref b.write("\\t");
        } else if c < 32 || c == 60 || c == 62 || c == 38 {
            ref b.write("\\u00");
            ref b.writeByte(digits.byteAt(int(c) >> 4));
            ref b.writeByte(digits.byteAt(int(c) & 15));
        } else if c == 226 && i + 2 < n && s.byteAt(i + 1) == 128 && (s.byteAt(i + 2) == 168 || s.byteAt(i + 2) == 169) {
            ref b.write(s.byteAt(i + 2) == 168 ? "\\u2028" : "\\u2029");
            i += 2;
        } else {
            ref b.writeByte(c);
        }
        i += 1;
    }
    ref b.writeByte(34);
    b.str()
}

// nowRFC3339 is time.Now().UTC().Truncate(time.Second) as JSON writes it.
fn nowRFC3339() : str {
    let secs = core.unixNanos() / 1000000000;
    let days = floorDiv(secs, 86400);
    let sod = secs - days * 86400;
    // civil from days (Howard Hinnant)
    let z = days + 719468;
    let era = floorDiv(z, 146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let mo = mp < 10 ? mp + 3 : mp - 9;
    let y = yoe + era * 400 + (mo <= 2 ? 1 : 0);
    "{pad(y, 4)}-{pad(mo, 2)}-{pad(d, 2)}T{pad(sod / 3600, 2)}:{pad(sod / 60 % 60, 2)}:{pad(sod % 60, 2)}Z"
}

fn floorDiv(int a, int b) : int {
    let q = a / b;
    (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
}

fn pad(int v, int w) : str {
    var s = "{v}";
    while s.len() < w { s = "0{s}"; }
    s
}

// sameTree reports whether the directories a and b hold the same names,
// the same subdirectories and files with the same bytes.
fn sameTree(view str a, view str b) : bool {
    var an = List<str>();
    var bn = List<str>();
    if osys.readDir(a, ref an) != "" || osys.readDir(b, ref bn) != "" { return false; }
    if an.len() != bn.len() { return false; }
    for n in an {
        var found = false;
        for m in bn {
            if m == n {
                found = true;
                break;
            }
        }
        if !found { return false; }
        let pa = fpath.join(a, n);
        let pb = fpath.join(b, n);
        var ia = osys.newInfo();
        var ib = osys.newInfo();
        if osys.stat(pa, ref ia) != "" || osys.stat(pb, ref ib) != "" { return false; }
        if osys.isDir(ia) != osys.isDir(ib) { return false; }
        if osys.isDir(ia) {
            if !sameTree(pa, pb) { return false; }
        } else if ia.size != ib.size || !sameContent(pa, pb) {
            return false;
        }
    }
    true
}

// copyTree copies the files and subdirectories of src into the existing
// directory dst.
fn copyTree(view str src, view str dst) : str {
    var names = List<str>();
    let re = osys.readDir(src, ref names);
    if re != "" { return re; }
    for n in names {
        let s = fpath.join(src, n);
        let d = fpath.join(dst, n);
        var fi = osys.newInfo();
        let se = osys.stat(s, ref fi);
        if se != "" { return se; }
        if osys.isDir(fi) {
            let me = osys.mkdirAll(d, 493);
            if me != "" { return me; }
            let ce = copyTree(s, d);
            if ce != "" { return ce; }
        } else {
            var err = "";
            let data = osys.readFile(s, ref err);
            if err != "" { return err; }
            let we = osys.writeFileTrunc(d, data, 420);
            if we != "" { return we; }
        }
    }
    ""
}

// placeTree puts a copy of the directory src at dst, as placeFile does a
// file: left alone when it already holds the same files, else copied
// beside dst and renamed into place, the old tree moved aside first and
// then removed, so dst is always a whole tree.
fn placeTree(view str src, view str dst, ref str err) : int {
    var si = osys.newInfo();
    let se = osys.stat(src, ref si);
    if se != "" {
        err = se;
        return 0;
    }
    var di = osys.newInfo();
    let existed = osys.stat(dst, ref di) == "";
    if existed && osys.sameFile(si, di) { return PLACED_SELF; }
    if existed && sameTree(src, dst) { return PLACED_UNCHANGED; }
    let parent = fpath.dir(dst);
    let me = osys.mkdirAll(parent, 493);
    if me != "" {
        err = me;
        return 0;
    }
    cleanTreeAside(dst);
    var tmp = "";
    let te = osys.mkdirTemp(parent, ".{fpath.base(dst)}.new-", ref tmp);
    if te != "" {
        err = te;
        return 0;
    }
    osys.chmod(tmp, 493);
    let ce = copyTree(src, tmp);
    if ce != "" {
        osys.removeAll(tmp);
        err = ce;
        return 0;
    }
    var aside = "";
    if existed {
        aside = "{dst}.old";
        osys.removeAll(aside);
        let re = osys.rename(dst, aside);
        if re != "" {
            osys.removeAll(tmp);
            err = re;
            return 0;
        }
    }
    let re = osys.rename(tmp, dst);
    if re != "" {
        if aside != "" { osys.rename(aside, dst); }
        osys.removeAll(tmp);
        err = re;
        return 0;
    }
    if aside != "" { osys.removeAll(aside); }
    if existed { return PLACED_UPDATED; }
    PLACED_NEW
}

// cleanTreeAside removes what an interrupted placeTree(.., dst) left
// beside dst.
fn cleanTreeAside(view str dst) {
    let parent = fpath.dir(dst);
    let base = fpath.base(dst);
    var ents = List<str>();
    if osys.readDir(parent, ref ents) != "" { return; }
    for n in ents {
        if n == "{base}.old" || n.startsWith(".{base}.new-") { osys.removeAll(fpath.join(parent, n)); }
    }
}
