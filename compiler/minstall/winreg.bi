// winreg: PATH and the .bi file type on Windows (a port of
// install/winreg.go).
//
// Windows: PATH is the Path value of HKCU\Environment (HKLM's Session
// Manager\Environment with --system), followed by a WM_SETTINGCHANGE
// broadcast so Explorer and new terminals see it, as rustup and the Go and
// Node installers do. .bi files get a ProgID, Bismuth.Source, under
// Software\Classes.
//
// Go's Registry interface has two implementations: the real registry
// (sys_windows.bi) and MemRegistry, an in-memory one for tests. Here a
// WinReg says which one it is, and the reg* functions dispatch.

import minstall.layout;
import minstall.profile;
import minstall.fpath;
import minstall.sys;

// ERR_NOT_FOUND is what a Registry returns for a missing key or value
// (Go's ErrNotFound).
const ERR_NOT_FOUND = "registry: not found";

const PROG_ID = "Bismuth.Source";
const MIME_TYPE = "text/x-bismuth";

// WinReg is a Registry with the keys install uses resolved (Go's winReg).
struct WinReg {
    bool mem;       // the options' MemRegistry, not the real one
    bool system;    // the real registry's hive: HKLM, else HKCU
    str env;        // the key holding Path
    str classes;    // Software\Classes
    str hive;       // for messages
    bool live;      // the real registry and real keys: broadcast changes
}

// registry is Go's Options.registry.
fn registry(view layout.Options o, view layout.Layout l, ref str err) : WinReg {
    var r = WinReg { mem: o.useMemReg, system: o.system, env: "Environment", classes: "Software\\Classes", hive: "HKCU", live: false };
    if o.system {
        r.env = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment";
        r.hive = "HKLM";
    }
    if !o.useMemReg {
        err = sys.systemRegistry(o.system);
        if err != "" { return r; }
        r.live = o.registryRoot == "";
    }
    let root = trimBackslashes(o.registryRoot);
    if root != "" {
        r.env = "{root}\\Environment";
        r.classes = "{root}\\Classes";
    }
    r
}

fn trimBackslashes(view str s) : str {
    var a = 0;
    var b = s.len();
    while a < b && s.byteAt(a) == 92 { a += 1; }
    while b > a && s.byteAt(b - 1) == 92 { b -= 1; }
    s.sub(a, b)
}

// The Registry methods.

fn regGetString(ref layout.Options o, view WinReg r, view str key, view str name, ref str val, ref bool expand) : str {
    if r.mem { return memGetString(o.memReg, key, name, ref val, ref expand); }
    sys.regGetString(r.system, key, name, ref val, ref expand)
}

fn regSetString(ref layout.Options o, view WinReg r, view str key, view str name, view str val, bool expand) : str {
    if r.mem { return memSetString(ref o.memReg, key, name, val, expand); }
    sys.regSetString(r.system, key, name, val, expand)
}

fn regDeleteValue(ref layout.Options o, view WinReg r, view str key, view str name) : str {
    if r.mem { return memDeleteValue(ref o.memReg, key, name); }
    sys.regDeleteValue(r.system, key, name)
}

fn regKeyInfo(ref layout.Options o, view WinReg r, view str key, ref bool exists, ref bool empty) : str {
    if r.mem { return memKeyInfo(o.memReg, key, ref exists, ref empty); }
    sys.regKeyInfo(r.system, key, ref exists, ref empty)
}

fn regDeleteKey(ref layout.Options o, view WinReg r, view str key) : str {
    if r.mem { return memDeleteKey(ref o.memReg, key); }
    sys.regDeleteKey(r.system, key)
}

fn regDeleteTree(ref layout.Options o, view WinReg r, view str key) : str {
    if r.mem { return memDeleteTree(ref o.memReg, key); }
    sys.regDeleteTree(r.system, key)
}

fn notifyEnv(view WinReg r) {
    if r.live { sys.broadcastEnvironment(); }
}

fn notifyAssoc(view WinReg r) {
    if r.live { sys.notifyAssociations(); }
}

// expandWin expands %NAME% references as REG_EXPAND_SZ values are.
fn expandWin(view layout.Options o, view str s0) : str {
    var s = "{s0}";
    var b = StrBuf.new();
    loop {
        let i0 = s.find("%");
        if i0 == null { break; }
        let i = i0;
        let rest = s.sub(i + 1, s.len());
        let j0 = rest.find("%");
        if j0 == null { break; }
        let j = j0;
        let name = s.sub(i + 1, i + 1 + j);
        let v = name == "" ? "" : layout.getenv(o, name);
        if name != "" && v != "" {
            ref b.write(s.sub(0, i));
            ref b.write(v);
        } else {
            ref b.write(s.sub(0, i + 2 + j));
        }
        s = s.sub(i + 2 + j, s.len());
    }
    ref b.write(s);
    b.str()
}

