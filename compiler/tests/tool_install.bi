// tool_install: install/install_test.go, installing, updating and
// removing the toolchain (minstall), on Unix layouts in temporary homes
// and with Windows conventions on the in-memory registry, and upgrading
// from a fake release served over HTTP and from a file:// mirror.

import tests.t;
import tests.toolutil;
import minstall.install;
import minstall.upgrade;
import minstall.layout;
import minstall.files;
import minstall.winreg;
import minstall.sys;
import minstall.osys;
import minstall.fpath;
import minstall.statx;
import std.net;
import std.net.http;
import std.io.fs;
import std.io.compression.gzip;
import std.crypto;
import std.encoding.hex;

fn register(ref t.Suite s) {
    ref s.add("TestUnixInstallReinstallUninstall");
    ref s.add("TestUnixAlreadyOnPath");
    ref s.add("TestUnixFishAndPrefix");
    ref s.add("TestUnixThirdParty");
    ref s.add("TestClaudeSkill");
    ref s.add("TestPlaceFileMovesRunningAside");
    ref s.add("TestWindowsInstallReinstallUninstall");
    ref s.add("TestWindowsKeepsOtherDefault");
    ref s.add("TestWindowsRegistryRoot");
    ref s.add("TestRealRegistry");
    ref s.add("TestCompareVersions");
    ref s.add("TestSafeJoin");
    ref s.add("TestStatxHighInode");
    ref s.add("TestUpgrade");
    ref s.add("TestUpgradeRejectsBadChecksum");
    ref s.add("TestUpgradeFromFileMirror");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestUnixInstallReinstallUninstall" { TestUnixInstallReinstallUninstall(ref tt); return true; }
    if name == "TestUnixAlreadyOnPath" { TestUnixAlreadyOnPath(ref tt); return true; }
    if name == "TestUnixFishAndPrefix" { TestUnixFishAndPrefix(ref tt); return true; }
    if name == "TestUnixThirdParty" { TestUnixThirdParty(ref tt); return true; }
    if name == "TestClaudeSkill" { TestClaudeSkill(ref tt); return true; }
    if name == "TestPlaceFileMovesRunningAside" { TestPlaceFileMovesRunningAside(ref tt); return true; }
    if name == "TestWindowsInstallReinstallUninstall" { TestWindowsInstallReinstallUninstall(ref tt); return true; }
    if name == "TestWindowsKeepsOtherDefault" { TestWindowsKeepsOtherDefault(ref tt); return true; }
    if name == "TestWindowsRegistryRoot" { TestWindowsRegistryRoot(ref tt); return true; }
    if name == "TestRealRegistry" { TestRealRegistry(ref tt); return true; }
    if name == "TestCompareVersions" { TestCompareVersions(ref tt); return true; }
    if name == "TestSafeJoin" { TestSafeJoin(ref tt); return true; }
    if name == "TestStatxHighInode" { TestStatxHighInode(ref tt); return true; }
    if name == "TestUpgrade" { TestUpgrade(ref tt); return true; }
    if name == "TestUpgradeRejectsBadChecksum" { TestUpgradeRejectsBadChecksum(ref tt); return true; }
    if name == "TestUpgradeFromFileMirror" { TestUpgradeFromFileMirror(ref tt); return true; }
    false
}

// A test's temporary directories (Go's t.TempDir) are made in one root,
// removed when the test ends.
struct Temp {
    str root;
    int n;
}

fn newTemp() : Temp { Temp { root: toolutil.tempDir(), n: 0 } }

impl Temp {
    fn dir(ref self) : str {
        self.n += 1;
        toolutil.subDir(self.root, "{self.n}")
    }

    fn done(view self) { toolutil.removeAll(self.root); }
}

fn read(ref t.T tt, view str p) : str {
    var err = "";
    let s = toolutil.read(p, ref err);
    if err != "" { ref tt.errorf(err); }
    s
}

fn exists(view str p) : bool { osys.exists(p) }

// fakeTools writes stand-ins for bic and bils into a new directory and
// returns bic's path.
fn fakeTools(ref Temp tmp, view str goos, view str content, bool withBils) : str {
    let dir = ref tmp.dir();
    let sfx = if goos == "windows" { ".exe" } else { "" };
    let bic = fpath.join(dir, "bic{sfx}");
    toolutil.writeExec(bic, "bic {content}");
    if withBils { toolutil.writeExec(fpath.join(dir, "bils{sfx}"), "bils {content}"); }
    bic
}

// unixOpts are Options for a Linux install into home, with a fake
// environment whose PATH is /usr/bin:/bin.
fn unixOpts(view str home, view str src, view str ver) : layout.Options {
    var o = layout.newOptions();
    o.home = "{home}";
    o.source = "{src}";
    o.version = "{ver}";
    o.capture = true;
    o.goos = "linux";
    o.fakeEnv = true;
    layout.setEnv(ref o, "PATH", "/usr/bin:/bin");
    o
}

// skipWindows skips a test of the Unix layout on Windows.
fn skipWindows(ref t.T tt) : bool {
    if osys.isWindows() {
        ref tt.skip("Unix layout");
        return true;
    }
    false
}

