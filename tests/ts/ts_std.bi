// bic ts: std structs of public fields only (time.Date, time.DateTime and
// the time.Time inside it) are plain data, as for std.encoding.json, so
// they are declared after the program's own types; std handles (Shared,
// time.Zone) stay errors (tests/ts/ts_errors.bi).
import std.encoding.json;
import std.time;

// Something on the calendar.
@ts
struct Event {
    str name;
    time.DateTime at;
    time.Date? until;
    List<time.Date> skipped;
}

fn main() {
    let at = time.DateTime.new(2026, 11, 23, 9, 30).expect("valid");
    let e = Event { name: "standup", at: at, until: time.Date.new(2026, 12, 18).expect("valid"), skipped: List<time.Date>() };
    print("Event = {json.encode(e)}");
}
