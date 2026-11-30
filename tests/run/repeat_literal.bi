// [value; count]: a fixed array of count copies of value, evaluated once,
// filled by memset (equal bytes), stores, doubling copies or a copy loop.

struct P { int x; f32 y; }

struct Cpu {
    u8 pc = 0;
    [4]u8 regs = [0; 4];
    [256]u8 mem = [0; 256];
}

const N = 16;
const [N]i32 MINUS = [-1; N];

fn next(ref int calls) : int {
    calls += 1;
    calls * 10
}

fn sumU8(view [256]u8 a) : int {
    var s = 0;
    for b in a { s += int(b); }
    s
}

fn main() {
    let cpu = Cpu {};
    print("cpu {sumU8(cpu.mem)} {cpu.regs} {cpu.mem.len}");
    print("ab {[u8(0xAB); 5]}");
    print("minus {MINUS[0]} {MINUS[N - 1]} {MINUS.len}");
    let i7 = [i32(7); 20];
    print("small {[7; 3]} large {i7[0]} {i7[19]} {i7.len}");
    let f15 = [1.5; 12];
    let d = [f64(2.25); 9];
    print("floats {[0.0; 4]} {f15[11]} {d[8]} {[true; 3]}");
    var rb = u8(3);
    rb += 4;
    print("runtime byte {[rb; 10]}");
    var calls = 0;
    let once = [next(ref calls); 11];
    print("once calls={calls} {once[0]} {once[10]}");
    let ps = [P { x: 1, y: 2.0 }; 10];
    print("structs {ps[0]} {ps[9]}");
    let name = "ann";
    print("borrowed {[name; 3]} {name}");
    let owned = ["x{calls}"; 12];
    print("owned {owned[0]} {owned[11]} {owned.len}");
    let none = ["dropped{calls}"; 0];
    print("zero {none.len}");
    print("nested {[[1; 4]; 3]}");
    var m = [u8(0); 8];
    m[3] = 9;
    print("mut {m}");
    let List<str> lst = ["a", "b"];
    let lists = [lst; 9];
    print("lists {lists[8]} {[true ? 1 : 2; 2]}");
}
