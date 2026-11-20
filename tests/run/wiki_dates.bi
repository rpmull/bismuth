// The complete program of wiki/Dates-and-Times.md: keep the two in step,
// so the page's code is known to run as printed.
import std.time;

fn main() : void ! time.TimeError {
    // a calendar date, checked: 2023-02-29 would be an error
    let d = time.Date.new(2024, 1, 31)?;
    print("{d} is a {d.weekday()}, day {d.dayOfYear()}, ISO week {d.isoWeek().week}");
    print("a month later: {d.addMonths(1)}; a year after that: {d.addMonths(1).addYears(1)}");

    // an instant: RFC 3339 in, Unix seconds and RFC 3339 out
    let launch = time.Timestamp.parse("2024-03-09T17:00:00Z")?;
    print("launch at {launch.secs} = {launch}");

    // the same instant on the wall clocks of two zones
    let ny = time.Zone.posix("EST5EDT,M3.2.0,M11.1.0")?;
    let local = launch.inZone(ny);
    print("in New York: {local} ({local.abbr()}), {local.strftime("%A %-d %B, %I:%M %p")}");
    print("in India: {launch.inZone(time.Zone.fixed(19800))}");

    // across the spring-forward night: a calendar day is 23 hours here
    let tomorrow = local.addDays(1);
    print("same time tomorrow: {tomorrow} {tomorrow.abbr()}, {(tomorrow - local).nanos / 3600000000000} hours later");

    // 02:30 doesn't exist that night; at() moves it forward by the gap
    let wall = time.DateTime.new(2024, 3, 10, 2, 30)?;
    let r = ny.resolve(wall);
    print("{wall} in New York: {r.kind}, so at() gives {ny.at(wall)}");
}
