// time: clocks, instants and sleeping. Durations come from the prelude
// (2.s, 16.ms, 1.5.s).

// Instant is a point on the monotonic clock.
struct Instant {
    int nanos;
}

impl Instant {
    fn elapsed(view self) : Duration -> Duration { nanos: core.nowNanos() - self.nanos };
    fn since(view self, Instant earlier) : Duration -> Duration { nanos: self.nanos - earlier.nanos };
    fn opSub(self, Instant o) : Duration -> Duration { nanos: self.nanos - o.nanos };
    fn opAdd(self, Duration d) : Instant -> Instant { nanos: self.nanos + d.nanos };
}

fn now() : Instant -> Instant { nanos: core.nowNanos() };

// unixMillis is wall-clock time in milliseconds since 1970.
fn unixMillis() : int -> unsafe {
    var [2]int ts;
    core.clock_gettime(0, mem.cast<u8>(mem.addr(ts)));
    ts[0] * 1000 + ts[1] / 1000000
}

// sleep pauses the current task; false if it was cancelled meanwhile.
fn sleep(Duration d) : bool -> core.sleep(d);
