// Numbers from and to text on the ESP32 chips, exact, in place of the C
// library's strtoll, strtod and snprintf (flt_uefi.bi has the arithmetic).

fn strtoll(*u8 s, *u8 end, i32 base) : i64 unsafe {
    var i = 0;
    while s[i] == 32 || (s[i] >= 9 && s[i] <= 13) { i += 1; }
    var neg = false;
    if s[i] == 45 || s[i] == 43 {
        neg = s[i] == 45;
        i += 1;
    }
    var b = int(base);
    if (b == 0 || b == 16) && s[i] == 48 && (s[i + 1] == 120 || s[i + 1] == 88) {
        b = 16;
        i += 2;
    }
    if b == 0 { b = s[i] == 48 ? 8 : 10; }
    var v = 0;
    loop {
        let ch = int(s[i]);
        var d = 99;
        if ch >= 48 && ch <= 57 { d = ch - 48; } else if ch >= 97 && ch <= 122 { d = ch - 87; } else if ch >= 65 && ch <= 90 { d = ch - 55; }
        if d >= b { break; }
        v = v * b + d;
        i += 1;
    }
    if !mem.isNull(end) { mem.cast<int>(end)[0] = core.bitcast<int>(mem.offset(s, i)); }
    neg ? -v : v
}

fn strtod(*u8 s, *u8 end) : f64 unsafe {
    var used = 0;
    let v = efiParseFloat(s, ref used);
    if !mem.isNull(end) { mem.cast<int>(end)[0] = core.bitcast<int>(mem.offset(s, used)); }
    v
}

// fmtFloatC formats val as printf's %.*f, %.*e or %.*g with precision
// prec, exactly, into buf, and returns the length it needs.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe {
    let conv = int(fmt[strlen(fmt) - 1]);
    let s = efiFormatFloat(val, int(prec), conv);
    var i = 0;
    while i < s.len() && i < n - 1 {
        buf[i] = s.byteAt(i);
        i += 1;
    }
    if n > 0 { buf[i] = 0; }
    i32(s.len())
}