fn TestUnixInstallReinstallUninstall(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let home = ref tmp.dir();
    toolutil.write(fpath.join(home, ".bashrc"), "alias ll='ls -l'"); // no final newline
    let src = fakeTools(ref tmp, "linux", "1", true);
    var o = unixOpts(home, src, "0.1.1");
    layout.setEnv(ref o, "SHELL", "/usr/bin/zsh");
    var k = 0;
    while k < 3 {
        let e = install.install(ref o);
        if e != "" {
            ref tt.errorf(e);
            tmp.done();
            return;
        }
        k += 1;
    }
    let bin = fpath.join3(home, ".local", "bin");
    let gotBic = read(ref tt, fpath.join(bin, "bic"));
    if gotBic != "bic 1" {
        ref tt.errorf("bic = {upgrade.quote(gotBic)}");
        tmp.done();
        return;
    }
    let gotBils = read(ref tt, fpath.join(bin, "bils"));
    if gotBils != "bils 1" {
        ref tt.errorf("bils = {upgrade.quote(gotBils)}");
        tmp.done();
        return;
    }
    let line = ". \"$HOME/.local/share/bismuth/env\"";
    for f in [".profile", ".bashrc", ".zshenv"] {
        let n = toolutil.count(read(ref tt, fpath.join(home, f)), line);
        if n != 1 { ref tt.errorf("{f} sources the env script {n} times, want once"); }
    }
    let bashrc = read(ref tt, fpath.join(home, ".bashrc"));
    if !bashrc.startsWith("alias ll='ls -l'\n") { ref tt.errorf(".bashrc lost its contents: {upgrade.quote(bashrc)}"); }
    let envScript = read(ref tt, fpath.join(home, ".local/share/bismuth/env"));
    if !envScript.contains("export PATH=\"$HOME/.local/bin:$PATH\"") { ref tt.errorf("env script:\n{envScript}"); }
    let xml = read(ref tt, fpath.join(home, ".local/share/mime/packages/bismuth.xml"));
    for want in ["type=\"text/x-bismuth\"", "<glob pattern=\"*.bi\"/>", "<sub-class-of type=\"text/plain\"/>"] {
        if !xml.contains(want) { ref tt.errorf("mime package lacks {want}"); }
    }
    var err = "";
    let l = layout.resolveOptions(o, ref err);
    var ok = false;
    let m = files.readManifest(l, ref ok);
    if !ok || m.version != "0.1.1" || m.tools.len() != 2 { ref tt.errorf("manifest = ok {ok}, version {m.version}, {m.tools.len()} tools"); }

    // a newer bic updates in place
    o.source = fakeTools(ref tmp, "linux", "2", true);
    o.version = "0.1.2";
    o.out = "";
    let e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    let after = read(ref tt, fpath.join(bin, "bic"));
    if after != "bic 2" {
        ref tt.errorf("after update bic = {upgrade.quote(after)}");
        tmp.done();
        return;
    }
    if !o.out.contains("updated bic (0.1.1 → 0.1.2)") { ref tt.errorf("update report:\n{o.out}"); }
    let n = toolutil.count(read(ref tt, fpath.join(home, ".profile")), line);
    if n != 1 { ref tt.errorf(".profile sources the env script {n} times after update"); }
    var ents = List<str>();
    osys.readDir(bin, ref ents);
    if ents.len() != 2 { ref tt.errorf("bin holds {ents.len()} files, want bic and bils"); }

    let ue = install.uninstall(ref o);
    if ue != "" {
        ref tt.errorf(ue);
        tmp.done();
        return;
    }
    for p in ["bin/bic", "bin/bils", "share/bismuth", "share/mime/packages/bismuth.xml", "share/icons/hicolor/scalable/mimetypes/text-x-bismuth.svg"] {
        if exists(fpath.join3(home, ".local", p)) { ref tt.errorf("~/.local/{p} is still there"); }
    }
    let bashrc2 = read(ref tt, fpath.join(home, ".bashrc"));
    if bashrc2 != "alias ll='ls -l'\n" { ref tt.errorf(".bashrc after uninstall = {upgrade.quote(bashrc2)}"); }
    for f in [".profile", ".zshenv"] { // created by install, with only its lines in them
        if exists(fpath.join(home, f)) { ref tt.errorf("~/{f} is still there"); }
    }
    if !exists(bin) { ref tt.errorf("~/.local/bin is shared and must stay"); }
    tmp.done();
}