// normWin is Go's normWin(getenv): how two Path entries are compared.
fn normWin(view layout.Options o, view str p0) : str {
    var p = trimQuotes(expandWin(o, p0).trim());
    p = p.replace("/", "\\");
    var e = p.len();
    while e > 0 && p.byteAt(e - 1) == 92 { e -= 1; }
    p.sub(0, e).toLower()
}

fn trimQuotes(view str s) : str {
    var a = 0;
    var b = s.len();
    while a < b && s.byteAt(a) == 34 { a += 1; }
    while b > a && s.byteAt(b - 1) == 34 { b -= 1; }
    s.sub(a, b)
}

fn addWindowsPath(ref layout.Options o, view WinReg r, view layout.Layout l) : str {
    var val = "";
    var expand = false;
    var err = regGetString(ref o, r, r.env, "Path", ref val, ref expand);
    if err == ERR_NOT_FOUND {
        val = "";
        expand = true;
        err = "";
    }
    if err != "" { return err; }
    let where = "{r.hive}\\{r.env}";
    if profile.onPath(o, val, l.bin, ";", profile.NORM_WIN) {
        layout.say(ref o, "{l.bin} is already on your Path ({where})\n");
        return "";
    }
    var e = val.len();
    while e > 0 && val.byteAt(e - 1) == 59 { e -= 1; }
    var nv = val.sub(0, e);
    if nv != "" { nv = "{nv};"; }
    nv = "{nv}{l.bin}";
    err = regSetString(ref o, r, r.env, "Path", nv, expand);
    if err != "" { return err; }
    layout.say(ref o, "added {l.bin} to your Path ({where}); open a new terminal to use bic\n");
    notifyEnv(r);
    ""
}

fn removeWindowsPath(ref layout.Options o, view WinReg r, view layout.Layout l) : str {
    var val = "";
    var expand = false;
    var err = regGetString(ref o, r, r.env, "Path", ref val, ref expand);
    if err == ERR_NOT_FOUND { return ""; }
    if err != "" { return err; }
    let want = normWin(o, l.bin);
    var kept = List<str>();
    var removed = false;
    for e in val.split(";") {
        if e != "" && normWin(o, e) == want {
            removed = true;
            continue;
        }
        ref kept.push(e);
    }
    if !removed { return ""; }
    let nv = kept.join(";");
    var t = 0;
    while t < nv.len() && nv.byteAt(t) == 59 { t += 1; }
    if t == nv.len() {
        err = regDeleteValue(ref o, r, r.env, "Path");
    } else {
        err = regSetString(ref o, r, r.env, "Path", nv, expand);
    }
    if err != "" { return err; }
    layout.say(ref o, "removed {l.bin} from your Path ({r.hive}\\{r.env})\n");
    notifyEnv(r);
    ""
}

// setIfChanged writes a value unless it already holds val, and reports
// whether it wrote.
fn setIfChanged(ref layout.Options o, view WinReg r, view str key, view str name, view str val, bool expand, ref str err) : bool {
    var cur = "";
    var curExpand = false;
    let ge = regGetString(ref o, r, key, name, ref cur, ref curExpand);
    if ge == "" && cur == val && curExpand == expand { return false; }
    if ge != "" && ge != ERR_NOT_FOUND {
        err = ge;
        return false;
    }
    err = regSetString(ref o, r, key, name, val, expand);
    true
}

