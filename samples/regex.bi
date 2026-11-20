// Regular expressions with std.text.regex: named groups, iterating over
// matches, replace with ${name}, and split, over a few lines of a log.
//
//   bic run regex.bi

import std.text.regex;

fn main() {
    let log = "2026-11-20 09:14:02 WARN disk 91% full on /dev/sda1\n2026-11-20 09:15:40 INFO login ryan@example.com from 10.0.0.7\n2026-11-20 09:17:11 ERROR timeout after 30s talking to db-2\n2026-11-20 09:18:55 INFO login alex@site.org from 10.0.0.12";

    // a pattern is compiled once and checked: a bad one is an error, with its position
    let line = regex.compile(r"(?m)^(?<date>\S+) (?<time>\S+) (?<level>[A-Z]+) (?<msg>.*)$").unwrap();
    for c in line.capturesAll(log) {
        let level = c.name("level")?.text() ?? "?";
        if level != "INFO" { print("{c.text(2)} {level}: {c.name("msg")?.text() ?? ""}"); }
    }

    // every match, with where it is
    let ip = regex.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b").unwrap();
    for m in ip.findAll(log) { print("address {m.text()} at byte {m.start}"); }

    // replace: hide the user part of each e-mail address
    let mail = regex.compile(r"[\w.+-]+@(?<host>[\w-]+\.\w+)").unwrap();
    let clean = mail.replaceAll(log, r"***@${host}");
    print(clean.lines()[1]);

    // case-insensitive, and split on runs of separators
    var errors = 0;
    for m in regex.compile(r"(?i)\berror\b").unwrap().findAll(log) { errors += 1; }
    print("errors: {errors}");
    print("{regex.compile(r"[\s,;]+").unwrap().split("disk, db-2;  cache   web")}");

    match regex.compile(r"(\d+") {
        Ok(re) => print("compiled?"),
        Err(e) => print("bad pattern: {e.message()}"),
    }
}
