// startThreadStack gives a thread a stack of the size asked for, for
// recursion deeper than the default stack holds (#259).
fn cell() : *int unsafe { mem.cast<int>(core.static<[1]int>("ts.result")) }

fn depth(int n) : int {
    var [512]u8 pad;
    pad[n % 512] = u8.wrap(n);
    if n == 0 { return int(pad[0]); }
    depth(n - 1) + 1
}

// about 100 MB of frames: more than any default thread stack
fn deep() unsafe { core.atomicStore(cell(), depth(200000)); }
fn shallow() unsafe { core.atomicStore(cell(), depth(1000)); }

fn wait() : int unsafe {
    loop {
        let v = core.atomicLoad(cell());
        if v != 0 {
            core.atomicStore(cell(), 0);
            return v;
        }
        if !sleep(1.ms) { return -1; }
    }
}

fn main() {
    unsafe {
        startThreadStack(deep, 256 * 1048576);
        print("deep {wait()}");
        startThreadStack(shallow, 0);
        print("default {wait()}");
    }
}
