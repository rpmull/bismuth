import std.esp;
import std.esp.irq;

@cname("__bi_timer_set") extern c fn setTimer(u32 ticks);

struct Count { u32 n; }
fn state() : *Count unsafe { core.static<Count>("test.irq") }

// the machine's clock is the device: it asks again after a while
fn arm() unsafe { setTimer(1000 + state()[0].n % 37); }

@cname("test_onClock") export c fn onClock(*u8 arg) unsafe {
    let s = mem.cast<Count>(arg);
    s[0].n += 1;
    arm();
    irq.wake();
}

fn deep(int n, f32 x) : f32 { if n == 0 { x } else { deep(n - 1, x * 1.5) / 1.5 + f32(n % 3) } }

@noinline
fn trapped(int n) : int {
    if n > 0 { return trapped(n - 1) * 3 + n; }
    var x = 0;
    core.panicTrap(() => { x += 1; });
    x + large(3, 4)
}

@noinline
fn large(int n, int m) : int {
    var [4200]int a;
    a[n] = m;
    a[4199 - n] = n;
    a[n] * 3 + a[4199 - n]
}

fn main() {
    unsafe {
        irq.handle(3, core.fnAddr(onClock), mem.cast<u8>(state()));
        arm();
    }
    var sum = 0;
    var f = 0.0;
    var h = u64(1469598103934665603);
    for i in 0..60000 {
        sum += (i * 7) % 13;
        h = (h ^ u64(i)) * 1099511628211;
        if i % 100 == 0 { f += deep(20, f32(i)); }
    }
    let t = "{sum} {h:x} {f}";
    // calls that a trap returns out of, and frames too large for one entry
    var g = 0;
    for i in 0..20000 { g = g * 31 + trapped(i % 9); }
    print("{g:x}");
    sleep(5.ms);
    print("{t}");
    let n = unsafe { core.atomicLoad(mem.addr(state()[0].n)) };
    print("{n > 100}");
}
