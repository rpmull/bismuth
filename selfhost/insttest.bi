// insttest: drives the install port (minstall/) for testing against Go.
//
//   insttest install|uninstall|upgrade ARGS...   bicinstall.installMain
//   insttest version                             "bic VERSION" and printInstalled
//   insttest fetch URL                           upgrade.fetchBytes
//   insttest winscn LOCAL HOME SRC VARIANT       Windows install/uninstall on the in-memory registry
//   insttest unpack ARCHIVE DIR                  upgrade.untar (.tar.gz) or unzip (.zip)
//   insttest test [RELEASE_URL MARKER]           install/install_test.go's scenarios
//
// The tests run in fresh temporary directories, with a fake environment;
// the upgrade ones need a release served at RELEASE_URL (api/releases,
// download/v0.1.40/...) whose bic writes its arguments to MARKER.

import minstall.bicinstall;
import minstall.install;
import minstall.upgrade;
import minstall.layout;
import minstall.files;
import minstall.winreg;
import minstall.osys;
import minstall.fpath;
import version;
import std.os;


fn fail(str msg) {
    eprint("FAIL: {msg}");
}

fn tempDir() : str {
    var d = "";
    let e = osys.mkdirTemp("", "insttest-", ref d);
    if e != "" { panic(e); }
    d
}

fn write(view str p, view str data) {
    let e = osys.writeFileTrunc(p, data, 493);
    if e != "" { panic(e); }
}

fn read(view str p) : str {
    var err = "";
    let s = osys.readFile(p, ref err);
    if err != "" { panic(err); }
    s
}

fn count(view str s, view str sub) : int {
    var n = 0;
    var i = 0;
    loop {
        let j = s.find(sub, i);
        if j == null { break; }
        n += 1;
        i = j + sub.len();
    }
    n
}

fn exists(view str p) : bool { osys.exists(p) }

// fakeTools writes stand-ins for bic and bils into a new directory and
// returns bic's path.
fn fakeTools(view str goos, view str content, bool withBils) : str {
    let dir = tempDir();
    var sfx = "";
    if goos == "windows" { sfx = ".exe"; }
    let bic = fpath.join(dir, "bic{sfx}");
    write(bic, "bic {content}");
    if withBils { write(fpath.join(dir, "bils{sfx}"), "bils {content}"); }
    bic
}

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

fn check(bool ok, str msg) : int {
    if !ok {
        fail(msg);
        return 1;
    }
    0
}