// registerWindows writes the .bi association: the extension key points to
// Bismuth.Source (unless the user already set another default, which is
// kept: Bismuth.Source is then only offered under Open with), and the
// ProgID carries the icon and the open, edit and "Run with bic" verbs.
fn registerWindows(ref layout.Options o, view WinReg r, view layout.Layout l, view str icon, ref str err) : bool {
    let ext = "{r.classes}\\.bi";
    let prog = "{r.classes}\\{PROG_ID}";
    let bic = fpath.join(l.bin, layout.exe(l, "bic"));
    let notepad = "\"%SystemRoot%\\System32\\notepad.exe\" \"%1\"";
    var vKey = List<str>();
    var vName = List<str>();
    var vVal = List<str>();
    var vExpand = List<bool>();
    var cur = "";
    var x = false;
    let ce = regGetString(ref o, r, ext, "", ref cur, ref x);
    if ce == ERR_NOT_FOUND || (ce == "" && (cur == "" || cur == PROG_ID)) {
        addVal(ref vKey, ref vName, ref vVal, ref vExpand, ext, "", PROG_ID, false);
    } else if ce != "" {
        err = ce;
        return false;
    } else {
        layout.say(ref o, "note: .bi files already open with {cur}; Bismuth.Source is added to Open with\n");
    }
    var ct = "";
    let cte = regGetString(ref o, r, ext, "Content Type", ref ct, ref x);
    if cte == ERR_NOT_FOUND || ct == MIME_TYPE { addVal(ref vKey, ref vName, ref vVal, ref vExpand, ext, "Content Type", MIME_TYPE, false); }
    var pt = "";
    let pte = regGetString(ref o, r, ext, "PerceivedType", ref pt, ref x);
    if pte == ERR_NOT_FOUND || pt == "text" { addVal(ref vKey, ref vName, ref vVal, ref vExpand, ext, "PerceivedType", "text", false); }
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{ext}\\OpenWithProgids", PROG_ID, "", false);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, prog, "", "Bismuth source file", false);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\DefaultIcon", "", icon, false);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell", "", "open", false);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell\\open\\command", "", notepad, true);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell\\edit\\command", "", notepad, true);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell\\run", "", "Run with bic", false);
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell\\run", "MUIVerb", "Run with bic", false);
    // cmd /k keeps the console open on the program's output; it strips
    // the outer quotes, leaving "bic.exe" run "file.bi"
    addVal(ref vKey, ref vName, ref vVal, ref vExpand, "{prog}\\shell\\run\\command", "", "\"%ComSpec%\" /k \"\"{bic}\" run \"%1\"\"", true);
    var changed = false;
    var i = 0;
    while i < vKey.len() {
        let w = setIfChanged(ref o, r, vKey[i], vName[i], vVal[i], vExpand[i], ref err);
        if err != "" { return changed; }
        changed = changed || w;
        i += 1;
    }
    changed
}

fn addVal(ref List<str> ks, ref List<str> ns, ref List<str> vs, ref List<bool> es, view str k, view str n, view str v, bool e) {
    ref ks.push("{k}");
    ref ns.push("{n}");
    ref vs.push("{v}");
    ref es.push(e);
}

// unregisterWindows removes Bismuth.Source and the parts of the .bi key
// that point to it, leaving anything else (another program's default, an
// editor's OpenWithProgids entry) in place.
fn unregisterWindows(ref layout.Options o, view WinReg r, ref str err) : bool {
    let ext = "{r.classes}\\.bi";
    let prog = "{r.classes}\\{PROG_ID}";
    var changed = false;
    var ok = false;
    var empty = false;
    err = regKeyInfo(ref o, r, prog, ref ok, ref empty);
    if err != "" { return false; }
    if ok {
        err = regDeleteTree(ref o, r, prog);
        if err != "" { return false; }
        changed = true;
    }
    var ours = false;
    var cur = "";
    var x = false;
    if regGetString(ref o, r, ext, "", ref cur, ref x) == "" && cur == PROG_ID {
        ours = true;
        err = regDeleteValue(ref o, r, ext, "");
        if err != "" { return changed; }
        changed = true;
    }
    var ct = "";
    if regGetString(ref o, r, ext, "Content Type", ref ct, ref x) == "" && ct == MIME_TYPE {
        err = regDeleteValue(ref o, r, ext, "Content Type");
        if err != "" { return changed; }
        changed = true;
    }
    var pt = "";
    if regGetString(ref o, r, ext, "PerceivedType", ref pt, ref x) == "" && pt == "text" && ours {
        err = regDeleteValue(ref o, r, ext, "PerceivedType");
        if err != "" { return changed; }
    }
    let owp = "{ext}\\OpenWithProgids";
    var pv = "";
    if regGetString(ref o, r, owp, PROG_ID, ref pv, ref x) == "" {
        err = regDeleteValue(ref o, r, owp, PROG_ID);
        if err != "" { return changed; }
        changed = true;
    }
    var ks = List<str>();
    ref ks.push(owp);
    ref ks.push(ext);
    for k in ks {
        var kok = false;
        var kempty = false;
        err = regKeyInfo(ref o, r, k, ref kok, ref kempty);
        if err != "" { return changed; }
        if kok && kempty {
            err = regDeleteKey(ref o, r, k);
            if err != "" { return changed; }
        }
    }
    changed
}

