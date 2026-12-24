# Dates and times

`std.time` has two kinds of time, and keeping them apart avoids most
date bugs:

- **The monotonic clock** (`time.now() : Instant`) only moves forward, at a
  steady rate, from some point in the past that means nothing outside the
  process. Use it to measure how long something took, for timeouts and for
  frame loops.
- **The wall clock** (`time.Timestamp.now()`) is the system's idea of the
  current date and time: Unix seconds since 1970-01-01T00:00:00Z. It means
  the same thing on every machine, so it is what you store, send and show,
  but it can jump backwards or forwards when the clock is set or
  synchronized. Never subtract two wall-clock readings to time something.

On top of the wall clock are calendar types: `Date`, `Time`, `DateTime`
(a date and a time with no zone, what a calendar and a wall clock show),
`Zone` and `ZonedDateTime` (an instant read in a zone). All of them use the
proleptic Gregorian calendar with no leap seconds, as ISO 8601 and Unix
time do.

```bismuth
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
```

```
2024-01-31 is a Wednesday, day 31, ISO week 5
a month later: 2024-02-29; a year after that: 2025-02-28
launch at 1710003600 = 2024-03-09T17:00:00Z
in New York: 2024-03-09T12:00:00-05:00 (EST), Saturday 9 March, 12:00 PM
in India: 2024-03-09T22:30:00+05:30
same time tomorrow: 2024-03-10T12:00:00-04:00 EDT, 23 hours later
2024-03-10T02:30:00 in New York: Gap, so at() gives 2024-03-10T03:30:00-04:00
```

The example uses a POSIX rule for New York so it prints the same on every
machine. A real program loads the zone from the IANA database, which also
knows the zone's history:

```bismuth
let ny = time.Zone.load("America/New_York")?;     // /usr/share/zoneinfo/America/New_York
let here = time.localZone();                      // TZ, /etc/localtime, or Windows' setting
print("{time.Timestamp.now().inZone(here)}");
```

`Zone.load(name, dir = "")` looks in `dir`, else the directory in
`ZONEINFO`, else `/usr/share/zoneinfo` and the other usual places.
Windows has no zone files, so there it needs `dir` or `ZONEINFO`;
`"UTC"` loads anywhere. `localZone()` never fails: what it can't read
gives UTC. `Zone.utc()`, `Zone.fixed(secs)`, `Zone.posix(rule)` and
`Zone.fromTzif(name, bytes)` make zones without files.

## Converting

| Call | Gives |
|---|---|
| `Timestamp.fromUnix(secs, nanos)`, `fromUnixMillis(ms)`, `ts.unixMillis()`, `ts.secs` | to and from Unix time |
| `ts.utc()`, `ts.inZone(zone)`, `ts.local()` | the `DateTime` in UTC, or a `ZonedDateTime` |
| `dt.asUtc()`, `dt.withOffset(secs)`, `zone.at(dt)` | a `DateTime` back to an instant |
| `zoned.timestamp`, `zoned.local`, `zoned.offset`, `zoned.withZone(z)` | a `ZonedDateTime`'s parts, or the same instant elsewhere |
| `date.at(time)`, `date.atMidnight()`, `dt.date`, `dt.time` | dates and times of day together and apart |

Errors are `time.TimeError`: `OutOfRange(what)`, `BadFormat(text, why)`,
`UnknownZone(name)` and `BadZoneData(name)`.

## Calendar arithmetic

| Call | Gives |
|---|---|
| `d.addDays(n)` | n days on; negative goes back |
| `d.addMonths(n)` | the same day n months on, clamped to the month's length: January 31st plus one month is February 29th in 2024 and the 28th in 2023 |
| `d.addYears(n)` | February 29th becomes the 28th in a year without one |
| `a.daysUntil(b)` | whole days from a to b |
| `d.weekday()`, `d.dayOfYear()`, `d.isoWeek()` | `Weekday.Monday` to `Sunday`; 1 to 366; an `IsoWeek { year, week }` whose year can differ from the date's at New Year |
| `time.isLeapYear(y)`, `time.daysInMonth(y, m)` | every 4th year, except centuries, except every 400th: 1900 wasn't, 2000 was |

## Exact time and calendar time

Two kinds of "later" differ whenever a zone changes its offset:

- `zoned + time.hours(24)` (or `+ 90.minutes`, `+ time.days(1)`) is exact
  time: 86400 seconds after, whatever the clocks say.
- `zoned.addDays(1)` is calendar time: the same wall-clock time on the next
  day, which is 23 or 25 hours later across a DST change.

`a - b` between two `Timestamp`s, `DateTime`s or `ZonedDateTime`s is the
`Duration` between them; to go back by a `Duration`, use `t.minus(d)`.

## Gaps and overlaps

When clocks spring forward, a stretch of wall-clock times never happens;
when they fall back, a stretch happens twice. `zone.resolve(dateTime)`
says which: `Unique`, `Gap` or `Overlap`, with the `earlier` and `later`
instants. `zone.at(dateTime)` picks for you, as most calendar software
does: a time in a gap moves forward by the gap's length, and a time in an
overlap takes the earlier instant (still on daylight time).

## Text

`print` shows every type in ISO 8601 / RFC 3339 form: `2024-02-29`,
`09:05:07.12`, `2024-02-29T09:05:07.12`, `2024-02-29T09:05:07Z` for a
`Timestamp`, and `2024-02-29T09:05:07-05:00` for a `ZonedDateTime`.
`time.parseRfc3339(s)`, `Timestamp.parse`, `Date.parse`, `Time.parse` and
`DateTime.parse` read them back. For other layouts, `strftime` takes the
usual `%` directives (English month and day names only); the full list is
in [`docs/stdlib.md`](../docs/stdlib.md#time).

## Command-line programs

[Command-line flags](Command-Line-Flags.md) shows `std.cli`. To take a date
on the command line, declare a flag such as `--since` as a string and read
it with `time.Date.parse`.
