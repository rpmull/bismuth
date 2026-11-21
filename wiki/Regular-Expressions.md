# Regular expressions

`std.text.regex` finds patterns in text: validate input, pull fields out
of log lines, rewrite dates, split on messy separators. It works on UTF-8
`str`s, and every search takes time linear in the length of the text, so a
pattern from a config file or a user can't hang your program.

- [Compiling a pattern](#compiling-a-pattern)
- [Finding matches](#finding-matches)
- [Groups](#groups)
- [Replacing and splitting](#replacing-and-splitting)
- [A whole program](#a-whole-program)
- [Syntax](#syntax)
- [How it runs, and what it costs](#how-it-runs-and-what-it-costs)
- [What it doesn't do](#what-it-doesnt-do)

## Compiling a pattern

```bismuth
import std.text.regex;

let re = regex.compile(r"(\d+)-(\d+)")?;
```

`compile` returns `Regex ! RegexError`. A bad pattern is an ordinary error
value, `RegexError.Syntax(pos, message)`, where `pos` is the byte offset
in the pattern; `e.message()` reads `unclosed group at position 0`.
Counts above 1000 and groups nested more than 200 deep are syntax errors
too, and a pattern that compiles to more than 50,000 instructions is
`RegexError.TooBig(size)`.

Write patterns as raw strings, `r"..."`. In a normal string, `{` starts
interpolation and `\` is a string escape, so `"\d{2}"` is not what it
looks like. A raw string can't hold `"`; for a pattern with one, use a
normal string, escape `"` and `\` and double `{` (`"\"{{2}"` is `"{2}`).

Compile a pattern once and keep the `Regex`: compiling builds the
automaton, and the `Regex` keeps what its searches learn (see
[below](#how-it-runs-and-what-it-costs)). Copies of a `Regex` share all of
that; give each thread its own with `re.fresh()`.

## Finding matches

```bismuth
re.isMatch(text)              // bool
re.find(text)                 // Match?: the leftmost match
re.findAt(text, from)         // the leftmost match at or after byte from
for m in re.findAll(text) {   // every match, left to right, not overlapping
    print("{m.start}..{m.end}: {m.text()}");
}
```

A `Match` has `start` and `end`, byte offsets with `end` exclusive,
`text()`, `len()` and `isEmpty()`. Interpolating a `Match` prints its
text, and interpolating a `Regex` prints its pattern (also `re.pattern()`).

Which match wins is decided as in Perl, Python, Go and Rust: the leftmost
one, and among the matches starting there, the one the pattern prefers:
the first alternative of `a|b`, as much as possible for `*`, `+`, `?` and
`{n,m}`, and as little as possible for their lazy forms `*?`, `+?`, `??`
and `{n,m}?`.

`findAll` can return empty matches (`a*` matches the empty string between
other characters), but not one that starts where the previous match
ended: `a*` over `baaac` gives `0..0`, `1..4` and `5..5`.

## Groups

Parentheses capture. Groups are numbered from 1 by their opening
parenthesis, and group 0 is the whole match. `(?<name>...)` or
`(?P<name>...)` also names a group, and `(?:...)` groups without
capturing.

```bismuth
let re = regex.compile(r"(?<user>[\w.]+)@(?<host>[\w.]+)")?;
let c = re.captures("mail ryan@example.com");
if c != null {
    print(c.text(1));                         // ryan
    print(c.name("host")?.text() ?? "");      // example.com
    print("{c.start(0)}..{c.end(0)}");        // 5..21
}
```

`captures` returns `Captures?`, `capturesAt(text, from)` starts at a byte
offset, and `capturesAll` iterates over the groups of every match.
`c.len()` counts the groups, group 0 included. `get(i)` and `name(n)`
give a `Match?`, `null` when the group
didn't take part (the `(a)` of `(a)|(b)` matching `b`); `text(i)` gives
`""` then, and `start(i)` and `end(i)` give -1. `re.groupCount()`,
`re.groupNames()` and `re.groupIndex(name)` describe the groups.

Finding the groups costs more than finding the match, so use `find` or
`findAll` when you only need where the matches are.

## Replacing and splitting

```bismuth
let date = regex.compile(r"(\d{4})-(\d\d)-(\d\d)")?;
date.replace(text, r"$3.$2.$1");          // the first match
date.replaceAll(text, r"${3}.${2}.$1");   // every match
date.replaceN(text, "<date>", 2);         // the first two
```

In the template, `$1` and `${1}` are group 1, `$name` and `${name}` a
named group, and `$$` a `$`. A group that didn't take part, or doesn't
exist, becomes nothing. `${...}` is needed when letters or digits follow:
`${1}st`. `replaceN` with a negative count replaces every match, and
`c.expand(template, ref buf)` appends a template's text for one
`Captures` to a `StrBuf`. For anything a template can't say,
`replaceAllWith` calls a function with each match's `Captures`:

```bismuth
let n = regex.compile(r"\d+")?;
print(n.replaceAllWith("3 apples, 12 pears", c => "{c.text(0).parseInt().or(0) * 2}"));
// 6 apples, 24 pears
```

`split(text)` cuts the text at every match (`[\s,]+` turns
`"a, b  c"` into `["a", "b", "c"]`), and `splitN(text, n)` makes at most
`n` pieces, the last holding the rest. `regex.escape(s)` backslashes the
metacharacters in `s`, so a literal string can go into a pattern.

## A whole program

It reads `key = value` settings, fills in placeholders, rewrites dates and
counts words in a long text.

```bismuth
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
```

```
name -> [torus]
port -> [7777]
motd -> [Welcome, <player>!]
Welcome, ryan! You are #1.
due 2026-11-20, paid 2026-12-3
4000 mentions
```

## Syntax

| Pattern | Matches |
|---|---|
| `abc`, `\.`, `\\`, `\$` | the characters themselves; `\` before punctuation makes it literal |
| `\t` `\n` `\r` `\f` `\v` `\a` `\e` | tab, newline, carriage return, form feed, vertical tab, bell, escape |
| `\x41`, `\x{1F600}`, `\u00e9` | a code point in hex |
| `.` | any character but `\n`; any character with `(?s)` |
| `[abc]`, `[a-z0-9]`, `[^"]` | one character from a set, or (with `^`) not in it |
| `\d` `\w` `\s` | an ASCII digit, word character (`[0-9A-Za-z_]`) or space (`[\t\n\v\f\r ]`) |
| `\D` `\W` `\S` | anything else, non-ASCII characters included |
| `[[:alpha:]]`, `[[:^digit:]]` | POSIX classes inside a set: `alnum` `alpha` `ascii` `blank` `cntrl` `digit` `graph` `lower` `print` `punct` `space` `upper` `word` `xdigit` |
| `^` `$` | the start and end of the text; of any line with `(?m)` |
| `\A` `\z` | the start and end of the text, always |
| `\b` `\B` | a word boundary (`\w` on one side only), and not one |
| `(x)` `(?<n>x)` `(?P<n>x)` `(?:x)` | a group: numbered, named, named, not capturing |
| `x\|y` | `x`, or else `y` |
| `x*` `x+` `x?` | 0 or more, 1 or more, 0 or 1 |
| `x{n}` `x{n,}` `x{n,m}` | exactly n, at least n, n to m (at most 1000) |
| `x*?` `x+?` `x??` `x{n,m}?` | the same, as few as possible |
| `(?i)` `(?m)` `(?s)` `(?x)` | flags to the end of the group: ignore case, multi-line `^` `$`, `.` takes `\n`, verbose |
| `(?i:x)`, `(?-i)` | flags for `x` only; a flag turned off |

`(?i)` folds case for Unicode letters, not only ASCII: `(?i)σ` matches
`Σ`, `σ` and `ς`, and `(?i)k` matches `K` and the Kelvin sign. It uses
simple folds, one character to one, so `ß` matches `ẞ` but not `ss`.

`(?x)` ignores spaces and `#` comments outside sets, for long patterns:

```bismuth
let ts = regex.compile(r"(?x)
    (?<h>\d\d) : (?<m>\d\d)    # hours and minutes
    (?: : (?<s>\d\d) )?         # optional seconds
")?;
```

Text is UTF-8 and the unit is the character: `.` takes `é` or `日`
whole, and matches start and end between characters. Bytes that are not
valid UTF-8 match no set at all, not even `.` or `[^a]`.

## How it runs, and what it costs

A pattern compiles to a Thompson NFA, a small program of
character-matching, branching and group-recording instructions. Searches
run it without ever backtracking:

- A **literal prefix** (`foo` in `foo\d+`), or a literal every match must
  contain (`@` in `\w+@\w+`), is looked for with `memchr` first. A text
  without it is turned down at memory speed.
- **A lazy DFA** finds where matches are. It turns sets of NFA states into
  DFA states the first time the text needs them and keeps them, so after
  warming up a search costs a table lookup per character. It runs
  forward to find where the leftmost match ends, then backward, over the
  reversed pattern, to find where it starts.
- **Groups** come from a bounded backtracker when the match is short,
  and from a Pike VM otherwise. Both visit each (instruction, position)
  pair at most once.

So the worst case is proportional to the pattern's size times the text's
length. `(a|aa)*c` or `(x+x+)+y` against 30,000 characters, patterns that
take a backtracking engine longer than the age of the universe, finish
in milliseconds; [`tests/run/regex_pathological.bi`](../tests/run/regex_pathological.bi)
runs them in CI.

The DFA's memory is bounded: when a pattern would need more than a few
thousand states, the cache is dropped and that search finishes on the
Pike VM.

## What it doesn't do

These need backtracking, or more Unicode data than std carries, and
`compile` refuses them with a message saying so:

- backreferences (`\1`), look-ahead and look-behind (`(?=x)`, `(?<!x)`),
  atomic groups and possessive repetition;
- Unicode classes (`\pL`, `\p{Greek}`): `\d`, `\w`, `\s` and `\b` are
  ASCII, as in RE2 and Go;
- case folds that change the length (`ß` and `ss`).

The rules for `std.text.regex`, method by method, are in
[`docs/stdlib.md`](../docs/stdlib.md#regex).
