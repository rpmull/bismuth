// app: app packaging for the driver (a port of cmd/bic/app.go): Windows
// resources (manifest, icon, version information) and macOS .app bundles.
// The packaging flags are plain values in AppFlags; functions return what
// backend.Options needs, and errors as strings ("" for none).

import minstall.osys;
import compat;
import std.io.fs;
import std.os.process;
import micon.icon;
import mpe.rsrc;
import mmacho.bundle;


// AppFlags are the packaging flags: --app, --icon, --app-name, --app-id,
// --app-version, --company, --copyright, --manifest, --sign-identity.
struct AppFlags {
    bool app;
    str icon;
    str name;
    str id;
    str version;
    str company;
    str copyright;
    str manifest;
    str signIdentity;
}

fn noAppFlags() : AppFlags {
    AppFlags { app: false, icon: "", name: "", id: "", version: "", company: "", copyright: "", manifest: "", signIdentity: "" }
}

// metadata reports whether any flag that sets version information is given.
fn metadata(view AppFlags a) : bool { a.name != "" || a.version != "" || a.company != "" || a.copyright != "" }

// check rejects flags that do nothing for the command and target ("linux",
// "windows" or "darwin"); hostOS is the OS bic runs on.
fn check(view AppFlags a, view str cmd, view str target, view str hostOS) : str {
    if a.app && cmd != "build" { return "--app is for bic build"; }
    if a.version != "" {
        var err = "";
        rsrc.parseVersion(a.version, ref err);
        if err != "" { return "--app-version: {err}"; }
    }
    let described = a.icon != "" || metadata(a) || a.id != "";
    if target == "linux" {
        if a.app || described || a.manifest != "" || a.signIdentity != "" { return "--app, --icon, --app-* and the other packaging flags are for Windows and macOS targets"; }
    } else if target == "windows" {
        if a.signIdentity != "" { return "--sign-identity signs macOS builds; sign a Windows executable with signtool"; }
    } else if target == "darwin" {
        if a.manifest != "" { return "--manifest is for Windows executables"; }
        if described && !a.app { return "--icon and --app-* describe an app bundle on macOS: add --app"; }
        if a.signIdentity != "" && hostOS != "darwin" { return "--sign-identity runs codesign, which needs a Mac; build here and sign there (docs/tooling.md)"; }
    }
    if a.icon != "" {
        var err = "";
        loadIcon(a, ref err);
        if err != "" { return err; }
    }
    ""
}

fn versionString(view AppFlags a) : str {
    if a.version != "" { return a.version; }
    "1.0"
}

// loadIcon reads and decodes --icon.
fn loadIcon(view AppFlags a, ref str err) : icon.Icon {
    let data = fs.read(a.icon).or(List<u8>());
    if !fs.exists(a.icon) {
        err = "--icon: open {a.icon}: no such file or directory";
        return icon.emptyIcon();
    }
    var e = "";
    let ic = icon.decode(data, ref e);
    if e != "" {
        err = "--icon {a.icon}: {e}";
        return icon.emptyIcon();
    }
    ic
}

// baseName is p's last element; "\" separates too, as in an output path
// written the Windows way ("C:\out\app.exe").
fn baseName(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == 47 || c == 92 { return p.sub(i + 1, p.len()); }
        i -= 1;
    }
    p
}

// trimExt is strings.TrimSuffix(base, filepath.Ext(base)).
fn trimExt(view str base) : str {
    var i = base.len() - 1;
    while i >= 0 {
        if base.byteAt(i) == 46 { return base.sub(0, i); }
        if base.byteAt(i) == 47 || base.byteAt(i) == 92 { break; }
        i -= 1;
    }
    base
}

// winResources are the resources of a Windows executable written to exe:
// the manifest (empty for the default), the icon, and version information
// for a GUI program or when a flag sets some.
fn winResources(view AppFlags a, view str exe, bool gui, ref str err) : rsrc.Resources {
    var res = rsrc.newResources();
    if a.manifest != "" {
        if !fs.exists(a.manifest) {
            err = "open {a.manifest}: no such file or directory";
            return res;
        }
        res.manifest = fs.readText(a.manifest).or("");
    }
    if a.icon != "" {
        let ic = loadIcon(a, ref err);
        if err != "" { return res; }
        var e = "";
        res.icons = rsrc.parseICO(icon.ico(ic), ref e);
        if e != "" {
            err = "{a.icon}: {e}";
            return res;
        }
    }
    if gui || metadata(a) {
        let base = baseName(exe);
        var name = a.name;
        if name == "" { name = trimExt(base); }
        let ver = versionString(a);
        var e = "";
        let v = rsrc.parseVersion(ver, ref e);
        var vi = rsrc.newVersionInfo(v);
        addString(ref vi, "CompanyName", a.company);
        addString(ref vi, "FileDescription", name);
        addString(ref vi, "FileVersion", ver);
        addString(ref vi, "InternalName", name);
        addString(ref vi, "LegalCopyright", a.copyright);
        addString(ref vi, "OriginalFilename", base);
        addString(ref vi, "ProductName", name);
        addString(ref vi, "ProductVersion", ver);
        res.hasVersion = true;
        res.version = vi;
    }
    res
}

