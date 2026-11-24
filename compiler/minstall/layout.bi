// layout: where an install lives (a port of install/layout.go).
//
// install puts the Bismuth toolchain (bic, and bils when it sits beside
// bic) on a machine, updates it in place and takes it off again,
// following what established toolchains do on each OS:
//
//   - Linux and macOS: binaries in ~/.local/bin (XDG), PATH through a
//     small env script sourced from the shell profiles as rustup does, and
//     on Linux a shared-mime-info type for .bi files.
//   - Windows: binaries in %LOCALAPPDATA%\Programs\Bismuth\bin, the user
//     Path in HKCU\Environment, and a .bi file association under
//     HKCU\Software\Classes.
//
// `bic install`, `bic uninstall` and `bic upgrade` (bicinstall.bi) are thin
// wrappers over install.install, install.uninstall and upgrade.upgrade.
//
// Errors are strs, "" for none (Go's error values and their texts).

import minstall.osys;
import minstall.fpath;
import minstall.winreg;

// Options says where and how to install. newOptions() installs for the
// current user on this machine.
struct Options {
    // system installs machine-wide: /usr/local on Linux and macOS,
    // %ProgramFiles%\Bismuth on Windows (with HKLM for PATH and file
    // types). It needs root or an administrator.
    bool system;
    // prefix installs under this directory instead: binaries in prefix/bin.
    str prefix;
    // noModifyPath leaves PATH (shell profiles, the Windows Path) alone.
    bool noModifyPath;
    // noRegister leaves file types alone (.bi stays unknown to the OS).
    bool noRegister;
    // noClaudeSkill leaves out the Claude Code skill (claudeskill.bi), and
    // takes off one installed before; so does BISMUTH_NO_CLAUDE_SKILL=1.
    bool noClaudeSkill = false;
    // registryRoot, on Windows, is a key under HKCU (or HKLM with system)
    // that stands in for both Environment and Software\Classes: Path goes
    // to registryRoot\Environment, file types to registryRoot\Classes, and
    // nothing is broadcast. Tests and CI use it to leave the host's real
    // settings alone.
    str registryRoot;

    // source is the bic binary to install (default: the running one). bils
    // is installed with it when the same directory has one.
    str source;
    // version is the version of source, recorded for `bic version`.
    str version;
    // Go's Out: the report of what changed goes to stdout, or to out when
    // capture is set (tests).
    bool capture;
    str out;

    // For tests: the OS whose conventions apply (default the host's), the
    // home directory (default osys.homeDir), the environment (default the
    // process's; with fakeEnv, envKeys and envVals) and the Windows
    // registry (default the real one; with useMemReg, memReg).
    str goos;
    str home;
    bool fakeEnv;
    List<str> envKeys;
    List<str> envVals;
    bool useMemReg;
    winreg.MemRegistry memReg;
}

fn newOptions() : Options {
    Options {
        system: false, prefix: "", noModifyPath: false, noRegister: false, registryRoot: "",
        source: "", version: "", capture: false, out: "",
        goos: "", home: "", fakeEnv: false, envKeys: List<str>(), envVals: List<str>(),
        useMemReg: false, memReg: winreg.newMemRegistry(),
    }
}

// getenv is o.Getenv.
fn getenv(view Options o, view str name) : str {
    if !o.fakeEnv { return osys.getenv("{name}"); }
    var i = 0;
    while i < o.envKeys.len() {
        if o.envKeys[i] == name { return o.envVals[i]; }
        i += 1;
    }
    ""
}

// setEnv sets a variable of a fake environment (tests).
fn setEnv(ref Options o, view str name, view str val) {
    o.fakeEnv = true;
    var i = 0;
    while i < o.envKeys.len() {
        if o.envKeys[i] == name {
            o.envVals[i] = "{val}";
            return;
        }
        i += 1;
    }
    ref o.envKeys.push("{name}");
    ref o.envVals.push("{val}");
}

// say writes text to o's Out.
fn say(ref Options o, view str text) {
    if o.capture {
        o.out = "{o.out}{text}";
        return;
    }
    printRaw("{text}");
}

