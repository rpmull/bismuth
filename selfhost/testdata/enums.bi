// Plain enums, match on variants, enum methods and printing.

enum Op { Add, Sub, Mul, Div }

enum Light { Red, Yellow, Green }

impl Light {
    fn next(self) : Light {
        match self {
            Red => Light.Green,
            Green => Light.Yellow,
            Yellow => Light.Red,
        }
    }
}

struct Instr {
    Op op;
    int arg;
}

fn apply(int acc, view Instr i) : int {
    match i.op {
        Add => acc + i.arg,
        Sub => acc - i.arg,
        Mul => acc * i.arg,
        Div => acc / i.arg,
    }
}

fn main() {
    let prog = [
        Instr { op: Op.Add, arg: 5 },
        Instr { op: Op.Mul, arg: 7 },
        Instr { op: Op.Sub, arg: 3 },
        Instr { op: Op.Div, arg: 4 },
    ];
    var acc = 0;
    for i in prog {
        acc = apply(acc, i);
        print("{i.op} {i.arg} -> {acc}");
    }
    var l = Light.Red;
    var k = 0;
    while k < 4 {
        print("light {l}");
        l = l.next();
        k += 1;
    }
    print("{Op.Mul == Op.Mul} {Op.Mul != Op.Div} {l == Light.Green}");
}
