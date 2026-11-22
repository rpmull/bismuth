// bicinstall: `bic install`, `bic uninstall` and `bic upgrade`, and the
// installed toolchain's line of `bic version` (a port of
// cmd/bic/install.go). The driver calls installMain and printInstalled.

import minstall.install;
import minstall.upgrade;
import minstall.layout;
import minstall.files;
import minstall.osys;
import minstall.fpath;
import version;

fn installUsage() : str {
    var b = StrBuf.new();
    ref b.write("usage:\n");
    ref b.write("  bic install   [flags]   install this bic (and bils beside it), or update in place\n");
    ref b.write("  bic uninstall [flags]   remove the installed toolchain, its PATH entry and file type\n");
    ref b.write("  bic upgrade   [flags] [--version V] [--force]\n");
    ref b.write("                          install the latest release (or V) from\n");
    ref b.write("                          https://git.philab.io/ryan/bismuth/releases\n");
    ref b.write("\n");
    ref b.write("flags:\n");
    ref b.write("  --system           machine-wide: /usr/local/bin, or %ProgramFiles%\\Bismuth\\bin (needs root/admin)\n");
    ref b.write("  --prefix dir       install into dir/bin instead\n");
    ref b.write("  --no-modify-path   leave PATH and shell profiles alone\n");
    ref b.write("  --no-register      leave .bi file types alone\n");
    ref b.write("  --no-claude-skill  leave out the Claude Code skill for Bismuth (also BISMUTH_NO_CLAUDE_SKILL=1);\n");
    ref b.write("                     by default install puts it in ~/.claude/skills/bismuth\n");
    ref b.write("  --registry-root k  Windows: use HKCU\\k\\Environment and HKCU\\k\\Classes instead of the\n");
    ref b.write("                     real keys, and broadcast nothing (for tests)\n");
    ref b.write("\n");
    ref b.write("By default bic goes in ~/.local/bin on Linux and macOS, and in\n");
    ref b.write("%LOCALAPPDATA%\\Programs\\Bismuth\\bin on Windows.\n");
    b.str()
}

// ewrite writes text that ends in a newline to stderr.
fn ewrite(view str text) {
    if text.endsWith("\n") {
        eprint(text.sub(0, text.len() - 1));
    } else {
        eprint("{text}");
    }
}

// parseBool is strconv.ParseBool: 1, 0 or -1 for an error.
fn parseBool(view str s) : int {
    if s == "1" || s == "t" || s == "T" || s == "TRUE" || s == "true" || s == "True" { return 1; }
    if s == "0" || s == "f" || s == "F" || s == "FALSE" || s == "false" || s == "False" { return 0; }
    -1
}

// flagFail is the FlagSet's failf: the message and the usage on stderr.
fn flagFail(view str msg) : int {
    eprint("{msg}");
    ewrite(installUsage());
    2
}

fn isBoolFlag(view str cmd, view str name) : bool {
    name == "system" || name == "no-modify-path" || name == "no-register" || name == "no-claude-skill" || (cmd == "upgrade" && name == "force")
}

fn isStrFlag(view str cmd, view str name) : bool {
    name == "prefix" || name == "registry-root" || (cmd == "upgrade" && name == "version")
}

