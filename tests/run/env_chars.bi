// os.setEnv, os.unsetEnv and os.envVars, and char's Unicode classes
// (isLetter, isNumber, isAlphanumeric, isWhitespace) beside the ASCII ones.
import std.os;

fn has(view List<(str, str)> vars, str name, str value) : bool {
    for (k, v) in vars {
        if k == name && v == value { return true; }
    }
    false
}

fn main() {
    let name = "BISMUTH_ENV_CHARS_TEST";
    print("set: {os.setEnv(name, "välue ✓ = two")}, read back {os.env(name) ?? "(unset)"}");
    print("listed: {has(os.envVars(), name, "välue ✓ = two")}");
    print("replaced: {os.setEnv(name, "second")} {os.env(name) ?? "(unset)"}");
    print("empty value: {os.setEnv(name, "")} [{os.env(name) ?? "(unset)"}]");
    print("unset: {os.unsetEnv(name)} {os.env(name) ?? "(unset)"}, listed {has(os.envVars(), name, "")}");
    print("unset again: {os.unsetEnv(name)}");
    print("bad names: {os.setEnv("", "x")} {os.setEnv("A=B", "x")}");

    for c in ['a', 'Z', 'é', 'ß', 'Ж', '中', 'ǅ', 'ʰ', '5', '٣', 'Ⅻ', '½', '€', '_', ' ', '\u{3000}', '\u{a0}', '\u{200b}'] {
        print("U+{int(c):04X} letter {c.isLetter()} number {c.isNumber()} alnum {c.isAlphanumeric()} space {c.isWhitespace()} | alpha {c.isAlpha()} digit {c.isDigit()}");
    }
}
