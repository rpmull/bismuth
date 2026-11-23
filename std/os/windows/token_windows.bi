// Access tokens, SIDs, privileges and impersonation (advapi32), Terminal
// Services sessions (wtsapi32, kernel32) and a user's environment and
// profile (userenv): what a service running as SYSTEM needs to act for the
// user signed in at the console.

@link("kernel32") extern c fn GetCurrentProcess() : int;
@link("kernel32") extern c fn GetCurrentThread() : int;
@link("kernel32") extern c fn ProcessIdToSessionId(u32 pid, *u32 session) : i32;
@link("kernel32") extern c fn WTSGetActiveConsoleSessionId() : u32;
@link("advapi32") extern c fn OpenProcessToken(int process, u32 access, *int token) : i32;
@link("advapi32") extern c fn OpenThreadToken(int thread, u32 access, i32 openAsSelf, *int token) : i32;
@link("advapi32") extern c fn GetTokenInformation(int token, i32 cls, *u8 info, u32 size, *u32 got) : i32;
@link("advapi32") extern c fn SetTokenInformation(int token, i32 cls, *u8 info, u32 size) : i32;
@link("advapi32") extern c fn DuplicateTokenEx(int token, u32 access, *u8 sa, i32 level, i32 kind, *int out) : i32;
@link("advapi32") extern c fn ImpersonateLoggedOnUser(int token) : i32;
@link("advapi32") extern c fn RevertToSelf() : i32;
@link("advapi32") extern c fn LookupPrivilegeValueW(*u16 system, *u16 name, *u8 luid) : i32;
@link("advapi32") extern c fn AdjustTokenPrivileges(int token, i32 disableAll, *u8 tp, u32 size, *u8 prev, *u32 got) : i32;
@link("advapi32") extern c fn IsWellKnownSid(*u8 sid, i32 kind) : i32;
@link("advapi32") extern c fn LookupAccountSidW(*u16 system, *u8 sid, *u16 name, *u32 nameLen, *u16 domain, *u32 domainLen, *i32 use) : i32;
@link("wtsapi32") extern c fn WTSQueryUserToken(u32 session, *int token) : i32;
@link("wtsapi32") extern c fn WTSEnumerateSessionsW(int server, u32 reserved, u32 version, **u8 info, *u32 count) : i32;
@link("wtsapi32") extern c fn WTSQuerySessionInformationW(int server, u32 session, i32 cls, **u16 buf, *u32 bytes) : i32;
@link("wtsapi32") extern c fn WTSFreeMemory(*u8 p);
@link("userenv") extern c fn CreateEnvironmentBlock(**u8 env, int token, i32 inherit) : i32;
@link("userenv") extern c fn DestroyEnvironmentBlock(*u8 env) : i32;
@link("userenv") extern c fn GetUserProfileDirectoryW(int token, *u16 buf, *u32 n) : i32;

// Token access rights (winnt.h)
const TOKEN_ASSIGN_PRIMARY = 1;
const TOKEN_DUPLICATE = 2;
const TOKEN_IMPERSONATE = 4;
const TOKEN_QUERY = 8;
const TOKEN_ADJUST_PRIVILEGES = 32;
const TOKEN_ADJUST_DEFAULT = 128;
const TOKEN_ADJUST_SESSIONID = 256;
const TOKEN_ALL_ACCESS = 983551;    // 0xF01FF

// TOKEN_INFORMATION_CLASS values used here
const TOKEN_USER = 1;
const TOKEN_SESSION_ID = 12;
const TOKEN_LINKED_TOKEN = 19;
const TOKEN_ELEVATION = 20;
const TOKEN_INTEGRITY_LEVEL = 25;