// A package's skills/bismuth folder goes to ~/.claude/skills/bismuth
// (#237); a newer package's drops files the old one had, a bic without one
// beside it keeps the installed skill, BISMUTH_NO_CLAUDE_SKILL=1 takes it
// off, and uninstall removes it.
fn TestClaudeSkill(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let home = ref tmp.dir();
    let src = fakeTools(ref tmp, "linux", "1", true);
    let pkg = fpath.join3(fpath.dir(src), "skills", "bismuth");
    osys.mkdirAll(fpath.join(pkg, "docs"), 493);
    toolutil.write(fpath.join(pkg, "SKILL.md"), "---\nname: bismuth\n---\nv1\n");
    toolutil.write(fpath.join(pkg, "docs/old.md"), "old");
    var o = unixOpts(home, src, "0.1.1");
    o.noModifyPath = true;
    o.noRegister = true;
    let skill = fpath.join(home, ".claude/skills/bismuth");
    var e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if read(ref tt, fpath.join(skill, "SKILL.md")) != "---\nname: bismuth\n---\nv1\n" || !exists(fpath.join(skill, "docs/old.md")) {
        ref tt.errorf("skill not installed:\n{o.out}");
    }
    if !o.out.contains("installed the Claude Code skill for Bismuth in ~/.claude/skills/bismuth") { ref tt.errorf("install report:\n{o.out}"); }
    var err = "";
    let l = layout.resolveOptions(o, ref err);
    var ok = false;
    if files.readManifest(l, ref ok).claudeSkill != skill { ref tt.errorf("install.json does not record the skill"); }

    // a newer package: changed and new files in, files it lacks out
    toolutil.write(fpath.join(pkg, "SKILL.md"), "v2\n");
    osys.remove(fpath.join(pkg, "docs/old.md"));
    toolutil.write(fpath.join(pkg, "docs/spec.md"), "spec");
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if read(ref tt, fpath.join(skill, "SKILL.md")) != "v2\n" || !exists(fpath.join(skill, "docs/spec.md")) || exists(fpath.join(skill, "docs/old.md")) {
        ref tt.errorf("skill not updated:\n{o.out}");
    }
    if !o.out.contains("updated the Claude Code skill") { ref tt.errorf("update report:\n{o.out}"); }

    // a bic with no skill beside it (built from source) keeps the one installed
    o.source = fakeTools(ref tmp, "linux", "2", true);
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if !exists(fpath.join(skill, "SKILL.md")) || files.readManifest(l, ref ok).claudeSkill != skill { ref tt.errorf("reinstall without a skill dropped it"); }

    // opting out takes it off
    o.source = src;
    layout.setEnv(ref o, "BISMUTH_NO_CLAUDE_SKILL", "1");
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if exists(skill) || exists(fpath.join(home, ".claude/skills")) { ref tt.errorf("BISMUTH_NO_CLAUDE_SKILL=1 left the skill:\n{o.out}"); }
    if files.readManifest(l, ref ok).claudeSkill != "" { ref tt.errorf("install.json still records the skill"); }

    // $CLAUDE_CONFIG_DIR moves it; uninstall removes it and leaves other skills
    layout.setEnv(ref o, "BISMUTH_NO_CLAUDE_SKILL", "");
    let cfg = fpath.join(home, "claude-config");
    layout.setEnv(ref o, "CLAUDE_CONFIG_DIR", cfg);
    let other = fpath.join(cfg, "skills/other/SKILL.md");
    osys.mkdirAll(fpath.dir(other), 493);
    toolutil.write(other, "other");
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    let moved = fpath.join(cfg, "skills/bismuth");
    if !exists(fpath.join(moved, "SKILL.md")) { ref tt.errorf("no skill in $CLAUDE_CONFIG_DIR"); }
    o.out = "";
    e = install.uninstall(ref o);
    if e != "" { ref tt.errorf(e); }
    if exists(moved) { ref tt.errorf("uninstall left the skill:\n{o.out}"); }
    if !exists(other) { ref tt.errorf("uninstall removed another skill"); }
    tmp.done();
}

fn TestUnixAlreadyOnPath(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let home = ref tmp.dir();
    let bin = fpath.join3(home, ".local", "bin");
    var o = unixOpts(home, fakeTools(ref tmp, "linux", "1", false), "0.1.1");
    layout.setEnv(ref o, "PATH", "/usr/bin:{bin}/");
    let e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    if exists(fpath.join(home, ".profile")) { ref tt.errorf("~/.profile written although the bin directory is on PATH"); }
    if !o.out.contains("already on PATH") { ref tt.errorf("report:\n{o.out}"); }
    tmp.done();
}

