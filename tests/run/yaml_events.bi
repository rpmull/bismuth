// std.encoding.yaml's event API: pulling events from a Parser, and
// writing a document from events built by hand with every scalar style,
// flow and block collections, anchors, aliases and tags; then the YAML
// 1.2 spec's examples 2.1 to 2.28 parsed into values (yaml-test-suite
// checks their events).
import std.encoding.yaml;

fn ev(yaml.EventKind k) : yaml.Event { yaml.Event { kind: k } }

fn scalar(str v, yaml.ScalarStyle st, str anchor = "", str tag = "") : yaml.Event {
    yaml.Event { kind: yaml.EventKind.Scalar, value: v, style: st, anchor: anchor, tag: tag }
}

fn main() {
    var p = yaml.Parser.new("%YAML 1.2\n---\nseq: &s [a, 'b', \"c\\n\"]\nref: *s\nblock: |-\n  line 1\n  line 2\nfold: >\n  folded\n  text\n...\n");
    loop {
        match ref p.next() {
            Ok(e) => {
                print("{e} @{e.line}:{e.col}");
                if e.kind == yaml.EventKind.StreamEnd { break; }
            },
            Err(err) => {
                print("error {err.message()}");
                break;
            },
        }
    }

    var em = yaml.Emitter.new();
    var List<yaml.Event> es = [
        ev(yaml.EventKind.StreamStart),
        yaml.Event { kind: yaml.EventKind.DocumentStart, implicit: false },
        ev(yaml.EventKind.MappingStart),
        scalar("plain", yaml.ScalarStyle.Plain), scalar("text", yaml.ScalarStyle.Plain),
        scalar("single", yaml.ScalarStyle.Plain), scalar("it's", yaml.ScalarStyle.SingleQuoted),
        scalar("double", yaml.ScalarStyle.Plain), scalar("tab\there \u{e9} \u{1}", yaml.ScalarStyle.DoubleQuoted),
        scalar("literal", yaml.ScalarStyle.Plain), scalar("a\n  b\nc\n", yaml.ScalarStyle.Literal),
        scalar("folded", yaml.ScalarStyle.Plain), scalar("one two\nthree\n\nfour", yaml.ScalarStyle.Folded),
        scalar("anchored", yaml.ScalarStyle.Plain),
        yaml.Event { kind: yaml.EventKind.SequenceStart, anchor: "list", flow: true },
        scalar("1", yaml.ScalarStyle.Plain), scalar("2", yaml.ScalarStyle.Plain, "", "tag:yaml.org,2002:str"),
        ev(yaml.EventKind.SequenceEnd),
        scalar("again", yaml.ScalarStyle.Plain),
        yaml.Event { kind: yaml.EventKind.Alias, anchor: "list" },
        scalar("local", yaml.ScalarStyle.Plain),
        yaml.Event { kind: yaml.EventKind.MappingStart, tag: "!point" },
        scalar("x", yaml.ScalarStyle.Plain), scalar("1", yaml.ScalarStyle.Plain),
        ev(yaml.EventKind.MappingEnd),
        ev(yaml.EventKind.MappingEnd),
        yaml.Event { kind: yaml.EventKind.DocumentEnd, implicit: false },
        ev(yaml.EventKind.StreamEnd),
    ];
    for e in es { ref em.emit(e); }
    let text = ref em.take();
    print(text);
    let back = yaml.parseEvents(text).expect("back");
    var same = back.len == es.len;
    var i = 0;
    while same && i < es.len {
        let a = es[i];
        let b = back[i];
        if a.kind != b.kind || a.value != b.value || a.anchor != b.anchor || a.tag != b.tag || a.flow != b.flow { same = false; }
        if a.kind == yaml.EventKind.Scalar && a.style != b.style { same = false; }
        i += 1;
    }
    print("same events back, styles included: {same}");

    // the spec's chapter 2 examples, as values
    let examples = [
        "- Mark McGwire\n- Sammy Sosa\n- Ken Griffey\n",
        "hr:  65    # Home runs\navg: 0.278 # Batting average\nrbi: 147   # Runs Batted In\n",
        "american:\n  - Boston Red Sox\n  - Detroit Tigers\nnational:\n  - New York Mets\n  - Chicago Cubs\n",
        "-\n  name: Mark McGwire\n  hr:   65\n-\n  name: Sammy Sosa\n  hr:   63\n",
        "- [name        , hr, avg  ]\n- [Mark McGwire, 65, 0.278]\n",
        "Mark McGwire: \{hr: 65, avg: 0.278\}\nSammy Sosa: \{\n    hr: 63,\n    avg: 0.288\n  \}\n",
        "hr:\n  - Mark McGwire\n  # Following node labeled SS\n  - &SS Sammy Sosa\nrbi:\n  - *SS # Subsequent occurrence\n  - Ken Griffey\n",
        "? - Detroit Tigers\n  - Chicago cubs\n:\n  - 2001-07-23\n\n? [ New York Yankees,\n    Atlanta Braves ]\n: [ 2001-07-02, 2001-08-12,\n    2001-08-14 ]\n",
        "---\n- item    : Super Hoop\n  quantity: 1\n- item    : Basketball\n  quantity: 4\n",
        "# ASCII Art\n--- |\n  \\//||\\/||\n  // ||  ||__\n",
        ">\n  Mark McGwire's\n  year was crippled\n  by a knee injury.\n",
        ">\n Sammy Sosa completed another\n fine season with great stats.\n\n   63 Home Runs\n   0.288 Batting Average\n\n What a year!\n",
        "name: Mark McGwire\naccomplishment: >\n  Mark set a major league\n  home run record in 1998.\nstats: |\n  65 Home Runs\n  0.278 Batting Average\n",
        "unicode: \"Sosa did fine.\\u263A\"\ncontrol: \"\\b1998\\t1999\\t2000\\n\"\nhex esc: \"\\x0d\\x0a is \\r\\n\"\n\nsingle: '\"Howdy!\" he cried.'\nquoted: ' # Not a ''comment''.'\ntie-fighter: '|\\-*-/|'\n",
        "plain:\n  This unquoted scalar\n  spans many lines.\n\nquoted: \"So does this\n  quoted scalar.\\n\"\n",
        "canonical: 12345\ndecimal: +12345\noctal: 0o14\nhexadecimal: 0xC\n",
        "canonical: 1.23015e+3\nexponential: 12.3015e+02\nfixed: 1230.15\nnegative infinity: -.inf\nnot a number: .nan\n",
        "null:\nbooleans: [ true, false ]\nstring: '012345'\n",
        "---\nnot-date: !!str 2002-04-28\n\npicture: !!binary |\n R0lGODlhDAAMAIQAAP//9/X\n\napplication specific tag: !something |\n The semantics of the tag\n above may be different for\n different documents.\n",
        "%TAG ! tag:clarkevans.com,2002:\n--- !shape\n- !circle\n  center: &ORIGIN \{x: 73, y: 129\}\n  radius: 7\n- !line\n  start: *ORIGIN\n  finish: \{ x: 89, y: 102 \}\n",
        "# Sets are represented as a\n# Mapping where each key is\n# associated with a null value\n--- !!set\n? Mark McGwire\n? Sammy Sosa\n? Ken Griff\n",
    ];
    var n = 1;
    for x in examples {
        match yaml.parseAll(x) {
            Ok(vs) => {
                for v in vs { print("example {n}: {yaml.stringifyFlow(v)}"); }
            },
            Err(e) => print("example {n}: error {e.message()}"),
        }
        n += 1;
    }
}
