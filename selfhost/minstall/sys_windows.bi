// sys on Windows (a port of install/sys_windows.go): the real registry,
// one hive of it (HKCU, or HKLM with --system), the WM_SETTINGCHANGE and
// SHChangeNotify broadcasts, and removing the running bic.exe.

import minstall.osys;
import minstall.fpath;
import minstall.files;
import minstall.winreg;

@link("advapi32") extern c fn RegOpenKeyExW(int hive, *u16 key, u32 options, u32 access, *int out) : i32;
@link("advapi32") extern c fn RegCreateKeyExW(int hive, *u16 key, u32 reserved, *u16 cls, u32 options, u32 access, *u8 sa, *int out, *u32 disp) : i32;
@link("advapi32") extern c fn RegQueryValueExW(int h, *u16 name, *u32 reserved, *u32 typ, *u8 data, *u32 size) : i32;
@link("advapi32") extern c fn RegSetValueExW(int h, *u16 name, u32 reserved, u32 typ, *u8 data, u32 size) : i32;
@link("advapi32") extern c fn RegDeleteValueW(int h, *u16 name) : i32;
@link("advapi32") extern c fn RegDeleteKeyW(int hive, *u16 key) : i32;
@link("advapi32") extern c fn RegDeleteTreeW(int hive, *u16 key) : i32;
@link("advapi32") extern c fn RegQueryInfoKeyW(int h, *u16 cls, *u32 clsLen, *u32 reserved, *u32 subkeys, *u32 maxSub, *u32 maxCls, *u32 values, *u32 maxName, *u32 maxVal, *u32 sd, *u8 lastWrite) : i32;
@link("advapi32") extern c fn RegCloseKey(int h) : i32;
@link("user32") extern c fn SendMessageTimeoutW(int hwnd, u32 msg, u64 wp, *u16 lp, u32 flags, u32 timeout, *u64 result) : int;
@link("shell32") extern c fn SHChangeNotify(i32 event, u32 flags, *u8 a, *u8 b);
@link("kernel32") extern c fn CreateProcessW(*u16 app, *u16 cmd, *u8 pattrs, *u8 tattrs, i32 inherit, u32 flags, *u8 env, *u16 cwd, *u8 si, *u8 pi) : i32;
@link("kernel32") @cname("CloseHandle") extern c fn closeH(int h) : i32;

const KEY_QUERY_VALUE = 1;
const KEY_SET_VALUE = 2;
const KEY_ENUMERATE_SUB_KEYS = 8;
const REG_SZ = 1;
const REG_EXPAND_SZ = 2;
const ERROR_FILE_NOT_FOUND = 2;
const ERROR_MORE_DATA = 234;

// HKEY_CURRENT_USER and HKEY_LOCAL_MACHINE, sign-extended as the headers
// define them.
fn hive(bool system) : int { system ? -2147483646 : -2147483647 }

// systemRegistry is Go's systemRegistry: "" when the real registry can be
// used.
fn systemRegistry(bool system) : str { "" }

fn openKey(bool system, view str key, int access, ref int h) : str unsafe {
    let w = osys.wide(key);
    var int out = 0;
    let rc = int(RegOpenKeyExW(hive(system), w, u32(0), u32.wrap(access), mem.addr(out)));
    mem.free(w);
    if rc == ERROR_FILE_NOT_FOUND { return winreg.ERR_NOT_FOUND; }
    if rc != 0 { return "opening {key}: {osys.errnoText(rc)}"; }
    h = out;
    ""
}

fn regGetString(bool system, view str key, view str name, ref str val, ref bool expand) : str unsafe {
    var h = 0;
    let oe = openKey(system, key, KEY_QUERY_VALUE, ref h);
    if oe != "" { return oe; }
    let wn = osys.wide(name);
    var n = 256;
    loop {
        let buf = mem.alloc<u16>(n / 2 + 1);
        var u32 typ = 0;
        var u32 size = u32.wrap((n / 2 + 1) * 2);
        let rc = int(RegQueryValueExW(h, wn, mem.null<u32>(), mem.addr(typ), mem.cast<u8>(buf), mem.addr(size)));
        if rc == ERROR_MORE_DATA {
            mem.free(buf);
            n = int(size);
            continue;
        }
        var err = "";
        if rc == ERROR_FILE_NOT_FOUND {
            err = winreg.ERR_NOT_FOUND;
        } else if rc != 0 {
            err = "reading {key}\\{name}: {osys.errnoText(rc)}";
        } else if typ != u32(REG_SZ) && typ != u32(REG_EXPAND_SZ) {
            err = "{key}\\{name} is not a string value";
        } else {
            // syscall.UTF16ToString: up to the first NUL
            var k = 0;
            let units = int(size) / 2;
            while k < units && buf[k] != 0 { k += 1; }
            val = osys.narrow(buf, k);
            expand = typ == u32(REG_EXPAND_SZ);
        }
        mem.free(buf);
        mem.free(wn);
        RegCloseKey(h);
        return err;
    }
}

