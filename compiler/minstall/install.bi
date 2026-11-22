// install: installing and uninstalling the toolchain (a port of
// install/install.go). See layout.bi for the overview.

import minstall.layout;
import minstall.files;
import minstall.mime;
import minstall.profile;
import minstall.winreg;
import minstall.sys;
import minstall.osys;
import minstall.fpath;
import minstall.assets;
import minstall.claudeskill;

// install installs (or updates in place) the toolchain the options name,
// puts its directory on PATH and registers .bi files, printing what
// changed. Running it again is safe: unchanged files are left alone and
// PATH entries and file types are never added twice. It returns "" or the
// error (several joined with newlines, as errors.Join).
fn install(ref layout.Options o) : str {
    var err = layout.defaults(ref o);
    if err != "" { return err; }
    let l = layout.resolve(ref o, ref err);
    if err != "" { return err; }
    var src = o.source;
    if src == "" {
        src = osys.executable(ref err);
        if err != "" { return err; }
    }
    var ok = false;
    let p = osys.evalSymlinks(src, ref ok);
    if ok { src = p; }
    err = osys.mkdirAll(l.bin, 493);
    if err != "" { return err; }
    files.cleanAside(l.bin);
    var hasOld = false;
    let old = files.readManifest(l, ref hasOld);
    var verNote = " {o.version}";
    if hasOld && old.version != "" && old.version != o.version { verNote = " ({old.version} → {o.version})"; }
    var installed = List<str>();
    var i = 0;
    for t in layout.tools() {
        var from = src;
        if i > 0 {
            from = fpath.join(fpath.dir(src), layout.exe(l, t));
            if !osys.exists(from) {
                if osys.exists(fpath.join(l.bin, layout.exe(l, t))) {
                    layout.say(ref o, "warning: no {t} beside {src}; the installed {t} is left as it was\n");
                }
                i += 1;
                continue;
            }
        }
        i += 1;
        let to = fpath.join(l.bin, layout.exe(l, t));
        var pe = "";
        let what = files.placeFile(from, to, l.goos, ref pe);
        if pe != "" { return "installing {t}: {pe}"; }
        ref installed.push(t);
        if what == files.PLACED_NEW {
            layout.say(ref o, "installed {t} {o.version} in {layout.tilde(l, l.bin)}\n");
        } else if what == files.PLACED_UPDATED {
            layout.say(ref o, "updated {t}{verNote} in {layout.tilde(l, l.bin)}\n");
        } else {
            layout.say(ref o, "{t} {o.version} is up to date in {layout.tilde(l, l.bin)}\n");
        }
    }
    var errs = List<str>();
    // the package's third_party/, beside its bic: what a bundled library
    // (sqlite's useBundled(), std.media.h264) is compiled from. A bic with
    // none beside it (an installed one, or one built from source) leaves
    // the installed copy as it is.
    var thirdParty = if hasOld { old.thirdParty } else { "" };
    let tpFrom = fpath.join(fpath.dir(src), "third_party");
    var tpi = osys.newInfo();
    if osys.stat(tpFrom, ref tpi) == "" && osys.isDir(tpi) {
        let tpTo = layout.thirdParty(l);
        var te = "";
        let what = files.placeTree(tpFrom, tpTo, ref te);
        if te != "" { return "installing third_party: {te}"; }
        if what == files.PLACED_NEW {
            layout.say(ref o, "installed third_party (the bundled C libraries' sources) in {layout.tilde(l, tpTo)}\n");
        } else if what == files.PLACED_UPDATED {
            layout.say(ref o, "updated third_party in {layout.tilde(l, tpTo)}\n");
        }
        thirdParty = tpTo;
    } else if thirdParty != "" && !osys.exists(thirdParty) {
        thirdParty = "";
    }
    var se = "";
    let skill = claudeskill.install(ref o, l, src, if hasOld { old.claudeSkill } else { "" }, ref se);
    if se != "" { ref errs.push("installing the Claude Code skill: {se}"); }
    let m = files.Manifest {
        version: o.version, bin: l.bin, tools: installed, toolsNull: installed.len() == 0, installed: files.nowRFC3339(), claudeSkill: skill,
        thirdParty: thirdParty,
    };
    err = files.writeManifest(l, m);
    if err != "" { return err; }

    if !o.noRegister {
        let re = registerFileType(ref o, l);
        if re != "" { ref errs.push("registering .bi files: {re}"); }
    }
    if !o.noModifyPath {
        let ae = addToPath(ref o, l);
        if ae != "" { ref errs.push("adding {l.bin} to PATH: {ae}"); }
    }
    errs.join("\n")
}

