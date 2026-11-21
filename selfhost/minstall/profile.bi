// profile: PATH on Linux and macOS (a port of install/profile.go).
//
// PATH works as rustup's does: a small env script
// (~/.local/share/bismuth/env) puts the bin directory first on PATH unless
// it is already there, and the shell profiles source it with one line
// each. fish gets a conf.d file instead. Nothing is written when the bin
// directory is already on PATH, and a profile that already sources the
// script is left alone, so PATH never holds the directory twice.

import minstall.layout;
import minstall.files;
import minstall.osys;
import minstall.fpath;
import minstall.winreg;

// The normalizers onPath compares entries with (Go passes a func).
const NORM_UNIX = 0;    // cleanUnix
const NORM_WIN = 1;     // winreg.normWin(o.Getenv)

fn envScript(view layout.Layout l) : str { fpath.join(l.state, "env") }

fn normalize(view layout.Options o, int norm, view str p) : str {
    if norm == NORM_WIN { return winreg.normWin(o, p); }
    cleanUnix(p)
}

// onPath reports whether dir is one of the entries of the PATH list.
fn onPath(view layout.Options o, view str list, view str dir, view str sep, int norm) : bool {
    let want = normalize(o, norm, dir);
    for e in list.split(sep) {
        if e != "" && normalize(o, norm, e) == want { return true; }
    }
    false
}

fn cleanUnix(view str p) : str { fpath.clean(p.trim()) }

// shQuote quotes s for a POSIX shell inside double quotes, keeping $HOME
// expandable when the caller put it there.
fn shQuote(view str s) : str {
    let r = s.replace("\\", "\\\\").replace("\"", "\\\"").replace("`", "\\`");
    "\"{r}\""
}

// homeRel writes p as $HOME/... when it is under the home directory, so
// profiles keep working if the home directory moves.
fn homeRel(view layout.Layout l, view str p) : str {
    let q = p.replace("$", "\\$");
    if l.home != "" {
        var err = "";
        let rel = fpath.rel(l.home, p, ref err);
        if err == "" && !rel.startsWith("..") {
            return shQuote("$HOME/{fpath.toSlash(rel.replace("$", "\\$"))}");
        }
    }
    shQuote(q)
}

fn envScriptText(view layout.Layout l) : str {
    let bin = homeRel(l, l.bin);
    var inner = bin;
    if inner.startsWith("\"") { inner = inner.sub(1, inner.len()); }
    if inner.endsWith("\"") { inner = inner.sub(0, inner.len() - 1); }
    var b = StrBuf.new();
    ref b.write("#!/bin/sh\n");
    ref b.write("# Bismuth: puts bic and bils on PATH. Written by \"bic install\", which\n");
    ref b.write("# sources it from your shell profiles; \"bic uninstall\" removes both.\n");
    ref b.write("case \":$\{PATH}:\" in\n");
    ref b.write("    *:\"{inner}\":*) ;;\n");
    ref b.write("    *) export PATH=\"{inner}:$PATH\" ;;\n");
    ref b.write("esac\n");
    b.str()
}

fn sourceLine(view layout.Layout l) : str { ". {homeRel(l, envScript(l))}" }

fn fishQuote(view str s) : str {
    let r = s.replace("\\", "\\\\").replace("'", "\\'");
    "'{r}'"
}

fn fishText(view layout.Layout l) : str {
    let b = fishQuote(l.bin);
    var t = StrBuf.new();
    ref t.write("# Bismuth: puts bic and bils on PATH. Written by \"bic install\";\n");
    ref t.write("# \"bic uninstall\" removes it.\n");
    ref t.write("if not contains -- {b} $PATH\n");
    ref t.write("    set -gx PATH {b} $PATH\n");
    ref t.write("end\n");
    t.str()
}

fn configHome(view layout.Options o, view layout.Layout l) : str {
    let x = layout.getenv(o, "XDG_CONFIG_HOME");
    if fpath.isAbs(x) { return x; }
    fpath.join(l.home, ".config")
}

fn fishFile(view layout.Layout l, view layout.Options o) : str {
    fpath.join4(configHome(o, l), "fish", "conf.d", "bismuth.fish")
}

fn exists(view str p) : bool { osys.exists(p) }

// profiles lists the shell startup files that should source the env
// script: ~/.profile always (sh, dash, and bash and zsh login shells
// without their own), the bash files that exist (each shadows .profile for
// bash), and zsh's .zshenv when zsh is in use (always on macOS, where it
// is the default shell).
fn profiles(view layout.Options o, view layout.Layout l) : List<str> {
    let h = l.home;
    var ps = List<str>();
    ref ps.push(fpath.join(h, ".profile"));
    var bash = List<str>();
    ref bash.push(".bash_profile");
    ref bash.push(".bash_login");
    ref bash.push(".bashrc");
    for f in bash {
        let p = fpath.join(h, f);
        if exists(p) { ref ps.push(p); }
    }
    let zdot = zdotdir(o, l);
    if layout.getenv(o, "SHELL").endsWith("zsh") || l.goos == "darwin" ||
        exists(fpath.join(zdot, ".zshrc")) || exists(fpath.join(zdot, ".zshenv")) {
        ref ps.push(fpath.join(zdot, ".zshenv"));
    }
    ps
}