// Privilege names (winnt.h), for enablePrivilege
const SE_DEBUG_NAME = "SeDebugPrivilege";
const SE_TCB_NAME = "SeTcbPrivilege";
const SE_ASSIGNPRIMARYTOKEN_NAME = "SeAssignPrimaryTokenPrivilege";
const SE_INCREASE_QUOTA_NAME = "SeIncreaseQuotaPrivilege";
const SE_SHUTDOWN_NAME = "SeShutdownPrivilege";
const SE_IMPERSONATE_NAME = "SeImpersonatePrivilege";
const SE_INC_BASE_PRIORITY_NAME = "SeIncreaseBasePriorityPrivilege";
const SE_BACKUP_NAME = "SeBackupPrivilege";
const SE_RESTORE_NAME = "SeRestorePrivilege";

// WELL_KNOWN_SID_TYPE values worth naming, for Sid.isWellKnown
const WIN_WORLD_SID = 1;
const WIN_LOCAL_SYSTEM_SID = 22;
const WIN_LOCAL_SERVICE_SID = 23;
const WIN_NETWORK_SERVICE_SID = 24;
const WIN_BUILTIN_ADMINISTRATORS_SID = 26;
const WIN_BUILTIN_USERS_SID = 27;

const ERROR_NOT_ALL_ASSIGNED = 1300;
const ERROR_INVALID_SID = 1337;
const ERROR_NO_TOKEN = 1008;

// Token is an access token: a process's or thread's identity, groups and
// privileges. Close it with close().
struct Token {
    priv int h;
}

// tokenOf takes over a token handle the caller holds.
fn tokenOf(int handle) : Token { Token { h: handle } }

// processToken opens this process's token with the given access.
fn processToken(int access = TOKEN_QUERY) : Token ! WinError unsafe {
    var int h = 0;
    if OpenProcessToken(GetCurrentProcess(), u32.wrap(access), mem.addr(h)) == 0 { return lastError("OpenProcessToken"); }
    Token { h: h }
}

// threadToken opens the calling OS thread's impersonation token: null
// while the thread is not impersonating.
fn threadToken(int access = TOKEN_QUERY) : Token? ! WinError unsafe {
    var int h = 0;
    if OpenThreadToken(GetCurrentThread(), u32.wrap(access), 1, mem.addr(h)) == 0 {
        let e = lastError("OpenThreadToken");
        if e.code == ERROR_NO_TOKEN { return null; }
        return e;
    }
    Token { h: h }
}

impl Process {
    // token opens the process's access token (the process handle needs
    // PROCESS_QUERY_LIMITED_INFORMATION).
    fn token(view self, int access = TOKEN_QUERY) : Token ! WinError unsafe {
        var int h = 0;
        if OpenProcessToken(self.handle(), u32.wrap(access), mem.addr(h)) == 0 { return lastError("OpenProcessToken {self.pid()}"); }
        Token { h: h }
    }
}

// sessionUserToken is the primary token of the user signed in to a
// Terminal Services session (WTSQueryUserToken): only LocalSystem with
// SeTcbPrivilege, a service, may ask. Error 1008 when no one is signed in.
fn sessionUserToken(int session) : Token ! WinError unsafe {
    var int h = 0;
    if WTSQueryUserToken(u32.wrap(session), mem.addr(h)) == 0 { return lastError("WTSQueryUserToken {session}"); }
    Token { h: h }
}

impl Token {
    fn handle(view self) : int { self.h }

    // info reads a TOKEN_INFORMATION_CLASS's bytes.
    fn info(view self, int cls) : List<u8> ! WinError unsafe {
        var u32 need = 0;
        GetTokenInformation(self.h, i32.wrap(cls), mem.null<u8>(), 0, mem.addr(need));
        if need == 0 { return lastError("GetTokenInformation {cls}"); }
        var List<u8> b = [];
        for i in 0..int(need) { ref b.push(0); }
        if GetTokenInformation(self.h, i32.wrap(cls), b.asMutSlice().data(), need, mem.addr(need)) == 0 { return lastError("GetTokenInformation {cls}"); }
        b
    }

