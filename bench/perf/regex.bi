import std.text.regex;

// Regular expressions over 4 MB of generated log text: counting matches,
// capturing groups, replacing and splitting.
fn main() {
    var b = StrBuf.new();
    var seed = 12345;
    for i in 0..60000 {
        seed = (seed * 1103515245 + 12345) % 2147483648;
        let ip = "{seed % 256}.{(seed / 256) % 256}.{(seed / 65536) % 256}.{i % 256}";
        let level = match seed % 4 {
            0 => "ERROR",
            1 => "WARN",
            _ => "INFO",
        };
        ref b.write("2026-12-{(i % 28) + 1:02}T{i % 24:02}:{i % 60:02}:{seed % 60:02} {level} host{i % 97} {ip} GET /api/v{i % 3}/items/{seed % 100000}?q=x{i} {seed % 5000}ms\n");
    }
    let text = b.str();
    let errors = regex.compile(r"(?m)^\S+ ERROR host(\d+)").expect("pattern");
    let ips = regex.compile(r"\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b").expect("pattern");
    let slow = regex.compile(r"/items/(\d+)\?q=(\w+) (\d{4})ms").expect("pattern");
    let words = regex.compile(r"[A-Z]{4,5}|v[0-2]").expect("pattern");
    var n = 0;
    var sum = 0;
    for round in 0..3 {
        for m in errors.findAll(text) { n += 1; sum += m.len(); }
        for c in ips.capturesAll(text) { sum += c.text(1).len() + c.end(4) % 7; }
        for c in slow.capturesAll(text) { n += 1; sum += c.text(3).parseInt().or(0); }
        for m in words.findAll(text) { sum += m.start % 3; }
    }
    let replaced = ips.replaceAll(text, "$4.$3.$2.$1");
    let parts = regex.compile(r"\s+").expect("pattern").split(text);
    print("{text.len()} {n} {sum} {replaced.len()} {parts.len()}");
}
