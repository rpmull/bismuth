// Time zones: UTC, fixed offsets, IANA zones from TZif files (RFC 8536)
// and POSIX TZ rules, and dates and times in them (ZonedDateTime).
//
// The machine's own zone, and where zone files live, are per OS:
// zone_unix.bi and zone_windows.bi.

import std.io.fs;
import std.os;

// ZoneOffset is what a zone's clocks read at some instant: the offset from
// UTC in seconds (east positive), whether it is daylight saving time, and
// the abbreviation (EST, CEST, +0530).
struct ZoneOffset {
    int seconds;
    bool dst = false;
    str abbr = "";
}

// RuleDate is a POSIX TZ rule's day: Jn (kind 0, day n of 1 to 365, never
// counting February 29th), n (kind 1, day n of 0 to 365) or Mm.w.d (kind
// 2, weekday d, 0 Sunday, of week w, 5 the last, of month m).
struct RuleDate {
    int kind;
    int n = 0;
    int month = 0;
    int week = 0;
    int weekday = 0;
}

// PosixRule is a TZ string such as EST5EDT,M3.2.0,M11.1.0: what TZif files
// give for times after their last transition, and what TZ may hold.
struct PosixRule {
    ZoneOffset std;
    bool hasDst = false;
    ZoneOffset dst;
    RuleDate start;
    int startTime = 7200;   // seconds after midnight, standard time
    RuleDate end;
    int endTime = 7200;     // seconds after midnight, daylight time
}

struct ZoneData {
    str name;
    List<int> trans;          // transition instants, ascending Unix seconds
    List<u8> kinds;           // the offset each transition starts, in offsets
    List<ZoneOffset> offsets;
    PosixRule? rule;          // after the last transition
}

// Zone is a time zone. A fixed offset (UTC included) is held inline;
// a named zone shares its transition table, so copying a Zone is cheap.
struct Zone {
    priv Shared<ZoneData>? data = null;
    priv int fixed = 0;
}

// LocalKind says how a zone's wall-clock reading maps to instants.
enum LocalKind {
    Unique,    // one instant
    Gap,       // none: the clocks jumped over it (spring forward)
    Overlap,   // two: the clocks ran through it twice (fall back)
}

// LocalResult is a wall-clock reading resolved in a zone. For Unique,
// earlier and later are the same. For Overlap they are the two instants
// with that reading. For Gap, earlier is the reading taken with the offset
// after the jump and later with the one before it: for a jump from 02:00
// to 03:00, 02:30 gives the instants shown as 01:30 and 03:30.
struct LocalResult {
    LocalKind kind;
    Timestamp earlier;
    Timestamp later;
}

impl Zone {
    fn utc() : Zone { Zone { fixed: 0 } }

    // fixed is a zone always offset seconds east of UTC (negative west).
    fn fixed(int offset) : Zone { Zone { fixed: offset } }

    // load reads an IANA zone ("Europe/Paris") from a TZif file: from dir
    // when given, else from the ZONEINFO directory when that variable is
    // set, else from the system's zoneinfo (/usr/share/zoneinfo on Linux
    // and macOS; Windows has none, so give a dir or ZONEINFO there). "UTC"
    // is known without a file.
    fn load(str name, str dir = "") : Zone ! TimeError {
        if name.isEmpty() || name.startsWith("/") || name.startsWith("\\") || name.contains("..") {
            return TimeError.UnknownZone(name);
        }
        if dir != "" { return loadZoneFile(name, joinPath(dir, name)); }
        let env = os.env("ZONEINFO");
        if env != null && env != "" {
            let z = loadZoneFile(name, joinPath(env, name));
            if z.isOk() { return z; }
        }
        for d in sysZoneDirs() {
            let path = joinPath(d, name);
            if fs.exists(path) { return loadZoneFile(name, path); }
        }
        if name == "UTC" || name == "Etc/UTC" || name == "Zulu" { return Zone.utc(); }
        TimeError.UnknownZone(name)
    }

    // fromTzif reads a zone from the bytes of a TZif file (versions 1 to 4).
    fn fromTzif(str name, view List<u8> bytes) : Zone ! TimeError {
        Zone { data: Shared<ZoneData>.new(parseTzif(name, bytes)?) }
    }

