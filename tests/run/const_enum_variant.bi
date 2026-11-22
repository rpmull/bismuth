// A field-less enum variant is a constant: const DEFAULT = Team.Blue, and
// fixed arrays and defaults built from such constants.
enum Team { Red, Blue, Spectator }
enum Shape { Circle(f32 r), Dot }
const DEFAULT = Team.Blue;
const [2]Team PAIR = [Team.Red, DEFAULT];
const SH = Shape.Dot;
struct P { Team t = DEFAULT; }
fn main() {
    let t = Team.Blue;
    let i = 1;
    let m = if t == DEFAULT { "default" } else { "other" };
    let s = match Shape.Circle(1.0) { Circle(r) => "c", Dot => "d" };
    print("{DEFAULT} {PAIR[i]} {PAIR} {m} {P {}} {SH} {s} {t == DEFAULT}");
}
