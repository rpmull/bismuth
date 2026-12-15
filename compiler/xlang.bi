// xlang: `bic transpile` front door. Picks the source language from --lang or
// from the input (go.mod or .go files: Go; Cargo.toml or .rs: Rust; otherwise
// C++) and hands the arguments to that transpiler. `bic cpp2bi`, `bic go2bi`
// and `bic rs2bi` name one directly. (Bismuth to WebAssembly is a build
// target, `bic build --target web`, not a transpiler.)

import std.io.fs;
import mcpp.transpile as cpp;
import mgo.transpile as gotr;
import mrust.transpile as rstr;
import mc.transpile as ctr;

// langOfCommand maps a bic subcommand to the language it transpiles, or "".
fn langOfCommand(view str cmd) : str {
    match cmd {
        "cpp2bi" => "cpp",
        "c2bi" => "c",
        "go2bi" => "go",
        "rs2bi" | "rust2bi" => "rust",
        "transpile" => "auto",
        _ => "",
    }
}

fn normLang(view str l) : str {
    match l.toLower() {
        "c" => "c",
        "c++" | "cpp" | "cxx" => "cpp",
        "go" | "golang" => "go",
        "rust" | "rs" => "rust",
        _ => "",
    }
}

fn langOfPath(view str p) : str {
    let l = p.toLower();
    if l.endsWith(".go") || l.endsWith("go.mod") { return "go"; }
    if l.endsWith(".rs") || l.endsWith("cargo.toml") { return "rust"; }
    if l.endsWith(".cpp") || l.endsWith(".cc") || l.endsWith(".cxx") || l.endsWith(".hpp") || l.endsWith(".h") { return "cpp"; }
    ""
}

// detect guesses the language of a file or project directory.
fn detect(view str path) : str {
    let byName = langOfPath(path);
    if byName != "" { return byName; }
    if fs.exists("{path}/go.mod") { return "go"; }
    if fs.exists("{path}/Cargo.toml") { return "rust"; }
    let entries = fs.listDir(path);
    if entries.isOk() {
        var goN = 0;
        var rsN = 0;
        for e in entries.or(List<str>()) {
            let l = langOfPath(e);
            if l == "go" { goN += 1; }
            if l == "rust" { rsN += 1; }
        }
        if goN > 0 && goN >= rsN { return "go"; }
        if rsN > 0 { return "rust"; }
        if fs.exists("{path}/src/main.rs") || fs.exists("{path}/src/lib.rs") { return "rust"; }
    }
    "cpp"
}

fn run(view str lang, view List<str> argv) : int {
    match lang {
        "go" => gotr.goMain(argv),
        "rust" => rstr.rustMain(argv),
        "c" => ctr.cMain(argv),
        _ => cpp.transpileMain(argv),
    }
}

// transpileMain runs `bic <cmd> argv...` for one of the transpile commands.
fn transpileMain(view str cmd, view List<str> argv) : int {
    var lang = langOfCommand(cmd);
    var rest = List<str>();
    var target = "";
    var i = 0;
    while i < argv.len() {
        let a = argv[i];
        if (a == "--lang" || a == "--from") && i + 1 < argv.len() {
            i += 1;
            let n = normLang(argv[i]);
            if n == "" {
                eprint("bic {cmd}: unknown source language {argv[i]} (c, cpp, go, rust)");
                return 2;
            }
            lang = n;
        } else {
            if a == "--file" && i + 1 < argv.len() { target = argv[i + 1]; }
            if !a.startsWith("-") && target == "" && (i == 0 || !takesValue(argv[i - 1])) { target = a; }
            ref rest.push(a);
        }
        i += 1;
    }
    if lang == "auto" {
        let helpOnly = rest.len() == 1 && (rest[0] == "-h" || rest[0] == "--help");
        if helpOnly {
            printRaw(USAGE);
            return 0;
        }
        lang = detect(target == "" ? "." : target);
    }
    run(lang, rest)
}

fn takesValue(view str flag) : bool {
    match flag {
        "-o" | "--out" | "--pkg" | "--strip-prefix" | "--exclude" | "--file" | "--report" | "--max-fix-passes" | "--module" | "--entry" | "--imports" => true,
        _ => false,
    }
}

const USAGE = "bic transpile — transpile C, C++, Go or Rust to optimized Bismuth

usage:
  bic transpile [--lang c|cpp|go|rust] [flags] [dir|file]

The source language is taken from --lang (C only by --lang c), else from the input: go.mod or
.go files are Go, Cargo.toml or .rs files Rust, anything else C++. Each
language also has its own command:

  bic c2bi     C files, kept exact        (bic c2bi --help)
  bic cpp2bi   C++ project or file        (bic cpp2bi --help)
  bic go2bi    Go module, package or file (bic go2bi --help)
  bic rs2bi    Rust crate or file         (bic rs2bi --help)

The Bismuth it writes builds for every bic target, the web included
(bic build --target web: WebAssembly with a JS loader and HTML page).
";
