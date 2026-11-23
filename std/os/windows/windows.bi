// windows: Windows system interfaces that std.os and std.os.process
// leave out, as typed wrappers: the registry (registry_windows.bi), job
// objects (job_windows.bi), other processes and the process list
// (proc_windows.bi), starting processes as another user, in jobs or with
// chosen handles (spawn_windows.bi), tokens, SIDs, privileges,
// impersonation and Terminal Services sessions (token_windows.bi),
// desktops, SendInput, window placement and DPI awareness
// (desktop_windows.bi), display configuration (display_windows.bi),
// SetupAPI device interfaces (device_windows.bi), known folders and the
// recycle bin (shell_windows.bi), OS threads, MMCSS, power throttling and
// SRW locks (thread_windows.bi), CPU, memory, disk and uptime
// (perf_windows.bi), network adapters (adapters_windows.bi), the Wintun
// driver (wintun_windows.bi), and WinError for GetLastError codes
// (error_windows.bi). Running as a service is std.os.windows.service; COM
// and WinRT are std.interop.com and std.interop.winrt.
//
//   let k = windows.createKey(.CurrentUser, "Software\\Phosphorus")?;
//   defer k.close();
//   k.setStr("Home", "C:\\phosphorus")?;
//   let port = k.getDword("Port").or(7777);
//
// This file is the part that is plain Bismuth: UTF-16 conversion, which
// every W function needs and which works on every OS (for UTF-16 files
// and protocols too). The rest is Windows only.

// toUtf16 encodes s as UTF-16 code units, without a terminating NUL.
// Bytes that are not valid UTF-8 become U+FFFD.
fn toUtf16(view str s) : List<u16> {
    var out = List<u16>.withCapacity(s.len());
    unsafe { encodeInto(ref out, s.cstr(), s.len()); }
    out
}

// wide is toUtf16 with a NUL after it: the form W functions take, through
// wide(s).asSlice().data(). The list must live as long as the call.
fn wide(view str s) : List<u16> {
    var out = List<u16>.withCapacity(s.len() + 1);
    unsafe { encodeInto(ref out, s.cstr(), s.len()); }
    ref out.push(0);
    out
}

// fromUtf16 decodes UTF-16 code units, all of them (NULs included).
// Unpaired surrogates become U+FFFD, as Rust's from_utf16_lossy does.
fn fromUtf16(view List<u16> w) : str unsafe {
    let s = w.asSlice();
    fromWide(s.data(), s.len())
}

// fromWide decodes n code units at p.
unsafe fn fromWide(*u16 p, int n) : str {
    var b = StrBuf.withCapacity(n);
    var i = 0;
    while i < n {
        let c = int(p[i]);
        i += 1;
        if c < 128 {
            ref b.writeByte(u8(c));
            continue;
        }
        var cp = c;
        if c >= 55296 && c <= 56319 {
            // a high surrogate, which needs a low one after it
            if i < n && int(p[i]) >= 56320 && int(p[i]) <= 57343 {
                cp = 65536 + ((c - 55296) << 10) + (int(p[i]) - 56320);
                i += 1;
            } else {
                cp = 65533;
            }
        } else if c >= 56320 && c <= 57343 {
            cp = 65533;
        }
        writeUtf8(ref b, cp);
    }
    ref b.take()
}

// fromWideZ decodes a NUL-terminated UTF-16 string (null gives "").
unsafe fn fromWideZ(*u16 p) : str {
    if mem.isNull(p) { return ""; }
    var n = 0;
    while p[n] != 0 { n += 1; }
    fromWide(p, n)
}

// wideLen is the number of code units before the first NUL in w.
fn wideLen(view List<u16> w) : int {
    var n = 0;
    while n < w.len() && w[n] != 0 { n += 1; }
    n
}

