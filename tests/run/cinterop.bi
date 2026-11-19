// C interop as bic bindgen writes it: extern c fn declarations, a str
// passed as const char*, and struct-valued constants. Uses only the C
// library, so it runs everywhere without a C compiler.

extern c fn strlen(str s) : u64;
extern c fn strcmp(str a, str b) : i32;

struct Color { u8 r; u8 g; u8 b; u8 a = 255; }
struct Theme { Color fg; Color bg; str name; }

const RED   = Color { r: 230, g: 41, b: 55 };
const BLUE  = Color { r: 0, g: 121, b: 241, a: 200 };
const THEME = Theme { fg: RED, bg: BLUE, name: "default" };

enum Team { Red, Blue }

fn teamColor(Team t) : Color -> match t { Red => RED, Blue => BLUE };

fn main() -> {
    print("{strlen("bismuth")} {strcmp("a", "a")} {strcmp("a", "b") < 0}");
    let n = 7;
    let built = "built {n} times";
    print("{strlen(built)} {strlen(THEME.name)}");
    var c = teamColor(Team.Blue);
    c.a = 1;
    print("{c.r} {c.g} {c.b} {c.a} / {RED.r} {RED.a} / {THEME.fg.g} {THEME.bg.a} {THEME.name}");
}