fn TestUnixFishAndPrefix(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let home = ref tmp.dir();
    let prefix = ref tmp.dir();
    var o = unixOpts(home, fakeTools(ref tmp, "linux", "1", true), "0.1.1");
    layout.setEnv(ref o, "SHELL", "/usr/bin/fish");
    o.prefix = prefix;
    o.noRegister = true;
    var k = 0;
    while k < 2 {
        let e = install.install(ref o);
        if e != "" {
            ref tt.errorf(e);
            tmp.done();
            return;
        }
        k += 1;
    }
    if !exists(fpath.join3(prefix, "bin", "bils")) {
        ref tt.errorf("stat {fpath.join3(prefix, "bin", "bils")}: no such file or directory");
        tmp.done();
        return;
    }
    let fish = read(ref tt, fpath.join(home, ".config/fish/conf.d/bismuth.fish"));
    if !fish.contains("'{fpath.join(prefix, "bin")}'") { ref tt.errorf("fish file:\n{fish}"); }
    let n = toolutil.count(read(ref tt, fpath.join(home, ".profile")), fpath.join(prefix, "share/bismuth/env"));
    if n != 1 { ref tt.errorf(".profile sources the prefix's env script {n} times"); }
    if exists(fpath.join(prefix, "share/mime")) { ref tt.errorf("--no-register wrote a mime type"); }
    let e = install.uninstall(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    if exists(fpath.join(home, ".config/fish/conf.d/bismuth.fish")) { ref tt.errorf("fish file left behind"); }
    tmp.done();
}

// thirdPartyTools are fake tools with a third_party/ and a Claude Code
// skill beside them, as a package has; extra is one more file in
// third_party.
fn thirdPartyTools(ref Temp tmp, view str content, view str extra) : str {
    let bic = fakeTools(ref tmp, "linux", content, true);
    let tp = fpath.join(fpath.dir(bic), "third_party");
    osys.mkdirAll(fpath.join(tp, "sqlite"), 493);
    osys.mkdirAll(fpath.join3(tp, "openh264", "codec"), 493);
    toolutil.write(fpath.join3(tp, "sqlite", "sqlite3.c"), "sqlite {content}");
    toolutil.write(fpath.join4(tp, "openh264", "codec", "a.cpp"), "a");
    if extra != "" { toolutil.write(fpath.join(tp, extra), extra); }
    let sk = fpath.join3(fpath.dir(bic), "skills", "bismuth");
    osys.mkdirAll(sk, 493);
    toolutil.write(fpath.join(sk, "SKILL.md"), "---\nname: bismuth\n---\n{content}\n");
    bic
}

fn TestUnixThirdParty(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let home = ref tmp.dir();
    var o = unixOpts(home, thirdPartyTools(ref tmp, "1", "old.txt"), "0.1.1");
    o.noModifyPath = true;
    o.noRegister = true;
    let tp = fpath.join(home, ".local/share/bismuth/third_party");
    var e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    if !o.out.contains("installed third_party") { ref tt.errorf("install report:\n{o.out}"); }
    if read(ref tt, fpath.join(tp, "sqlite/sqlite3.c")) != "sqlite 1" { ref tt.errorf("no sqlite3.c in {tp}"); }
    if !exists(fpath.join(tp, "openh264/codec/a.cpp")) { ref tt.errorf("no openh264/codec/a.cpp in {tp}"); }
    // installed beside the Claude Code skill, both recorded
    let skill = fpath.join(home, ".claude/skills/bismuth");
    if !exists(fpath.join(skill, "SKILL.md")) { ref tt.errorf("no skill beside third_party:\n{o.out}"); }
    var le = "";
    let l = layout.resolveOptions(o, ref le);
    var ok = false;
    let m = files.readManifest(l, ref ok);
    if !ok || m.thirdParty != tp || m.claudeSkill != skill {
        ref tt.errorf("install.json records third_party {upgrade.quote(m.thirdParty)} and the skill {upgrade.quote(m.claudeSkill)}");
    }

    // the same tree again: left alone
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if o.out.contains("third_party") { ref tt.errorf("reinstall touched third_party:\n{o.out}"); }

    // a newer package's: replaced whole, a file it lacks gone
    o.source = thirdPartyTools(ref tmp, "2", "new.txt");
    o.version = "0.1.2";
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if !o.out.contains("updated third_party") { ref tt.errorf("update report:\n{o.out}"); }
    if read(ref tt, fpath.join(tp, "sqlite/sqlite3.c")) != "sqlite 2" { ref tt.errorf("sqlite3.c not updated"); }
    if exists(fpath.join(tp, "old.txt")) || !exists(fpath.join(tp, "new.txt")) { ref tt.errorf("third_party not replaced whole"); }
    var ents = List<str>();
    osys.readDir(fpath.dir(tp), ref ents);
    for n in ents {
        if n != "third_party" && n != "install.json" { ref tt.errorf("left beside third_party: {n}"); }
    }

    // the installed bic installing itself has no third_party beside it
    o.source = fpath.join(home, ".local/bin/bic");
    o.out = "";
    e = install.install(ref o);
    if e != "" { ref tt.errorf(e); }
    if !exists(fpath.join(tp, "sqlite/sqlite3.c")) { ref tt.errorf("a self-install removed third_party"); }
    let m2 = files.readManifest(l, ref ok);
    if m2.thirdParty != tp || m2.claudeSkill != skill { ref tt.errorf("a self-install dropped a record from install.json"); }

    e = install.uninstall(ref o);
    if e != "" { ref tt.errorf(e); }
    if exists(fpath.join(home, ".local/share/bismuth")) { ref tt.errorf("~/.local/share/bismuth is still there"); }
    if exists(skill) { ref tt.errorf("uninstall left the skill"); }
    tmp.done();
}

fn placedName(int what) : str {
    if what == files.PLACED_UPDATED { return "updated"; }
    if what == files.PLACED_UNCHANGED { return "unchanged"; }
    if what == files.PLACED_SELF { return "self"; }
    "{what}"
}

fn TestPlaceFileMovesRunningAside(ref t.T tt) {
    // the Windows path: the old file is renamed aside before the new one
    // takes its name (here on whatever OS runs the test)
    var tmp = newTemp();
    let dir = ref tmp.dir();
    let dst = fpath.join(dir, "bic.exe");
    toolutil.writeExec(dst, "old");
    toolutil.writeExec("{dst}.old", "older"); // left by an earlier update
    let src = fpath.join(ref tmp.dir(), "bic.exe");
    toolutil.writeExec(src, "new");
    var err = "";
    let what = files.placeFile(src, dst, "windows", ref err);
    if err != "" || what != files.PLACED_UPDATED {
        ref tt.errorf("placeFile = {placedName(what)}, {err}");
        tmp.done();
        return;
    }
    let got = read(ref tt, dst);
    if got != "new" {
        ref tt.errorf("dst = {upgrade.quote(got)}");
        tmp.done();
        return;
    }
    files.cleanAside(dir);
    var ents = List<str>();
    osys.readDir(dir, ref ents);
    if ents.len() != 1 { ref tt.errorf("left {ents.len()} files, want only bic.exe"); }
    let again = files.placeFile(src, dst, "windows", ref err);
    if again != files.PLACED_UNCHANGED { ref tt.errorf("same bytes again: {placedName(again)}, want unchanged"); }
    let itself = files.placeFile(dst, dst, "windows", ref err);
    if itself != files.PLACED_SELF { ref tt.errorf("installing itself: {placedName(itself)}, want self"); }
    tmp.done();
}

// winOpts are Options for a Windows install on the in-memory registry,
// with LOCALAPPDATA a temporary directory.
fn winOpts(ref Temp tmp, view str src) : layout.Options {
    var o = layout.newOptions();
    o.goos = "windows";
    o.home = ref tmp.dir();
    o.fakeEnv = true;
    layout.setEnv(ref o, "LOCALAPPDATA", ref tmp.dir());
    layout.setEnv(ref o, "SystemRoot", "C:\\Windows");
    o.useMemReg = true;
    o.source = "{src}";
    o.version = "0.1.1";
    o.capture = true;
    o
}

// regGet is MemRegistry.GetString: the value, with expand and err ("" when
// it is there).
fn regGet(view layout.Options o, view str key, view str name, ref bool expand, ref str err) : str {
    var v = "";
    err = winreg.memGetString(o.memReg, key, name, ref v, ref expand);
    v
}

fn TestWindowsInstallReinstallUninstall(ref t.T tt) {
    var tmp = newTemp();
    var o = winOpts(ref tmp, fakeTools(ref tmp, "windows", "1", true));
    let local = layout.getenv(o, "LOCALAPPDATA");
    o.envKeys = List<str>();
    o.envVals = List<str>();
    layout.setEnv(ref o, "LOCALAPPDATA", local);
    layout.setEnv(ref o, "USERPROFILE", "C:\\Users\\u");
    let before = "C:\\Windows;%USERPROFILE%\\go\\bin;";
    winreg.memSetString(ref o.memReg, "Environment", "Path", before, true);
    winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi\\OpenWithProgids", "Editor.bi", "", false);
    var k = 0;
    while k < 3 {
        let e = install.install(ref o);
        if e != "" {
            ref tt.errorf(e);
            tmp.done();
            return;
        }
        k += 1;
    }
    var err = "";
    let l = layout.resolveOptions(o, ref err);
    let wantBin = fpath.join4(local, "Programs", "Bismuth", "bin");
    if l.bin != wantBin {
        ref tt.errorf("bin = {l.bin}, want {wantBin}");
        tmp.done();
        return;
    }
    for f in ["bic.exe", "bils.exe"] {
        if !exists(fpath.join(l.bin, f)) {
            ref tt.errorf("stat {fpath.join(l.bin, f)}: no such file or directory");
            tmp.done();
            return;
        }
    }
    var expand = false;
    let path = regGet(o, "Environment", "Path", ref expand, ref err);
    if !expand { ref tt.errorf("Path lost its REG_EXPAND_SZ type"); }
    if path != "C:\\Windows;%USERPROFILE%\\go\\bin;{l.bin}" { ref tt.errorf("Path = {upgrade.quote(path)}"); }
    let assoc = regGet(o, "Software\\Classes\\.bi", "", ref expand, ref err);
    if assoc != winreg.PROG_ID { ref tt.errorf(".bi = {upgrade.quote(assoc)}"); }
    let kvs = [
        ["Software\\Classes\\.bi", "PerceivedType", "text"],
        ["Software\\Classes\\.bi", "Content Type", "text/x-bismuth"],
        ["Software\\Classes\\Bismuth.Source\\DefaultIcon", "", fpath.join(l.root, "bismuth.ico")],
        ["Software\\Classes\\Bismuth.Source\\shell\\open\\command", "", "\"%SystemRoot%\\System32\\notepad.exe\" \"%1\""],
        ["Software\\Classes\\Bismuth.Source\\shell\\run\\command", "", "\"%ComSpec%\" /k \"\"{fpath.join(l.bin, "bic.exe")}\" run \"%1\"\""],
    ];
    for kv in kvs {
        let got = regGet(o, kv[0], kv[1], ref expand, ref err);
        if err != "" || got != kv[2] { ref tt.errorf("{kv[0]}\\{kv[1]} = {upgrade.quote(got)}, {err}; want {upgrade.quote(kv[2])}"); }
    }
    if !exists(fpath.join(l.root, "bismuth.ico")) { ref tt.errorf("stat {fpath.join(l.root, "bismuth.ico")}: no such file or directory"); }

    // a Path entry written another way (%LOCALAPPDATA%, trailing slash) is
    // the same entry
    winreg.memSetString(ref o.memReg, "Environment", "Path", "C:\\Windows;%LOCALAPPDATA%\\Programs\\Bismuth\\bin\\", true);
    let e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    let p2 = regGet(o, "Environment", "Path", ref expand, ref err);
    if p2 != "C:\\Windows;%LOCALAPPDATA%\\Programs\\Bismuth\\bin\\" { ref tt.errorf("Path = {upgrade.quote(p2)}, want it unchanged"); }

    let ue = install.uninstall(ref o);
    if ue != "" {
        ref tt.errorf(ue);
        tmp.done();
        return;
    }
    let p3 = regGet(o, "Environment", "Path", ref expand, ref err);
    if p3 != "C:\\Windows" { ref tt.errorf("Path after uninstall = {upgrade.quote(p3)}"); }
    let ks = winreg.memKeys(o.memReg, "Software\\Classes\\Bismuth.Source");
    if ks.len() != 0 { ref tt.errorf("left [{ks.join(" ")}]"); }
    regGet(o, "Software\\Classes\\.bi\\OpenWithProgids", "Editor.bi", ref expand, ref err);
    if err != "" { ref tt.errorf("an editor's OpenWithProgids entry was removed"); }
    regGet(o, "Software\\Classes\\.bi", "", ref expand, ref err);
    if err == "" { ref tt.errorf(".bi default left behind"); }
    if exists(l.root) { ref tt.errorf("{l.root} left behind"); }
    tmp.done();
}

fn TestWindowsKeepsOtherDefault(ref t.T tt) {
    var tmp = newTemp();
    var o = winOpts(ref tmp, fakeTools(ref tmp, "windows", "1", false));
    o.noModifyPath = true;
    winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi", "", "VSCode.bi", false);
    let e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    var err = "";
    var x = false;
    let v = regGet(o, "Software\\Classes\\.bi", "", ref x, ref err);
    if v != "VSCode.bi" { ref tt.errorf(".bi = {upgrade.quote(v)}, want the user's VSCode.bi kept"); }
    regGet(o, "Software\\Classes\\.bi\\OpenWithProgids", winreg.PROG_ID, ref x, ref err);
    if err != "" { ref tt.errorf("Bismuth.Source not offered under Open with"); }
    regGet(o, "Environment", "Path", ref x, ref err);
    if err == "" { ref tt.errorf("--no-modify-path wrote Path"); }
    let ue = install.uninstall(ref o);
    if ue != "" {
        ref tt.errorf(ue);
        tmp.done();
        return;
    }
    let v2 = regGet(o, "Software\\Classes\\.bi", "", ref x, ref err);
    if v2 != "VSCode.bi" { ref tt.errorf(".bi after uninstall = {upgrade.quote(v2)}"); }
    tmp.done();
}

fn TestWindowsRegistryRoot(ref t.T tt) {
    var tmp = newTemp();
    var o = winOpts(ref tmp, fakeTools(ref tmp, "windows", "1", false));
    o.registryRoot = "Software\\BismuthTest";
    let e = install.install(ref o);
    if e != "" {
        ref tt.errorf(e);
        tmp.done();
        return;
    }
    let ke = winreg.memKeys(o.memReg, "Environment");
    if ke.len() != 0 { ref tt.errorf("wrote the real Environment key: [{ke.join(" ")}]"); }
    let kc = winreg.memKeys(o.memReg, "Software\\Classes");
    if kc.len() != 0 { ref tt.errorf("wrote the real Classes key: [{kc.join(" ")}]"); }
    var err = "";
    var x = false;
    regGet(o, "Software\\BismuthTest\\Environment", "Path", ref x, ref err);
    if err != "" { ref tt.errorf(err); }
    let v = regGet(o, "Software\\BismuthTest\\Classes\\.bi", "", ref x, ref err);
    if v != winreg.PROG_ID { ref tt.errorf(".bi under the test root = {upgrade.quote(v)}"); }
    tmp.done();
}

// TestRealRegistry installs into a throwaway key of the real registry
// (minstall.sys on Windows).
fn TestRealRegistry(ref t.T tt) {
    if !osys.isWindows() {
        ref tt.skip("Windows registry");
        return;
    }
    let root = "Software\\BismuthTest-{osys.pid()}";
    var tmp = newTemp();
    let local = ref tmp.dir();
    var o = layout.newOptions();
    o.source = fakeTools(ref tmp, "windows", "1", true);
    o.version = "0.1.1";
    o.registryRoot = root;
    o.capture = true;
    o.fakeEnv = true;
    layout.setEnv(ref o, "LOCALAPPDATA", local);
    var k = 0;
    while k < 2 {
        let e = install.install(ref o);
        if e != "" {
            ref tt.errorf(e);
            sys.regDeleteTree(false, root);
            tmp.done();
            return;
        }
        k += 1;
    }
    var p = "";
    var x = false;
    let err = sys.regGetString(false, "{root}\\Environment", "Path", ref p, ref x);
    if err != "" || toolutil.count(p.toLower(), local.toLower()) != 1 { ref tt.errorf("Path = {upgrade.quote(p)}, {err}"); }
    let ue = install.uninstall(ref o);
    if ue != "" { ref tt.errorf(ue); }
    var there = false;
    var empty = false;
    sys.regKeyInfo(false, "{root}\\Classes\\Bismuth.Source", ref there, ref empty);
    if there { ref tt.errorf("Bismuth.Source left"); }
    sys.regDeleteTree(false, root);
    tmp.done();
}

fn TestCompareVersions(ref t.T tt) {
    let cases = [
        ["0.1.23", "0.1.23", "0"],
        ["v0.1.23", "0.1.9", "1"],
        ["0.1.9", "0.1.23", "-1"],
        ["0.0.0-ci.5", "0.1.1", "-1"],
        ["0.1.1-rc.1", "0.1.1", "-1"],
        ["0.0.0-ci.10", "0.0.0-ci.9", "1"],
        ["0.2", "0.1.99", "1"],
    ];
    for c in cases {
        let got = upgrade.compareVersions(c[0], c[1]);
        if "{got}" != c[2] { ref tt.errorf("CompareVersions({c[0]}, {c[1]}) = {got}, want {c[2]}"); }
    }
}

fn TestSafeJoin(ref t.T tt) {
    var tmp = newTemp();
    for bad in ["../x", "a/../../x", "/etc/passwd"] {
        var err = "";
        upgrade.safeJoin(ref tmp.dir(), bad, ref err);
        if err == "" { ref tt.errorf("safeJoin accepted {upgrade.quote(bad)}"); }
    }
    tmp.done();
}

// TestStatxHighInode decodes a statx buffer whose inode has the top bit
// set, as overlay filesystems report (issue #600: install panicked
// narrowing it to int), and checks two such files compare as the same
// file only when their inodes match.
fn TestStatxHighInode(ref t.T tt) {
    let u64 ino = 9223372036854775905;  // above i64.max
    var [32]u64 buf;
    buf[3] = u64(16877) << 32;           // mode: a directory, 0755
    buf[4] = ino;
    buf[5] = 4096;
    buf[17] = (u64(1) << 32) | 259;      // dev_major 259, dev_minor 1
    let st = statx.decode(buf);
    if st.ino != ino { ref tt.errorf("ino {st.ino}, want {ino}"); }
    if st.mode != 16877 || st.size != 4096 || st.dev != (259 << 32 | 1) {
        ref tt.errorf("decoded {st}");
    }
    let a = osys.FileInfo { mode: st.mode, ino: st.ino, dev: st.dev, size: st.size };
    var b = a;
    if !osys.sameFile(a, b) { ref tt.errorf("a file is not the same as itself"); }
    b.ino = ino + 1;
    if osys.sameFile(a, b) { ref tt.errorf("inodes {a.ino} and {b.ino} compare as the same file"); }
}

// ---------------------------------------------------------------- upgrades

// octal is a tar header number: width-1 octal digits and a NUL.
fn octal(int v, int width) : str {
    var digits = "";
    var x = v;
    while x > 0 {
        digits = "{x % 8}{digits}";
        x = x / 8;
    }
    while digits.len() < width - 1 { digits = "0{digits}"; }
    "{digits}\u{0}"
}

fn putStr(ref List<u8> h, int off, view str s) {
    var i = 0;
    for b in s.bytes() {
        h[off + i] = b;
        i += 1;
    }
}

// tarHeader is a ustar header block (archive/tar's Writer.WriteHeader).
fn tarHeader(view str name, int mode, int size, u8 typeflag) : List<u8> {
    var h = List<u8>();
    var i = 0;
    while i < 512 {
        ref h.push(u8(0));
        i += 1;
    }
    putStr(ref h, 0, name);
    putStr(ref h, 100, octal(mode, 8));
    putStr(ref h, 108, octal(0, 8));
    putStr(ref h, 116, octal(0, 8));
    putStr(ref h, 124, octal(size, 12));
    putStr(ref h, 136, octal(0, 12));
    putStr(ref h, 148, "        ");
    h[156] = typeflag;
    putStr(ref h, 257, "ustar\u{0}00");
    var sum = 0;
    for b in h { sum += int(b); }
    var cs = octal(sum, 7);
    putStr(ref h, 148, "{cs} ");
    h
}

fn pushAll(ref List<u8> dst, view List<u8> src) {
    for b in src { ref dst.push(b); }
}

// Release is a fake release, its files laid out under dir as the server
// has them (api/releases, download/vVER/...), and its bic's marker.
struct Release {
    str dir;
    str marker;
    str ver;
    str pkg;
}

// release writes a fake release whose bic is a shell script that records
// how it was run.
fn release(ref Temp tmp, view str ver, bool corrupt) : Release {
    let marker = fpath.join(ref tmp.dir(), "ran");
    let dir = ref tmp.dir();
    let pkg = "bic-{ver}-linux-x86_64";
    let script = "#!/bin/sh\necho \"$@\" > {upgrade.quote(marker)}\n";
    var tar = List<u8>();
    pushAll(ref tar, tarHeader("{pkg}/", 493, 0, u8(53)));
    pushAll(ref tar, tarHeader("{pkg}/bic", 493, script.len(), u8(48)));
    pushAll(ref tar, script.bytes());
    while tar.len() % 512 != 0 { ref tar.push(u8(0)); }
    var i = 0;
    while i < 1024 {
        ref tar.push(u8(0));
        i += 1;
    }
    let data = gzip.compress(tar);
    var sums = "{hex.encode(crypto.sha256(data))}  {pkg}.tar.gz\n";
    if corrupt { sums = "{"0".repeat(64)}  {pkg}.tar.gz\n"; }
    let dl = fpath.join3(dir, "download", "v{ver}");
    osys.mkdirAll(dl, 493);
    osys.mkdirAll(fpath.join(dir, "api"), 493);
    toolutil.write(fpath.join(dir, "api/releases"), "[\{\"tag_name\":\"v99.0.0\",\"draft\":true\},\{\"tag_name\":\"v{ver}\",\"draft\":false,\"prerelease\":false\},\{\"tag_name\":\"v0.0.1\"\}]");
    toolutil.write(fpath.join(dl, "SHA256SUMS"), sums);
    fs.writeBytes(fpath.join(dl, "{pkg}.tar.gz"), data).expect("write the package");
    Release { dir: dir, marker: marker, ver: "{ver}", pkg: pkg }
}

// serveFile answers with the file at the request's path (the server
// serves a release's directory by its absolute path).
fn serveFile(http.Request req) : http.Response {
    match fs.read(req.path) {
        Ok(b) => http.Response.new(200, upgrade.fromBytes(b), "application/octet-stream"),
        Err(e) => http.Response.text(404, "404 page not found\n"),
    }
}

// newApp is the server of a fake release: every file by its absolute
// path, so a release's URL (as httptest.Server.URL) is
// http://127.0.0.1:PORT followed by its directory.
fn newApp() : http.Server {
    var app = http.Server.new();
    ref app.get("/*", serveFile);
    app
}

fn upgradeOpts(view str base, view str have) : upgrade.UpgradeOptions {
    var o = layout.newOptions();
    o.goos = "linux";
    o.home = osys.tempDir();
    o.prefix = "{osys.tempDir()}/none";
    o.version = "{have}";
    o.capture = true;
    o.fakeEnv = true;
    var u = upgrade.newUpgradeOptions(o);
    u.goarch = "amd64";
    u.api = "{base}/api/releases";
    u.download = "{base}/download";
    ref u.installArgs.push("--prefix");
    ref u.installArgs.push("/somewhere");
    u
}

fn TestUpgrade(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let r = release(ref tmp, "0.1.40", false);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}{r.dir}";
    let srv = spawn newApp().serve(l);
    upgradeCases(ref tt, base, r.marker);
    srv.cancel();
    match await srv { Ok(x) => {}, Err(e) => {} }
    tmp.done();
}