    // user is the SID of the token's user (TokenUser).
    fn user(view self) : Sid ! WinError unsafe {
        let b = self.info(TOKEN_USER)?;
        // TOKEN_USER: SID_AND_ATTRIBUTES { PSID Sid; DWORD Attributes }, the
        // SID itself later in the same buffer
        sidAt(mem.cast<*u8>(b.asSlice().data())[0])
    }

    // isSystem reports whether the token is LocalSystem's (S-1-5-18).
    fn isSystem(view self) : bool ! WinError {
        let u = self.user()?;
        u.str() == "S-1-5-18"
    }

    // sessionId is the Terminal Services session the token belongs to.
    fn sessionId(view self) : int ! WinError unsafe {
        var u32 s = 0;
        var u32 got = 0;
        if GetTokenInformation(self.h, TOKEN_SESSION_ID, mem.cast<u8>(mem.addr(s)), 4, mem.addr(got)) == 0 { return lastError("GetTokenInformation TokenSessionId"); }
        int(s)
    }

    // setSessionId moves a (primary, duplicated) token to another session,
    // so a process started with it shows there. Needs SeTcbPrivilege.
    fn setSessionId(view self, int session) : void ! WinError unsafe {
        var u32 s = u32.wrap(session);
        if SetTokenInformation(self.h, TOKEN_SESSION_ID, mem.cast<u8>(mem.addr(s)), 4) == 0 { return lastError("SetTokenInformation TokenSessionId"); }
    }

    // isElevated reports whether the token has administrator rights in
    // effect (TokenElevation).
    fn isElevated(view self) : bool ! WinError unsafe {
        var u32 e = 0;
        var u32 got = 0;
        if GetTokenInformation(self.h, TOKEN_ELEVATION, mem.cast<u8>(mem.addr(e)), 4, mem.addr(got)) == 0 { return lastError("GetTokenInformation TokenElevation"); }
        e != 0
    }

    // integrityLevel is the token's mandatory integrity level, the last
    // part of its label SID: 0x1000 low, 0x2000 medium, 0x3000 high,
    // 0x4000 system.
    fn integrityLevel(view self) : int ! WinError unsafe {
        let b = self.info(TOKEN_INTEGRITY_LEVEL)?;
        let sid = sidAt(mem.cast<*u8>(b.asSlice().data())[0])?;
        sid.rid()
    }

    // linked is the other half of a split (UAC) token: the elevated one
    // for a filtered token, the filtered one for an elevated token.
    fn linked(view self) : Token ! WinError unsafe {
        var int h = 0;
        var u32 got = 0;
        if GetTokenInformation(self.h, TOKEN_LINKED_TOKEN, mem.cast<u8>(mem.addr(h)), 8, mem.addr(got)) == 0 { return lastError("GetTokenInformation TokenLinkedToken"); }
        Token { h: h }
    }

    // duplicate copies the token (DuplicateTokenEx) as a primary token, for
    // starting processes, or an impersonation token (primary false), at
    // the impersonation level.
    fn duplicate(view self, bool primary = true, int access = TOKEN_ALL_ACCESS) : Token ! WinError unsafe {
        var int h = 0;
        // SecurityImpersonation, TokenPrimary or TokenImpersonation
        if DuplicateTokenEx(self.h, u32.wrap(access), mem.null<u8>(), 2, primary ? 1 : 2, mem.addr(h)) == 0 { return lastError("DuplicateTokenEx"); }
        Token { h: h }
    }

    // enablePrivilege turns a privilege the token holds on (or off). The
    // token needs TOKEN_ADJUST_PRIVILEGES; a privilege it does not hold is
    // error 1300 (ERROR_NOT_ALL_ASSIGNED).
    fn enablePrivilege(view self, str name, bool on = true) : void ! WinError unsafe {
        // TOKEN_PRIVILEGES with one LUID_AND_ATTRIBUTES: count, LUID, attributes
        var [4]u32 tp;
        tp[0] = 1;
        let w = wide(name);
        if LookupPrivilegeValueW(mem.null<u16>(), w.asSlice().data(), mem.cast<u8>(mem.addr(tp[1]))) == 0 { return lastError("LookupPrivilegeValueW {name}"); }
        // SE_PRIVILEGE_ENABLED
        tp[3] = on ? 2 : 0;
        if AdjustTokenPrivileges(self.h, 0, mem.cast<u8>(mem.addr(tp)), 16, mem.null<u8>(), mem.null<u32>()) == 0 { return lastError("AdjustTokenPrivileges {name}"); }
        let code = int(GetLastError());
        if code == ERROR_NOT_ALL_ASSIGNED { return winErr("AdjustTokenPrivileges {name}", code); }
    }