fn addString(ref rsrc.VersionInfo vi, str k, str v) {
    if v != "" {
        ref vi.keys.push(k);
        ref vi.values.push(v);
    }
}

// bundlePath is where --app writes the bundle: out, with .app added when
// it lacks it, else the program's name plus .app.
fn bundlePath(view AppFlags a, view str out, view str file) : str {
    if out != "" {
        if out.len() >= 4 && out.sub(out.len() - 4, out.len()) == ".app" { return out; }
        return "{out}.app";
    }
    var name = a.name;
    if name == "" {
        name = baseName(file);
        if name.len() >= 3 && name.sub(name.len() - 3, name.len()) == ".bi" { name = name.sub(0, name.len() - 3); }
    }
    "{name}.app"
}

// bundleIDPart makes a name usable in a bundle identifier.
fn bundleIDPart(view str s) : str {
    var sb = StrBuf.new();
    var n = 0;
    var i = 0;
    while i < s.len() {
        var c = int(s.byteAt(i));
        var w = 1;
        if c >= 128 {
            // a non-ASCII rune: one '-'
            if c >= 240 { w = 4; } else if c >= 224 { w = 3; } else if c >= 192 { w = 2; }
            c = 45;
        }
        if c >= 65 && c <= 90 { c += 32; }
        if (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 { ref sb.writeByte(u8(c)); } else { ref sb.writeByte(u8(45)); }
        n += 1;
        i += w;
    }
    if n == 0 { return "app"; }
    sb.str()
}

// appBundle describes the bundle at path (Go's appFlags.bundle).
fn appBundle(view AppFlags a, view str path, ref str err) : bundle.Bundle {
    var name = a.name;
    if name == "" {
        name = baseName(path);
        if name.len() >= 4 && name.sub(name.len() - 4, name.len()) == ".app" { name = name.sub(0, name.len() - 4); }
    }
    var id = a.id;
    if id == "" { id = "local.bismuth.{bundleIDPart(name)}"; }
    var i = 0;
    while i < id.len() {
        let c = int(id.byteAt(i));
        if !(c == 46 || c == 45 || (c >= 48 && c <= 57) || (c >= 97 && c <= 122) || (c >= 65 && c <= 90)) {
            err = "--app-id \"{id}\": use letters, digits, '-' and '.' (com.example.app)";
            return bundle.newBundle(name, name, id, versionString(a), a.copyright);
        }
        i += 1;
    }
    var b = bundle.newBundle(name, name, id, versionString(a), a.copyright);
    if a.icon != "" {
        let ic = loadIcon(a, ref err);
        if err != "" { return b; }
        b.hasIcon = true;
        b.icon = icon.icns(ic);
    }
    b
}

fn isDir(view str p) : bool { fs.listDir(p).isOk() }

fn removeAll(view str p) : bool {
    if isDir(p) {
        let names = fs.listDir(p).or(List<str>());
        for n in names {
            if !removeAll("{p}/{n}") { return false; }
        }
        return rmdir(p);
    }
    fs.remove(p).isOk()
}

fn rmdir(view str p) : bool { osys.remove(p) == "" }

fn mkdirAll(view str p) : bool {
    if p == "" || isDir(p) { return true; }
    var i = p.len() - 1;
    while i > 0 && p.byteAt(i) != 47 { i -= 1; }
    if i > 0 && !mkdirAll(p.sub(0, i)) { return false; }
    fs.makeDir(p).isOk() || isDir(p)
}

// writeBundle writes the .app bundle at path around img, an executable as
// the macOS linker wrote it. A bundle already at path is replaced.
fn writeBundle(view List<u8> img, view str path, view bundle.Bundle b) : str {
    if fs.exists(path) {
        if !isDir(path) || !fs.exists("{path}/Contents/Info.plist") { return "{path} exists and is not an app bundle"; }
        if !removeAll(path) { return "cannot remove {path}"; }
    }
    let files = bundle.files(b, img);
    var i = 0;
    while i < files.paths.len() {
        let p = files.paths[i];
        let full = "{path}/{p}";
        var d = full.len() - 1;
        while d > 0 && full.byteAt(d) != 47 { d -= 1; }
        if !mkdirAll(full.sub(0, d)) { return "mkdir {full.sub(0, d)}: cannot create"; }
        if fs.writeBytes(full, files.data[i]).isErr() { return "open {full}: cannot write"; }
        if p.len() > 15 && p.sub(0, 15) == "Contents/MacOS/" {
            if !compat.setExecutable(full) { return "chmod {full}: failed"; }
        }
        i += 1;
    }
    ""
}

// codesign signs path (a bundle or an executable) with a Developer ID
// identity and the hardened runtime, which notarization requires.
fn codesign(view str path, view str identity) : str {
    var argv = List<str>();
    for x in ["codesign", "--force", "--timestamp", "--options", "runtime", "--sign"] { ref argv.push(x); }
    ref argv.push(identity);
    ref argv.push(path);
    match process.run(argv) {
        Ok(r) => {
            print(r.stdout);
            eprint(r.stderr);
            if !r.status.success() { return "codesign: {r.status}"; }
        },
        Err(e) => { return "codesign: cannot run codesign"; },
    }
    ""
}
