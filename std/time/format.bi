// Text forms: RFC 3339 / ISO 8601 parsing and printing, and strftime.
// Everything writes into a StrBuf with no intermediate strings.

// writeNum writes v in decimal, padded with fill to at least width digits.
fn writeNum(ref StrBuf b, int v, int width, u8 fill = 48) {
    var n = v;
    if n < 0 {
        ref b.writeByte(45);
        n = -n;
    }
    var [20]u8 buf;
    var k = 0;
    loop {
        buf[k] = u8.wrap(48 + n % 10);
        k += 1;
        n = n / 10;
        if n == 0 { break; }
    }
    var pad = width - k;
    while pad > 0 {
        ref b.writeByte(fill);
        pad -= 1;
    }
    while k > 0 {
        k -= 1;
        ref b.writeByte(buf[k]);
    }
}

fn pad2(int v) : str {
    var b = StrBuf.new();
    writeNum(ref b, v, 2);
    ref b.take()
}

// writeYear writes four digits for years 0 to 9999, and a sign and at
// least four digits outside them (ISO 8601's expanded years).
fn writeYear(ref StrBuf b, int y) {
    if y > 9999 { ref b.writeByte(43); }
    writeNum(ref b, y, 4);
}

fn writeDate(ref StrBuf b, view Date d) {
    writeYear(ref b, d.year);
    ref b.writeByte(45);
    writeNum(ref b, d.month, 2);
    ref b.writeByte(45);
    writeNum(ref b, d.day, 2);
}

// writeFraction writes .digits for a nonzero nano, without trailing zeros.
fn writeFraction(ref StrBuf b, int nano) {
    if nano == 0 { return; }
    var digits = 9;
    var v = nano;
    while v % 10 == 0 {
        v = v / 10;
        digits -= 1;
    }
    ref b.writeByte(46);
    writeNum(ref b, v, digits);
}

fn writeTime(ref StrBuf b, view Time t) {
    writeNum(ref b, t.hour, 2);
    ref b.writeByte(58);
    writeNum(ref b, t.minute, 2);
    ref b.writeByte(58);
    writeNum(ref b, t.second, 2);
    writeFraction(ref b, t.nano);
}

fn writeDateTime(ref StrBuf b, view DateTime dt) {
    writeDate(ref b, dt.date);
    ref b.writeByte(84);
    writeTime(ref b, dt.time);
}

// writeOffset writes +HH:MM (or +HHMM without the colon), adding :SS for
// the odd historical offset that isn't whole minutes.
fn writeOffset(ref StrBuf b, int offset, bool colon) {
    ref b.writeByte(offset < 0 ? 45 : 43);
    let a = offset < 0 ? -offset : offset;
    writeNum(ref b, a / 3600, 2);
    if colon { ref b.writeByte(58); }
    writeNum(ref b, a / 60 % 60, 2);
    if a % 60 != 0 {
        if colon { ref b.writeByte(58); }
        writeNum(ref b, a % 60, 2);
    }
}

// writeRfc3339 writes a date, time and offset, with Z for offset 0.
fn writeRfc3339(ref StrBuf b, view DateTime local, int offset) {
    writeDateTime(ref b, local);
    if offset == 0 {
        ref b.writeByte(90);
    } else {
        writeOffset(ref b, offset, true);
    }
}

// ---------------------------------------------------------------- parsing

fn isDigitByte(u8 c) : bool { c >= 48 && c <= 57 }

// scanDigits reads exactly count digits at i, or gives -1 and leaves i.
fn scanDigits(view str s, ref int i, int count) : int {
    if i + count > s.len() { return -1; }
    var v = 0;
    var k = 0;
    while k < count {
        let c = s.byteAt(i + k);
        if !isDigitByte(c) { return -1; }
        v = v * 10 + int(c) - 48;
        k += 1;
    }
    i += count;
    v
}

fn scanByte(view str s, ref int i, u8 c) : bool {
    if i < s.len() && s.byteAt(i) == c {
        i += 1;
        return true;
    }
    false
}