    // impersonate makes the calling OS thread act as the token's user
    // (ImpersonateLoggedOnUser) until revertToSelf. Impersonation belongs
    // to an OS thread, and a task can move between threads at any await:
    // impersonate on a thread of your own (windows.thread) or within one
    // blocking() call.
    fn impersonate(view self) : void ! WinError unsafe {
        if ImpersonateLoggedOnUser(self.h) == 0 { return lastError("ImpersonateLoggedOnUser"); }
    }

    // environment is the user's environment as a new logon would have it
    // (CreateEnvironmentBlock, not this process's): NAME=value entries.
    fn environment(view self) : List<str> ! WinError unsafe {
        var env = mem.null<u8>();
        if CreateEnvironmentBlock(mem.addr(env), self.h, 0) == 0 { return lastError("CreateEnvironmentBlock"); }
        let out = envEntries(mem.cast<u16>(env));
        DestroyEnvironmentBlock(env);
        out
    }

    // profileDir is the user's profile directory (C:\Users\name).
    fn profileDir(view self) : str ! WinError unsafe {
        var u32 n = 0;
        GetUserProfileDirectoryW(self.h, mem.null<u16>(), mem.addr(n));
        if n == 0 { return lastError("GetUserProfileDirectoryW"); }
        let buf = mem.allocZeroed<u16>(int(n));
        if GetUserProfileDirectoryW(self.h, buf, mem.addr(n)) == 0 {
            mem.free(buf);
            return lastError("GetUserProfileDirectoryW");
        }
        let s = fromWideZ(buf);
        mem.free(buf);
        s
    }