    // posix makes a zone from a POSIX TZ rule, such as
    // CET-1CEST,M3.5.0,M10.5.0/3 (note the sign: hours west of UTC).
    fn posix(str rule) : Zone ! TimeError {
        let r = parsePosixRule(rule)?;
        Zone { data: new ZoneData { name: rule, trans: List<int>(), kinds: List<u8>(), offsets: [r.std], rule: r } }
    }

    // name is the IANA name, the TZ rule, or +HH:MM for a fixed offset
    // ("UTC" for offset 0).
    fn name(view self) : str {
        let d = self.data;
        if d != null { return d.name; }
        fixedName(self.fixed)
    }

    fn isFixed(view self) : bool { self.data == null }

    // offsetAt is the offset from UTC in seconds at an instant.
    fn offsetAt(view self, view Timestamp t) : int { self.offsetAtSecs(t.secs) }

    // infoAt is the offset, DST flag and abbreviation at an instant.
    fn infoAt(view self, view Timestamp t) : ZoneOffset {
        let d = self.data;
        if d == null { return ZoneOffset { seconds: self.fixed, abbr: fixedName(self.fixed) }; }
        let secs = t.secs;
        let n = d.trans.len();
        if n == 0 || secs >= d.trans[n - 1] {
            let r = d.rule;
            if r != null && (n == 0 || secs > d.trans[n - 1]) { return ruleInfo(r, secs); }
            if n == 0 { return d.offsets[0]; }
        }
        let i = findTransition(d.trans, secs);
        if i < 0 { return d.offsets[0]; }
        d.offsets[int(d.kinds[i])]
    }

    priv fn offsetAtSecs(view self, int secs) : int {
        let d = self.data;
        if d == null { return self.fixed; }
        let n = d.trans.len();
        if n == 0 || secs >= d.trans[n - 1] {
            let r = d.rule;
            if r != null && (n == 0 || secs > d.trans[n - 1]) { return ruleOffset(r, secs); }
            if n == 0 { return d.offsets[0].seconds; }
        }
        let i = findTransition(d.trans, secs);
        if i < 0 { return d.offsets[0].seconds; }
        d.offsets[int(d.kinds[i])].seconds
    }

    // nextTransition is the first instant after t at which the offset or
    // abbreviation changes, or null if it never does again.
    fn nextTransition(view self, view Timestamp t) : Timestamp? {
        let d = self.data;
        if d == null { return null; }
        let n = d.trans.len();
        var i = findTransition(d.trans, t.secs) + 1;
        while i < n {
            // skip table entries that change nothing visible
            let prev = i == 0 ? d.offsets[0] : d.offsets[int(d.kinds[i - 1])];
            if d.offsets[int(d.kinds[i])] != prev { return Timestamp { secs: d.trans[i] }; }
            i += 1;
        }
        let r = d.rule;
        if r == null || !r.hasDst { return null; }
        let from = n > 0 && d.trans[n - 1] > t.secs ? d.trans[n - 1] : t.secs;
        let y = civilFromDays(floorDiv(from + r.std.seconds, SECS_PER_DAY)).year;
        var best = 0;
        var found = false;
        var yy = y - 1;
        while yy <= y + 1 {
            let s = ruleStart(r, yy);
            let e = ruleEnd(r, yy);
            if s > from && (!found || s < best) { best = s; found = true; }
            if e > from && (!found || e < best) { best = e; found = true; }
            yy += 1;
        }
        found ? Timestamp { secs: best } : null
    }

    // resolve maps a wall-clock reading in this zone to instants. It looks
    // a day either side, so it assumes no two transitions within two days,
    // which holds for every zone in the IANA database.
    fn resolve(view self, view DateTime local) : LocalResult {
        let l = local.unixSeconds();
        let nano = local.time.nano;
        let before = self.offsetAtSecs(l - SECS_PER_DAY);
        let after = self.offsetAtSecs(l + SECS_PER_DAY);
        let a = Timestamp { secs: l - before, nanos: nano };
        let b = Timestamp { secs: l - after, nanos: nano };
        if before == after { return LocalResult { kind: LocalKind.Unique, earlier: a, later: a }; }
        let okBefore = self.offsetAtSecs(l - before) == before;
        let okAfter = self.offsetAtSecs(l - after) == after;
        if okBefore && okAfter {
            // both offsets read this way: the clocks went back
            return LocalResult { kind: LocalKind.Overlap, earlier: a < b ? a : b, later: a < b ? b : a };
        }
        if okBefore { return LocalResult { kind: LocalKind.Unique, earlier: a, later: a }; }
        if okAfter { return LocalResult { kind: LocalKind.Unique, earlier: b, later: b }; }
        LocalResult { kind: LocalKind.Gap, earlier: b, later: a }
    }

