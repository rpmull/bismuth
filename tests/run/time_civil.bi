// std.time's calendar: the proleptic Gregorian conversions, leap years
// (1900 isn't one, 2000 is), weekdays, ISO weeks, month arithmetic with
// clamping, Unix timestamps and durations. Fixed instants only.
import std.time;

fn date(int y, int m, int d) : time.Date { time.Date.new(y, m, d).expect("valid date") }

fn main() {
    // leap years: every 4th, except centuries, except every 400th
    for y in [1900, 2000, 2023, 2024, 2100, 2400, 0, -4, -100] {
        print("leap {y}: {time.isLeapYear(y)} feb has {time.daysInMonth(y, 2)} days");
    }
    for d in [date(1970, 1, 1), date(1969, 12, 31), date(2000, 2, 29), date(2000, 3, 1), date(1900, 2, 28),
              date(1900, 3, 1), date(2024, 2, 29), date(1, 1, 1), date(0, 2, 29), date(-1, 12, 31), date(9999, 12, 31)] {
        print("{d}: day {d.unixDays()} {d.weekday()} doy {d.dayOfYear()} week {d.isoWeek().year}-W{d.isoWeek().week}");
    }
    // February 29th exists only in leap years
    for t in [(1900, 2, 29), (2000, 2, 29), (2100, 2, 29), (2023, 2, 29), (2024, 2, 30), (2024, 13, 1), (2024, 4, 31), (2024, 0, 1)] {
        let (y, m, d) = t;
        match time.Date.new(y, m, d) {
            Ok(v) => print("new {y}-{m}-{d}: {v}"),
            Err(e) => print("new {y}-{m}-{d}: {e}"),
        }
    }

    // round trips over two million years, and a day-by-day walk from 1900 to 2100
    var bad = 0;
    var n = -400000000;
    while n < 400000000 {
        if time.Date.fromUnixDays(n).unixDays() != n { bad += 1; }
        n += 3989;
    }
    var walk = date(1900, 1, 1);
    var days = walk.unixDays();
    var count = 0;
    var leapDays = 0;
    while walk.year < 2101 {
        if walk.unixDays() != days || !walk.isValid() { bad += 1; }
        if walk.month == 2 && walk.day == 29 { leapDays += 1; }
        walk = walk.addDays(1);
        days += 1;
        count += 1;
    }
    print("round trips bad {bad}; 1900 to 2100 has {count} days, {leapDays} of them February 29th");

    // weekdays and ISO weeks at the year edges
    for d in [date(2021, 1, 3), date(2021, 1, 4), date(2024, 12, 30), date(2026, 1, 1), date(2008, 12, 29),
              date(2010, 1, 3), date(2020, 12, 31), date(1900, 1, 1)] {
        let w = d.isoWeek();
        print("{d} {d.weekday().shortName()} #{d.weekday().number()}: ISO {w.year}-W{w.week}");
    }
    print("2020-W53-7 is {time.Date.fromIsoWeek(2020, 53, time.Weekday.Sunday).expect("week")}");
    print("2021-W53 {time.Date.fromIsoWeek(2021, 53, time.Weekday.Monday).isErr()}");
    print("2000 day 60 is {time.Date.fromOrdinal(2000, 60).expect("doy")}, 1900 day 60 is {time.Date.fromOrdinal(1900, 60).expect("doy")}");
    print("days in 1900 {time.daysInYear(1900)}, 2000 {time.daysInYear(2000)}");

    // months clamp the day; years clamp February 29th
    print("2024-01-31 +1 month: {date(2024, 1, 31).addMonths(1)}");
    print("2023-01-31 +1 month: {date(2023, 1, 31).addMonths(1)}");
    print("1900-01-31 +1 month: {date(1900, 1, 31).addMonths(1)}");
    print("2000-01-31 +1 month: {date(2000, 1, 31).addMonths(1)}");
    print("2024-03-31 -1 month: {date(2024, 3, 31).addMonths(-1)}");
    print("2024-05-15 -17 months: {date(2024, 5, 15).addMonths(-17)}");
    print("2024-02-29 +1 year: {date(2024, 2, 29).addYears(1)}, +4: {date(2024, 2, 29).addYears(4)}");
    print("1896-02-29 +4 years: {date(1896, 2, 29).addYears(4)}");
    print("2024-12-31 +1 day: {date(2024, 12, 31).addDays(1)}, 2025-03-01 -1 day: {date(2025, 3, 1).addDays(-1)}");
    print("1999-12-31 to 2000-12-31: {date(1999, 12, 31).daysUntil(date(2000, 12, 31))} days");
    print("compare {date(2024, 2, 29) < date(2024, 3, 1)} {date(2024, 3, 1) == date(2024, 3, 1)} {date(2025, 1, 1) > date(2024, 12, 31)}");

    // times of day
    for t in [(0, 0, 0, 0), (23, 59, 59, 999999999), (24, 0, 0, 0), (12, 60, 0, 0), (12, 0, 60, 0), (1, 2, 3, 1000000000)] {
        let (h, m, s, ns) = t;
        match time.Time.new(h, m, s, ns) {
            Ok(v) => print("time {h}:{m}:{s}.{ns}: {v} second {v.secondOfDay()}"),
            Err(e) => print("time {h}:{m}:{s}.{ns}: {e}"),
        }
    }
    print("second 90061 of a day: {time.Time.fromSecondOfDay(90061)}, -1: {time.Time.fromSecondOfDay(-1)}");

    // Unix timestamps, before and after 1970
    for s in [0, -1, 951782400, 951868799, -2208988800, 1709210096, 253402300799, -62135596800, 4102444800] {
        let ts = time.Timestamp.fromUnix(s);
        print("unix {s}: {ts.utc()} {ts.utc().weekday()} -> {ts.utc().unixSeconds() == s}");
    }
    let t0 = time.Timestamp.fromUnix(1709210096, 123456789);
    print("ts {t0} millis {t0.unixMillis()} nanos {t0.unixNanos()}");
    print("from millis {time.Timestamp.fromUnixMillis(-1)}, from nanos {time.Timestamp.fromUnixNanos(-1500000000)}");
    print("carry {time.Timestamp.fromUnix(10, -1)} {time.Timestamp.fromUnix(10, 2500000000)}");
    print("+90m {t0 + 90.minutes} -1s {t0.minus(1.s)} -1.2s {t0.minus(1200.ms)} +2d {t0 + time.days(2)}");
    let t1 = time.Timestamp.fromUnix(1709210096 + 3600, 0);
    print("diff {(t1 - t0).nanos} ns, {(t0 - t1).millis()} ms, order {t0 < t1} {t1 > t0} {t0 == t0}");
    print("hours {time.hours(3).nanos / 1000000000} s, weeks {time.weeks(2).nanos / 1000000000} s");

    // date-times move by exact time across days, months and leap days
    let dt = time.DateTime.new(2024, 2, 28, 23, 30).expect("dt");
    print("{dt} +1h = {dt + 1.minutes * 60}; +1d = {dt.addDays(1)}; -24h = {dt.minus(time.hours(24))}");
    let dt2 = time.DateTime.new(1900, 2, 28, 23, 30).expect("dt");
    print("{dt2} +1h = {dt2 + time.hours(1)}");
    print("dt span {(dt.addMonths(1) - dt).nanos / 3600000000000} h; as UTC {dt.asUtc()}; at +05:30 {dt.withOffset(19800)}");
    print("parts {dt.year()} {dt.month()} {dt.day()} {dt.hour()} {dt.minute()} {dt.second()} {dt.nano()} {dt.dayOfYear()}");
    print("bad dt {time.DateTime.new(2023, 2, 29, 12).isErr()} {time.DateTime.new(2024, 2, 29, 12, 61).isErr()}");

    // the wall clock is past 2020 (its exact reading varies)
    print("wall clock sane {time.Timestamp.now().secs > 1577836800} {time.Timestamp.now().utc().year() >= 2020}");
}
