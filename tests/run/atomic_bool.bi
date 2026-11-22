// Atomic<T> holds bools and other plain values of up to 8 bytes, and a
// narrow integer that wraps still compares equal in compareSwap (#342)
enum Phase { Idle, Busy, Done }

fn main() {
    let a = Atomic<bool>(false);
    a.store(true);
    print("{a.load()} {a.swap(false)} {a.load()} {a.compareSwap(false, true)} {a}");
    let b = Atomic<u8>(255);
    print("{b.add(1)} {b.load()} {b.compareSwap(0, 7)} {b.load()} {b.sub(8)} {b.load()}");
    let c = Atomic<i32>(-1);
    print("{c.add(1)} {c.load()} {c.sub(2)} {c.load()} {c.compareSwap(-2, 5)} {c.load()}");
    let d = Atomic<u64>(u64.max);
    print("{d.add(2)} {d.load()} {d.sub(1)} {d.load()}");
    let e = Atomic<f64>(1.5);
    e.store(2.25);
    print("{e.load()} {e.compareSwap(2.25, 3.0)} {e.load()}");
    let p = Atomic<Phase>(.Idle);
    print("{p.compareSwap(.Idle, .Busy)} {p.load()}");
    let flag = Atomic<bool>(false);
    let t = spawn setFlag(flag);
    await t;
    print("{flag.load()}");
}

fn setFlag(Atomic<bool> f) { f.store(true); }