    // at gives the date and time in this zone. A reading in a gap moves
    // forward by the gap's length (02:30 becomes 03:30); one in an overlap
    // takes the earlier instant. Use resolve to choose otherwise.
    fn at(view self, view DateTime local) : ZonedDateTime {
        let r = self.resolve(local);
        ZonedDateTime.of(r.kind == LocalKind.Overlap ? r.earlier : r.later, self)
    }

    // now is the current date and time in this zone.
    fn now(view self) : ZonedDateTime { ZonedDateTime.of(Timestamp.now(), self) }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.name()); }
}

fn fixedName(int offset) : str {
    if offset == 0 { return "UTC"; }
    var b = StrBuf.new();
    writeOffset(ref b, offset, true);
    ref b.take()
}

// findTransition gives the last index whose instant is <= secs, or -1.
fn findTransition(view List<int> trans, int secs) : int {
    var lo = 0;
    var hi = trans.len();
    while lo < hi {
        let mid = (lo + hi) / 2;
        if trans[mid] <= secs { lo = mid + 1; } else { hi = mid; }
    }
    lo - 1
}

fn joinPath(str dir, str name) : str {
    if dir.endsWith("/") || dir.endsWith("\\") { return "{dir}{name}"; }
    "{dir}/{name}"
}

fn loadZoneFile(str name, str path) : Zone ! TimeError {
    match fs.read(path) {
        Ok(bytes) => Zone.fromTzif(name, bytes),
        Err(e) => TimeError.UnknownZone(name),
    }
}

// zoneFromTz reads TZ's value: empty for UTC, an absolute path to a TZif
// file, a zone name, or a POSIX rule; a leading ':' is dropped. Anything
// unreadable gives UTC, as in C's tzset.
fn zoneFromTz(str tz) : Zone {
    var v = tz;
    if v.startsWith(":") { v = v.sub(1, v.len()); }
    if v.isEmpty() { return Zone.utc(); }
    if v.startsWith("/") || (v.len() > 2 && v.byteAt(1) == 58) {
        let at = v.rfind("zoneinfo/");
        let name = at != null ? v.sub(at + 9, v.len()) : v;
        return loadZoneFile(name, v).or(Zone.utc());
    }
    let z = Zone.load(v);
    if z.isOk() { return z.or(Zone.utc()); }
    Zone.posix(v).or(Zone.utc())
}

// localZone is the machine's zone. On Linux and macOS that is TZ when set,
// else /etc/localtime; on Windows, TZ when set (a POSIX rule, or a name
// found through ZONEINFO), else the system's zone setting, whose current
// rule is applied to every year. It gives UTC when nothing can be read.
fn localZone() : Zone {
    let tz = os.env("TZ");
    if tz != null { return zoneFromTz(tz); }
    sysLocalZone()
}

// ---------------------------------------------------------------- TZif

fn be32(view List<u8> b, int at) : int {
    (int(b[at]) << 24) | (int(b[at + 1]) << 16) | (int(b[at + 2]) << 8) | int(b[at + 3])
}

fn sbe32(view List<u8> b, int at) : int {
    let v = be32(b, at);
    v >= 2147483648 ? v - 4294967296 : v
}

fn sbe64(view List<u8> b, int at) : int { sbe32(b, at) * 4294967296 + be32(b, at + 4) }

struct TzifCounts {
    int isut;
    int isstd;
    int leap;
    int time;
    int types;
    int chars;
}

fn tzifHeader(view List<u8> b, int at) : TzifCounts? {
    if b.len() < at + 44 || b[at] != 84 || b[at + 1] != 90 || b[at + 2] != 105 || b[at + 3] != 102 { return null; }
    TzifCounts {
        isut: be32(b, at + 20), isstd: be32(b, at + 24), leap: be32(b, at + 28),
        time: be32(b, at + 32), types: be32(b, at + 36), chars: be32(b, at + 40),
    }
}

