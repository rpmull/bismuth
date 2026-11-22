// main.bi: read the flags, load the file, pick the reports, set the exit
// status. The only file here that touches the file system or the process.
//
//   bic run main.bi crate.obj
//   bic run main.bi crate.obj --tree
//   bic run main.bi crate.obj --process --json
//   bic build main.bi -o inspect && ./inspect --strict assets/*.fbx

import std.cli;
import std.os;
import std.io.fs;
import std.gfx.model;
import summary;
import checks;
import report;

fn app() : cli.Command {
    var c = cli.Command.new("inspect", "Summarizes and checks 3D model files (FBX, OBJ, STL).");
    ref c.restArgs("files", help: "models to inspect", required: true);
    ref c.boolFlag("tree", short: 't', help: "also print the node hierarchy");
    ref c.boolFlag("process", short: 'p', help: "triangulate and make normals first, as an engine would");
    ref c.boolFlag("json", help: "print JSON instead of text");
    ref c.boolFlag("strict", help: "exit with 1 when a check finds a problem");
    c
}

fn main() {
    let m = app().parseOs();
    var problems = 0;
    for file in m.list("files") {
        var opts = model.Options {};
        if m.bool("process") { opts.steps = model.Steps.realtimeQuality(); }
        let scene = match model.load(file, opts) {
            Ok(s) => s,
            Err(e) => {
                eprint("{file}: {e.message()}");
                problems += 1;
                continue;
            },
        };

        // textures are named relative to the model's folder
        let dir = fs.parentOf(file);
        let found = checks.check(scene, p => fs.exists(dir.isEmpty() ? p : fs.joinPath(dir, p)));
        problems += found.countWhere(f => checks.severity(f) == checks.Severity.Problem);

        let s = summary.summarize(file, scene);
        if m.bool("json") {
            print(report.jsonText(s, found));
            continue;
        }
        printRaw(report.text(s));
        if m.bool("tree") {
            print("\n  tree");
            printRaw(report.tree(scene));
        }
        print("\n  findings");
        printRaw(report.findings(found));
    }
    if m.bool("strict") && problems > 0 { os.exit(1); }
}