fn scanDate(view str s, ref int i) : Date ! TimeError {
    let why = "a date, YYYY-MM-DD";
    var sign = 0;
    if i < s.len() && s.byteAt(i) == 43 { sign = 1; }
    if i < s.len() && s.byteAt(i) == 45 { sign = -1; }
    var year = 0;
    if sign == 0 {
        year = scanDigits(s, ref i, 4);
        if year < 0 { return TimeError.BadFormat(s, why); }
    } else {
        // an expanded year: a sign and 4 to 6 digits
        i += 1;
        var k = 0;
        while i < s.len() && isDigitByte(s.byteAt(i)) && k < 6 {
            year = year * 10 + int(s.byteAt(i)) - 48;
            i += 1;
            k += 1;
        }
        if k < 4 { return TimeError.BadFormat(s, why); }
        year = year * sign;
    }
    if !scanByte(s, ref i, 45) { return TimeError.BadFormat(s, why); }
    let month = scanDigits(s, ref i, 2);
    if month < 0 || !scanByte(s, ref i, 45) { return TimeError.BadFormat(s, why); }
    let day = scanDigits(s, ref i, 2);
    if day < 0 { return TimeError.BadFormat(s, why); }
    Date.new(year, month, day)
}

fn scanTime(view str s, ref int i, bool needSeconds) : Time ! TimeError {
    let why = needSeconds ? "a time, HH:MM:SS" : "a time, HH:MM or HH:MM:SS";
    let hour = scanDigits(s, ref i, 2);
    if hour < 0 || !scanByte(s, ref i, 58) { return TimeError.BadFormat(s, why); }
    let minute = scanDigits(s, ref i, 2);
    if minute < 0 { return TimeError.BadFormat(s, why); }
    var second = 0;
    var nano = 0;
    if scanByte(s, ref i, 58) {
        second = scanDigits(s, ref i, 2);
        if second < 0 { return TimeError.BadFormat(s, why); }
        if i < s.len() && (s.byteAt(i) == 46 || s.byteAt(i) == 44) {
            i += 1;
            // digits past nanoseconds are read and dropped
            var k = 0;
            while i < s.len() && isDigitByte(s.byteAt(i)) {
                if k < 9 { nano = nano * 10 + int(s.byteAt(i)) - 48; }
                i += 1;
                k += 1;
            }
            if k == 0 { return TimeError.BadFormat(s, "digits after the decimal point"); }
            while k < 9 {
                nano *= 10;
                k += 1;
            }
        }
    } else if needSeconds {
        return TimeError.BadFormat(s, why);
    }
    Time.new(hour, minute, second, nano)
}

fn scanDateTime(view str s, ref int i, bool needSeconds) : DateTime ! TimeError {
    let date = scanDate(s, ref i)?;
    if i >= s.len() { return TimeError.BadFormat(s, "a time after the date"); }
    let c = s.byteAt(i);
    if c != 84 && c != 116 && c != 32 { return TimeError.BadFormat(s, "T between the date and the time"); }
    i += 1;
    DateTime { date: date, time: scanTime(s, ref i, needSeconds)? }
}

// scanOffset reads Z, or +HH:MM, +HHMM or +HH (and - forms).
fn scanOffset(view str s, ref int i) : int ! TimeError {
    let why = "an offset, Z or +HH:MM";
    if scanByte(s, ref i, 90) || scanByte(s, ref i, 122) { return 0; }
    if i >= s.len() { return TimeError.BadFormat(s, why); }
    let c = s.byteAt(i);
    if c != 43 && c != 45 { return TimeError.BadFormat(s, why); }
    let start = i;
    i += 1;
    let hh = scanDigits(s, ref i, 2);
    if hh < 0 { return TimeError.BadFormat(s, why); }
    var mm = 0;
    if scanByte(s, ref i, 58) {
        mm = scanDigits(s, ref i, 2);
        if mm < 0 { return TimeError.BadFormat(s, why); }
    } else if i < s.len() && isDigitByte(s.byteAt(i)) {
        mm = scanDigits(s, ref i, 2);
        if mm < 0 { return TimeError.BadFormat(s, why); }
    }
    if hh > 23 || mm > 59 { return TimeError.OutOfRange("offset {s.sub(start, i)}"); }
    let off = hh * 3600 + mm * 60;
    c == 45 ? -off : off
}

// parseRfc3339 reads an RFC 3339 date and time, as 2024-02-29T12:30:00Z or
// 2024-02-29T12:30:00.5+05:30, into a ZonedDateTime with a fixed-offset
// zone. As RFC 3339 allows, t, z and a space instead of T are accepted; as
// ISO 8601 allows, so are +HHMM, +HH and a comma before the fraction.
// Leap seconds (:60) are refused.
fn parseRfc3339(str s) : ZonedDateTime ! TimeError {
    var i = 0;
    let dt = scanDateTime(s, ref i, true)?;
    let off = scanOffset(s, ref i)?;
    if i != s.len() { return TimeError.BadFormat(s, "nothing after the offset"); }
    ZonedDateTime { local: dt, offset: off, timestamp: dt.withOffset(off), zone: Zone.fixed(off) }
}