// uninstall removes what install put in place: the binaries, the PATH
// entry and profile lines, the file type, the Claude Code skill,
// third_party and the install record. It leaves shared directories such as ~/.local/bin.
fn uninstall(ref layout.Options o) : str {
    var err = layout.defaults(ref o);
    if err != "" { return err; }
    let l = layout.resolve(ref o, ref err);
    if err != "" { return err; }
    var errs = List<str>();
    var hasOld = false;
    let old = files.readManifest(l, ref hasOld);
    if hasOld && old.claudeSkill != "" {
        var se = "";
        claudeskill.remove(ref o, l, old.claudeSkill, ref se);
        if se != "" { ref errs.push(se); }
    }
    for t in layout.tools() {
        let p = fpath.join(l.bin, layout.exe(l, t));
        var re = "";
        var gone = files.removeFile(p, ref re);
        if re != "" && l.goos == "windows" {
            // the running bic.exe: move it out of the way and delete it
            // once it exits
            gone = true;
            re = sys.removeRunning(p);
        }
        if re != "" {
            ref errs.push(re);
        } else if gone {
            layout.say(ref o, "removed {layout.tilde(l, p)}\n");
        }
    }
    files.cleanAside(l.bin);
    // third_party where this layout puts it, and where install.json says
    // it went (another XDG_DATA_HOME then): only a folder named so
    var tps = List<str>();
    ref tps.push(layout.thirdParty(l));
    if hasOld && old.thirdParty != "" && old.thirdParty != tps[0] && fpath.base(old.thirdParty) == "third_party" {
        ref tps.push(old.thirdParty);
    }
    for tp in tps {
        files.cleanTreeAside(tp);
        if osys.exists(tp) {
            let te = osys.removeAll(tp);
            if te != "" {
                ref errs.push(te);
            } else {
                layout.say(ref o, "removed {layout.tilde(l, tp)}\n");
            }
        }
    }
    if !o.noModifyPath {
        let re = removeFromPath(ref o, l);
        if re != "" { ref errs.push(re); }
    }
    if !o.noRegister {
        let re = unregisterFileType(ref o, l);
        if re != "" { ref errs.push(re); }
    }
    var me = "";
    files.removeFile(files.manifestPath(l), ref me);
    if me != "" { ref errs.push(me); }
    files.removeEmptyDir(l.state);
    if l.goos == "windows" && !l.prefix {
        // the Bismuth directory is ours alone
        files.removeEmptyDir(l.bin);
        files.removeEmptyDir(l.root);
    }
    if errs.len() == 0 { layout.say(ref o, "Bismuth is uninstalled\n"); }
    errs.join("\n")
}

// installed returns the install recorded for the current user, or the
// machine-wide one, and its layout; found is false when there is neither.
fn installed(ref layout.Layout lay, ref bool found) : files.Manifest {
    found = false;
    var k = 0;
    while k < 2 {
        var o = layout.newOptions();
        o.system = k == 1;
        k += 1;
        var err = "";
        let l = layout.resolveOptions(o, ref err);
        if err != "" { continue; }
        var ok = false;
        let m = files.readManifest(l, ref ok);
        if ok {
            lay = l;
            found = true;
            return m;
        }
    }
    files.emptyManifest()
}

// registerFileType tells the OS what a .bi file is.
fn registerFileType(ref layout.Options o, view layout.Layout l) : str {
    if l.goos == "windows" {
        let icon = fpath.join(l.state, "bismuth.ico");
        var err = "";
        files.writeFileAtomic(icon, assets.iconICO(), 420, ref err);
        if err != "" { return err; }
        let r = winreg.registry(o, l, ref err);
        if err != "" { return err; }
        let changed = winreg.registerWindows(ref o, r, l, icon, ref err);
        if err != "" { return err; }
        if changed {
            layout.say(ref o, "registered .bi files (Bismuth.Source: open and edit in Notepad, \"Run with bic\")\n");
            winreg.notifyAssoc(r);
        } else {
            layout.say(ref o, ".bi files are already registered\n");
        }
        return "";
    }
    if l.goos == "darwin" {
        // see docs/tooling.md, "File types on macOS"
        return "";
    }
    mime.registerMime(ref o, l)
}

fn unregisterFileType(ref layout.Options o, view layout.Layout l) : str {
    if l.goos == "windows" {
        var err = "";
        let r = winreg.registry(o, l, ref err);
        if err != "" { return err; }
        let changed = winreg.unregisterWindows(ref o, r, ref err);
        if err != "" { return err; }
        var re = "";
        files.removeFile(fpath.join(l.state, "bismuth.ico"), ref re);
        if changed {
            layout.say(ref o, "unregistered .bi files\n");
            winreg.notifyAssoc(r);
        }
        return "";
    }
    if l.goos == "darwin" { return ""; }
    mime.unregisterMime(ref o, l)
}

fn addToPath(ref layout.Options o, view layout.Layout l) : str {
    if l.goos == "windows" {
        var err = "";
        let r = winreg.registry(o, l, ref err);
        if err != "" { return err; }
        return winreg.addWindowsPath(ref o, r, l);
    }
    profile.addProfilePath(ref o, l)
}

fn removeFromPath(ref layout.Options o, view layout.Layout l) : str {
    if l.goos == "windows" {
        var err = "";
        let r = winreg.registry(o, l, ref err);
        if err != "" { return err; }
        return winreg.removeWindowsPath(ref o, r, l);
    }
    profile.removeProfilePath(ref o, l)
}
