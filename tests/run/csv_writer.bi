// std.encoding.csv: the writer, and reading back what it wrote.
import std.encoding.csv;
import std.io.fs;

fn visible(str s) : str { s.replace("\r", "\\r").replace("\n", "\\n") }

fn main() : void ! csv.CsvError {
    var w = csv.writer();
    ref w.writeRow(["id", "text", "note"]);
    ref w.writeRow(["1", "plain", ""]);
    ref w.writeRow(["2", "a,b", "say \"hi\""]);
    ref w.writeRow(["3", "two\nlines", "cr\rhere"]);
    ref w.writeRow(["4", " spaces kept ", "\"\""]);
    ref w.field("");
    ref w.endRow();
    ref w.value(5);
    ref w.value(2.5);
    ref w.value(true);
    ref w.endRow();
    let text = w.str();
    print("{visible(text)}");

    // what was written reads back field for field
    let back = csv.readAll(text, { mode: .lenient })?;
    print("{back}");

    // other delimiters and CRLF rows
    var t = csv.writer({ delimiter: '\t', crlf: true });
    ref t.writeRow(["a\tb", "c,d", "e"]);
    ref t.writeRow(["x", "", "y"]);
    print("{visible(ref t.take())} then {t.len()} bytes");

    // flush hands the text to a file as it grows
    let path = "csv_writer_test.csv";
    var f = fs.open(path, .write)?;
    var big = csv.writer();
    var i = 0;
    var check = 0;
    while i < 1000 {
        ref big.value(i);
        ref big.field("note \"{i}\"");
        ref big.endRow();
        if big.len() > 4000 { ref big.flush(ref f)?; }
        check += i;
        i += 1;
    }
    ref big.flush(ref f)?;
    ref f.close();
    var rf = fs.open(path)?;
    var sum = 0;
    var ok = true;
    for row in csv.fromFile(rf) {
        let v = row[0].parseInt().or(-1);
        sum += v;
        if !row[1].eq("note \"{v}\"") { ok = false; }
    }
    ref rf.close();
    fs.remove(path)?;
    print("file sum {sum} want {check} fields ok {ok}");
}
