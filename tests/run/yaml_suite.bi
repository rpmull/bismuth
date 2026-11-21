// std.encoding.yaml against the yaml-test-suite (github.com/yaml/yaml-test-suite,
// data-2022-01-17, MIT; see yaml-test-suite/LICENSE), every case: the
// events parsing gives must be the suite's (test.event), documents marked
// as errors must fail, the emitter's output must parse back to the same
// events (scalar styles and "---" aside, which may change), and values
// must equal the suite's JSON (in.json) where it has one. The suite's
// cases include every example of the YAML 1.2 spec.
import std.encoding.yaml;
import std.encoding.json;
import std.io.fs;

struct Counts {
    int events = 0;
    int errors = 0;
    int spec = 0;
    int roundTrip = 0;
    int values = 0;
    int cases = 0;
    int failed = 0;
}

fn eventsText(view List<yaml.Event> es) : str {
    var b = StrBuf.new();
    for e in es.asSlice() {
        ref b.write(yaml.eventText(e));
        ref b.writeByte(10);
    }
    ref b.take()
}

// semantic writes events with what may change in a round trip left out.
fn semantic(view List<yaml.Event> es) : str {
    var b = StrBuf.new();
    for e in es.asSlice() {
        var t = e;
        if t.kind == yaml.EventKind.DocumentStart || t.kind == yaml.EventKind.DocumentEnd { t.implicit = true; }
        if t.kind == yaml.EventKind.Scalar {
            var r = "str";
            if t.tag.isEmpty() && t.style == yaml.ScalarStyle.Plain && !t.value.contains("\n") && !t.value.contains(":") && !t.value.contains("#") {
                r = yaml.parse("x: {t.value}").or(yaml.Value.Null)["x"].kind();
            }
            ref b.write("=VAL &{t.anchor} <{t.tag}> {r} [{t.value}]\n");
            continue;
        }
        ref b.write(yaml.eventText(t));
        ref b.writeByte(10);
    }
    ref b.take()
}

fn sorted(List<str> xs) : List<str> {
    var out = xs;
    ref out.sortByInPlace((a, b) => a < b);
    out
}

fn runCase(view str dir, view str name, ref Counts c) {
    c.cases += 1;
    let title = fs.readText("{dir}/===").or("").trim();
    let input = fs.readText("{dir}/in.yaml").or("");
    let res = yaml.parseEvents(input);
    if fs.exists("{dir}/error") {
        match res {
            Ok(es) => {
                c.failed += 1;
                print("FAIL {name} ({title}): parsed, but it is an error");
            },
            Err(e) => { c.errors += 1; },
        }
        return;
    }
    var es = List<yaml.Event>();
    match res {
        Ok(x) => { es = x; },
        Err(e) => {
            c.failed += 1;
            print("FAIL {name} ({title}): {e.message()}");
            return;
        },
    }
    if eventsText(es) != fs.readText("{dir}/test.event").or("") {
        c.failed += 1;
        print("FAIL {name} ({title}): events differ");
        return;
    }
    c.events += 1;
    if title.startsWith("Spec Example") { c.spec += 1; }
    // the emitter's output reads back the same
    var em = yaml.Emitter.new();
    for e in es.asSlice() { ref em.emit(e); }
    let out = ref em.take();
    match yaml.parseEvents(out) {
        Ok(es2) => {
            if semantic(es2) == semantic(es) {
                c.roundTrip += 1;
            } else {
                c.failed += 1;
                print("FAIL {name} ({title}): emitted text reads back differently:\n{out}");
            }
        },
        Err(e) => {
            c.failed += 1;
            print("FAIL {name} ({title}): emitted text doesn't parse ({e.message()}):\n{out}");
        },
    }
    // values against the suite's JSON, for single documents
    if fs.exists("{dir}/in.json") {
        let want = json.parse(fs.readText("{dir}/in.json").or(""));
        let docs = yaml.parseAll(input);
        match want {
            Ok(w) => {
                match docs {
                    Ok(vs) => {
                        if vs.len == 1 {
                            let got = json.parse(json.encode(vs[0])).or(json.Value.Null);
                            if got.equals(w) {
                                c.values += 1;
                            } else {
                                c.failed += 1;
                                print("FAIL {name} ({title}): value {json.stringify(got)}, want {json.stringify(w)}");
                            }
                        }
                    },
                    Err(e) => {
                        c.failed += 1;
                        print("FAIL {name} ({title}): {e.message()}");
                    },
                }
            },
            Err(e) => {},
        }
    }
}

fn main() {
    let root = "yaml-test-suite";
    var c = Counts {};
    for name in sorted(fs.listDir(root).or(List<str>())) {
        let dir = "{root}/{name}";
        if fs.exists("{dir}/in.yaml") {
            runCase(dir, name, ref c);
            continue;
        }
        for sub in sorted(fs.listDir(dir).or(List<str>())) {
            if fs.exists("{dir}/{sub}/in.yaml") { runCase("{dir}/{sub}", "{name}/{sub}", ref c); }
        }
    }
    print("{c.cases} cases: {c.events} parse to the expected events ({c.spec} of them spec examples), {c.errors} errors found");
    print("{c.roundTrip} read back the same after emitting; {c.values} values equal their JSON");
    print("{c.failed} failed");
}
