// A negative literal enters a ranged type as a positive one does.
type Temp = int in -50..=150;
type Neg = int in -10..=-1;
type Unit = f32 in -1.0..=1.0;

struct Reading { Temp t = -20; }

fn show(Temp t) : str { "{t}" }

fn main() {
    let Temp warm = 20;
    let Temp cold = -5;
    let Neg n = -10;
    let Unit u = -0.5;
    let Unit one = -1;
    let r = Reading { t: -1 };
    print("{warm} {cold} {n} {u} {one} {show(-50)} {r} {Reading {}}");
}
