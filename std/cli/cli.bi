// cli: command-line flags, positional arguments and subcommands.
//
// A Command declares what it takes; parse reads a list of arguments into
// Matches, or a CliError that says what was wrong (with a suggestion for a
// misspelled flag or command) or that --help was asked for. parse takes
// the arguments explicitly, so it is the same in tests as in a program;
// parseOs reads the process's own and exits on errors and --help.

import std.os;

enum FlagKind { Bool, Int, Float, Str, List }

enum Value {
    BoolValue(bool v),
    IntValue(int v),
    FloatValue(f64 v),
    StrValue(str v),
    ListValue(List<str> v),
}

struct Flag {
    str name;            // the long form, without --
    str short;           // one ASCII character, without -, or ""
    FlagKind kind;
    str help;
    str valueName;       // shown in help: --count <N>
    Value def;
    bool showDefault;
    bool required;
}

struct Arg {
    str name;
    str help;
    bool required;
    bool many;           // takes every remaining positional argument
}

// Command is a program, or one of its subcommands, and what it accepts.
struct Command {
    str name;
    str about;
    priv List<Flag> flags;
    priv List<Arg> args;
    priv List<Command> subs;
}

enum ErrorKind {
    Help,             // --help or -h: message is the help text
    UnknownFlag,
    MissingValue,     // a flag that takes a value came last
    BadValue,         // a value that isn't an int, a number or a bool
    MissingFlag,      // a required flag wasn't given
    MissingArg,       // a required positional argument wasn't given
    UnexpectedArg,    // more positional arguments than declared
    UnknownCommand,
    MissingCommand,
}

// CliError is why parsing stopped. message is one line (the help text for
// Help); suggestion is the closest known name for an unknown flag or
// command ("" if none is close); usage is the usage line of the command
// the error is about.
struct CliError {
    ErrorKind kind;
    str message;
    str suggestion = "";
    str usage = "";
    str command = "";   // the command's full name, as "git remote add"

    fn isHelp(view self) : bool { self.kind == ErrorKind.Help }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.message); }
}

// Matches holds what parse read: every declared flag and positional
// argument (with its default when not given), and the subcommand chosen.
// Reading a name that wasn't declared, or as another kind, panics: that is
// a bug in the program, whatever its input was.
struct Matches {
    str command = "";            // the subcommand chosen, or ""
    priv Map<str, Value> values;
    priv Map<str, bool> given;
    priv List<Matches> chosen;
}

impl Matches {
    priv fn value(view self, view str name) : Value {
        let v = self.values.get(name);
        if v == null { panic("cli: no flag or argument named {name} was declared"); }
        v
    }

    fn bool(view self, str name) : bool {
        match self.value(name) {
            BoolValue(v) => v,
            _ => panic("cli: {name} is not a bool flag"),
        }
    }

    fn int(view self, str name) : int {
        match self.value(name) {
            IntValue(v) => v,
            _ => panic("cli: {name} is not an int flag"),
        }
    }

    fn float(view self, str name) : f64 {
        match self.value(name) {
            FloatValue(v) => v,
            _ => panic("cli: {name} is not a float flag"),
        }
    }

    // str is a string flag's value or a positional argument ("" if absent).
    fn str(view self, str name) : str {
        match self.value(name) {
            StrValue(v) => v,
            _ => panic("cli: {name} is not a string flag or argument"),
        }
    }

    // list is a repeated flag's values or a rest argument's, in order.
    fn list(view self, str name) : List<str> {
        match self.value(name) {
            ListValue(v) => v,
            _ => panic("cli: {name} is not a list flag or rest argument"),
        }
    }

    // isSet reports whether a flag or argument was on the command line.
    fn isSet(view self, str name) : bool { self.given.has(name) }

    // sub is what the chosen subcommand read, or null if there was none.
    fn sub(view self) : Matches? {
        if self.chosen.len() == 0 { return null; }
        self.chosen[0]
    }
}

impl Command {
    fn new(str name, str about = "") : Command {
        Command { name: name, about: about, flags: List<Flag>(), args: List<Arg>(), subs: List<Command>() }
    }

    priv fn add(ref self, view Flag f) {
        if f.name.isEmpty() || f.name.startsWith("-") { panic("cli: flag name \"{f.name}\" (write it without dashes)"); }
        if f.short.len() > 1 { panic("cli: short form of --{f.name} must be one character"); }
        for g in self.flags {
            if g.name == f.name || (!f.short.isEmpty() && g.short == f.short) { panic("cli: flag --{f.name} declared twice"); }
        }
        ref self.flags.push(f);
    }

