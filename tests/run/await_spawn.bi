// await spawn f(): start a task and wait for it in one expression, from
// main's thread and from inside a task, with ? and a method after it.

fn sq(int x) : int { x * x }

fn half(int x) : int ! str {
    if x % 2 != 0 { return "odd {x}"; }
    x / 2
}

fn inner() : int ! str {
    let a = await spawn sq(4);
    let b = await spawn half(a)?;
    a + b
}

fn main() {
    let x = await spawn sq(7);
    print("{x}");
    print("{await spawn half(10)} {(await spawn half(3)).isErr()}");
    print("{(await spawn inner()).or(-1)}");
    var s = 0;
    for i in 0..100 { s += await spawn sq(i); }
    print("{s}");
}