fn zdotdir(view layout.Options o, view layout.Layout l) : str {
    let z = layout.getenv(o, "ZDOTDIR");
    if fpath.isAbs(z) { return z; }
    l.home
}

// allProfiles is every file uninstall looks in.
fn allProfiles(view layout.Options o, view layout.Layout l) : List<str> {
    let h = l.home;
    var ps = List<str>();
    ref ps.push(fpath.join(h, ".profile"));
    ref ps.push(fpath.join(h, ".bash_profile"));
    ref ps.push(fpath.join(h, ".bash_login"));
    ref ps.push(fpath.join(h, ".bashrc"));
    ref ps.push(fpath.join(h, ".zshenv"));
    ref ps.push(fpath.join(h, ".zshrc"));
    let z = zdotdir(o, l);
    if z != h {
        ref ps.push(fpath.join(z, ".zshenv"));
        ref ps.push(fpath.join(z, ".zshrc"));
    }
    ps
}

fn addProfilePath(ref layout.Options o, view layout.Layout l) : str {
    if onPath(o, layout.getenv(o, "PATH"), l.bin, ":", NORM_UNIX) {
        layout.say(ref o, "{layout.tilde(l, l.bin)} is already on PATH\n");
        return "";
    }
    if l.system {
        layout.say(ref o, "note: {l.bin} is not on PATH; add it in /etc/profile or /etc/paths.d\n");
        return "";
    }
    var err = "";
    files.writeFileAtomic(envScript(l), envScriptText(l), 420, ref err);
    if err != "" { return err; }
    let line = sourceLine(l);
    var changed = false;
    for p in profiles(o, l) {
        let added = appendLine(p, line, ref err);
        if err != "" { return err; }
        if added {
            changed = true;
            layout.say(ref o, "added {layout.tilde(l, l.bin)} to PATH in {layout.tilde(l, p)}\n");
        }
    }
    if layout.getenv(o, "SHELL").endsWith("fish") || exists(fpath.join(configHome(o, l), "fish")) {
        let f = fishFile(l, o);
        let w = files.writeFileAtomic(f, fishText(l), 420, ref err);
        if err != "" { return err; }
        if w {
            changed = true;
            layout.say(ref o, "added {layout.tilde(l, l.bin)} to PATH in {layout.tilde(l, f)}\n");
        }
    }
    if changed {
        layout.say(ref o, "open a new terminal to use bic, or run now:  {line}\n");
    } else {
        layout.say(ref o, "your shell profiles already put {layout.tilde(l, l.bin)} on PATH; open a new terminal to use it\n");
    }
    ""
}

fn removeProfilePath(ref layout.Options o, view layout.Layout l) : str {
    let line = sourceLine(l);
    var err = "";
    for p in allProfiles(o, l) {
        let removed = removeLine(p, line, ref err);
        if err != "" { return err; }
        if removed { layout.say(ref o, "removed {layout.tilde(l, l.bin)} from PATH in {layout.tilde(l, p)}\n"); }
    }
    let gone = files.removeFile(fishFile(l, o), ref err);
    if err != "" { return err; }
    if gone { layout.say(ref o, "removed {layout.tilde(l, fishFile(l, o))}\n"); }
    files.removeFile(envScript(l), ref err);
    err
}

// appendLine adds line to the end of file p unless a line of p already is
// line. It creates p when missing.
fn appendLine(view str p, view str line, ref str err) : bool {
    var re = "";
    let b = osys.readFile(p, ref re);
    if re != "" && !osys.isNotExist(re) {
        err = re;
        return false;
    }
    for l in b.split("\n") {
        if l.trim() == line { return false; }
    }
    var text = "{line}\n";
    if b.len() > 0 && b.byteAt(b.len() - 1) != 10 { text = "\n{text}"; }
    let we = osys.appendFile(p, text, 420);
    if we != "" {
        err = we;
        return false;
    }
    true
}

// removeLine removes every line of p that is line, keeping the rest of
// the file as it was (and its permissions). A file left with nothing but
// whitespace is removed.
fn removeLine(view str p0, view str line, ref str err) : bool {
    var p = "{p0}";
    var ok = false;
    let r = osys.evalSymlinks(p, ref ok);
    if ok { p = r; }  // a profile managed as a symlink stays one
    var re = "";
    let b = osys.readFile(p, ref re);
    if re != "" {
        if osys.isNotExist(re) { return false; }
        err = re;
        return false;
    }
    // strings.SplitAfter(b, "\n")
    var kept = StrBuf.new();
    var removed = false;
    var start = 0;
    let n = b.len();
    while start <= n {
        var end = start;
        while end < n && b.byteAt(end) != 10 { end += 1; }
        if end < n { end += 1; }
        let l = b.sub(start, end);
        if l.trim() == line {
            removed = true;
        } else {
            ref kept.write(l);
        }
        if end >= n { break; }
        start = end;
    }
    if !removed { return false; }
    let rest = kept.str();
    if rest.trim() == "" {
        err = osys.remove(p);
        return true;
    }
    var fi = osys.newInfo();
    let se = osys.stat(p, ref fi);
    if se != "" {
        err = se;
        return false;
    }
    files.writeFileAtomic(p, rest, osys.perm(fi), ref err);
    true
}
