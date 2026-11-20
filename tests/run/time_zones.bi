// std.time's zones: UTC, fixed offsets, POSIX TZ rules, and IANA zones read
// from the TZif fixtures in testdata/ (never the machine's own zone):
// DST gaps and overlaps on both hemispheres, a 30-minute DST, slim, fat and
// version 1 files, and dates before and after each file's table.
//
// testdata/fixtures.zi is the source of the fixtures, compiled with zic:
//   zic -b slim -d zoneinfo fixtures.zi
//   zic -b fat -d zoneinfo-fat fixtures.zi   (America/New_York only kept)
// zoneinfo-v1/America/New_York is the fat file's version 1 part alone.
import std.time;

fn dt(int y, int mo, int d, int h, int mi) : time.DateTime { time.DateTime.new(y, mo, d, h, mi).expect("dt") }

fn zone(str name, str dir = "testdata/zoneinfo") : time.Zone { time.Zone.load(name, dir: dir).expect("zone") }

fn show(view time.Zone z, view time.DateTime local) {
    let r = z.resolve(local);
    let at = z.at(local);
    match r.kind {
        Unique => print("  {local} {z.name()}: unique {r.earlier}, at {at} {at.abbr()} dst {at.isDst()}"),
        Gap => print("  {local} {z.name()}: gap, earlier {r.earlier} later {r.later}, at {at} {at.abbr()}"),
        Overlap => print("  {local} {z.name()}: overlap, earlier {r.earlier.inZone(z)} later {r.later.inZone(z)}, at {at} {at.abbr()}"),
    }
}

fn transitions(view time.Zone z, int fromYear, int toYear) : int {
    var t = dt(fromYear, 1, 1, 0, 0).asUtc();
    let end = dt(toYear, 1, 1, 0, 0).asUtc();
    var n = 0;
    loop {
        let next = z.nextTransition(t);
        if next == null || next >= end { break; }
        t = next;
        n += 1;
    }
    n
}

