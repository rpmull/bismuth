// The complete program of wiki/Regular-Expressions.md: keep the two in
// step, so the page's code is known to run as printed.

import std.text.regex;

struct Setting {
    str key;
    str value;
}

// parseConfig reads "key = value" lines, skipping comments and blanks.
fn parseConfig(str text) : List<Setting> ! regex.RegexError {
    let line = regex.compile(r"(?m)^\s*(?<key>[A-Za-z_][\w.]*)\s*=\s*(?<value>.*?)\s*$")?;
    var out = List<Setting>();
    for c in line.capturesAll(text) {
        ref out.push(Setting { key: c.text(1), value: c.text(2) });
    }
    out
}

fn main() {
    let config = "# server\nname = torus\nport=7777\n\n  motd = Welcome, <player>!   \nbad line\n";
    match parseConfig(config) {
        Ok(settings) => {
            for s in settings { print("{s.key} -> [{s.value}]"); }
        },
        Err(e) => print("bad pattern: {e.message()}"),
    }

    // fill in <name> placeholders
    let slot = regex.compile(r"<(\w+)>").unwrap();
    let motd = slot.replaceAllWith("Welcome, <player>! You are #<rank>.", c => c.text(1) == "player" ? "ryan" : "1");
    print(motd);

    // dates to ISO form, with named groups in the template
    let date = regex.compile(r"\b(?<d>\d{1,2})/(?<m>\d{1,2})/(?<y>\d{4})\b").unwrap();
    print(date.replaceAll("due 20/11/2026, paid 3/12/2026", r"${y}-${m}-${d}"));

    // one pass over a long text, without backtracking
    let words = regex.compile(r"(?i)\b(?:bismuth|regex)\b").unwrap();
    var n = 0;
    for m in words.findAll("Bismuth has regex; REGEX in bismuth. ".repeat(1000)) { n += 1; }
    print("{n} mentions");
}