fn writeUtf8(ref StrBuf b, int cp) {
    if cp < 128 {
        ref b.writeByte(u8(cp));
    } else if cp < 2048 {
        ref b.writeByte(u8(192 | (cp >> 6)));
        ref b.writeByte(u8(128 | (cp & 63)));
    } else if cp < 65536 {
        ref b.writeByte(u8(224 | (cp >> 12)));
        ref b.writeByte(u8(128 | ((cp >> 6) & 63)));
        ref b.writeByte(u8(128 | (cp & 63)));
    } else {
        ref b.writeByte(u8(240 | (cp >> 18)));
        ref b.writeByte(u8(128 | ((cp >> 12) & 63)));
        ref b.writeByte(u8(128 | ((cp >> 6) & 63)));
        ref b.writeByte(u8(128 | (cp & 63)));
    }
}

// encodeInto appends the UTF-16 form of n bytes of UTF-8 at p. Invalid
// input becomes U+FFFD, one for each maximal part of a sequence that
// cannot be completed (Unicode 3.9's recommended practice, as WHATWG and
// Rust's from_utf8_lossy do): a stray continuation byte, an overlong form,
// an encoded surrogate, a value past U+10FFFF, a sequence cut short.
unsafe fn encodeInto(ref List<u16> out, *u8 p, int n) {
    var i = 0;
    while i < n {
        let c = int(p[i]);
        if c < 128 {
            ref out.push(u16(c));
            i += 1;
            continue;
        }
        // the continuation bytes the lead wants, and the second byte's range
        var need = 0;
        var lo = 128;
        var hi = 191;
        if c >= 194 && c <= 223 {
            need = 1;
        } else if c >= 224 && c <= 239 {
            need = 2;
            if c == 224 { lo = 160; }
            if c == 237 { hi = 159; }
        } else if c >= 240 && c <= 244 {
            need = 3;
            if c == 240 { lo = 144; }
            if c == 244 { hi = 143; }
        }
        var cp = need == 1 ? c & 31 : (need == 2 ? c & 15 : c & 7);
        var j = 1;
        while j <= need && i + j < n {
            let b = int(p[i + j]);
            if j == 1 ? (b < lo || b > hi) : !cont(p[i + j]) { break; }
            cp = (cp << 6) | (b & 63);
            j += 1;
        }
        if need == 0 || j <= need {
            ref out.push(65533);
            i += j;
            continue;
        }
        if cp >= 65536 {
            let v = cp - 65536;
            ref out.push(u16(55296 + (v >> 10)));
            ref out.push(u16(56320 + (v & 1023)));
        } else {
            ref out.push(u16(cp));
        }
        i += need + 1;
    }
}

fn cont(u8 b) : bool { (b & 192) == 128 }

// ipText formats an IPv4 (4 bytes) or IPv6 (16 bytes) address as text:
// dotted quad, or RFC 5952 (lowercase, the longest run of two or more zero
// groups as "::", IPv4-mapped addresses as ::ffff:a.b.c.d).
fn ipText(view List<u8> a) : str {
    if a.len() == 4 { return "{a[0]}.{a[1]}.{a[2]}.{a[3]}"; }
    if a.len() != 16 { return ""; }
    var [8]int g;
    for i in 0..8 { g[i] = (int(a[i * 2]) << 8) | int(a[i * 2 + 1]); }
    if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 65535 {
        return "::ffff:{a[12]}.{a[13]}.{a[14]}.{a[15]}";
    }
    // the longest run of zero groups, the first of equals; one alone stays
    var best = -1;
    var bestLen = 1;
    var i = 0;
    while i < 8 {
        if g[i] == 0 {
            var j = i;
            while j < 8 && g[j] == 0 { j += 1; }
            if j - i > bestLen {
                best = i;
                bestLen = j - i;
            }
            i = j;
        } else {
            i += 1;
        }
    }
    var b = StrBuf.new();
    i = 0;
    while i < 8 {
        if i == best {
            ref b.write("::");
            i += bestLen;
            continue;
        }
        if i > 0 && i != best + bestLen { ref b.writeByte(58); }
        ref b.write("{g[i]:x}");
        i += 1;
    }
    ref b.take()
}