    // boolFlag declares --name (and -c): false unless given. --name=false
    // and --name=true (also yes/no, on/off, 1/0) set it explicitly.
    fn boolFlag(ref self, str name, char? short = null, str help = "") {
        ref self.add(Flag {
            name: name, short: shortStr(short), kind: FlagKind.Bool, help: help, valueName: "",
            def: Value.BoolValue(false), showDefault: false, required: false,
        });
    }

    fn intFlag(ref self, str name, char? short = null, str help = "", int def = 0, bool required = false, str valueName = "N") {
        ref self.add(Flag {
            name: name, short: shortStr(short), kind: FlagKind.Int, help: help, valueName: valueName,
            def: Value.IntValue(def), showDefault: def != 0, required: required,
        });
    }

    fn floatFlag(ref self, str name, char? short = null, str help = "", f64 def = 0.0, bool required = false, str valueName = "X") {
        ref self.add(Flag {
            name: name, short: shortStr(short), kind: FlagKind.Float, help: help, valueName: valueName,
            def: Value.FloatValue(def), showDefault: def != 0.0, required: required,
        });
    }

    fn strFlag(ref self, str name, char? short = null, str help = "", str def = "", bool required = false, str valueName = "VALUE") {
        ref self.add(Flag {
            name: name, short: shortStr(short), kind: FlagKind.Str, help: help, valueName: valueName,
            def: Value.StrValue(def), showDefault: !def.isEmpty(), required: required,
        });
    }

    // listFlag may be given any number of times; its values keep their order.
    fn listFlag(ref self, str name, char? short = null, str help = "", bool required = false, str valueName = "VALUE") {
        ref self.add(Flag {
            name: name, short: shortStr(short), kind: FlagKind.List, help: help, valueName: valueName,
            def: Value.ListValue(List<str>()), showDefault: false, required: required,
        });
    }

    // arg declares the next positional argument, read with Matches.str.
    fn arg(ref self, str name, str help = "", bool required = true) {
        if self.args.len() > 0 && self.args[self.args.len() - 1].many { panic("cli: argument {name} after a rest argument"); }
        ref self.args.push(Arg { name: name, help: help, required: required, many: false });
    }

    // restArgs takes every remaining positional argument, read with Matches.list.
    fn restArgs(ref self, str name, str help = "", bool required = false) {
        if self.args.len() > 0 && self.args[self.args.len() - 1].many { panic("cli: two rest arguments"); }
        ref self.args.push(Arg { name: name, help: help, required: required, many: true });
    }

    // command adds a subcommand. A command with subcommands takes its first
    // positional argument as the subcommand's name, and the arguments after
    // that name belong to the subcommand.
    fn command(ref self, view Command sub) {
        if self.args.len() > 0 { panic("cli: {self.name} has positional arguments, so it can't have subcommands"); }
        ref self.subs.push(sub);
    }

    // parse reads args (without the program's name, so os.args() from index 1).
    fn parse(view self, view List<str> args) : Matches ! CliError { self.parseFrom(args, 0, self.name) }

    // parseOrExit is parse for a program's main: on --help it prints the
    // help and exits with 0; on an error it prints the error and the usage
    // to stderr and exits with 2.
    fn parseOrExit(view self, view List<str> args) : Matches {
        match self.parse(args) {
            Ok(m) => m,
            Err(e) => {
                if e.isHelp() {
                    printRaw(e.message);
                    os.exit(0);
                }
                eprint("error: {e.message}\n\n{e.usage}\nFor more, try '{e.command} --help'.");
                os.exit(2)
            },
        }
    }

    // parseOs is parseOrExit on the process's own arguments.
    fn parseOs(view self) : Matches {
        var all = os.args();
        var rest = List<str>.withCapacity(all.len());
        var i = 1;
        while i < all.len() {
            ref rest.push(all[i]);
            i += 1;
        }
        self.parseOrExit(rest)
    }

    // help is the --help text.
    fn help(view self) : str { self.helpText(self.name) }

    // usage is the one-line synopsis: Usage: tool [options] <file>.
    fn usage(view self) : str { self.usageLine(self.name) }

    priv fn findLong(view self, view str name) : int {
        var i = 0;
        while i < self.flags.len() {
            if self.flags[i].name == name { return i; }
            i += 1;
        }
        -1
    }

    priv fn findShort(view self, view str c) : int {
        var i = 0;
        while i < self.flags.len() {
            if self.flags[i].short == c { return i; }
            i += 1;
        }
        -1
    }

