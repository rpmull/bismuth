// WinError: a failed Windows call and its error code (GetLastError, or
// the status a registry or service function returns), with the system's
// text for it from FormatMessageW.

@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn FormatMessageW(u32 flags, *u8 source, u32 id, u32 lang, *u16 buf, u32 size, *u8 args) : u32;
@link("kernel32") @cname("CloseHandle") extern c fn closeHandle(int h) : i32;

// Error codes (winerror.h) worth naming.
const ERROR_SUCCESS = 0;
const ERROR_FILE_NOT_FOUND = 2;
const ERROR_PATH_NOT_FOUND = 3;
const ERROR_ACCESS_DENIED = 5;
const ERROR_INVALID_HANDLE = 6;
const ERROR_INVALID_DATA = 13;
const ERROR_HANDLE_EOF = 38;
const ERROR_NOT_SUPPORTED = 50;
const ERROR_INVALID_PARAMETER = 87;
const ERROR_BUFFER_OVERFLOW = 111;
const ERROR_CALL_NOT_IMPLEMENTED = 120;
const ERROR_MOD_NOT_FOUND = 126;
const ERROR_PROC_NOT_FOUND = 127;
const ERROR_ALREADY_EXISTS = 183;
const ERROR_MORE_DATA = 234;
const ERROR_NO_MORE_ITEMS = 259;
const ERROR_SERVICE_DOES_NOT_EXIST = 1060;
const ERROR_SERVICE_NOT_ACTIVE = 1062;
const ERROR_FAILED_SERVICE_CONTROLLER_CONNECT = 1063;
const ERROR_SERVICE_ALREADY_RUNNING = 1056;
const ERROR_SERVICE_EXISTS = 1073;
const ERROR_SERVICE_MARKED_FOR_DELETE = 1072;

struct WinError {
    str call;   // "RegOpenKeyExW Software\Phosphorus", "OpenProcess 1234", ...
    int code;

    // message is the system's text for code ("Access is denied.").
    fn message(view self) : str { errorMessage(self.code) }

    fn isNotFound(view self) : bool { self.code == ERROR_FILE_NOT_FOUND || self.code == ERROR_PATH_NOT_FOUND || self.code == ERROR_SERVICE_DOES_NOT_EXIST }

    fn isAccessDenied(view self) : bool { self.code == ERROR_ACCESS_DENIED }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.call}: {self.message()} (error {self.code})"); }
}

// lastError is the WinError for call, from GetLastError.
fn lastError(str call) : WinError { WinError { call: call, code: unsafe { int(GetLastError()) } } }

fn winErr(str call, int code) : WinError { WinError { call: call, code: code } }

// errorMessage is FormatMessageW's text for a system error code, without
// the line break it ends in; "error N" for a code it does not know.
fn errorMessage(int code) : str unsafe {
    var [512]u16 buf;
    let p = mem.cast<u16>(mem.addr(buf));
    // FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, default language
    let n = int(FormatMessageW(4608, mem.null<u8>(), u32.wrap(code), 0, p, 512, mem.null<u8>()));
    if n == 0 { return "error {code}"; }
    fromWide(p, n).trimEnd()
}

// The handle values Windows APIs use for none.
fn noHandle(int h) : bool { h == 0 || h == -1 }