// installMain runs `bic install|uninstall|upgrade args...` and returns the
// exit code.
fn installMain(str cmd, List<str> args) : int {
    var o = layout.newOptions();
    var want = "";
    var force = false;
    // Go's flag package: flags end at the first non-flag argument or "--";
    // set records the flags given, as fs.Visit sees them
    var setNames = List<str>();
    var setVals = List<str>();
    var i = 0;
    while i < args.len() {
        let s = args[i];
        if s.len() < 2 || s.byteAt(0) != 45 { break; }
        var minus = 1;
        if s.byteAt(1) == 45 {
            minus = 2;
            if s.len() == 2 {
                i += 1;
                break;
            }
        }
        var name = s.sub(minus, s.len());
        if name.len() == 0 || name.byteAt(0) == 45 || name.byteAt(0) == 61 { return flagFail("bad flag syntax: {s}"); }
        i += 1;
        var hasValue = false;
        var value = "";
        var k = 1;
        while k < name.len() {
            if name.byteAt(k) == 61 {
                value = name.sub(k + 1, name.len());
                hasValue = true;
                name = name.sub(0, k);
                break;
            }
            k += 1;
        }
        if isBoolFlag(cmd, name) {
            var v = true;
            if hasValue {
                let pb = parseBool(value);
                if pb < 0 { return flagFail("invalid boolean value {upgrade.quote(value)} for -{name}: parse error"); }
                v = pb == 1;
            }
            if name == "system" {
                o.system = v;
            } else if name == "no-modify-path" {
                o.noModifyPath = v;
            } else if name == "no-register" {
                o.noRegister = v;
            } else if name == "no-claude-skill" {
                o.noClaudeSkill = v;
            } else {
                force = v;
            }
            value = v ? "true" : "false";
        } else if isStrFlag(cmd, name) {
            if !hasValue && i < args.len() {
                hasValue = true;
                value = args[i];
                i += 1;
            }
            if !hasValue { return flagFail("flag needs an argument: -{name}"); }
            if name == "prefix" {
                o.prefix = value;
            } else if name == "registry-root" {
                o.registryRoot = value;
            } else {
                want = value;
            }
        } else {
            if name == "help" || name == "h" {
                ewrite(installUsage());
                return 0;
            }
            return flagFail("flag provided but not defined: -{name}");
        }
        var found = false;
        var j = 0;
        while j < setNames.len() {
            if setNames[j] == name {
                setVals[j] = value;
                found = true;
            }
            j += 1;
        }
        if !found {
            ref setNames.push(name);
            ref setVals.push(value);
        }
    }
    if i < args.len() {
        eprint("bic {cmd}: unexpected argument {upgrade.quote(args[i])}");
        return 2;
    }
    o.version = version.VERSION;
    var err = "";
    if cmd == "install" {
        err = install.install(ref o);
    } else if cmd == "uninstall" {
        err = install.uninstall(ref o);
    } else if cmd == "upgrade" {
        // fs.Visit: the flags given, in name order
        var order = List<str>();
        for n in setNames { ref order.push(n); }
        ref order.sort();
        var pass = List<str>();
        for n in order {
            var v = "";
            var j = 0;
            while j < setNames.len() {
                if setNames[j] == n { v = setVals[j]; }
                j += 1;
            }
            if n == "version" || n == "force" { continue; }
            if n == "prefix" || n == "registry-root" {
                ref pass.push("--{n}");
                ref pass.push(v);
            } else {
                ref pass.push("--{n}");
            }
        }
        if o.prefix != "" {
            // the new bic runs in another directory
            var perr = "";
            let p = fpath.abs(o.prefix, ref perr);
            if perr == "" {
                var j = 0;
                while j < pass.len() {
                    if pass[j] == "--prefix" { pass[j + 1] = p; }
                    j += 1;
                }
            }
        }
        var u = upgrade.newUpgradeOptions(o);
        u.want = want;
        u.force = force;
        u.installArgs = pass;
        err = upgrade.upgrade(ref u);
    }
    if err != "" {
        eprint("bic {cmd}: {err}");
        return 1;
    }
    0
}

// printInstalled is the second part of Go's printVersion (the driver
// prints "bic VERSION" first): the installed toolchain's version and,
// when it differs from the running one, how to install this bic there.
fn printInstalled(str ver) {
    var l = layout.emptyLayout();
    var found = false;
    let m = install.installed(ref l, ref found);
    if !found { return; }
    let exe = fpath.join(l.bin, layout.exe(l, "bic"));
    print("installed: bic {m.version} in {l.bin}");
    var err = "";
    let me = osys.executable(ref err);
    if err != "" { return; }
    var si = osys.newInfo();
    var ii = osys.newInfo();
    let e1 = osys.stat(me, ref si);
    let e2 = osys.stat(exe, ref ii);
    if e1 == "" && e2 == "" && !osys.sameFile(si, ii) && m.version != ver {
        print("run `bic install` to install this bic ({ver}) there");
    }
}