fn regSetString(bool system, view str key, view str name, view str val, bool expand) : str unsafe {
    let wk = osys.wide(key);
    var int h = 0;
    var u32 disp = 0;
    let rc = int(RegCreateKeyExW(hive(system), wk, u32(0), mem.null<u16>(), u32(0), u32(KEY_SET_VALUE | KEY_QUERY_VALUE), mem.null<u8>(), mem.addr(h), mem.addr(disp)));
    mem.free(wk);
    if rc != 0 { return "creating {key}: {osys.errnoText(rc)}"; }
    let wn = osys.wide(name);
    let data = osys.wide(val);
    var units = 0;
    while data[units] != 0 { units += 1; }
    let typ = expand ? REG_EXPAND_SZ : REG_SZ;
    let rc2 = int(RegSetValueExW(h, wn, u32(0), u32.wrap(typ), mem.cast<u8>(data), u32.wrap((units + 1) * 2)));
    mem.free(wn);
    mem.free(data);
    RegCloseKey(h);
    if rc2 != 0 { return "writing {key}\\{name}: {osys.errnoText(rc2)}"; }
    ""
}

fn regDeleteValue(bool system, view str key, view str name) : str unsafe {
    var h = 0;
    let oe = openKey(system, key, KEY_SET_VALUE, ref h);
    if oe == winreg.ERR_NOT_FOUND { return ""; }
    if oe != "" { return oe; }
    let wn = osys.wide(name);
    let rc = int(RegDeleteValueW(h, wn));
    mem.free(wn);
    RegCloseKey(h);
    if rc != 0 && rc != ERROR_FILE_NOT_FOUND { return "deleting {key}\\{name}: {osys.errnoText(rc)}"; }
    ""
}

fn regKeyInfo(bool system, view str key, ref bool exists, ref bool empty) : str unsafe {
    var h = 0;
    let oe = openKey(system, key, KEY_QUERY_VALUE | KEY_ENUMERATE_SUB_KEYS, ref h);
    if oe == winreg.ERR_NOT_FOUND {
        exists = false;
        empty = false;
        return "";
    }
    if oe != "" { return oe; }
    var u32 subkeys = 0;
    var u32 values = 0;
    let rc = int(RegQueryInfoKeyW(h, mem.null<u16>(), mem.null<u32>(), mem.null<u32>(), mem.addr(subkeys), mem.null<u32>(), mem.null<u32>(), mem.addr(values), mem.null<u32>(), mem.null<u32>(), mem.null<u32>(), mem.null<u8>()));
    RegCloseKey(h);
    exists = true;
    if rc != 0 {
        empty = false;
        return osys.errnoText(rc);
    }
    empty = subkeys == u32(0) && values == u32(0);
    ""
}

fn regDeleteKey(bool system, view str key) : str unsafe {
    let w = osys.wide(key);
    let rc = int(RegDeleteKeyW(hive(system), w));
    mem.free(w);
    if rc != 0 && rc != ERROR_FILE_NOT_FOUND { return "deleting {key}: {osys.errnoText(rc)}"; }
    ""
}

fn regDeleteTree(bool system, view str key) : str unsafe {
    let w = osys.wide(key);
    let rc = int(RegDeleteTreeW(hive(system), w));
    mem.free(w);
    if rc != 0 && rc != ERROR_FILE_NOT_FOUND { return "deleting {key}: {osys.errnoText(rc)}"; }
    ""
}

// broadcastEnvironment tells Explorer and other top-level windows that the
// environment changed, so terminals started from them get the new Path.
fn broadcastEnvironment() unsafe {
    let w = osys.wide("Environment");
    var u64 res = 0;
    // HWND_BROADCAST, WM_SETTINGCHANGE, SMTO_ABORTIFHUNG
    SendMessageTimeoutW(65535, u32(26), u64(0), w, u32(2), u32(5000), mem.addr(res));
    mem.free(w);
}

// notifyAssociations makes Explorer reread file associations (icons, verbs).
fn notifyAssociations() unsafe {
    // SHCNE_ASSOCCHANGED, SHCNF_IDLIST
    SHChangeNotify(i32(134217728), u32(0), mem.null<u8>(), mem.null<u8>());
}

// removeRunning takes the running bic.exe away: Windows refuses to delete
// it, but it can be renamed, so it moves to the temporary directory (or
// aside in place) and a detached cmd deletes it once this process exits.
fn removeRunning(view str p) : str unsafe {
    var dst = fpath.join(osys.tempDir(), "bic-uninstalled-{osys.pid()}-{fpath.base(p)}");
    if osys.rename(p, dst) != "" {
        var err = "";
        dst = files.moveAside(p, ref err);
        if err != "" { return err; }
    }
    let comspec = osys.getenv("ComSpec");
    // cmd strips the outer quotes of /c's argument
    let cmdLine = osys.wide("cmd.exe /d /c \"ping -n 3 127.0.0.1 >nul & del /f /q \"{dst}\"\"");
    var app = mem.null<u16>();
    if comspec != "" { app = osys.wide(comspec); }
    // STARTUPINFOW (104 bytes): cb, dwFlags STARTF_USESHOWWINDOW at 60,
    // wShowWindow SW_HIDE at 64; PROCESS_INFORMATION (24 bytes)
    var [13]u64 si;
    let sp = mem.cast<u8>(mem.addr(si));
    core.memset(sp, 0, 104);
    mem.cast<u32>(sp)[0] = 104;
    mem.cast<u32>(mem.offset(sp, 60))[0] = 1;
    var [3]u64 pi;
    let pp = mem.cast<u8>(mem.addr(pi));
    core.memset(pp, 0, 24);
    // CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP
    if CreateProcessW(app, cmdLine, mem.null<u8>(), mem.null<u8>(), 0, u32(134218240), mem.null<u8>(), mem.null<u16>(), sp, pp) != 0 {
        closeH(mem.cast<int>(pp)[0]);
        closeH(mem.cast<int>(pp)[1]);
    }
    if !mem.isNull(app) { mem.free(app); }
    mem.free(cmdLine);
    ""
}
