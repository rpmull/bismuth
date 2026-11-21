// fpath: the parts of Go's path/filepath that install uses (Join, Clean,
// Dir, Base, IsAbs, Rel, Abs, ToSlash, FromSlash, VolumeName), for the
// OS this program runs on: `\` paths with volume names on Windows, `/`
// paths elsewhere, as Go's filepath does whatever GOOS the options name.

import minstall.osys;

fn sep() : u8 { osys.isWindows() ? 92 : 47 }

fn sepStr() : str { osys.isWindows() ? "\\" : "/" }

fn isSep(u8 c) : bool { c == 47 || (osys.isWindows() && c == 92) }

fn isLetter(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }

// volumeNameLen is the length of p's leading volume name: "C:" or
// `\\host\share` on Windows, nothing elsewhere.
fn volumeNameLen(view str p) : int {
    if !osys.isWindows() { return 0; }
    let n = p.len();
    if n >= 2 && p.byteAt(1) == 58 && isLetter(p.byteAt(0)) { return 2; }
    if n >= 2 && isSep(p.byteAt(0)) && isSep(p.byteAt(1)) {
        // UNC: \\host\share
        var i = 2;
        while i < n && !isSep(p.byteAt(i)) { i += 1; }
        if i == 2 || i >= n { return n >= 3 ? i : 0; }
        i += 1;
        while i < n && !isSep(p.byteAt(i)) { i += 1; }
        return i;
    }
    0
}

fn volumeName(view str p) : str { p.sub(0, volumeNameLen(p)) }

fn fromSlash(view str p) : str {
    if !osys.isWindows() { return "{p}"; }
    p.replace("/", "\\")
}

fn toSlash(view str p) : str {
    if !osys.isWindows() { return "{p}"; }
    p.replace("\\", "/")
}

fn isAbs(view str p) : bool {
    if !osys.isWindows() { return p.len() > 0 && p.byteAt(0) == 47; }
    let l = volumeNameLen(p);
    if l == 0 { return false; }
    if l > 2 { return true; }  // UNC
    p.len() > l && isSep(p.byteAt(l))
}

// clean is filepath.Clean.
fn clean(view str path0) : str {
    let vl = volumeNameLen(path0);
    let path = path0.sub(vl, path0.len());
    if path == "" {
        if vl > 1 && isSep(path0.byteAt(0)) && isSep(path0.byteAt(1)) { return fromSlash(path0); }
        return "{path0}.";
    }
    let rooted = isSep(path.byteAt(0));
    let n = path.len();
    var out = List<u8>();
    var r = 0;
    var dotdot = 0;
    if rooted {
        ref out.push(sep());
        r = 1;
        dotdot = 1;
    }
    while r < n {
        let c = path.byteAt(r);
        if isSep(c) {
            r += 1;
        } else if c == 46 && (r + 1 == n || isSep(path.byteAt(r + 1))) {
            r += 1;
        } else if c == 46 && path.byteAt(r + 1) == 46 && (r + 2 == n || isSep(path.byteAt(r + 2))) {
            r += 2;
            if out.len() > dotdot {
                var w = out.len() - 1;
                while w > dotdot && !isSep(out[w]) { w -= 1; }
                ref out.truncate(w);
            } else if !rooted {
                if out.len() > 0 { ref out.push(sep()); }
                ref out.push(46);
                ref out.push(46);
                dotdot = out.len();
            }
        } else {
            if (rooted && out.len() != 1) || (!rooted && out.len() != 0) { ref out.push(sep()); }
            while r < n && !isSep(path.byteAt(r)) {
                ref out.push(path.byteAt(r));
                r += 1;
            }
        }
    }
    if out.len() == 0 { ref out.push(46); }
    var b = StrBuf.new();
    ref b.write(path0.sub(0, vl));
    for c in out { ref b.writeByte(c); }
    fromSlash(b.str())
}