fn testUnixInstallReinstallUninstall() : int {
    var bad = 0;
    let home = tempDir();
    osys.writeFileTrunc(fpath.join(home, ".bashrc"), "alias ll='ls -l'", 420);  // no final newline
    let src = fakeTools("linux", "1", true);
    var o = unixOpts(home, src, "0.1.1");
    layout.setEnv(ref o, "SHELL", "/usr/bin/zsh");
    var k = 0;
    while k < 3 {
        let e = install.install(ref o);
        if e != "" {
            fail(e);
            return 1;
        }
        k += 1;
    }
    let bin = fpath.join3(home, ".local", "bin");
    bad += check(read(fpath.join(bin, "bic")) == "bic 1", "bic = {read(fpath.join(bin, "bic"))}");
    bad += check(read(fpath.join(bin, "bils")) == "bils 1", "bils");
    let line = ". \"$HOME/.local/share/bismuth/env\"";
    var fs = List<str>();
    ref fs.push(".profile");
    ref fs.push(".bashrc");
    ref fs.push(".zshenv");
    for f in fs {
        let n = count(read(fpath.join(home, f)), line);
        bad += check(n == 1, "{f} sources the env script {n} times, want once");
    }
    bad += check(read(fpath.join(home, ".bashrc")).startsWith("alias ll='ls -l'\n"), ".bashrc lost its contents");
    bad += check(read(fpath.join(home, ".local/share/bismuth/env")).contains("export PATH=\"$HOME/.local/bin:$PATH\""), "env script");
    let xml = read(fpath.join(home, ".local/share/mime/packages/bismuth.xml"));
    bad += check(xml.contains("type=\"text/x-bismuth\"") && xml.contains("<glob pattern=\"*.bi\"/>") && xml.contains("<sub-class-of type=\"text/plain\"/>"), "mime package");
    var err = "";
    let l = layout.resolveOptions(o, ref err);
    var ok = false;
    let m = files.readManifest(l, ref ok);
    bad += check(ok && m.version == "0.1.1" && m.tools.len() == 2, "manifest");

    // a newer bic updates in place
    o.source = fakeTools("linux", "2", true);
    o.version = "0.1.2";
    o.out = "";
    let e = install.install(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    bad += check(read(fpath.join(bin, "bic")) == "bic 2", "after update bic");
    bad += check(o.out.contains("updated bic (0.1.1 → 0.1.2)"), "update report:\n{o.out}");
    bad += check(count(read(fpath.join(home, ".profile")), line) == 1, ".profile after update");
    var ents = List<str>();
    osys.readDir(bin, ref ents);
    bad += check(ents.len() == 2, "bin holds {ents.len()} files, want bic and bils");

    let ue = install.uninstall(ref o);
    if ue != "" {
        fail(ue);
        return 1;
    }
    var gone = List<str>();
    ref gone.push("bin/bic");
    ref gone.push("bin/bils");
    ref gone.push("share/bismuth");
    ref gone.push("share/mime/packages/bismuth.xml");
    ref gone.push("share/icons/hicolor/scalable/mimetypes/text-x-bismuth.svg");
    for p in gone { bad += check(!exists(fpath.join3(home, ".local", p)), "~/.local/{p} is still there"); }
    bad += check(read(fpath.join(home, ".bashrc")) == "alias ll='ls -l'\n", ".bashrc after uninstall = {read(fpath.join(home, ".bashrc"))}");
    bad += check(!exists(fpath.join(home, ".profile")) && !exists(fpath.join(home, ".zshenv")), "profiles left");
    bad += check(exists(bin), "~/.local/bin is shared and must stay");
    bad
}

fn testUnixAlreadyOnPath() : int {
    let home = tempDir();
    let bin = fpath.join3(home, ".local", "bin");
    var o = unixOpts(home, fakeTools("linux", "1", false), "0.1.1");
    layout.setEnv(ref o, "PATH", "/usr/bin:{bin}/");
    let e = install.install(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    var bad = 0;
    bad += check(!exists(fpath.join(home, ".profile")), "~/.profile written although the bin directory is on PATH");
    bad += check(o.out.contains("already on PATH"), "report:\n{o.out}");
    bad
}

fn testUnixFishAndPrefix() : int {
    let home = tempDir();
    let prefix = tempDir();
    var o = unixOpts(home, fakeTools("linux", "1", true), "0.1.1");
    layout.setEnv(ref o, "SHELL", "/usr/bin/fish");
    o.prefix = prefix;
    o.noRegister = true;
    var k = 0;
    while k < 2 {
        let e = install.install(ref o);
        if e != "" {
            fail(e);
            return 1;
        }
        k += 1;
    }
    var bad = 0;
    bad += check(exists(fpath.join3(prefix, "bin", "bils")), "no bils");
    let fish = read(fpath.join(home, ".config/fish/conf.d/bismuth.fish"));
    bad += check(fish.contains("'{fpath.join(prefix, "bin")}'"), "fish file:\n{fish}");
    bad += check(count(read(fpath.join(home, ".profile")), fpath.join(prefix, "share/bismuth/env")) == 1, ".profile sources the prefix's env script");
    bad += check(!exists(fpath.join(prefix, "share/mime")), "--no-register wrote a mime type");
    let e = install.uninstall(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    bad += check(!exists(fpath.join(home, ".config/fish/conf.d/bismuth.fish")), "fish file left behind");
    bad
}

fn testPlaceFileMovesRunningAside() : int {
    let dir = tempDir();
    let dst = fpath.join(dir, "bic.exe");
    write(dst, "old");
    write("{dst}.old", "older");  // left by an earlier update
    let src = fpath.join(tempDir(), "bic.exe");
    write(src, "new");
    var err = "";
    let what = files.placeFile(src, dst, "windows", ref err);
    if err != "" || what != files.PLACED_UPDATED {
        fail("placeFile = {what}, {err}");
        return 1;
    }
    var bad = 0;
    bad += check(read(dst) == "new", "dst = {read(dst)}");
    files.cleanAside(dir);
    var ents = List<str>();
    osys.readDir(dir, ref ents);
    bad += check(ents.len() == 1, "left {ents.len()} files, want only bic.exe");
    bad += check(files.placeFile(src, dst, "windows", ref err) == files.PLACED_UNCHANGED, "same bytes again");
    bad += check(files.placeFile(dst, dst, "windows", ref err) == files.PLACED_SELF, "installing itself");
    bad
}

fn winOpts(view str src) : layout.Options {
    var o = layout.newOptions();
    o.goos = "windows";
    o.home = tempDir();
    o.fakeEnv = true;
    layout.setEnv(ref o, "LOCALAPPDATA", tempDir());
    layout.setEnv(ref o, "SystemRoot", "C:\\Windows");
    o.useMemReg = true;
    o.source = "{src}";
    o.version = "0.1.1";
    o.capture = true;
    o
}

fn regGet(view layout.Options o, view str key, view str name, ref bool expand, ref str err) : str {
    var v = "";
    err = winreg.memGetString(o.memReg, key, name, ref v, ref expand);
    v
}

fn testWindowsInstallReinstallUninstall() : int {
    var o = winOpts(fakeTools("windows", "1", true));
    let local = layout.getenv(o, "LOCALAPPDATA");
    o.envKeys = List<str>();
    o.envVals = List<str>();
    layout.setEnv(ref o, "LOCALAPPDATA", local);
    layout.setEnv(ref o, "USERPROFILE", "C:\\Users\\u");
    winreg.memSetString(ref o.memReg, "Environment", "Path", "C:\\Windows;%USERPROFILE%\\go\\bin;", true);
    winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi\\OpenWithProgids", "Editor.bi", "", false);
    var k = 0;
    while k < 3 {
        let e = install.install(ref o);
        if e != "" {
            fail(e);
            return 1;
        }
        k += 1;
    }
    var bad = 0;
    var err = "";
    let l = layout.resolveOptions(o, ref err);
    let wantBin = fpath.join4(local, "Programs", "Bismuth", "bin");
    if l.bin != wantBin {
        fail("bin = {l.bin}, want {wantBin}");
        return 1;
    }
    bad += check(exists(fpath.join(l.bin, "bic.exe")) && exists(fpath.join(l.bin, "bils.exe")), "tools");
    var expand = false;
    let path = regGet(o, "Environment", "Path", ref expand, ref err);
    bad += check(expand, "Path lost its REG_EXPAND_SZ type");
    bad += check(path == "C:\\Windows;%USERPROFILE%\\go\\bin;{l.bin}", "Path = {path}");
    bad += check(regGet(o, "Software\\Classes\\.bi", "", ref expand, ref err) == winreg.PROG_ID, ".bi");
    bad += check(regGet(o, "Software\\Classes\\.bi", "PerceivedType", ref expand, ref err) == "text", "PerceivedType");
    bad += check(regGet(o, "Software\\Classes\\.bi", "Content Type", ref expand, ref err) == "text/x-bismuth", "Content Type");
    bad += check(regGet(o, "Software\\Classes\\Bismuth.Source\\DefaultIcon", "", ref expand, ref err) == fpath.join(l.root, "bismuth.ico"), "DefaultIcon");
    bad += check(regGet(o, "Software\\Classes\\Bismuth.Source\\shell\\open\\command", "", ref expand, ref err) == "\"%SystemRoot%\\System32\\notepad.exe\" \"%1\"", "open command");
    bad += check(regGet(o, "Software\\Classes\\Bismuth.Source\\shell\\run\\command", "", ref expand, ref err) == "\"%ComSpec%\" /k \"\"{fpath.join(l.bin, "bic.exe")}\" run \"%1\"\"", "run command");
    bad += check(exists(fpath.join(l.root, "bismuth.ico")), "no icon");

    // a Path entry written another way (%LOCALAPPDATA%, trailing slash) is
    // the same entry
    winreg.memSetString(ref o.memReg, "Environment", "Path", "C:\\Windows;%LOCALAPPDATA%\\Programs\\Bismuth\\bin\\", true);
    let e = install.install(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    let p2 = regGet(o, "Environment", "Path", ref expand, ref err);
    bad += check(p2 == "C:\\Windows;%LOCALAPPDATA%\\Programs\\Bismuth\\bin\\", "Path = {p2}, want it unchanged");

    let ue = install.uninstall(ref o);
    if ue != "" {
        fail(ue);
        return 1;
    }
    let p3 = regGet(o, "Environment", "Path", ref expand, ref err);
    bad += check(p3 == "C:\\Windows", "Path after uninstall = {p3}");
    bad += check(winreg.memKeys(o.memReg, "Software\\Classes\\Bismuth.Source").len() == 0, "Bismuth.Source left");
    regGet(o, "Software\\Classes\\.bi\\OpenWithProgids", "Editor.bi", ref expand, ref err);
    bad += check(err == "", "an editor's OpenWithProgids entry was removed");
    regGet(o, "Software\\Classes\\.bi", "", ref expand, ref err);
    bad += check(err != "", ".bi default left behind");
    bad += check(!exists(l.root), "{l.root} left behind");
    bad
}

fn testWindowsKeepsOtherDefault() : int {
    var o = winOpts(fakeTools("windows", "1", false));
    o.noModifyPath = true;
    winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi", "", "VSCode.bi", false);
    let e = install.install(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    var bad = 0;
    var err = "";
    var x = false;
    bad += check(regGet(o, "Software\\Classes\\.bi", "", ref x, ref err) == "VSCode.bi", "the user's VSCode.bi kept");
    regGet(o, "Software\\Classes\\.bi\\OpenWithProgids", winreg.PROG_ID, ref x, ref err);
    bad += check(err == "", "Bismuth.Source not offered under Open with");
    regGet(o, "Environment", "Path", ref x, ref err);
    bad += check(err != "", "--no-modify-path wrote Path");
    let ue = install.uninstall(ref o);
    if ue != "" {
        fail(ue);
        return 1;
    }
    bad += check(regGet(o, "Software\\Classes\\.bi", "", ref x, ref err) == "VSCode.bi", ".bi after uninstall");
    bad
}

fn testWindowsRegistryRoot() : int {
    var o = winOpts(fakeTools("windows", "1", false));
    o.registryRoot = "Software\\BismuthTest";
    let e = install.install(ref o);
    if e != "" {
        fail(e);
        return 1;
    }
    var bad = 0;
    var err = "";
    var x = false;
    bad += check(winreg.memKeys(o.memReg, "Environment").len() == 0, "wrote the real Environment key");
    bad += check(winreg.memKeys(o.memReg, "Software\\Classes").len() == 0, "wrote the real Classes key");
    regGet(o, "Software\\BismuthTest\\Environment", "Path", ref x, ref err);
    bad += check(err == "", "no Path under the test root");
    bad += check(regGet(o, "Software\\BismuthTest\\Classes\\.bi", "", ref x, ref err) == winreg.PROG_ID, ".bi under the test root");
    bad
}

fn testCompareVersions() : int {
    var bad = 0;
    bad += check(upgrade.compareVersions("0.1.23", "0.1.23") == 0, "0.1.23 0.1.23");
    bad += check(upgrade.compareVersions("v0.1.23", "0.1.9") == 1, "v0.1.23 0.1.9");
    bad += check(upgrade.compareVersions("0.1.9", "0.1.23") == -1, "0.1.9 0.1.23");
    bad += check(upgrade.compareVersions("0.0.0-ci.5", "0.1.1") == -1, "ci.5");
    bad += check(upgrade.compareVersions("0.1.1-rc.1", "0.1.1") == -1, "rc.1");
    bad += check(upgrade.compareVersions("0.0.0-ci.10", "0.0.0-ci.9") == 1, "ci.10");
    bad += check(upgrade.compareVersions("0.2", "0.1.99") == 1, "0.2");
    bad
}

fn testSafeJoin() : int {
    var bad = 0;
    var bads = List<str>();
    ref bads.push("../x");
    ref bads.push("a/../../x");
    ref bads.push("/etc/passwd");
    for b in bads {
        var err = "";
        upgrade.safeJoin(tempDir(), b, ref err);
        bad += check(err != "", "safeJoin accepted {b}");
    }
    bad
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

fn testUpgrade(view str base, view str marker) : int {
    var bad = 0;
    osys.remove(marker);
    var u = upgradeOpts(base, "0.1.30");
    let e = upgrade.upgrade(ref u);
    if e != "" {
        fail("{e}\n{u.opts.out}");
        return 1;
    }
    bad += check(exists(marker) && read(marker) == "install --prefix /somewhere\n", "the new bic ran with the wrong arguments");
    osys.remove(marker);
    u = upgradeOpts(base, "0.1.40");
    let e2 = upgrade.upgrade(ref u);
    if e2 != "" {
        fail(e2);
        return 1;
    }
    bad += check(!exists(marker), "upgraded although up to date");
    bad += check(u.opts.out.contains("up to date"), "report:\n{u.opts.out}");
    u.force = true;
    let e3 = upgrade.upgrade(ref u);
    if e3 != "" {
        fail(e3);
        return 1;
    }
    bad += check(exists(marker), "--force did not reinstall");
    u = upgradeOpts(base, "0.1.50");
    u.want = "0.1.40";
    bad += check(upgrade.upgrade(ref u) != "", "installed an older version without --force");
    bad
}

fn testUpgradeRejectsBadChecksum(view str base, view str marker) : int {
    osys.remove(marker);
    var u = upgradeOpts(base, "0.1.30");
    let e = upgrade.upgrade(ref u);
    var bad = 0;
    bad += check(e.contains("SHA256SUMS says"), "err = {e}");
    bad += check(!exists(marker), "ran a package that failed its checksum");
    bad
}

fn testUpgradeFromFileMirror(view str mirror, view str marker) : int {
    osys.remove(marker);
    var u = upgradeOpts("unused", "0.1.30");
    u.api = "";
    u.download = "";
    layout.setEnv(ref u.opts, "BISMUTH_RELEASES_API", "file://{mirror}/api/releases");
    layout.setEnv(ref u.opts, "BISMUTH_DOWNLOAD", "file://{mirror}/download");
    let e = upgrade.upgrade(ref u);
    if e != "" {
        fail("{e}\n{u.opts.out}");
        return 1;
    }
    check(exists(marker), "the mirrored bic did not run")
}

// winScenario is install, reinstall and uninstall with Windows
// conventions on the in-memory registry, printing the report and the
// registry after each step (compared with a Go driver of the install
// package doing the same).
fn winScenario(view str local, view str home, view str src, view str variant) {
    var o = layout.newOptions();
    o.goos = "windows";
    o.home = "{home}";
    o.fakeEnv = true;
    layout.setEnv(ref o, "LOCALAPPDATA", local);
    layout.setEnv(ref o, "USERPROFILE", "C:\\Users\\u");
    layout.setEnv(ref o, "SystemRoot", "C:\\Windows");
    layout.setEnv(ref o, "ProgramFiles", "{local}/pf");
    o.useMemReg = true;
    o.source = "{src}";
    o.version = "0.1.1";
    o.capture = true;
    if variant == "other" {
        winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi", "", "Other.bi", false);
        winreg.memSetString(ref o.memReg, "Software\\Classes\\.bi\\OpenWithProgids", "Editor.bi", "", false);
    } else if variant == "root" {
        o.registryRoot = "\\Software\\T\\";
    } else if variant == "system" {
        o.system = true;
    } else if variant == "prefix" {
        o.prefix = "{local}/pfx";
    }
    winreg.memSetString(ref o.memReg, "Environment", "Path", "C:\\Windows;%USERPROFILE%\\go\\bin;;", true);
    var k = 0;
    while k < 2 {
        let e = install.install(ref o);
        if e != "" { print("error: {e}"); }
        winDump(ref o);
        k += 1;
    }
    let e = install.uninstall(ref o);
    if e != "" { print("error: {e}"); }
    winDump(ref o);
}

fn winDump(ref layout.Options o) {
    printRaw(o.out);
    o.out = "";
    var ks = List<str>();
    var ns = List<str>();
    let pairs = "Environment|Path;Software\\T\\Environment|Path;SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment|Path;Software\\Classes\\.bi|;Software\\Classes\\.bi|Content Type;Software\\Classes\\.bi|PerceivedType;Software\\Classes\\.bi\\OpenWithProgids|Bismuth.Source;Software\\Classes\\.bi\\OpenWithProgids|Editor.bi;Software\\Classes\\Bismuth.Source|;Software\\Classes\\Bismuth.Source\\DefaultIcon|;Software\\Classes\\Bismuth.Source\\shell|;Software\\Classes\\Bismuth.Source\\shell\\open\\command|;Software\\Classes\\Bismuth.Source\\shell\\edit\\command|;Software\\Classes\\Bismuth.Source\\shell\\run|MUIVerb;Software\\Classes\\Bismuth.Source\\shell\\run\\command|;Software\\T\\Classes\\.bi|";
    for pr in pairs.split(";") {
        let kv = pr.split("|");
        var v = "";
        var x = false;
        if winreg.memGetString(o.memReg, kv[0], kv[1], ref v, ref x) == "" {
            print("  {kv[0]}\\{kv[1]} = {upgrade.quote(v)} {x}");
        }
    }
    print("  keys [{winreg.memKeys(o.memReg, "Software").join(" ")}] [{winreg.memKeys(o.memReg, "Environment").join(" ")}]");
}

fn run(view str name, int bad) : int {
    if bad == 0 {
        print("ok   {name}");
    } else {
        print("FAIL {name}");
    }
    bad
}

fn main() {
    let args = os.args();
    if args.len() < 2 {
        eprint("usage: insttest install|uninstall|upgrade|version|test ...");
        os.exit(2);
    }
    let cmd = args[1];
    var rest = List<str>();
    var i = 2;
    while i < args.len() {
        ref rest.push(args[i]);
        i += 1;
    }
    if cmd == "version" {
        print("bic {version.VERSION}");
        bicinstall.printInstalled(version.VERSION);
        os.exit(0);
    }
    if cmd == "fetch" {
        var err = "";
        let b = upgrade.fetchBytes(rest[0], ref err);
        if err != "" {
            eprint("fetch: {err}");
            os.exit(1);
        }
        print("{b.len()} bytes: {b.sub(0, 200)}");
        os.exit(0);
    }
    if cmd == "winscn" {
        winScenario(rest[0], rest[1], rest[2], rest[3]);
        os.exit(0);
    }
    if cmd == "unpack" {
        var err = "";
        if rest[0].endsWith(".zip") {
            err = upgrade.unzip(rest[0], rest[1]);
        } else {
            err = upgrade.untar(rest[0], rest[1]);
        }
        if err != "" {
            eprint("unpack: {err}");
            os.exit(1);
        }
        os.exit(0);
    }
    if cmd != "test" { os.exit(bicinstall.installMain(cmd, rest)); }
    var bad = 0;
    bad += run("UnixInstallReinstallUninstall", testUnixInstallReinstallUninstall());
    bad += run("UnixAlreadyOnPath", testUnixAlreadyOnPath());
    bad += run("UnixFishAndPrefix", testUnixFishAndPrefix());
    bad += run("PlaceFileMovesRunningAside", testPlaceFileMovesRunningAside());
    bad += run("WindowsInstallReinstallUninstall", testWindowsInstallReinstallUninstall());
    bad += run("WindowsKeepsOtherDefault", testWindowsKeepsOtherDefault());
    bad += run("WindowsRegistryRoot", testWindowsRegistryRoot());
    bad += run("CompareVersions", testCompareVersions());
    bad += run("SafeJoin", testSafeJoin());
    // insttest test GOOD_URL BAD_URL MIRROR_DIR MARKER
    if rest.len() >= 4 {
        bad += run("Upgrade", testUpgrade(rest[0], rest[3]));
        bad += run("UpgradeRejectsBadChecksum", testUpgradeRejectsBadChecksum(rest[1], rest[3]));
        bad += run("UpgradeFromFileMirror", testUpgradeFromFileMirror(rest[2], rest[3]));
    }
    os.exit(bad == 0 ? 0 : 1);
}