fn main() {
    let utc = time.Zone.utc();
    let ist = time.Zone.fixed(19800);
    let pst = time.Zone.fixed(-28800);
    let t = time.Timestamp.fromUnix(1709210096);
    print("fixed: {utc} {ist} {pst} {time.Zone.fixed(-17762)}; {t.inZone(utc)} {t.inZone(ist)} {t.inZone(pst)}");
    print("fixed resolve: {ist.at(dt(2024, 2, 29, 18, 4))} {ist.resolve(dt(2024, 2, 29, 18, 4)).kind} {utc.nextTransition(t) == null} {ist.isFixed()}");

    // New York: spring forward 2024-03-10 02:00 EST to 03:00 EDT, fall back 2024-11-03 02:00 EDT to 01:00 EST
    let ny = zone("America/New_York");
    print("{ny}: fixed {ny.isFixed()}");
    for s in ["2024-01-15T12:00:00Z", "2024-07-04T16:00:00Z", "2024-03-10T06:59:59Z", "2024-03-10T07:00:00Z",
              "2024-11-03T05:59:59Z", "2024-11-03T06:00:00Z", "1990-06-01T12:00:00Z", "1975-02-01T12:00:00Z",
              "1974-01-06T12:00:00Z", "2006-04-02T07:00:00Z", "2006-10-29T06:00:00Z", "1883-11-18T16:00:00Z",
              "1800-01-01T00:00:00Z", "2099-07-01T00:00:00Z", "2400-03-12T07:00:00Z", "-0500-01-01T00:00:00Z"] {
        let ts = time.Timestamp.parse(s).expect("ts");
        let z = ts.inZone(ny);
        let info = ny.infoAt(ts);
        print("  {s} -> {z} {z.abbr()} dst {info.dst} offset {info.seconds}");
    }
    show(ny, dt(2024, 3, 10, 1, 59));
    show(ny, dt(2024, 3, 10, 2, 0));
    show(ny, dt(2024, 3, 10, 2, 30));
    show(ny, dt(2024, 3, 10, 3, 0));
    show(ny, dt(2024, 11, 3, 0, 59));
    show(ny, dt(2024, 11, 3, 1, 0));
    show(ny, dt(2024, 11, 3, 1, 30));
    show(ny, dt(2024, 11, 3, 2, 0));
    show(ny, dt(1975, 2, 23, 2, 30));
    show(ny, dt(2050, 3, 13, 2, 30));
    show(ny, dt(2050, 11, 6, 1, 30));

    let from = time.Timestamp.parse("2024-01-01T00:00:00Z").expect("ts");
    let first = ny.nextTransition(from) ?? from;
    let second = ny.nextTransition(first) ?? from;
    print("next transitions after {from}: {first.inZone(ny)}, {second.inZone(ny)}");
    print("transitions 2000 to 2030: {transitions(ny, 2000, 2030)}; 1970 to 1990: {transitions(ny, 1970, 1990)}");

    // calendar days and exact durations differ across a DST change
    let before = ny.at(dt(2024, 3, 9, 12, 0));
    let nextDay = before.addDays(1);
    let plus24 = before + time.hours(24);
    print("day after {before}: {nextDay} ({(nextDay - before).nanos / 3600000000000} h); 24 h later: {plus24}");
    let fall = ny.at(dt(2024, 11, 2, 12, 0));
    print("day after {fall}: {fall.addDays(1)} ({(fall.addDays(1) - fall).nanos / 3600000000000} h); a month on: {fall.addMonths(1)}");
    print("2024-01-31 +1 month in NY: {ny.at(dt(2024, 1, 31, 2, 30)).addMonths(1)}; 2024-02-29 +1 year: {ny.at(dt(2024, 2, 29, 9, 0)).addYears(1)}");

    // slim (rule after 2007), fat (table to 2037) and version 1 (32-bit table) files agree
    let fat = zone("America/New_York", "testdata/zoneinfo-fat");
    let v1 = zone("America/New_York", "testdata/zoneinfo-v1");
    let rule = time.Zone.posix("EST5EDT,M3.2.0,M11.1.0").expect("rule");
    var diffFat = 0;
    var diffV1 = 0;
    var diffRule = 0;
    var checked = 0;
    var s = dt(1902, 1, 1, 0, 0).unixSeconds();
    let stop = dt(2037, 12, 31, 0, 0).unixSeconds();
    while s < stop {
        let ts = time.Timestamp.fromUnix(s);
        let off = ny.offsetAt(ts);
        if fat.offsetAt(ts) != off { diffFat += 1; }
        if v1.offsetAt(ts) != off { diffV1 += 1; }
        if s >= dt(2007, 1, 1, 0, 0).unixSeconds() && rule.offsetAt(ts) != off { diffRule += 1; }
        checked += 1;
        s += 3593;
    }
    print("compared {checked} instants: fat differs {diffFat}, v1 differs {diffV1}, TZ rule after 2007 differs {diffRule}");
    print("fat transitions 2000 to 2030: {transitions(fat, 2000, 2030)}; v1 2030 to 2037: {transitions(v1, 2030, 2037)}");

    // London: GMT and BST, changing at 01:00 UTC
    let london = zone("Europe/London");
    show(london, dt(2024, 3, 31, 1, 30));
    show(london, dt(2024, 10, 27, 1, 30));
    show(london, dt(2024, 6, 1, 12, 0));
    show(london, dt(1990, 9, 30, 1, 30));
    let meeting = ny.at(dt(2024, 3, 20, 9, 0));
    print("9:00 in New York on 2024-03-20 is {meeting.withZone(london)} in London, {meeting.withZone(ist)} at +05:30");

    // Lord Howe: southern hemisphere, and DST of half an hour
    let lh = zone("Australia/Lord_Howe");
    show(lh, dt(2024, 4, 7, 1, 45));
    show(lh, dt(2024, 10, 6, 2, 15));
    show(lh, dt(2024, 1, 1, 12, 0));
    show(lh, dt(2024, 7, 1, 12, 0));
    print("lord howe transitions 2024: {transitions(lh, 2024, 2025)}");

    // Kolkata: no DST at all
    let kol = zone("Asia/Kolkata");
    show(kol, dt(2024, 3, 10, 2, 30));
    print("kolkata next transition: {kol.nextTransition(from) == null}");

    // POSIX TZ rules, as TZ or a TZif footer holds them
    for r in ["CET-1CEST,M3.5.0,M10.5.0/3", "<+0330>-3:30", "AEST-10AEDT,M10.1.0,M4.1.0/3", "IST-5:30",
              "EST5EDT", "<-03>3<-02>,M3.5.0/-2,M10.5.0/-1", "XXX3YYY,J60/0,J300/0", "XXX3YYY,59/0,299/0"] {
        let z = time.Zone.posix(r).expect("rule");
        let jan = z.at(dt(2024, 1, 15, 12, 0));
        let jul = z.at(dt(2024, 7, 15, 12, 0));
        let next = z.nextTransition(from);
        print("  {r}: jan {jan} {jan.abbr()}, jul {jul} {jul.abbr()}, next {next != null ? "{next.inZone(z)}" : "none"}");
    }
    for r in ["", "E5", "EST", "EST5EDT,M3.2.0", "EST5EDT,M13.1.0,M11.1.0", "EST5EDT,M3.2.0,M11.1.0junk", "<+05"] {
        print("  rule [{r}]: {time.Zone.posix(r).isErr()}");
    }

    // names that can't be loaded
    match time.Zone.load("Mars/Olympus_Mons", dir: "testdata/zoneinfo") {
        Ok(z) => print("??? {z}"),
        Err(e) => print("unknown: {e}"),
    }
    print("refused: {time.Zone.load("../time_zones.bi", dir: "testdata/zoneinfo").isErr()} {time.Zone.load("/etc/passwd").isErr()}");
    match time.Zone.load("fixtures.zi", dir: "testdata") {
        Ok(z) => print("??? {z}"),
        Err(e) => print("not a zone file: {e}"),
    }
    var junk = List<u8>();
    for b in "TZif2 but not really".bytes() { ref junk.push(b); }
    print("bad data: {time.Zone.fromTzif("junk", junk).isErr()}");

    // the machine's zone exists and gives a sane offset (its value varies)
    let local = time.localZone();
    let off = local.offsetAt(time.Timestamp.now());
    print("local zone sane: {off >= -50400 && off <= 50400} {time.Timestamp.now().local().year() >= 2020}");
}