    priv fn fail(view self, str path, ErrorKind kind, str message, str suggestion = "") : CliError {
        CliError { kind: kind, message: message, suggestion: suggestion, usage: self.usageLine(path), command: path }
    }

    priv fn unknownFlag(view self, str path, str flag, view str name) : CliError {
        var names = List<str>();
        for f in self.flags { ref names.push(f.name); }
        if self.findLong("help") < 0 { ref names.push("help"); }
        let close = closest(name, names);
        if close.isEmpty() { return self.fail(path, ErrorKind.UnknownFlag, "unknown flag {flag}"); }
        self.fail(path, ErrorKind.UnknownFlag, "unknown flag {flag} (did you mean --{close}?)", "--{close}")
    }

    priv fn parseFrom(view self, view List<str> args, int start, str path) : Matches ! CliError {
        var m = Matches { values: Map<str, Value>(), given: Map<str, bool>(), chosen: List<Matches>() };
        for f in self.flags { ref m.values.set(f.name, f.def); }
        for a in self.args { ref m.values.set(a.name, a.many ? Value.ListValue(List<str>()) : Value.StrValue("")); }
        let digitShorts = self.hasDigitShort();
        let n = args.len();
        var pos = 0;
        var onlyPositional = false;
        var i = start;
        while i < n {
            let a = args[i];
            i += 1;
            if !onlyPositional && a == "--" {
                onlyPositional = true;
                continue;
            }
            if !onlyPositional && a.len() > 2 && a.startsWith("--") {
                let body = a.sub(2, a.len());
                let eq = body.find("=");
                let name = eq != null ? body.sub(0, eq) : body;
                let fi = self.findLong(name);
                if fi < 0 {
                    if name == "help" { return self.fail(path, ErrorKind.Help, self.helpText(path)); }
                    return self.unknownFlag(path, "--{name}", name);
                }
                let f = self.flags[fi];
                if f.kind == FlagKind.Bool {
                    var on = true;
                    if eq != null {
                        let v = body.sub(eq + 1, body.len());
                        let b = parseBool(v);
                        if b == null { return self.fail(path, ErrorKind.BadValue, "--{name}: \"{v}\" is not true or false"); }
                        on = b;
                    }
                    ref m.values.set(f.name, Value.BoolValue(on));
                    ref m.given.set(f.name, true);
                    continue;
                }
                var v = "";
                if eq != null {
                    v = body.sub(eq + 1, body.len());
                } else {
                    if i >= n { return self.fail(path, ErrorKind.MissingValue, "--{name} needs a value <{f.valueName}>"); }
                    v = args[i];
                    i += 1;
                }
                match setValue(ref m, f, "--{name}", v) {
                    Ok(x) => {},
                    Err(e) => { return self.fail(path, ErrorKind.BadValue, e); },
                }
                continue;
            }
            if !onlyPositional && a.len() > 1 && a.startsWith("-") && !(isNumber(a) && !digitShorts) {
                // one or more short flags: -v, -vx, -n5, -n 5, -vn5
                var j = 1;
                while j < a.len() {
                    let c = a.sub(j, j + 1);
                    let fi = self.findShort(c);
                    if fi < 0 {
                        if c == "h" && self.findLong("help") < 0 { return self.fail(path, ErrorKind.Help, self.helpText(path)); }
                        // -verbose for --verbose
                        let whole = a.sub(1, a.len());
                        if a.len() > 2 && (self.findLong(whole) >= 0 || whole == "help") {
                            return self.fail(path, ErrorKind.UnknownFlag, "unknown flag -{c} in {a} (did you mean --{whole}?)", "--{whole}");
                        }
                        return self.fail(path, ErrorKind.UnknownFlag, "unknown flag -{c}{a.len() > 2 ? " in {a}" : ""}");
                    }
                    let f = self.flags[fi];
                    if f.kind == FlagKind.Bool {
                        ref m.values.set(f.name, Value.BoolValue(true));
                        ref m.given.set(f.name, true);
                        j += 1;
                        continue;
                    }
                    // a value flag takes the rest of the word, or the next one
                    var v = a.sub(j + 1, a.len());
                    if v.startsWith("=") { v = v.sub(1, v.len()); }
                    if j + 1 >= a.len() {
                        if i >= n { return self.fail(path, ErrorKind.MissingValue, "-{c} needs a value <{f.valueName}>"); }
                        v = args[i];
                        i += 1;
                    }
                    match setValue(ref m, f, "-{c}", v) {
                        Ok(x) => {},
                        Err(e) => { return self.fail(path, ErrorKind.BadValue, e); },
                    }
                    break;
                }
                continue;
            }
            // a positional argument, or the subcommand's name
            if self.subs.len() > 0 {
                var si = 0;
                while si < self.subs.len() && self.subs[si].name != a { si += 1; }
                if si == self.subs.len() {
                    var names = List<str>();
                    for s in self.subs { ref names.push(s.name); }
                    let close = closest(a, names);
                    if close.isEmpty() { return self.fail(path, ErrorKind.UnknownCommand, "unknown command {a}"); }
                    return self.fail(path, ErrorKind.UnknownCommand, "unknown command {a} (did you mean {close}?)", close);
                }
                let sub = self.subs[si].parseFrom(args, i, "{path} {a}")?;
                ref m.chosen.push(sub);
                m.command = a;
                i = n;
                break;
            }
            if pos >= self.args.len() { return self.fail(path, ErrorKind.UnexpectedArg, "unexpected argument {a}"); }
            let arg = self.args[pos];
            ref m.given.set(arg.name, true);
            if arg.many {
                var cur = m.list(arg.name);
                ref cur.push(a);
                ref m.values.set(arg.name, Value.ListValue(cur));
            } else {
                ref m.values.set(arg.name, Value.StrValue(a));
                pos += 1;
            }
        }
        for f in self.flags {
            if f.required && !m.given.has(f.name) {
                return self.fail(path, ErrorKind.MissingFlag, "missing required flag --{f.name} <{f.valueName}>");
            }
        }
        for a in self.args {
            if a.required && !m.given.has(a.name) {
                return self.fail(path, ErrorKind.MissingArg, "missing argument <{a.name}>");
            }
        }
        if self.subs.len() > 0 && m.command.isEmpty() {
            var names = List<str>();
            for s in self.subs { ref names.push(s.name); }
            return self.fail(path, ErrorKind.MissingCommand, "missing command: one of {names.join(", ")}");
        }
        m
    }