// Layout is where an install lives.
struct Layout {
    str goos;
    bool system;
    bool prefix;    // installed under an explicit --prefix
    str home;       // the user's home directory
    str root;       // Windows: the Bismuth directory; elsewhere the prefix (~/.local)
    str bin;        // where bic and bils go
    str data;       // shared data: ~/.local/share ($XDG_DATA_HOME), PREFIX/share; Windows: root
    str state;      // install.json, env scripts, the icon: data/bismuth; Windows: root
}

fn emptyLayout() : Layout {
    Layout { goos: "", system: false, prefix: false, home: "", root: "", bin: "", data: "", state: "" }
}

// defaults fills in o's defaults; it returns "" or the error.
fn defaults(ref Options o) : str {
    if o.goos == "" { o.goos = osys.hostOS(); }
    if o.home == "" {
        var err = "";
        let h = osys.homeDir(ref err);
        if err != "" && !o.system && o.prefix == "" { return "no home directory: {err} (use --prefix)"; }
        o.home = h;
    }
    if o.prefix != "" {
        var err = "";
        let p = fpath.abs(o.prefix, ref err);
        if err != "" { return err; }
        o.prefix = p;
    }
    ""
}

// resolveOptions is Go's Resolve: where an install with these options
// lives.
fn resolveOptions(view Options o0, ref str err) : Layout {
    var o = o0;
    err = defaults(ref o);
    if err != "" { return emptyLayout(); }
    resolve(ref o, ref err)
}

fn resolve(ref Options o, ref str err) : Layout {
    var l = Layout { goos: o.goos, system: o.system, prefix: o.prefix != "", home: o.home, root: "", bin: "", data: "", state: "" };
    if o.goos == "windows" {
        if o.prefix != "" {
            l.root = o.prefix;
        } else if o.system {
            let pf = getenv(o, "ProgramFiles");
            if pf == "" {
                err = "%ProgramFiles% is not set";
                return emptyLayout();
            }
            l.root = fpath.join(pf, "Bismuth");
        } else {
            var local = getenv(o, "LOCALAPPDATA");
            if local == "" { local = fpath.join3(o.home, "AppData", "Local"); }
            l.root = fpath.join3(local, "Programs", "Bismuth");
        }
        l.bin = fpath.join(l.root, "bin");
        l.data = l.root;
        l.state = l.root;
        return l;
    }
    if o.prefix != "" {
        l.root = o.prefix;
        l.data = fpath.join(o.prefix, "share");
    } else if o.system {
        l.root = "/usr/local";
        l.data = "/usr/local/share";
    } else {
        l.root = fpath.join(o.home, ".local");
        l.data = fpath.join3(o.home, ".local", "share");
        let x = getenv(o, "XDG_DATA_HOME");
        if fpath.isAbs(x) { l.data = x; }
    }
    l.bin = fpath.join(l.root, "bin");
    l.state = fpath.join(l.data, "bismuth");
    l
}

// exe is the file name of a tool on the layout's OS.
fn exe(view Layout l, view str tool) : str {
    if l.goos == "windows" { return "{tool}.exe"; }
    "{tool}"
}

// thirdParty is where install puts the package's third_party/ (the C
// sources of the libraries bic builds itself, which cbuild.bi looks for):
// ~/.local/share/bismuth/third_party, PREFIX/share/bismuth/third_party,
// or third_party in the Bismuth directory on Windows (beside bin).
fn thirdParty(view Layout l) : str { fpath.join(l.state, "third_party") }

// tools are installed in this order; bic must be first (it's the one that
// is always there).
fn tools() : List<str> {
    var t = List<str>();
    ref t.push("bic");
    ref t.push("bils");
    ref t.push("bimake");
    t
}

// tilde shortens a path under the home directory for messages.
fn tilde(view Layout l, view str p) : str {
    if l.home != "" && l.goos != "windows" {
        var err = "";
        let rel = fpath.rel(l.home, p, ref err);
        if err == "" && !rel.startsWith("..") { return fpath.join("~", rel); }
    }
    "{p}"
}