fn upgradeCases(ref t.T tt, view str base, view str marker) {
    var u = upgradeOpts(base, "0.1.30");
    let e = upgrade.upgrade(ref u);
    if e != "" {
        ref tt.errorf("{e}\n{u.opts.out}");
        return;
    }
    var err = "";
    let got = toolutil.read(marker, ref err);
    if got != "install --prefix /somewhere\n" { ref tt.errorf("the new bic ran with {upgrade.quote(got)}"); }

    osys.remove(marker);
    u = upgradeOpts(base, "0.1.40");
    let e2 = upgrade.upgrade(ref u);
    if e2 != "" {
        ref tt.errorf(e2);
        return;
    }
    if exists(marker) { ref tt.errorf("upgraded although up to date"); }
    if !u.opts.out.contains("up to date") { ref tt.errorf("report:\n{u.opts.out}"); }
    u.force = true;
    let e3 = upgrade.upgrade(ref u);
    if e3 != "" {
        ref tt.errorf(e3);
        return;
    }
    if !exists(marker) { ref tt.errorf("--force did not reinstall"); }
    u = upgradeOpts(base, "0.1.50");
    u.want = "0.1.40";
    if upgrade.upgrade(ref u) == "" { ref tt.errorf("installed an older version without --force"); }
}

fn TestUpgradeRejectsBadChecksum(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let r = release(ref tmp, "0.1.40", true);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}{r.dir}";
    let srv = spawn newApp().serve(l);
    var u = upgradeOpts(base, "0.1.30");
    let e = upgrade.upgrade(ref u);
    if e == "" || !e.contains("SHA256SUMS says") { ref tt.errorf("err = {e}"); }
    if exists(r.marker) { ref tt.errorf("ran a package that failed its checksum"); }
    srv.cancel();
    match await srv { Ok(x) => {}, Err(e) => {} }
    tmp.done();
}