fn tzifBodyLen(view TzifCounts c, int timeSize) : int {
    c.time * timeSize + c.time + c.types * 6 + c.chars + c.leap * (timeSize + 4) + c.isstd + c.isut
}

fn parseTzif(str name, view List<u8> b) : ZoneData ! TimeError {
    let first = tzifHeader(b, 0);
    if first == null { return TimeError.BadZoneData(name); }
    var c = first;
    var p = 44;
    var timeSize = 4;
    if b[4] >= 50 {
        // version 2+: skip the 32-bit data for the 64-bit copy after it
        p += tzifBodyLen(first, 4);
        let second = tzifHeader(b, p);
        if second == null { return TimeError.BadZoneData(name); }
        c = second;
        p += 44;
        timeSize = 8;
    }
    if c.types < 1 || c.types > 256 || c.chars < 1 || p + tzifBodyLen(c, timeSize) > b.len() {
        return TimeError.BadZoneData(name);
    }
    var trans = List<int>.withCapacity(c.time);
    var k = 0;
    while k < c.time {
        ref trans.push(timeSize == 8 ? sbe64(b, p + k * 8) : sbe32(b, p + k * 4));
        k += 1;
    }
    p += c.time * timeSize;
    var kinds = List<u8>.withCapacity(c.time);
    k = 0;
    while k < c.time {
        if int(b[p + k]) >= c.types { return TimeError.BadZoneData(name); }
        ref kinds.push(b[p + k]);
        k += 1;
    }
    p += c.time;
    let chars = p + c.types * 6;
    var offsets = List<ZoneOffset>.withCapacity(c.types);
    k = 0;
    while k < c.types {
        let at = p + k * 6;
        let ai = int(b[at + 5]);
        if ai >= c.chars { return TimeError.BadZoneData(name); }
        var ab = StrBuf.new();
        var j = chars + ai;
        while j < chars + c.chars && b[j] != 0 {
            ref ab.writeByte(b[j]);
            j += 1;
        }
        ref offsets.push(ZoneOffset { seconds: sbe32(b, at), dst: b[at + 4] != 0, abbr: ref ab.take() });
        k += 1;
    }
    p = chars + c.chars + c.leap * (timeSize + 4) + c.isstd + c.isut;
    // version 2+ ends with \nTZ-rule\n for times after the table
    var PosixRule? rule = null;
    if timeSize == 8 && p < b.len() && b[p] == 10 {
        var e = p + 1;
        while e < b.len() && b[e] != 10 { e += 1; }
        if e > p + 1 && e < b.len() {
            var fb = StrBuf.new();
            var j = p + 1;
            while j < e {
                ref fb.writeByte(b[j]);
                j += 1;
            }
            let text = ref fb.take();
            match parsePosixRule(text) {
                Ok(r) => { rule = r; },
                Err(err) => { return TimeError.BadZoneData(name); },
            }
        }
    }
    ZoneData { name: name, trans: trans, kinds: kinds, offsets: offsets, rule: rule }
}

// ---------------------------------------------------------------- POSIX TZ rules

fn isAlphaByte(u8 c) : bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }

// scanTzName reads an abbreviation: 3+ letters, or <...> quoted (<+0530>).
fn scanTzName(view str s, ref int i) : str? {
    let n = s.len();
    if i < n && s.byteAt(i) == 60 {
        let close = s.find(">", i);
        if close == null || close - i < 4 { return null; }
        let name = s.sub(i + 1, close);
        i = close + 1;
        return name;
    }
    let start = i;
    while i < n && isAlphaByte(s.byteAt(i)) { i += 1; }
    if i - start < 3 { return null; }
    s.sub(start, i)
}

// scanTzTime reads [+-]hh[:mm[:ss]] as seconds, hours up to 167.
fn scanTzTime(view str s, ref int i) : int? {
    let n = s.len();
    var sign = 1;
    if i < n && s.byteAt(i) == 45 { sign = -1; i += 1; } else if i < n && s.byteAt(i) == 43 { i += 1; }
    var h = 0;
    var k = 0;
    while i < n && isDigitByte(s.byteAt(i)) && k < 3 {
        h = h * 10 + int(s.byteAt(i)) - 48;
        i += 1;
        k += 1;
    }
    if k == 0 || h > 167 { return null; }
    var secs = h * 3600;
    if scanByte(s, ref i, 58) {
        let m = scanDigits(s, ref i, 2);
        if m < 0 || m > 59 { return null; }
        secs += m * 60;
        if scanByte(s, ref i, 58) {
            let sec = scanDigits(s, ref i, 2);
            if sec < 0 || sec > 59 { return null; }
            secs += sec;
        }
    }
    sign * secs
}

