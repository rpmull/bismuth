// Zones on Windows. There is no IANA database, so Zone.load finds names
// only through its dir argument or ZONEINFO; the machine's zone comes from
// GetDynamicTimeZoneInformation and becomes a POSIX-style rule.

@link("kernel32") extern c fn GetDynamicTimeZoneInformation(*u8 info) : u32;

fn sysZoneDirs() : List<str> { List<str>() }

fn le16(*u8 p, int at) : int unsafe { int(p[at]) | (int(p[at + 1]) << 8) }

fn sle32(*u8 p, int at) : int unsafe {
    let v = le16(p, at) | (le16(p, at + 2) << 16);
    v >= 2147483648 ? v - 4294967296 : v
}

// wideName reads a NUL-terminated UTF-16 string of at most max units.
fn wideName(*u8 p, int at, int max) : str unsafe {
    var b = StrBuf.new();
    var k = 0;
    while k < max {
        let u = le16(p, at + k * 2);
        if u == 0 { break; }
        // surrogate pairs don't occur in zone names; replace them
        ref b.writeChar(u >= 55296 && u <= 57343 ? '?' : char(u32.wrap(u)));
        k += 1;
    }
    ref b.take()
}

// systemTimeRule turns a SYSTEMTIME transition (wMonth, wDayOfWeek, wDay as
// the week, 5 the last) into a rule date and a time of day.
fn systemTimeRule(*u8 p, int at) : RuleDate unsafe {
    RuleDate { kind: 2, month: le16(p, at + 2), week: le16(p, at + 6), weekday: le16(p, at + 4) }
}

fn systemTimeSecs(*u8 p, int at) : int unsafe {
    le16(p, at + 8) * 3600 + le16(p, at + 10) * 60 + le16(p, at + 12)
}

fn sysLocalZone() : Zone unsafe {
    // DYNAMIC_TIME_ZONE_INFORMATION: Bias at 0, StandardName at 4,
    // StandardDate at 68, StandardBias at 84, DaylightName at 88,
    // DaylightDate at 152, DaylightBias at 168, TimeZoneKeyName at 172
    var [432]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    if GetDynamicTimeZoneInformation(p) == 4294967295 { return Zone.utc(); }
    let bias = sle32(p, 0);
    var name = wideName(p, 172, 128);
    if name.isEmpty() { name = "Local"; }
    // Bias counts minutes west: UTC = local + bias
    let std = ZoneOffset { seconds: -(bias + sle32(p, 84)) * 60, abbr: wideName(p, 4, 32) };
    var rule = PosixRule {
        std: std,
        dst: ZoneOffset { seconds: -(bias + sle32(p, 168)) * 60, dst: true, abbr: wideName(p, 88, 32) },
        start: systemTimeRule(p, 152),
        startTime: systemTimeSecs(p, 152),
        end: systemTimeRule(p, 68),
        endTime: systemTimeSecs(p, 68),
    };
    // wMonth 0: no daylight saving time
    rule.hasDst = le16(p, 154) != 0 && le16(p, 70) != 0;
    Zone { data: new ZoneData { name: name, trans: List<int>(), kinds: List<u8>(), offsets: [std], rule: rule } }
}