fn TestUpgradeFromFileMirror(ref t.T tt) {
    if skipWindows(ref tt) { return; }
    var tmp = newTemp();
    let r = release(ref tmp, "0.1.41", false);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}{r.dir}";
    let srv = spawn newApp().serve(l);
    let mirror = ref tmp.dir();
    var failed = false;
    for p in ["/api/releases", "/download/v0.1.41/SHA256SUMS", "/download/v0.1.41/bic-0.1.41-linux-x86_64.tar.gz"] {
        var err = "";
        let b = upgrade.fetchBytes("{base}{p}", ref err);
        if err != "" {
            ref tt.errorf(err);
            failed = true;
            break;
        }
        osys.mkdirAll(fpath.dir("{mirror}{p}"), 493);
        toolutil.write("{mirror}{p}", b);
    }
    var u = upgradeOpts(base, "0.1.30");
    u.api = "";
    u.download = "";
    layout.setEnv(ref u.opts, "BISMUTH_RELEASES_API", "file://{mirror}/api/releases");
    layout.setEnv(ref u.opts, "BISMUTH_DOWNLOAD", "file://{mirror}/download");
    srv.cancel();
    match await srv { Ok(x) => {}, Err(e) => {} }
    if failed {
        tmp.done();
        return;
    }
    let e = upgrade.upgrade(ref u);
    if e != "" { ref tt.errorf("{e}\n{u.opts.out}"); }
    if !exists(r.marker) { ref tt.errorf("the mirrored bic did not run"); }
    tmp.done();
}