// MemRegistry is an in-memory Registry for tests. Key and value names are
// case-insensitive, as in the real registry. Keys are kept lowercased, a
// key's values in parallel lists.
struct MemRegistry {
    List<str> keys;
    List<List<str>> names;
    List<List<str>> vals;
    List<List<bool>> expands;
}

fn newMemRegistry() : MemRegistry {
    MemRegistry { keys: List<str>(), names: List<List<str>>(), vals: List<List<str>>(), expands: List<List<bool>>() }
}

fn memKey(view str k) : str { trimBackslashes(k).toLower() }

fn memFind(view MemRegistry m, view str k) : int {
    var i = 0;
    while i < m.keys.len() {
        if m.keys[i] == k { return i; }
        i += 1;
    }
    -1
}

fn memGetString(view MemRegistry m, view str key, view str name, ref str val, ref bool expand) : str {
    let ki = memFind(m, memKey(key));
    if ki < 0 { return ERR_NOT_FOUND; }
    let n = name.toLower();
    var i = 0;
    while i < m.names[ki].len() {
        if m.names[ki][i] == n {
            val = m.vals[ki][i];
            expand = m.expands[ki][i];
            return "";
        }
        i += 1;
    }
    ERR_NOT_FOUND
}

fn memSetString(ref MemRegistry m, view str key, view str name, view str val, bool expand) : str {
    let k = memKey(key);
    var p = k;
    while p != "" {
        if memFind(m, p) < 0 {
            ref m.keys.push(p);
            ref m.names.push(List<str>());
            ref m.vals.push(List<str>());
            ref m.expands.push(List<bool>());
        }
        var i = p.len() - 1;
        while i >= 0 && p.byteAt(i) != 92 { i -= 1; }
        if i < 0 { break; }
        p = p.sub(0, i);
    }
    let ki = memFind(m, k);
    let n = name.toLower();
    var i = 0;
    while i < m.names[ki].len() {
        if m.names[ki][i] == n {
            m.vals[ki][i] = "{val}";
            m.expands[ki][i] = expand;
            return "";
        }
        i += 1;
    }
    ref m.names[ki].push(n);
    ref m.vals[ki].push("{val}");
    ref m.expands[ki].push(expand);
    ""
}

fn memDeleteValue(ref MemRegistry m, view str key, view str name) : str {
    let ki = memFind(m, memKey(key));
    if ki < 0 { return ""; }
    let n = name.toLower();
    var i = 0;
    while i < m.names[ki].len() {
        if m.names[ki][i] == n {
            ref m.names[ki].remove(i);
            ref m.vals[ki].remove(i);
            ref m.expands[ki].remove(i);
            return "";
        }
        i += 1;
    }
    ""
}

fn memKeyInfo(view MemRegistry m, view str key, ref bool exists, ref bool empty) : str {
    let k = memKey(key);
    let ki = memFind(m, k);
    if ki < 0 {
        exists = false;
        empty = false;
        return "";
    }
    exists = true;
    for o in m.keys {
        if o.startsWith("{k}\\") {
            empty = false;
            return "";
        }
    }
    empty = m.names[ki].len() == 0;
    ""
}

fn memRemoveAt(ref MemRegistry m, int i) {
    ref m.keys.remove(i);
    ref m.names.remove(i);
    ref m.vals.remove(i);
    ref m.expands.remove(i);
}

fn memDeleteKey(ref MemRegistry m, view str key) : str {
    var ok = false;
    var empty = false;
    memKeyInfo(m, key, ref ok, ref empty);
    if ok && !empty { return "registry: {key} is not empty"; }
    let ki = memFind(m, memKey(key));
    if ki >= 0 { memRemoveAt(ref m, ki); }
    ""
}

fn memDeleteTree(ref MemRegistry m, view str key) : str {
    let k = memKey(key);
    var i = 0;
    while i < m.keys.len() {
        let o = m.keys[i];
        if o == k || o.startsWith("{k}\\") {
            memRemoveAt(ref m, i);
        } else {
            i += 1;
        }
    }
    ""
}

// memKeys lists the keys under prefix, sorted, for tests.
fn memKeys(view MemRegistry m, view str prefix) : List<str> {
    let p = memKey(prefix);
    var ks = List<str>();
    for k in m.keys {
        if k == p || k.startsWith("{p}\\") { ref ks.push(k); }
    }
    ref ks.sort();
    ks
}