    fn close(view self) unsafe {
        if !noHandle(self.h) { closeHandle(self.h); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Token"); }
}

// revertToSelf ends the calling thread's impersonation.
fn revertToSelf() : void ! WinError unsafe {
    if RevertToSelf() == 0 { return lastError("RevertToSelf"); }
}

// enablePrivilege enables a privilege this process's token holds
// (SE_DEBUG_NAME, ...).
fn enablePrivilege(str name, bool on = true) : void ! WinError {
    let t = processToken(TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY)?;
    let r = t.enablePrivilege(name, on);
    unsafe { t.close(); }
    r
}

// envEntries reads an environment block: NUL-terminated NAME=value
// strings, then an empty one.
unsafe fn envEntries(*u16 p) : List<str> {
    var List<str> out = [];
    var i = 0;
    loop {
        var n = 0;
        while p[i + n] != 0 { n += 1; }
        if n == 0 { break; }
        ref out.push(fromWide(mem.offset(p, i), n));
        i += n + 1;
    }
    out
}

// ---------------------------------------------------------------- SIDs

// Sid is a security identifier, as its bytes: revision, the number of
// subauthorities, a 6-byte big-endian authority, then the subauthorities
// (little-endian u32s). str() is S-1-5-18 form.
struct Sid {
    priv List<u8> b;

    // fromBytes checks a SID's bytes.
    fn fromBytes(view List<u8> b) : Sid ! WinError {
        if b.len() < 8 || b[0] != 1 || b.len() != 8 + int(b[1]) * 4 { return winErr("bad SID ({b.len()} bytes)", ERROR_INVALID_SID); }
        Sid { b: b }
    }

    fn bytes(view self) : List<u8> { self.b }

    // ptr is the SID for a call that takes a PSID; it lives as long as
    // this Sid.
    fn ptr(view self) : *u8 { self.b.asSlice().data() }

    // authority is the identifier authority (5 for NT AUTHORITY).
    fn authority(view self) : int {
        var a = 0;
        for i in 2..8 { a = (a << 8) | int(self.b[i]); }
        a
    }

    // subauthorities are the parts after the authority.
    fn subauthorities(view self) : List<int> {
        var List<int> out = [];
        for i in 0..int(self.b[1]) {
            let o = 8 + i * 4;
            ref out.push(int(self.b[o]) | (int(self.b[o + 1]) << 8) | (int(self.b[o + 2]) << 16) | (int(self.b[o + 3]) << 24));
        }
        out
    }

    // rid is the last subauthority: the relative id (500 Administrator,
    // 18 for S-1-5-18, an integrity level for a label).
    fn rid(view self) : int {
        let s = self.subauthorities();
        s.isEmpty() ? 0 : s[s.len() - 1]
    }

    // str is the SID's text, as ConvertSidToStringSidW writes it.
    fn str(view self) : str {
        var b = StrBuf.new();
        ref b.write("S-{self.b[0]}-");
        let a = self.authority();
        if a < 4294967296 { ref b.write("{a}"); } else { ref b.write("0x{a:012X}"); }
        for s in self.subauthorities() { ref b.write("-{s}"); }
        ref b.take()
    }

    // isWellKnown asks IsWellKnownSid (WIN_LOCAL_SYSTEM_SID, ...).
    fn isWellKnown(view self, int kind) : bool unsafe { IsWellKnownSid(self.ptr(), i32.wrap(kind)) != 0 }

    // account looks the SID up (LookupAccountSidW): its domain and name,
    // NT AUTHORITY and SYSTEM for S-1-5-18.
    fn account(view self) : Account ! WinError unsafe {
        var u32 nn = 0;
        var u32 dn = 0;
        var i32 use = 0;
        LookupAccountSidW(mem.null<u16>(), self.ptr(), mem.null<u16>(), mem.addr(nn), mem.null<u16>(), mem.addr(dn), mem.addr(use));
        if nn == 0 { return lastError("LookupAccountSidW {self.str()}"); }
        let name = mem.allocZeroed<u16>(int(nn) + 1);
        let dom = mem.allocZeroed<u16>(int(dn) + 1);
        if LookupAccountSidW(mem.null<u16>(), self.ptr(), name, mem.addr(nn), dom, mem.addr(dn), mem.addr(use)) == 0 {
            mem.free(name);
            mem.free(dom);
            return lastError("LookupAccountSidW {self.str()}");
        }
        let a = Account { domain: fromWideZ(dom), name: fromWideZ(name), kind: int(use) };
        mem.free(name);
        mem.free(dom);
        a
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.str()); }
}

// Account is a SID's account: domain, name and SID_NAME_USE (1 user, 2
// group, 5 well-known group, ...).
struct Account {
    str domain;
    str name;
    int kind;
}

// parseSid reads a SID's text (S-1-5-21-...).
fn parseSid(view str s) : Sid ! WinError {
    let bad = winErr("bad SID \"{s}\"", ERROR_INVALID_SID);
    let parts = s.split("-");
    if parts.len() < 3 || parts[0] != "S" && parts[0] != "s" { return bad; }
    let rev = parts[1].parseInt().or(-1);
    if rev != 1 { return bad; }
    var a = 0;
    if parts[2].startsWith("0x") || parts[2].startsWith("0X") {
        for c in parts[2].sub(2, parts[2].len()).bytes() {
            let x = int(c);
            let d = x >= 48 && x <= 57 ? x - 48 : (x >= 97 && x <= 102 ? x - 87 : (x >= 65 && x <= 70 ? x - 55 : -1));
            if d < 0 { return bad; }
            a = a * 16 + d;
        }
    } else {
        a = parts[2].parseInt().or(-1);
    }
    let n = parts.len() - 3;
    if a < 0 || a > 281474976710655 || n > 15 { return bad; }
    var List<u8> b = [1, u8(n)];
    for i in 0..6 { ref b.push(u8((a >> ((5 - i) * 8)) & 255)); }
    for i in 0..n {
        let v = parts[3 + i].parseInt().or(-1);
        if v < 0 || v > 4294967295 { return bad; }
        for k in 0..4 { ref b.push(u8((v >> (k * 8)) & 255)); }
    }
    Sid { b: b }
}

// sidAt copies a SID from memory.
unsafe fn sidAt(*u8 p) : Sid ! WinError {
    if mem.isNull(p) { return winErr("null SID", ERROR_INVALID_SID); }
    let n = 8 + int(p[1]) * 4;
    var List<u8> b = [];
    for i in 0..n { ref b.push(p[i]); }
    Sid.fromBytes(b)
}

// ---------------------------------------------------------------- sessions

// WtsState is a session's connection state (WTS_CONNECTSTATE_CLASS).
enum WtsState { Active, Connected, ConnectQuery, Shadow, Disconnected, Idle, Listen, Reset, Down, Init, Other }

// WtsSession is one Terminal Services session.
struct WtsSession {
    int id;
    str station;    // "Console", "RDP-Tcp#0", "Services", ...
    WtsState state;
}

// activeConsoleSession is the session attached to the physical console
// (WTSGetActiveConsoleSessionId), or -1 while it is changing.
fn activeConsoleSession() : int unsafe {
    let s = WTSGetActiveConsoleSessionId();
    s == 4294967295 ? -1 : int(s)
}

// processSession is the session a process runs in (ProcessIdToSessionId).
fn processSession(int pid) : int ! WinError unsafe {
    var u32 s = 0;
    if ProcessIdToSessionId(u32.wrap(pid), mem.addr(s)) == 0 { return lastError("ProcessIdToSessionId {pid}"); }
    int(s)
}

// sessions lists this machine's sessions (WTSEnumerateSessionsW).
fn sessions() : List<WtsSession> ! WinError unsafe {
    var p = mem.null<u8>();
    var u32 n = 0;
    if WTSEnumerateSessionsW(0, 0, 1, mem.addr(p), mem.addr(n)) == 0 { return lastError("WTSEnumerateSessionsW"); }
    var List<WtsSession> out = [];
    // WTS_SESSION_INFOW: SessionId, pWinStationName (8), State (16); 24 bytes
    for i in 0..int(n) {
        let e = mem.offset(p, i * 24);
        let st = int(mem.cast<u32>(mem.offset(e, 16))[0]);
        let states = [WtsState.Active, WtsState.Connected, WtsState.ConnectQuery, WtsState.Shadow, WtsState.Disconnected, WtsState.Idle, WtsState.Listen, WtsState.Reset, WtsState.Down, WtsState.Init];
        ref out.push(WtsSession {
            id: int(mem.cast<u32>(e)[0]),
            station: fromWideZ(mem.cast<*u16>(mem.offset(e, 8))[0]),
            state: st >= 0 && st < 10 ? states[st] : WtsState.Other,
        });
    }
    WTSFreeMemory(p);
    out
}

// sessionUser is the name and domain of the user signed in to a session
// ("" names when no one is).
fn sessionUser(int session) : Account ! WinError unsafe {
    let name = sessionText(session, 5)?;
    let domain = sessionText(session, 7)?;
    Account { domain: domain, name: name, kind: 1 }
}

// sessionText is a WTS_INFO_CLASS string (WTSUserName 5, WTSWinStationName
// 6, WTSDomainName 7).
fn sessionText(int session, int cls) : str ! WinError unsafe {
    var p = mem.null<u16>();
    var u32 bytes = 0;
    if WTSQuerySessionInformationW(0, u32.wrap(session), i32.wrap(cls), mem.addr(p), mem.addr(bytes)) == 0 { return lastError("WTSQuerySessionInformationW {session}"); }
    let s = fromWideZ(p);
    WTSFreeMemory(mem.cast<u8>(p));
    s
}