fn scanTzNumber(view str s, ref int i) : int? {
    let start = i;
    var v = 0;
    while i < s.len() && isDigitByte(s.byteAt(i)) && i - start < 4 {
        v = v * 10 + int(s.byteAt(i)) - 48;
        i += 1;
    }
    i == start ? null : v
}

fn scanRuleDate(view str s, ref int i) : RuleDate? {
    if scanByte(s, ref i, 74) {
        let n = scanTzNumber(s, ref i);
        if n == null || n < 1 || n > 365 { return null; }
        return RuleDate { kind: 0, n: n };
    }
    if scanByte(s, ref i, 77) {
        let m = scanTzNumber(s, ref i);
        if m == null || m < 1 || m > 12 || !scanByte(s, ref i, 46) { return null; }
        let w = scanTzNumber(s, ref i);
        if w == null || w < 1 || w > 5 || !scanByte(s, ref i, 46) { return null; }
        let d = scanTzNumber(s, ref i);
        if d == null || d > 6 { return null; }
        return RuleDate { kind: 2, month: m, week: w, weekday: d };
    }
    let n = scanTzNumber(s, ref i);
    if n == null || n > 365 { return null; }
    RuleDate { kind: 1, n: n }
}

fn parsePosixRule(str s) : PosixRule ! TimeError {
    let bad = TimeError.BadZoneData(s);
    var i = 0;
    let stdName = scanTzName(s, ref i);
    if stdName == null { return bad; }
    let stdOff = scanTzTime(s, ref i);
    if stdOff == null { return bad; }
    // TZ counts hours west of UTC; offsets here are east
    var r = PosixRule {
        std: ZoneOffset { seconds: -stdOff, abbr: stdName },
        dst: ZoneOffset { seconds: 0 },
        start: RuleDate { kind: 2, month: 3, week: 2, weekday: 0 },
        end: RuleDate { kind: 2, month: 11, week: 1, weekday: 0 },
    };
    if i == s.len() { return r; }
    let dstName = scanTzName(s, ref i);
    if dstName == null { return bad; }
    var dstOff = -stdOff + 3600;
    if i < s.len() && s.byteAt(i) != 44 {
        let o = scanTzTime(s, ref i);
        if o == null { return bad; }
        dstOff = -o;
    }
    r.hasDst = true;
    r.dst = ZoneOffset { seconds: dstOff, dst: true, abbr: dstName };
    // without dates, the US rules (as glibc assumes)
    if i == s.len() { return r; }
    if !scanByte(s, ref i, 44) { return bad; }
    let start = scanRuleDate(s, ref i);
    if start == null { return bad; }
    r.start = start;
    if scanByte(s, ref i, 47) {
        let t = scanTzTime(s, ref i);
        if t == null { return bad; }
        r.startTime = t;
    }
    if !scanByte(s, ref i, 44) { return bad; }
    let end = scanRuleDate(s, ref i);
    if end == null { return bad; }
    r.end = end;
    if scanByte(s, ref i, 47) {
        let t = scanTzTime(s, ref i);
        if t == null { return bad; }
        r.endTime = t;
    }
    if i != s.len() { return bad; }
    r
}

// ruleDay is the Unix day a rule date falls on in a year.
fn ruleDay(view RuleDate d, int year) : int {
    let jan1 = daysFromCivil(year, 1, 1);
    if d.kind == 0 {
        // Jn never counts February 29th
        return jan1 + d.n - 1 + (isLeapYear(year) && d.n >= 60 ? 1 : 0);
    }
    if d.kind == 1 { return jan1 + d.n; }
    let first = daysFromCivil(year, d.month, 1);
    // weekday of the 1st, 0 Sunday
    let wd = floorMod(first + 4, 7);
    var day = first + floorMod(d.weekday - wd, 7) + (d.week - 1) * 7;
    let last = first + daysInMonth(year, d.month) - 1;
    while day > last { day -= 7; }
    day
}

