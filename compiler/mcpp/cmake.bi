// mcpp.cmake: parses CMakeLists.txt (via mbimake.lists) and generates
// BiMakeLists.txt + all.bi for the transpiled Bismuth project.

import std.io.fs;
import mbimake.lists;
import mcpp.project;
import mcpp.typemap;

struct CMakeTarget {
    str name = "";
    bool isExe = false;
    List<str> sources = List<str>();
}

struct CMakeInfo {
    str projectName = "";
    str version = "0.1.0";
    List<CMakeTarget> targets = List<CMakeTarget>();
    List<str> options = List<str>();
    List<str> testLines = List<str>();
}

fn expandCmakeVars(view str raw, view Map<str, List<str>> vars) : List<str> {
    var s = "{raw}";
    // Expand simple `${VAR}` occurrences
    loop {
        let start = s.find("$\{");
        if start == null { break; }
        let end = s.find("\}", start + 2);
        if end == null { break; }
        let vname = s.sub(start + 2, end);
        let valOpt = vars.get(vname);
        let repl = valOpt != null ? valOpt.join(";") : "";
        s = "{s.sub(0, start)}{repl}{s.sub(end + 1, s.len())}";
    }
    var out = List<str>();
    for part in s.split(";") {
        let t = part.trim();
        if t != "" { ref out.push(t); }
    }
    out
}

fn parseCMakeFile(view str rootDir) : CMakeInfo {
    var info = CMakeInfo {
        projectName: typemap.toModuleName(project.baseName(rootDir)),
    };
    let cmPath = "{project.normSlash(rootDir)}/CMakeLists.txt";
    let srcRes = fs.readText(cmPath);
    if srcRes.isErr() { return info; }

    var diags = List<lists.Diag>();
    let cmds = lists.parse(srcRes.or(""), "CMakeLists.txt", ref diags);
    var vars = Map<str, List<str>>();

    for cmd in cmds {
        if cmd.name == "project" && cmd.args.len() >= 1 {
            info.projectName = typemap.toModuleName(cmd.args[0].text);
            var i = 1;
            while i + 1 < cmd.args.len() {
                if cmd.args[i].text.toUpper() == "VERSION" {
                    let v = expandCmakeVars(cmd.args[i + 1].text, vars);
                    if v.len() > 0 && !v[0].contains("$") { info.version = v[0]; }
                }
                i += 1;
            }
        } else if cmd.name == "set" && cmd.args.len() >= 1 {
            let vname = cmd.args[0].text;
            var vals = List<str>();
            var i = 1;
            while i < cmd.args.len() {
                let a = cmd.args[i].text;
                if a == "CACHE" || a == "PARENT_SCOPE" { break; }
                for x in expandCmakeVars(a, vars) { ref vals.push(x); }
                i += 1;
            }
            ref vars.set(vname, vals);
        } else if cmd.name == "list" && cmd.args.len() >= 3 && cmd.args[0].text.toUpper() == "APPEND" {
            let vname = cmd.args[1].text;
            var cur = (vars.get(vname) ?? List<str>()).clone();
            var i = 2;
            while i < cmd.args.len() {
                for x in expandCmakeVars(cmd.args[i].text, vars) { ref cur.push(x); }
                i += 1;
            }
            ref vars.set(vname, cur);
        } else if cmd.name == "add_executable" && cmd.args.len() >= 2 {
            var srcs = List<str>();
            var i = 1;
            while i < cmd.args.len() {
                let a = cmd.args[i].text;
                if a != "WIN32" && a != "MACOSX_BUNDLE" && a != "EXCLUDE_FROM_ALL" {
                    for x in expandCmakeVars(a, vars) { ref srcs.push(x); }
                }
                i += 1;
            }
            ref info.targets.push(CMakeTarget { name: cmd.args[0].text, isExe: true, sources: srcs });
        } else if cmd.name == "add_library" && cmd.args.len() >= 2 {
            var srcs = List<str>();
            var i = 1;
            while i < cmd.args.len() {
                let a = cmd.args[i].text;
                if a != "STATIC" && a != "SHARED" && a != "MODULE" && a != "OBJECT" && a != "INTERFACE" {
                    for x in expandCmakeVars(a, vars) { ref srcs.push(x); }
                }
                i += 1;
            }
            ref info.targets.push(CMakeTarget { name: cmd.args[0].text, isExe: false, sources: srcs });
        } else if cmd.name == "option" && cmd.args.len() >= 2 {
            let oname = cmd.args[0].text;
            let desc = cmd.args[1].text;
            let defVal = cmd.args.len() >= 3 ? cmd.args[2].text : "OFF";
            ref info.options.push("option({oname} \"{desc}\" {defVal})");
        }
    }
    info
}

fn generateAllBi(view project.ProjectModel pm) : str {
    var b = StrBuf.new();
    ref b.write("// all: imports every library module in the transpiled project so\n");
    ref b.write("// bimake and `bic check` verify the full library surface together.\n\n");
    var mods = List<str>();
    for m in pm.modules {
        if !m.isEntry { ref mods.push(m.modPath); }
    }
    ref mods.sort();
    for mp in mods {
        ref b.write("import {mp};\n");
    }
    b.str()
}

fn generateBiMakeLists(view project.ProjectModel pm, view CMakeInfo cm, bool hasAllBi) : str {
    var b = StrBuf.new();
    ref b.write("# Generated by `bic transpile` from {project.baseName(pm.rootDir)}\n");
    ref b.write("bimake_minimum_required(VERSION 1.0)\n");
    let projName = cm.projectName != "" ? cm.projectName : "app";
    ref b.write("project({projName} VERSION {cm.version})\n\n");

    for optLine in cm.options {
        ref b.write("{optLine}\n");
    }
    if cm.options.len() > 0 { ref b.write("\n"); }

    var libName = "";
    for t in cm.targets {
        if !t.isExe && libName == "" { libName = typemap.toModuleName(t.name); }
    }
    if libName == "" && hasAllBi { libName = "{projName}_lib"; }

    if hasAllBi && libName != "" {
        ref b.write("add_library({libName} STATIC all.bi)\n\n");
    }

    var exeCount = 0;
    for m in pm.modules {
        if m.isEntry {
            let exeName = typemap.toModuleName(project.stripExt(m.relOutPath));
            ref b.write("add_executable({exeName} {m.relOutPath})\n");
            if hasAllBi && libName != "" {
                ref b.write("target_link_libraries({exeName} PRIVATE {libName})\n");
            }
            exeCount += 1;
        }
    }

    if exeCount == 0 && !hasAllBi && pm.modules.len() > 0 {
        ref b.write("add_library({projName} STATIC {pm.modules[0].relOutPath})\n");
    }

    b.str()
}