    priv fn hasDigitShort(view self) : bool {
        for f in self.flags {
            if f.short.len() == 1 && f.short.byteAt(0) >= 48 && f.short.byteAt(0) <= 57 { return true; }
        }
        false
    }

    priv fn usageLine(view self, str path) : str {
        var b = StrBuf.new();
        ref b.write("Usage: {path}");
        if self.flags.len() > 0 { ref b.write(" [options]"); }
        for f in self.flags {
            if f.required { ref b.write(" --{f.name} <{f.valueName}>"); }
        }
        for a in self.args {
            if a.many {
                ref b.write(a.required ? " <{a.name}>..." : " [{a.name}...]");
            } else {
                ref b.write(a.required ? " <{a.name}>" : " [{a.name}]");
            }
        }
        if self.subs.len() > 0 { ref b.write(" <command> [args...]"); }
        ref b.take()
    }

    priv fn helpText(view self, str path) : str {
        var b = StrBuf.new();
        if !self.about.isEmpty() { ref b.write("{self.about}\n\n"); }
        ref b.write(self.usageLine(path));
        ref b.write("\n");
        // left column: flags and arguments as written, then the help aligned
        var lefts = List<str>();
        var rights = List<str>();
        var sections = List<int>();
        for a in self.args {
            ref lefts.push(a.many ? (a.required ? "<{a.name}>..." : "[{a.name}...]") : (a.required ? "<{a.name}>" : "[{a.name}]"));
            ref rights.push(a.help);
            ref sections.push(0);
        }
        var hasHelp = false;
        for f in self.flags {
            if f.name == "help" { hasHelp = true; }
            var l = StrBuf.new();
            ref l.write(f.short.isEmpty() ? "    " : "-{f.short}, ");
            ref l.write("--{f.name}");
            if f.kind != FlagKind.Bool { ref l.write(" <{f.valueName}>"); }
            var r = StrBuf.new();
            ref r.write(f.help);
            if f.showDefault {
                ref r.write(r.len() > 0 ? " " : "");
                ref r.write("[default: {defaultText(f.def)}]");
            }
            if f.required { ref r.write(r.len() > 0 ? " (required)" : "(required)"); }
            if f.kind == FlagKind.List { ref r.write(r.len() > 0 ? " (repeatable)" : "(repeatable)"); }
            ref lefts.push(ref l.take());
            ref rights.push(ref r.take());
            ref sections.push(1);
        }
        if !hasHelp {
            ref lefts.push(self.findShort("h") < 0 ? "-h, --help" : "    --help");
            ref rights.push("print this help");
            ref sections.push(1);
        }
        for s in self.subs {
            ref lefts.push(s.name);
            ref rights.push(s.about);
            ref sections.push(2);
        }
        var width = 0;
        for l in lefts { width = width.max(l.len()); }
        width = width.min(28);
        var section = -1;
        var k = 0;
        while k < lefts.len() {
            if sections[k] != section {
                section = sections[k];
                ref b.write(section == 0 ? "\nArguments:\n" : (section == 1 ? "\nOptions:\n" : "\nCommands:\n"));
            }
            let l = lefts[k];
            ref b.write("  {l}");
            if !rights[k].isEmpty() {
                if l.len() > width {
                    ref b.write("\n");
                    ref b.writeRepeat(32, width + 4);
                } else {
                    ref b.writeRepeat(32, width - l.len() + 2);
                }
                ref b.write(rights[k]);
            }
            ref b.write("\n");
            k += 1;
        }
        ref b.take()
    }
}