// ---------------------------------------------------------------- strftime

// writeStrftime writes dt by a strftime pattern. offset and abbr are the
// zone's, used by %z, %Z and %s when zoned is true.
fn writeStrftime(ref StrBuf b, view DateTime dt, int offset, view str abbr, bool zoned, view str pattern) {
    let n = pattern.len();
    var i = 0;
    while i < n {
        let c = pattern.byteAt(i);
        if c != 37 || i + 1 >= n {
            ref b.writeByte(c);
            i += 1;
            continue;
        }
        i += 1;
        var d = pattern.byteAt(i);
        // %-d: no padding
        var pad = true;
        if d == 45 && i + 1 < n {
            pad = false;
            i += 1;
            d = pattern.byteAt(i);
        }
        // %:z: an offset with a colon
        var colon = false;
        if d == 58 && i + 1 < n && pattern.byteAt(i + 1) == 122 {
            colon = true;
            i += 1;
            d = 122;
        }
        i += 1;
        let w2 = pad ? 2 : 1;
        match int(d) {
            89 => writeYear(ref b, dt.date.year),                                  // Y
            121 => writeNum(ref b, floorMod(dt.date.year, 100), w2),              // y
            67 => writeNum(ref b, floorDiv(dt.date.year, 100), w2),               // C
            109 => writeNum(ref b, dt.date.month, w2),                            // m
            100 => writeNum(ref b, dt.date.day, w2),                              // d
            101 => writeNum(ref b, dt.date.day, w2, 32),                          // e
            106 => writeNum(ref b, dt.date.dayOfYear(), pad ? 3 : 1),             // j
            72 => writeNum(ref b, dt.time.hour, w2),                              // H
            73 => writeNum(ref b, dt.time.hour % 12 == 0 ? 12 : dt.time.hour % 12, w2), // I
            77 => writeNum(ref b, dt.time.minute, w2),                            // M
            83 => writeNum(ref b, dt.time.second, w2),                            // S
            76 => writeNum(ref b, dt.time.nano / 1000000, 3),                     // L
            102 => writeNum(ref b, dt.time.nano / 1000, 6),                       // f
            78 => writeNum(ref b, dt.time.nano, 9),                               // N
            112 => ref b.write(dt.time.hour < 12 ? "AM" : "PM"),                  // p
            97 => ref b.write(dt.date.weekday().shortName()),                     // a
            65 => ref b.write(dt.date.weekday().name()),                          // A
            98 => ref b.write(monthShortName(dt.date.month)),                     // b
            104 => ref b.write(monthShortName(dt.date.month)),                    // h
            66 => ref b.write(monthName(dt.date.month)),                          // B
            117 => writeNum(ref b, dt.date.weekday().number(), 1),                // u
            119 => writeNum(ref b, dt.date.weekday().number() % 7, 1),            // w
            86 => writeNum(ref b, dt.date.isoWeek().week, w2),                    // V
            71 => writeYear(ref b, dt.date.isoWeek().year),                       // G
            70 => writeDate(ref b, dt.date),                                      // F
            84 => {                                                               // T
                writeNum(ref b, dt.time.hour, 2);
                ref b.writeByte(58);
                writeNum(ref b, dt.time.minute, 2);
                ref b.writeByte(58);
                writeNum(ref b, dt.time.second, 2);
            },
            82 => {                                                               // R
                writeNum(ref b, dt.time.hour, 2);
                ref b.writeByte(58);
                writeNum(ref b, dt.time.minute, 2);
            },
            115 => writeNum(ref b, dt.unixSeconds() - offset, 1),                 // s
            122 => { if zoned { writeOffset(ref b, offset, colon); } },          // z
            90 => { if zoned { ref b.write(abbr); } },                            // Z
            110 => ref b.writeByte(10),                                           // n
            116 => ref b.writeByte(9),                                            // t
            37 => ref b.writeByte(37),                                            // %
            _ => {
                // not a directive: copied as written
                ref b.writeByte(37);
                if !pad { ref b.writeByte(45); }
                ref b.writeByte(d);
            },
        }
    }
}
