// std.encoding.csv: reading, both modes, errors with line:column, files.
import std.encoding.csv;
import std.io.fs;

fn show(str label, str text, csv.Options opts = {}) {
    match csv.readAll(text, opts) {
        Ok(rows) => print("{label}: {rows}"),
        Err(e) => print("{label}: error {e.message()}"),
    }
}

fn main() : void ! csv.CsvError {
    // RFC 4180: quoted fields, doubled quotes, line breaks inside quotes
    show("rfc", "a,b,c\r\n1,\"x,y\",\"say \"\"hi\"\"\"\r\n2,\"two\r\nlines\",\r\n");
    show("lf", "a,b\n1,2\n");
    show("no final newline", "a,b\n1,2");
    show("blank lines", "\n\na,b\n\n\r\n1,2\n\n");
    show("empty fields", ",,\n\"\",x,\n");
    show("one empty field", "\"\"\n");
    show("bom", "\u{FEFF}a,b\n1,2\n");
    show("tabs", "a\tb c\t\"d\te\"\n", { delimiter: '\t' });
    show("semicolons", "1;2,5;3\n", { delimiter: ';' });
    show("single quotes", "'a,b','it''s'\n", { quote: '\'' });
    show("lone cr", "a\rb,c\n");
    show("utf-8", "größe,\"naïve, café\"\n");

    // strict errors carry line:column (columns count characters)
    show("bare quote", "a,b\nx,y\"z\n");
    show("after quote", "a,b\n\"ab\"c,d\n");
    show("unclosed", "a,b\nc,\"de\nf\n");
    show("field count", "a,b\n1,2\n3\n");
    show("column in chars", "ä,ö\"x\n");
    show("after multiline", "a,\"x\ny\"z\n");

    // lenient: stray quotes are text, unclosed quotes run to the end
    let lax = csv.Options { mode: .lenient };
    show("lenient bare quote", "a,b\nx,y\"z\n", lax);
    show("lenient inner quotes", "\"say \"hi\" now\",x\n", lax);
    show("lenient unclosed", "a,\"de\nf\n", lax);
    show("lenient ragged", "a,b\n1\n1,2,3\n", lax);

    // the streaming reader: views, header lookups, line numbers
    let people = "name,age,city\nAda,36,London\n\"Lin, Jr.\",41,\"New\nYork\"\nGrace,85,Arlington\n";
    var r = csv.parse(people, { header: true });
    let names = ref r.header()?;
    print("header {names.toList()}, age is column {r.column("age") ?? -1}");
    var total = 0;
    loop {
        let row = ref r.read()?;
        if row == null { break; }
        let age = row.field("age");
        if age != null { total += age.parseInt().or(0); }
        let name = row[0];
        print("line {row.line()}: {name} ({name.len()} bytes) eq Ada {name.eq("Ada")} city {row.field("city")?.str() ?? "?"} missing {row.field("zip") == null} past end {row.get(9) == null}");
    }
    print("ages {total}");

    // for loops keep the error for err()
    var bad = csv.parse("a,b\n1,2\n3,\"4\n");
    var n = 0;
    for row in bad { n += row.len(); }
    print("fields before the error {n}, error {bad.err()?.message() ?? "none"}");

    // numbers in fields, without copying them
    for row in csv.parse(" 42 ,-7,x,9223372036854775807,-9223372036854775808,9223372036854775808,2.5e3, 1.25 ,\n") {
        var parts = List<str>();
        for f in row {
            match f.parseInt() {
                Ok(v) => ref parts.push("int {v}"),
                Err(e) => match f.parseFloat() {
                    Ok(x) => ref parts.push("float {x}"),
                    Err(e2) => ref parts.push("{e2}"),
                },
            }
        }
        print("{parts.join(" | ")}");
    }

    // files are read in chunks; records cross the chunk boundaries
    var w = csv.writer();
    var i = 0;
    while i < 3000 {
        ref w.value(i);
        ref w.field("row {i}, \"quoted\"");
        ref w.field(i % 7 == 0 ? "multi\nline" : "plain");
        ref w.endRow();
        i += 1;
    }
    let text = ref w.take();
    let path = "csv_reader_test.csv";
    fs.write(path, text)?;
    var f = fs.open(path)?;
    var fromFile = csv.fromFile(f);
    var rows = 0;
    var sum = 0;
    var multi = 0;
    var linesOk = true;
    var expectLine = 1;
    loop {
        let row = ref fromFile.read()?;
        if row == null { break; }
        if row.line() != expectLine { linesOk = false; }
        let v = row[0].parseInt().or(-1);
        sum += v;
        if !row[1].eq("row {v}, \"quoted\"") { print("mismatch at {v}: {row}"); }
        if row[2].eq("multi\nline") {
            multi += 1;
            expectLine += 2;
        } else {
            expectLine += 1;
        }
        rows += 1;
    }
    ref f.close();
    fs.remove(path)?;
    print("file: {text.len} bytes, {rows} rows, sum {sum}, {multi} multi-line, lines ok {linesOk}");
}