fn shortStr(char? c) : str {
    if c == null { return ""; }
    var b = StrBuf.new();
    ref b.writeChar(c);
    ref b.take()
}

fn parseBool(view str v) : bool? {
    let l = v.toLower();
    if l == "true" || l == "yes" || l == "on" || l == "1" { return true; }
    if l == "false" || l == "no" || l == "off" || l == "0" { return false; }
    null
}

// isNumber is true for -5 and -0.5, which are values, not short flags,
// unless some short flag is a digit.
fn isNumber(view str a) : bool {
    var i = a.startsWith("-") ? 1 : 0;
    if i >= a.len() { return false; }
    var digits = 0;
    while i < a.len() {
        let c = a.byteAt(i);
        if c >= 48 && c <= 57 { digits += 1; } else if c != 46 { return false; }
        i += 1;
    }
    digits > 0
}

fn defaultText(view Value v) : str {
    match v {
        BoolValue(b) => "{b}",
        IntValue(n) => "{n}",
        FloatValue(x) => "{x}",
        StrValue(s) => s,
        ListValue(l) => l.join(","),
    }
}

// setValue stores a flag's value; the error is the message for BadValue.
fn setValue(ref Matches m, view Flag f, str flag, str v) : void ! str {
    match f.kind {
        Int => {
            let n = v.parseInt();
            if n.isErr() { return "{flag}: \"{v}\" is not an integer"; }
            ref m.values.set(f.name, Value.IntValue(n.or(0)));
        },
        Float => {
            let x = v.parseFloat();
            if x.isErr() { return "{flag}: \"{v}\" is not a number"; }
            ref m.values.set(f.name, Value.FloatValue(x.or(0.0)));
        },
        Str => { ref m.values.set(f.name, Value.StrValue(v)); },
        List => {
            var cur = m.list(f.name);
            ref cur.push(v);
            ref m.values.set(f.name, Value.ListValue(cur));
        },
        Bool => { ref m.values.set(f.name, Value.BoolValue(true)); },
    }
    ref m.given.set(f.name, true);
}

// editDistance is the optimal string alignment distance between two ASCII
// words: Levenshtein's insertions, deletions and substitutions, plus
// swapping two neighbours, the commonest typo.
fn editDistance(view str a, view str b) : int {
    let n = b.len();
    var prev2 = List<int>.withCapacity(n + 1);
    var prev = List<int>.withCapacity(n + 1);
    var cur = List<int>.withCapacity(n + 1);
    var j = 0;
    while j <= n {
        ref prev2.push(0);
        ref prev.push(j);
        ref cur.push(0);
        j += 1;
    }
    var i = 1;
    while i <= a.len() {
        cur[0] = i;
        j = 1;
        while j <= n {
            let cost = a.byteAt(i - 1) == b.byteAt(j - 1) ? 0 : 1;
            var d = (prev[j] + 1).min(cur[j - 1] + 1).min(prev[j - 1] + cost);
            if i > 1 && j > 1 && a.byteAt(i - 1) == b.byteAt(j - 2) && a.byteAt(i - 2) == b.byteAt(j - 1) {
                d = d.min(prev2[j - 2] + 1);
            }
            cur[j] = d;
            j += 1;
        }
        // rotate the rows: prev2 <- prev <- cur
        swap(ref prev2, ref prev);
        swap(ref prev, ref cur);
        i += 1;
    }
    prev[n]
}

// closest is the candidate nearest to word, if it is near enough to be a
// typo (an edit for every three letters, at least one), else "".
fn closest(view str word, view List<str> candidates) : str {
    var best = "";
    var bestD = word.len() / 3;
    if bestD < 1 { bestD = 1; }
    bestD += 1;
    for c in candidates {
        let d = editDistance(word.toLower(), c.toLower());
        if d < bestD {
            best = c;
            bestD = d;
        }
    }
    best
}
