// std.time's text forms: RFC 3339 / ISO 8601 parsing and printing, and
// the strftime subset. Fixed instants and offsets only.
import std.time;

fn main() {
    // printing: fractions without trailing zeros, expanded years with a sign
    let dt = time.DateTime.new(2024, 2, 29, 9, 5, 7, 120000000).expect("dt");
    print("{dt.date} | {dt.time} | {dt} | {dt.asUtc()}");
    print("{time.DateTime.new(2024, 1, 2, 3, 4, 5).expect("dt")} {time.Time.new(1, 2, 3, 400).expect("t")}");
    print("{time.Date.new(12345, 6, 7).expect("d")} {time.Date.new(-44, 3, 15).expect("d")} {time.Date.new(33, 1, 1).expect("d")}");

    // RFC 3339, and the ISO 8601 forms it is parsed with
    for s in ["2024-02-29T12:30:45Z", "2024-02-29t12:30:45.5z", "2024-02-29 12:30:45.123456789+05:30",
              "1999-12-31T23:59:59-08:00", "2024-02-29T12:30:45.1234567891-00:00", "2024-02-29T12:30:45,25+0100",
              "2024-02-29T12:30:45+01", "1900-02-28T23:00:00-04:56", "+12345-01-01T00:00:00Z", "-0044-03-15T12:00:00Z"] {
        match time.parseRfc3339(s) {
            Ok(z) => print("ok  {s} -> {z} = {z.timestamp} offset {z.offset} zone {z.zone.name()}"),
            Err(e) => print("bad {s}: {e}"),
        }
    }
    for s in ["", "2024-02-29", "2024-02-29T12:30Z", "2024-02-30T12:30:00Z", "1900-02-29T00:00:00Z", "2024-02-29T24:00:00Z",
              "2024-02-29T23:59:60Z", "2024-2-29T12:30:00Z", "2024-02-29T12:30:00", "2024-02-29T12:30:00+24:00",
              "2024-02-29T12:30:00.Z", "2024-02-29T12:30:00Z junk", "2024-02-29X12:30:00Z", "+123-01-01T00:00:00Z"] {
        match time.parseRfc3339(s) {
            Ok(z) => print("ok  [{s}] -> {z}"),
            Err(e) => print("bad [{s}]: {e}"),
        }
    }
    print("timestamp {time.Timestamp.parse("2000-02-29T00:00:00.001+01:00").expect("ts").unixMillis()}");
    print("rfc3339 {time.Timestamp.fromUnix(-1, 5).rfc3339()} {time.parseRfc3339("2024-06-01T08:00:00-03:30").expect("z").rfc3339()}");

    // dates, times and zone-less date-times
    print("date {time.Date.parse("2000-02-29").expect("d")} {time.Date.parse("1900-02-29").isErr()} {time.Date.parse("2000-02-29T00:00").isErr()}");
    print("time {time.Time.parse("07:08").expect("t")} {time.Time.parse("07:08:09.010").expect("t")} {time.Time.parse("7:08").isErr()}");
    print("datetime {time.DateTime.parse("2024-02-29T07:08").expect("dt")} {time.DateTime.parse("2024-02-29 07:08:09").expect("dt")} {time.DateTime.parse("2024-02-29T07:08Z").isErr()}");
    match time.Date.parse("2024/02/29") {
        Ok(d) => print("??? {d}"),
        Err(e) => print("date error: {e}"),
    }

    // strftime: every directive of the subset
    let z = time.parseRfc3339("2024-03-05T07:08:09.123456789-05:00").expect("z");
    print(z.strftime("%Y-%m-%d %H:%M:%S %z %:z %Z|%y %C %e %j %I %p|%L %f %N|%a %A %b %h %B|%u %w %V %G|%F %T %R|%s|%-d/%-m %-H:%M|%%|%Q|%n%t|"));
    let pm = time.DateTime.new(2021, 1, 3, 23, 0).expect("dt");
    print(pm.strftime("%A %d %B %Y, %I:%M %p, ISO %G-W%V-%u, day %j, %s"));
    let noon = time.DateTime.new(2024, 12, 30, 12, 0).expect("dt");
    print(noon.strftime("%a %e %b: %I %p, ISO %G-W%V, zone [%z%Z]"));
    print(time.Date.new(2000, 2, 29).expect("d").strftime("%A %-d %B %Y (day %j of a leap year)"));
    print(time.Time.new(0, 30).expect("t").strftime("%I:%M %p"));
    print(time.Timestamp.fromUnix(0).strftime("%c? %F %T %Z %z %s"));
    for m in 1..=12 {
        printRaw("{time.monthShortName(m)}{m < 12 ? " " : "\n"}");
    }
    for n in 1..=7 {
        printRaw("{time.Weekday.fromNumber(n).name()}{n < 7 ? " " : "\n"}");
    }
}