// join is filepath.Join of two elements.
fn join(view str a, view str b) : str {
    if a == "" && b == "" { return ""; }
    if a == "" { return clean(b); }
    if b == "" { return clean(a); }
    clean("{a}{sepStr()}{b}")
}

fn join3(view str a, view str b, view str c) : str { join(join(a, b), c) }

fn join4(view str a, view str b, view str c, view str d) : str { join(join3(a, b, c), d) }

// joinList is filepath.Join.
fn joinList(view List<str> elems) : str {
    var r = "";
    for e in elems { r = join(r, e); }
    r
}

// dir is filepath.Dir.
fn dir(view str p) : str {
    let vol = volumeName(p);
    var i = p.len() - 1;
    while i >= vol.len() && !isSep(p.byteAt(i)) { i -= 1; }
    let d = clean(p.sub(vol.len(), i + 1));
    if d == "." && vol.len() > 2 { return vol; }
    "{vol}{d}"
}

// base is filepath.Base.
fn base(view str p0) : str {
    if p0 == "" { return "."; }
    var p = p0.sub(0, p0.len());
    while p.len() > 0 && isSep(p.byteAt(p.len() - 1)) { p = p.sub(0, p.len() - 1); }
    p = p.sub(volumeNameLen(p), p.len());
    var i = p.len() - 1;
    while i >= 0 && !isSep(p.byteAt(i)) { i -= 1; }
    if i >= 0 { p = p.sub(i + 1, p.len()); }
    if p == "" { return sepStr(); }
    p
}

fn sameWord(view str a, view str b) : bool {
    if osys.isWindows() { return a.toLower() == b.toLower(); }
    a == b
}

// rel is filepath.Rel; err gets Go's error text when there is no relative
// path.
fn rel(view str basepath, view str targpath, ref str err) : str {
    let baseVol = volumeName(basepath);
    let targVol = volumeName(targpath);
    var b = clean(basepath);
    var t = clean(targpath);
    if sameWord(t, b) { return "."; }
    b = b.sub(baseVol.len(), b.len());
    t = t.sub(targVol.len(), t.len());
    if b == "." {
        b = "";
    } else if b == "" && volumeNameLen(baseVol) > 2 {
        b = sepStr();
    }
    let s = sep();
    let baseSlashed = b.len() > 0 && b.byteAt(0) == s;
    let targSlashed = t.len() > 0 && t.byteAt(0) == s;
    if baseSlashed != targSlashed || !sameWord(baseVol, targVol) {
        err = "Rel: can't make {targpath} relative to {basepath}";
        return "";
    }
    let bl = b.len();
    let tl = t.len();
    var b0 = 0;
    var bi = 0;
    var t0 = 0;
    var ti = 0;
    loop {
        while bi < bl && b.byteAt(bi) != s { bi += 1; }
        while ti < tl && t.byteAt(ti) != s { ti += 1; }
        if !sameWord(t.sub(t0, ti), b.sub(b0, bi)) { break; }
        if bi < bl { bi += 1; }
        if ti < tl { ti += 1; }
        b0 = bi;
        t0 = ti;
    }
    if b.sub(b0, bi) == ".." {
        err = "Rel: can't make {targpath} relative to {basepath}";
        return "";
    }
    if b0 != bl {
        var seps = 0;
        var k = b0;
        while k < bl {
            if b.byteAt(k) == s { seps += 1; }
            k += 1;
        }
        var out = StrBuf.new();
        ref out.write("..");
        var i = 0;
        while i < seps {
            ref out.writeByte(s);
            ref out.write("..");
            i += 1;
        }
        if t0 != tl {
            ref out.writeByte(s);
            ref out.write(t.sub(t0, tl));
        }
        return out.str();
    }
    t.sub(t0, tl)
}

// abs is filepath.Abs.
fn abs(view str p, ref str err) : str {
    if isAbs(p) { return clean(p); }
    let wd = osys.getwd(ref err);
    if err != "" { return ""; }
    join(wd, p)
}