fn ruleStart(view PosixRule r, int year) : int {
    ruleDay(r.start, year) * SECS_PER_DAY + r.startTime - r.std.seconds
}

fn ruleEnd(view PosixRule r, int year) : int {
    ruleDay(r.end, year) * SECS_PER_DAY + r.endTime - r.dst.seconds
}

fn ruleIsDst(view PosixRule r, int secs) : bool {
    if !r.hasDst { return false; }
    let year = civilFromDays(floorDiv(secs + r.std.seconds, SECS_PER_DAY)).year;
    let s = ruleStart(r, year);
    let e = ruleEnd(r, year);
    // southern hemisphere rules start DST late in the year and end it early
    s < e ? (secs >= s && secs < e) : (secs < e || secs >= s)
}

fn ruleOffset(view PosixRule r, int secs) : int { ruleIsDst(r, secs) ? r.dst.seconds : r.std.seconds }

fn ruleInfo(view PosixRule r, int secs) : ZoneOffset { ruleIsDst(r, secs) ? r.dst : r.std }

// ---------------------------------------------------------------- ZonedDateTime

// ZonedDateTime is an instant together with the zone it is read in: the
// wall-clock date and time there, and the offset in effect. Build one with
// zone.at(dateTime), timestamp.inZone(zone) or parseRfc3339.
struct ZonedDateTime {
    DateTime local;
    int offset;           // seconds east of UTC
    Timestamp timestamp;
    Zone zone;
}

impl ZonedDateTime {
    fn of(view Timestamp t, view Zone z) : ZonedDateTime {
        let off = z.offsetAt(t);
        ZonedDateTime { local: DateTime.fromUnix(t.secs + off, t.nanos), offset: off, timestamp: t, zone: z }
    }

    fn date(view self) : Date { self.local.date }
    fn time(view self) : Time { self.local.time }
    fn year(view self) : int { self.local.date.year }
    fn month(view self) : int { self.local.date.month }
    fn day(view self) : int { self.local.date.day }
    fn hour(view self) : int { self.local.time.hour }
    fn minute(view self) : int { self.local.time.minute }
    fn second(view self) : int { self.local.time.second }
    fn nano(view self) : int { self.local.time.nano }
    fn weekday(view self) : Weekday { self.local.date.weekday() }

    // abbr is the zone's abbreviation at this instant (EST, CEST).
    fn abbr(view self) : str { self.zone.infoAt(self.timestamp).abbr }

    fn isDst(view self) : bool { self.zone.infoAt(self.timestamp).dst }

    // withZone is the same instant read in another zone.
    fn withZone(view self, view Zone z) : ZonedDateTime { ZonedDateTime.of(self.timestamp, z) }

    // addDays, addMonths and addYears move the calendar date and keep the
    // wall-clock time, resolved again as zone.at does: one day after 12:00
    // the day before a DST change is 12:00, 23 or 25 hours later.
    fn addDays(view self, int n) : ZonedDateTime { self.zone.at(self.local.addDays(n)) }
    fn addMonths(view self, int n) : ZonedDateTime { self.zone.at(self.local.addMonths(n)) }
    fn addYears(view self, int n) : ZonedDateTime { self.zone.at(self.local.addYears(n)) }

    // z + d moves by exact time; the wall clock may move more or less.
    fn opAdd(self, Duration d) : ZonedDateTime { ZonedDateTime.of(self.timestamp + d, self.zone) }

    fn minus(view self, Duration d) : ZonedDateTime { ZonedDateTime.of(self.timestamp.minus(d), self.zone) }

    fn opSub(view self, view ZonedDateTime o) : Duration { self.timestamp - o.timestamp }

    // a < b compares instants, whatever the zones.
    fn opCmp(view self, view ZonedDateTime o) : int { self.timestamp.opCmp(o.timestamp) }

    fn rfc3339(view self) : str { "{self}" }

    fn strftime(view self, str pattern) : str {
        var b = StrBuf.new();
        writeStrftime(ref b, self.local, self.offset, self.abbr(), true, pattern);
        ref b.take()
    }

    // format prints RFC 3339: 2024-03-10T03:30:00-04:00.
    fn format(view self, ref StrBuf b, str spec) { writeRfc3339(ref b, self.local, self.offset); }
}
