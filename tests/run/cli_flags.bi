// std.cli: declared flags of every kind, short and long forms, bundles,
// --, positionals, subcommands, generated help and errors with
// suggestions. Arguments are given explicitly, never read from the
// process.
import std.cli;

fn tool() : cli.Command {
    var c = cli.Command.new("tool", "Copies files, carefully.");
    ref c.boolFlag("verbose", short: 'v', help: "print each file");
    ref c.boolFlag("all", short: 'a', help: "include hidden files");
    ref c.boolFlag("force", short: 'f');
    ref c.intFlag("jobs", short: 'j', help: "copies at once", def: 4);
    ref c.floatFlag("ratio", help: "compression ratio", def: 0.5);
    ref c.strFlag("mode", short: 'm', help: "copy mode", def: "fast", valueName: "MODE");
    ref c.strFlag("to", help: "destination directory", required: true, valueName: "DIR");
    ref c.listFlag("exclude", short: 'x', help: "skip files matching", valueName: "GLOB");
    ref c.intFlag("offset", help: "start at this byte", valueName: "BYTES");
    ref c.arg("source", help: "file to copy");
    ref c.restArgs("more", help: "more files to copy");
    c
}

fn args(str line) : List<str> {
    var out = List<str>();
    if line.isEmpty() { return out; }
    for w in line.split(" ") { ref out.push(w.replace("_", " ")); }
    out
}

fn run(view cli.Command c, str line) {
    match c.parse(args(line)) {
        Ok(m) => {
            print("[{line}] verbose={m.bool("verbose")} all={m.bool("all")} force={m.bool("force")} jobs={m.int("jobs")} ratio%={int(m.float("ratio") * 100.0)} mode={m.str("mode")} to={m.str("to")} exclude={m.list("exclude")} offset={m.int("offset")} source={m.str("source")} more={m.list("more")} set(jobs)={m.isSet("jobs")} set(more)={m.isSet("more")}");
        },
        Err(e) => {
            print("[{line}] {e.kind}: {e}");
            if !e.suggestion.isEmpty() { print("  suggestion {e.suggestion}"); }
            if !e.isHelp() { print("  {e.usage}"); }
        },
    }
}

fn git() : cli.Command {
    var g = cli.Command.new("git", "A version control system.");
    ref g.boolFlag("quiet", short: 'q', help: "say less");
    ref g.strFlag("dir", short: 'C', help: "run as if started in DIR", valueName: "DIR");
    var commit = cli.Command.new("commit", "Record changes.");
    ref commit.strFlag("message", short: 'm', help: "the message", required: true, valueName: "MSG");
    ref commit.boolFlag("amend", help: "replace the last commit");
    ref commit.restArgs("paths", help: "files to commit");
    var remote = cli.Command.new("remote", "Manage remotes.");
    var add = cli.Command.new("add", "Add a remote.");
    ref add.arg("name");
    ref add.arg("url");
    ref add.boolFlag("fetch", short: 'f', help: "fetch after adding");
    ref remote.command(add);
    var rm = cli.Command.new("remove", "Remove a remote.");
    ref rm.arg("name");
    ref remote.command(rm);
    ref g.command(commit);
    ref g.command(remote);
    ref g.command(cli.Command.new("status", "Show the working tree status."));
    g
}

fn runGit(view cli.Command g, str line) {
    match g.parse(args(line)) {
        Ok(m) => {
            var desc = "quiet={m.bool("quiet")} dir={m.str("dir")} command={m.command}";
            let sub = m.sub();
            if sub != null {
                if m.command == "commit" {
                    desc = "{desc} message={sub.str("message")} amend={sub.bool("amend")} paths={sub.list("paths")}";
                } else if m.command == "remote" {
                    let inner = sub.sub();
                    if inner != null {
                        if sub.command == "add" {
                            desc = "{desc} remote {sub.command} {inner.str("name")} {inner.str("url")} fetch={inner.bool("fetch")}";
                        } else {
                            desc = "{desc} remote {sub.command} {inner.str("name")}";
                        }
                    }
                }
            }
            print("[{line}] {desc}");
        },
        Err(e) => {
            if e.isHelp() {
                print("[{line}] help for {e.command}:");
                printRaw(e.message);
            } else {
                print("[{line}] {e.kind}: {e} | {e.usage}");
            }
        },
    }
}

fn main() {
    let c = tool();
    // long forms, both value spellings, defaults
    run(c, "--to out a.txt");
    run(c, "--to=out --jobs=8 --ratio 0.25 --mode=safe --exclude *.o --exclude=*.tmp a.txt b.txt c.txt");
    run(c, "--to out --verbose=false --all=yes a.txt");
    // short forms: bundles of bools, a value glued on, after =, or next
    run(c, "-vaf --to out a.txt");
    run(c, "-vj8 --to out a.txt");
    run(c, "-j 2 -m=slow -xA -x B --to out a.txt");
    run(c, "-vx *.bak --to out a.txt");
    // -- ends the flags; - alone and negative numbers are values
    run(c, "--to out -- -v --jobs a.txt");
    run(c, "--to out - --offset -5");
    run(c, "--to out a.txt -3");
    run(c, "--to with_space a_b.txt");
    // errors
    run(c, "--to out --verbos a.txt");
    run(c, "--to out --exlude x a.txt");
    run(c, "--to out --jbos 3 a.txt");
    run(c, "--to out --zzz a.txt");
    run(c, "--to out -verbose a.txt");
    run(c, "--to out -vq a.txt");
    run(c, "--to out a.txt --jobs");
    run(c, "--to out -j");
    run(c, "--to out --jobs many a.txt");
    run(c, "--to out --ratio fast a.txt");
    run(c, "--to out --force=maybe a.txt");
    run(c, "a.txt");
    run(c, "--to out");
    run(c, "");
    // help
    run(c, "--to out --help");
    print(c.help());
    print(c.usage());

    let g = git();
    runGit(g, "status");
    runGit(g, "-q -C /src commit -m fix --amend a.bi b.bi");
    runGit(g, "commit --message=wip");
    runGit(g, "remote add origin https://example.com/r.git");
    runGit(g, "remote add -f origin https://example.com/r.git");
    runGit(g, "remote remove origin");
    runGit(g, "comit -m x");
    runGit(g, "remote ad x y");
    runGit(g, "frobnicate");
    runGit(g, "commit");
    runGit(g, "commit -m x --amned");
    runGit(g, "remote");
    runGit(g, "remote add origin");
    runGit(g, "status extra");
    runGit(g, "-h");
    runGit(g, "remote --help");
    runGit(g, "remote add -h");

    // a program's own help flag replaces the built-in one
    var h = cli.Command.new("hosts");
    ref h.boolFlag("human", short: 'h', help: "sizes for humans");
    ref h.restArgs("names");
    match h.parse(args("-h a b")) {
        Ok(m) => print("human={m.bool("human")} names={m.list("names")}"),
        Err(e) => print("?? {e}"),
    }
    print(h.help());
}
