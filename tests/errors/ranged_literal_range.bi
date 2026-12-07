// error: 12:19: error: -100 does not fit in Temp (-50..=150)
// error: 13:17: error: 5 does not fit in Neg (-10..=-1)
// error: 14:18: error: 1.5 does not fit in Unit (-1..=1)
// error: 15:19: error: -1.5 does not fit in Unit (-1..=1)
// error: 16:18: error: -0.5 does not fit in Pos (0..=1)
// error: 17:17: error: 2 does not fit in Pos (0..=1)
type Temp = int in -50..=150;
type Neg = int in -10..=-1;
type Unit = f32 in -1.0..=1.0;
type Pos = f64 in 0.0..=1.0;
fn main() {
    let Temp a = -100;
    let Neg m = 5;
    let Unit t = 1.5;
    let Unit u = -1.5;
    let Pos p = -0.5;
    let Pos q = 2;
    let Pos ok = 1;
    print("{a} {m} {t} {u} {p} {q} {ok}");
}
