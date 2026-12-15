// tool_profile: cmd/bic/profile_test.go — gcc-style -O flags and the
// build profiles (drvlib.parseFlags and drvlib.pickProfile).

import tests.t;
import drvlib;

fn register(ref t.Suite s) {
    ref s.add("TestGccArgs");
    ref s.add("TestProfiles");
    ref s.add("TestFlagsAfterFile");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestGccArgs" { TestGccArgs(ref tt); return true; }
    if name == "TestProfiles" { TestProfiles(ref tt); return true; }
    if name == "TestFlagsAfterFile" { TestFlagsAfterFile(ref tt); return true; }
    false
}

fn q(view List<str> xs) : str {
    var parts = List<str>();
    for x in xs { ref parts.push("\"{x}\""); }
    "[{parts.join(" ")}]"
}

// flagsKey is what a parse says about the flags gccArgs is about: the
// output, the level, the target and architecture, -g and --debug, and the
// arguments left after the flags.
fn flagsKey(view drvlib.Flags f) : str {
    "o={f.out} oSet={f.oSet} O={f.oLevel} s={f.oSize} target={f.target} arch={f.arch} g={f.g} debug={f.debug} args={q(f.args)}"
}

fn ss(view str a) : List<str> {
    var out = List<str>();
    for x in a.split(" ") {
        if x != "" { ref out.push(x); }
    }
    out
}

// Bismuth's driver has no gccArgs pass: parseFlags reads gcc's attached
// -O3 and -Os itself. Each case's input must parse as its gccArgs
// rewriting does.
fn TestGccArgs(ref t.T tt) {
    let cases = [
        ["-O3 f.bi", "-O=3 f.bi"],
        ["-Os -g f.bi", "-O=s -g f.bi"],
        ["-O 2 f.bi", "-O 2 f.bi"],
        ["-o out -O0 f.bi", "-o out -O=0 f.bi"],
        ["--target windows -Og f.bi", "--target windows -O=g f.bi"],
        // a value flag added later (--arch) is known from the flag set
        ["--arch arm64 -Os f.bi", "--arch arm64 -O=s f.bi"],
        ["--arch=arm64 -O3 f.bi", "--arch=arm64 -O=3 f.bi"],
        ["--debug -g -Os f.bi", "--debug -g -O=s f.bi"],
        // a program's own arguments after the file stay as they are
        ["f.bi -O3", "f.bi -O3"],
    ];
    for c in cases {
        var e1 = "";
        var e2 = "";
        let got = drvlib.parseFlags(ss(c[0]), ref e1);
        let want = drvlib.parseFlags(ss(c[1]), ref e2);
        if e1 != "" || e2 != "" {
            ref tt.errorf("parseFlags({q(ss(c[0]))}): {e1}{e2}");
            continue;
        }
        if flagsKey(got) != flagsKey(want) {
            ref tt.errorf("parseFlags({q(ss(c[0]))}) = {flagsKey(got)}, want {flagsKey(want)}");
        }
    }
    // the program's arguments are passed on untouched
    var e = "";
    let f = drvlib.parseFlags(ss("f.bi -O3"), ref e);
    if q(f.args) != q(ss("f.bi -O3")) || f.oSet {
        ref tt.errorf("f.bi -O3: args {q(f.args)}, -O set {f.oSet}");
    }
}

// parseProfile parses the flags, then picks the profile; "" for no error.
fn parseProfile(view List<str> args, ref str err) : drvlib.Profile {
    err = "";
    let fl = drvlib.parseFlags(args, ref err);
    if err != "" { return drvlib.profileNamed("default"); }
    drvlib.pickProfile(fl, ref err)
}

fn TestProfiles(ref t.T tt) {
    let args = ["", "--release", "--debug", "-O0", "-Og", "-O 1", "-O=3 -g", "-Os", "--release --unchecked", "--release -O3", "--debug -O2", "-O3 -O0"];
    let want = ["-O2", "-O2", "-Og -g", "-O0", "-Og", "-O1", "-O3 -g", "-Os", "-O2 --unchecked", "-O3", "-O2 -g", "-O0"];
    // --debug -O2: the level overrides the profile's; -O3 -O0: the last -O
    // wins, as in gcc
    let fp = [false, false, true, true, true, false, true, false, false, false, true, true];
    var i = 0;
    while i < 12 {
        var a = ss(args[i]);
        ref a.push("f.bi");
        var err = "";
        let p = parseProfile(a, ref err);
        if err != "" {
            ref tt.errorf("{q(ss(args[i]))}: {err}");
        } else if drvlib.profileStr(p) != want[i] || drvlib.framePointers(p) != fp[i] {
            ref tt.errorf("{q(ss(args[i]))}: got {drvlib.profileStr(p)} (frame pointers {drvlib.framePointers(p)}), want {want[i]} ({fp[i]})");
        }
        i += 1;
    }
    for bad in ["--debug --release", "-O4", "-O fast"] {
        var a = ss(bad);
        ref a.push("f.bi");
        var err = "";
        parseProfile(a, ref err);
        if err == "" { ref tt.errorf("{q(ss(bad))}: no error"); }
    }
}

// bic check file.bi --target windows reads the flags after the file
// (parseFlagsAnywhere, for every command but run); they used to be left
// as arguments, so a cross-target check checked the host (#88).
fn TestFlagsAfterFile(ref t.T tt) {
    let cases = [
        ["f.bi --target windows", "--target windows f.bi"],
        ["f.bi -O3 --arch=arm64", "-O3 --arch=arm64 f.bi"],
        ["-o out f.bi -g", "-o out -g f.bi"],
        ["--debug f.bi", "--debug f.bi"],
    ];
    for c in cases {
        var e1 = "";
        var e2 = "";
        let got = drvlib.parseFlagsAnywhere(ss(c[0]), ref e1);
        let want = drvlib.parseFlags(ss(c[1]), ref e2);
        if e1 != "" || e2 != "" {
            ref tt.errorf("parseFlagsAnywhere({q(ss(c[0]))}): {e1}{e2}");
            continue;
        }
        if flagsKey(got) != flagsKey(want) {
            ref tt.errorf("parseFlagsAnywhere({q(ss(c[0]))}) = {flagsKey(got)}, want {flagsKey(want)}");
        }
    }
    // after "--" everything is an argument
    var e = "";
    let f = drvlib.parseFlagsAnywhere(ss("-g f.bi -- -O3"), ref e);
    if e != "" || q(f.args) != q(ss("f.bi -O3")) || f.oSet || !f.g {
        ref tt.errorf("-g f.bi -- -O3: {e} args {q(f.args)}, -O set {f.oSet}, -g {f.g}");
    }
    drvlib.parseFlagsAnywhere(ss("f.bi --bogus"), ref e);
    if e == "" { ref tt.errorf("f.bi --bogus: no error"); }
}
