// Calendar dates, times of day and wall-clock timestamps.
//
// Dates use the proleptic Gregorian calendar: years before 1582 are counted
// as if the Gregorian rules already applied, year 0 is 1 BC and -1 is 2 BC,
// as in ISO 8601. There are no leap seconds: every day has 86400 seconds,
// as in Unix time. Conversions between dates and day counts are Howard
// Hinnant's days_from_civil and civil_from_days, which need no tables and
// no loops.

const MIN_YEAR = -999999;
const MAX_YEAR = 999999;
const NANOS_PER_SEC = 1000000000;
const SECS_PER_DAY = 86400;

enum TimeError {
    // a field outside its range, as "month 13" or "day 30 of 2023-02"
    OutOfRange(str what),
    // text that isn't the format asked for; why says what was expected
    BadFormat(str text, str why),
    // no zone of that name in the zoneinfo directories
    UnknownZone(str name),
    // a zone file or TZ rule that couldn't be read
    BadZoneData(str name),
}

// floorDiv and floorMod round toward negative infinity, so days and seconds
// before 1970 split into whole days the same way as after it.
fn floorDiv(int a, int b) : int {
    let q = a / b;
    (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
}

fn floorMod(int a, int b) : int { a - floorDiv(a, b) * b }

fn isLeapYear(int year) : bool { (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 }

fn daysInMonth(int year, int month) : int {
    if month == 2 { return isLeapYear(year) ? 29 : 28; }
    if month == 4 || month == 6 || month == 9 || month == 11 { return 30; }
    31
}

fn daysInYear(int year) : int { isLeapYear(year) ? 366 : 365 }

// daysFromCivil counts days from 1970-01-01 to a valid date (negative before).
fn daysFromCivil(int year, int month, int day) : int {
    let y = month <= 2 ? year - 1 : year;
    let era = floorDiv(y, 400);
    let yoe = y - era * 400;
    let mp = month > 2 ? month - 3 : month + 9;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

// civilFromDays is the inverse of daysFromCivil.
fn civilFromDays(int days) : Date {
    let z = days + 719468;
    let era = floorDiv(z, 146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp < 10 ? mp + 3 : mp - 9;
    Date { year: m <= 2 ? yoe + era * 400 + 1 : yoe + era * 400, month: m, day: d }
}

// ---------------------------------------------------------------- names

fn monthName(int month) : str {
    if month < 1 || month > 12 { return "?"; }
    match month {
        1 => "January", 2 => "February", 3 => "March", 4 => "April",
        5 => "May", 6 => "June", 7 => "July", 8 => "August",
        9 => "September", 10 => "October", 11 => "November", _ => "December",
    }
}

fn monthShortName(int month) : str {
    if month < 1 || month > 12 { return "?"; }
    match month {
        1 => "Jan", 2 => "Feb", 3 => "Mar", 4 => "Apr", 5 => "May", 6 => "Jun",
        7 => "Jul", 8 => "Aug", 9 => "Sep", 10 => "Oct", 11 => "Nov", _ => "Dec",
    }
}

enum Weekday { Monday, Tuesday, Wednesday, Thursday, Friday, Saturday, Sunday }

impl Weekday {
    // number is the ISO 8601 number: Monday 1 to Sunday 7.
    fn number(self) : int {
        match self {
            Monday => 1, Tuesday => 2, Wednesday => 3, Thursday => 4,
            Friday => 5, Saturday => 6, Sunday => 7,
        }
    }

    // fromNumber takes an ISO number, wrapping any int into 1 to 7.
    fn fromNumber(int n) : Weekday {
        match floorMod(n - 1, 7) {
            0 => Weekday.Monday, 1 => Weekday.Tuesday, 2 => Weekday.Wednesday,
            3 => Weekday.Thursday, 4 => Weekday.Friday, 5 => Weekday.Saturday,
            _ => Weekday.Sunday,
        }
    }

    fn name(self) : str {
        match self {
            Monday => "Monday", Tuesday => "Tuesday", Wednesday => "Wednesday",
            Thursday => "Thursday", Friday => "Friday", Saturday => "Saturday",
            Sunday => "Sunday",
        }
    }

    fn shortName(self) : str { self.name().sub(0, 3) }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.name()); }
}

// ---------------------------------------------------------------- Date

// IsoWeek is an ISO 8601 week: weeks start on Monday, and week 1 is the one
// holding the year's first Thursday, so early January can belong to the
// previous year's last week and late December to the next year's week 1.
struct IsoWeek {
    int year;
    int week;
}

// Date is a calendar date with no time of day and no zone.
struct Date {
    int year;
    int month = 1;   // 1 to 12
    int day = 1;     // 1 to the month's length
}

impl Date {
    // new checks the fields: the year within MIN_YEAR..MAX_YEAR, the month
    // 1 to 12 and the day within the month.
    fn new(int year, int month, int day) : Date ! TimeError {
        if year < MIN_YEAR || year > MAX_YEAR { return TimeError.OutOfRange("year {year}"); }
        if month < 1 || month > 12 { return TimeError.OutOfRange("month {month}"); }
        if day < 1 || day > daysInMonth(year, month) {
            return TimeError.OutOfRange("day {day} of {year}-{pad2(month)}");
        }
        Date { year: year, month: month, day: day }
    }

    // fromUnixDays gives the date that many days after 1970-01-01.
    fn fromUnixDays(int days) : Date { civilFromDays(days) }

    // fromOrdinal gives day n (1 to 365 or 366) of a year.
    fn fromOrdinal(int year, int n) : Date ! TimeError {
        if n < 1 || n > daysInYear(year) { return TimeError.OutOfRange("day {n} of {year}"); }
        civilFromDays(daysFromCivil(year, 1, 1) + n - 1)
    }

    // fromIsoWeek gives the date of an ISO week's weekday.
    fn fromIsoWeek(int year, int week, Weekday wd) : Date ! TimeError {
        if week < 1 || week > isoWeeksIn(year) { return TimeError.OutOfRange("week {week} of {year}"); }
        // January 4th is always in week 1
        let jan4 = daysFromCivil(year, 1, 4);
        let monday = jan4 - (isoWeekdayOf(jan4) - 1);
        civilFromDays(monday + (week - 1) * 7 + wd.number() - 1)
    }

    fn isValid(view self) : bool {
        self.year >= MIN_YEAR && self.year <= MAX_YEAR && self.month >= 1 && self.month <= 12
            && self.day >= 1 && self.day <= daysInMonth(self.year, self.month)
    }

    // unixDays counts days from 1970-01-01 (negative before it).
    fn unixDays(view self) : int { daysFromCivil(self.year, self.month, self.day) }

    fn weekday(view self) : Weekday { Weekday.fromNumber(isoWeekdayOf(self.unixDays())) }

    // dayOfYear is 1 on January 1st.
    fn dayOfYear(view self) : int { self.unixDays() - daysFromCivil(self.year, 1, 1) + 1 }

    fn isoWeek(view self) : IsoWeek {
        // the week belongs to the year its Thursday is in
        let days = self.unixDays();
        let thu = civilFromDays(days + 4 - isoWeekdayOf(days));
        let n = days + 4 - isoWeekdayOf(days) - daysFromCivil(thu.year, 1, 1);
        IsoWeek { year: thu.year, week: n / 7 + 1 }
    }

    fn isLeapYear(view self) : bool { isLeapYear(self.year) }

    fn daysInMonth(view self) : int { daysInMonth(self.year, self.month) }

    fn addDays(view self, int n) : Date { civilFromDays(self.unixDays() + n) }

    // addMonths moves by calendar months and clamps the day to the new
    // month's length: January 31st plus one month is February 28th or 29th.
    fn addMonths(view self, int n) : Date {
        let total = self.year * 12 + self.month - 1 + n;
        let y = floorDiv(total, 12);
        let m = floorMod(total, 12) + 1;
        let dim = daysInMonth(y, m);
        Date { year: y, month: m, day: self.day > dim ? dim : self.day }
    }

    // addYears clamps February 29th to the 28th in years without one.
    fn addYears(view self, int n) : Date { self.addMonths(n * 12) }

    // daysUntil counts days from self to other (negative if other is earlier).
    fn daysUntil(view self, view Date other) : int { other.unixDays() - self.unixDays() }

    fn at(view self, Time t) : DateTime { DateTime { date: self, time: t } }

    fn atMidnight(view self) : DateTime { DateTime { date: self, time: Time {} } }

    fn opCmp(self, Date o) : int {
        if self.year != o.year { return self.year < o.year ? -1 : 1; }
        if self.month != o.month { return self.month < o.month ? -1 : 1; }
        self.day < o.day ? -1 : (self.day > o.day ? 1 : 0)
    }

    // parse reads an ISO 8601 calendar date, YYYY-MM-DD (years outside
    // 0000 to 9999 take a sign: +10000-01-01, -0001-12-31).
    fn parse(str s) : Date ! TimeError {
        var i = 0;
        let d = scanDate(s, ref i)?;
        if i != s.len() { return TimeError.BadFormat(s, "a date, YYYY-MM-DD"); }
        d
    }

    fn strftime(view self, str pattern) : str {
        var b = StrBuf.new();
        writeStrftime(ref b, self.atMidnight(), 0, "", false, pattern);
        ref b.take()
    }

    // format prints YYYY-MM-DD.
    fn format(view self, ref StrBuf b, str spec) { writeDate(ref b, self); }
}

// isoWeekdayOf gives the ISO weekday number of a unix day: 1970-01-01 was a Thursday.
fn isoWeekdayOf(int days) : int { floorMod(days + 3, 7) + 1 }

// isoWeeksIn is 53 for years whose January 1st is a Thursday, or a
// Wednesday in a leap year; 52 otherwise.
fn isoWeeksIn(int year) : int {
    let wd = isoWeekdayOf(daysFromCivil(year, 1, 1));
    (wd == 4 || (wd == 3 && isLeapYear(year))) ? 53 : 52
}

// ---------------------------------------------------------------- Time

// Time is a time of day, to the nanosecond, with no date and no zone.
struct Time {
    int hour = 0;     // 0 to 23
    int minute = 0;   // 0 to 59
    int second = 0;   // 0 to 59: there are no leap seconds
    int nano = 0;     // 0 to 999999999
}

impl Time {
    fn new(int hour, int minute, int second = 0, int nano = 0) : Time ! TimeError {
        if hour < 0 || hour > 23 { return TimeError.OutOfRange("hour {hour}"); }
        if minute < 0 || minute > 59 { return TimeError.OutOfRange("minute {minute}"); }
        if second < 0 || second > 59 { return TimeError.OutOfRange("second {second}"); }
        if nano < 0 || nano >= NANOS_PER_SEC { return TimeError.OutOfRange("nanosecond {nano}"); }
        Time { hour: hour, minute: minute, second: second, nano: nano }
    }

    // fromSecondOfDay wraps any count of seconds into one day.
    fn fromSecondOfDay(int secs, int nano = 0) : Time {
        let s = floorMod(secs, SECS_PER_DAY);
        Time { hour: s / 3600, minute: s / 60 % 60, second: s % 60, nano: nano }
    }

    fn isValid(view self) : bool {
        self.hour >= 0 && self.hour <= 23 && self.minute >= 0 && self.minute <= 59
            && self.second >= 0 && self.second <= 59 && self.nano >= 0 && self.nano < NANOS_PER_SEC
    }

    fn secondOfDay(view self) : int { self.hour * 3600 + self.minute * 60 + self.second }

    fn opCmp(self, Time o) : int {
        let a = self.secondOfDay();
        let b = o.secondOfDay();
        if a != b { return a < b ? -1 : 1; }
        self.nano < o.nano ? -1 : (self.nano > o.nano ? 1 : 0)
    }

    // parse reads HH:MM, HH:MM:SS or HH:MM:SS.fraction (1 to 9 digits).
    fn parse(str s) : Time ! TimeError {
        var i = 0;
        let t = scanTime(s, ref i, false)?;
        if i != s.len() { return TimeError.BadFormat(s, "a time, HH:MM:SS"); }
        t
    }

    fn strftime(view self, str pattern) : str {
        var b = StrBuf.new();
        writeStrftime(ref b, DateTime { date: Date { year: 1970 }, time: self }, 0, "", false, pattern);
        ref b.take()
    }

    // format prints HH:MM:SS, with a fraction when nano isn't 0.
    fn format(view self, ref StrBuf b, str spec) { writeTime(ref b, self); }
}

// ---------------------------------------------------------------- DateTime

// DateTime is a date and a time of day with no zone: what a wall clock and
// calendar show, which names an instant only once a zone or offset is given.
struct DateTime {
    Date date;
    Time time;
}

impl DateTime {
    fn new(int year, int month, int day, int hour = 0, int minute = 0, int second = 0, int nano = 0) : DateTime ! TimeError {
        DateTime { date: Date.new(year, month, day)?, time: Time.new(hour, minute, second, nano)? }
    }

    // fromUnix gives the date and time of a Unix time read in UTC.
    fn fromUnix(int secs, int nano = 0) : DateTime {
        let days = floorDiv(secs, SECS_PER_DAY);
        DateTime { date: civilFromDays(days), time: Time.fromSecondOfDay(secs - days * SECS_PER_DAY, nano) }
    }

    fn year(view self) : int { self.date.year }
    fn month(view self) : int { self.date.month }
    fn day(view self) : int { self.date.day }
    fn hour(view self) : int { self.time.hour }
    fn minute(view self) : int { self.time.minute }
    fn second(view self) : int { self.time.second }
    fn nano(view self) : int { self.time.nano }
    fn weekday(view self) : Weekday { self.date.weekday() }
    fn dayOfYear(view self) : int { self.date.dayOfYear() }
    fn isoWeek(view self) : IsoWeek { self.date.isoWeek() }

    fn isValid(view self) : bool { self.date.isValid() && self.time.isValid() }

    // unixSeconds reads the date and time as UTC.
    fn unixSeconds(view self) : int { self.date.unixDays() * SECS_PER_DAY + self.time.secondOfDay() }

    // asUtc is the instant this date and time names in UTC.
    fn asUtc(view self) : Timestamp { Timestamp { secs: self.unixSeconds(), nanos: self.time.nano } }

    // withOffset is the instant it names at offset seconds east of UTC.
    fn withOffset(view self, int offset) : Timestamp {
        Timestamp { secs: self.unixSeconds() - offset, nanos: self.time.nano }
    }

    fn addDays(view self, int n) : DateTime { DateTime { date: self.date.addDays(n), time: self.time } }
    fn addMonths(view self, int n) : DateTime { DateTime { date: self.date.addMonths(n), time: self.time } }
    fn addYears(view self, int n) : DateTime { DateTime { date: self.date.addYears(n), time: self.time } }

    // dt + d moves by exact time, as a clock in UTC would.
    fn opAdd(self, Duration d) : DateTime {
        let ts = self.asUtc() + d;
        DateTime.fromUnix(ts.secs, ts.nanos)
    }

    fn minus(view self, Duration d) : DateTime {
        let ts = self.asUtc().minus(d);
        DateTime.fromUnix(ts.secs, ts.nanos)
    }

    // a - b is the time from b to a, both read in the same zone.
    fn opSub(self, DateTime o) : Duration { self.asUtc() - o.asUtc() }

    fn opCmp(self, DateTime o) : int {
        let c = self.date.opCmp(o.date);
        c != 0 ? c : self.time.opCmp(o.time)
    }

    // parse reads YYYY-MM-DDTHH:MM[:SS[.fraction]] (or a space for the T).
    fn parse(str s) : DateTime ! TimeError {
        var i = 0;
        let dt = scanDateTime(s, ref i, false)?;
        if i != s.len() { return TimeError.BadFormat(s, "a date and time, YYYY-MM-DDTHH:MM:SS"); }
        dt
    }

    fn strftime(view self, str pattern) : str {
        var b = StrBuf.new();
        writeStrftime(ref b, self, 0, "", false, pattern);
        ref b.take()
    }

    // format prints YYYY-MM-DDTHH:MM:SS, with a fraction when nano isn't 0.
    fn format(view self, ref StrBuf b, str spec) {
        writeDate(ref b, self.date);
        ref b.writeByte(84);
        writeTime(ref b, self.time);
    }
}

// ---------------------------------------------------------------- Timestamp

// Timestamp is an instant on the wall clock: seconds and nanoseconds since
// 1970-01-01T00:00:00Z, as Unix time counts them (no leap seconds). Unlike
// an Instant it means the same thing in every process and on every
// machine, but the system clock it is read from can jump when it is set
// or synchronized, so measure intervals with time.now() instead.
struct Timestamp {
    int secs;
    int nanos = 0;   // 0 to 999999999, also before 1970
}

impl Timestamp {
    // now reads the system's wall clock.
    fn now() : Timestamp { Timestamp.fromUnixNanos(core.unixNanos()) }

    // fromUnix takes any nanos and carries whole seconds into secs.
    fn fromUnix(int secs, int nanos = 0) : Timestamp {
        Timestamp { secs: secs + floorDiv(nanos, NANOS_PER_SEC), nanos: floorMod(nanos, NANOS_PER_SEC) }
    }

    fn fromUnixMillis(int ms) : Timestamp {
        Timestamp { secs: floorDiv(ms, 1000), nanos: floorMod(ms, 1000) * 1000000 }
    }

    fn fromUnixNanos(int ns) : Timestamp {
        Timestamp { secs: floorDiv(ns, NANOS_PER_SEC), nanos: floorMod(ns, NANOS_PER_SEC) }
    }

    fn unixMillis(view self) : int { self.secs * 1000 + self.nanos / 1000000 }

    // unixNanos overflows (and panics) outside the years 1678 to 2262.
    fn unixNanos(view self) : int { self.secs * NANOS_PER_SEC + self.nanos }

    // utc is the date and time in UTC.
    fn utc(view self) : DateTime { DateTime.fromUnix(self.secs, self.nanos) }

    // inZone is the date and time in a zone, with its offset there.
    fn inZone(view self, view Zone z) : ZonedDateTime { ZonedDateTime.of(self, z) }

    // local is the date and time in the machine's zone (localZone()).
    fn local(view self) : ZonedDateTime { ZonedDateTime.of(self, localZone()) }

    fn opAdd(self, Duration d) : Timestamp {
        let ns = self.nanos + floorMod(d.nanos, NANOS_PER_SEC);
        Timestamp {
            secs: self.secs + floorDiv(d.nanos, NANOS_PER_SEC) + ns / NANOS_PER_SEC,
            nanos: ns % NANOS_PER_SEC,
        }
    }

    fn minus(view self, Duration d) : Timestamp {
        // -d.nanos would overflow for the most negative Duration
        let ns = self.nanos - floorMod(d.nanos, NANOS_PER_SEC);
        Timestamp {
            secs: self.secs - floorDiv(d.nanos, NANOS_PER_SEC) + floorDiv(ns, NANOS_PER_SEC),
            nanos: floorMod(ns, NANOS_PER_SEC),
        }
    }

    // a - b is the time from b to a; it panics on overflow past 292 years.
    fn opSub(self, Timestamp o) : Duration {
        Duration { nanos: (self.secs - o.secs) * NANOS_PER_SEC + (self.nanos - o.nanos) }
    }

    fn opCmp(self, Timestamp o) : int {
        if self.secs != o.secs { return self.secs < o.secs ? -1 : 1; }
        self.nanos < o.nanos ? -1 : (self.nanos > o.nanos ? 1 : 0)
    }

    // parse reads an RFC 3339 date and time with an offset.
    fn parse(str s) : Timestamp ! TimeError {
        let z = parseRfc3339(s)?;
        z.timestamp
    }

    fn rfc3339(view self) : str { "{self}" }

    fn strftime(view self, str pattern) : str {
        var b = StrBuf.new();
        writeStrftime(ref b, self.utc(), 0, "UTC", true, pattern);
        ref b.take()
    }

    // format prints RFC 3339 in UTC: 2024-02-29T12:00:00Z.
    fn format(view self, ref StrBuf b, str spec) {
        writeDateTime(ref b, self.utc());
        ref b.writeByte(90);
    }
}

// hours, days and weeks give Durations of exact time, for the units the
// prelude has no suffix for (it has 2.s, 16.ms and 3.minutes). A day here
// is 86400 seconds: across a DST change, add calendar days with addDays.
fn hours(int n) : Duration { Duration { nanos: n * 3600 * NANOS_PER_SEC } }
fn days(int n) : Duration { Duration { nanos: n * SECS_PER_DAY * NANOS_PER_SEC } }
fn weeks(int n) : Duration { Duration { nanos: n * 7 * SECS_PER_DAY * NANOS_PER_SEC } }
