// A Timestamp minus a Duration is t.minus(d): `-` between two Timestamps
// gives the Duration between them.
// error: operator - is not defined for Timestamp and Duration
import std.time;

fn main() {
    let t = time.Timestamp.fromUnix(0);
    let earlier = t - 5.s;
}
