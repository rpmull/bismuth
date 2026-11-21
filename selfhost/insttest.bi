// insttest: drives the install port (minstall/) for testing against Go.
//
//   insttest install|uninstall|upgrade ARGS...   bicinstall.installMain
//   insttest version                             "bic VERSION" and printInstalled
//   insttest fetch URL                           upgrade.fetchBytes
//   insttest winscn LOCAL HOME SRC VARIANT       Windows install/uninstall on the in-memory registry
//   insttest unpack ARCHIVE DIR                  upgrade.untar (.tar.gz) or unzip (.zip)
//
// install/install_test.go's scenarios are unit tests: tests/tool_install.bi.

import minstall.bicinstall;
import minstall.install;
import minstall.upgrade;
import minstall.layout;
import minstall.winreg;
import version;
import std.os;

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

fn main() {
    let args = os.args();
    if args.len() < 2 {
        eprint("usage: insttest install|uninstall|upgrade|version|fetch|winscn|unpack ...");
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
    os.exit(bicinstall.installMain(cmd, rest));
}
