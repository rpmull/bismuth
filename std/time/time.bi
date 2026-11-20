// time: clocks, instants and sleeping; calendar dates and times
// (civil.bi), time zones (zone.bi) and their text forms (format.bi).
// Durations come from the prelude (2.s, 16.ms, 1.5.s).
//
// There are two clocks. The monotonic clock (now, Instant) never goes back
// and its zero means nothing outside the process: measure intervals with
// it. The wall clock (Timestamp.now, unixMillis) is Unix time, the same on
// every machine, but the system may step it either way at any moment:
// store and show it, never time anything with it.

// Instant is a point on the monotonic clock.
struct Instant {
    int nanos;
}

impl Instant {
    fn elapsed(view self) : Duration { Duration { nanos: core.nowNanos() - self.nanos } }
    fn since(view self, Instant earlier) : Duration { Duration { nanos: self.nanos - earlier.nanos } }
    fn opSub(self, Instant o) : Duration { Duration { nanos: self.nanos - o.nanos } }
    fn opAdd(self, Duration d) : Instant { Instant { nanos: self.nanos + d.nanos } }
}

fn now() : Instant { Instant { nanos: core.nowNanos() } }

// unixMillis is wall-clock time in milliseconds since 1970.
fn unixMillis() : int { core.unixNanos() / 1000000 }

// sleep pauses the current task; false if it was cancelled meanwhile.
fn sleep(Duration d) : bool { core.sleep(d) }
