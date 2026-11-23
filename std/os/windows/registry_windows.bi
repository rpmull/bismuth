// The registry (advapi32): keys under the predefined roots, values of the
// usual types, enumeration and deletion. Paths use backslashes
// ("Software\\Phosphorus"); value name "" is the key's default value.
// Registry functions return their error code rather than setting
// GetLastError, and WinError carries it either way.

@link("advapi32") extern c fn RegOpenKeyExW(int key, *u16 sub, u32 options, u32 sam, *int result) : i32;
@link("advapi32") extern c fn RegCreateKeyExW(int key, *u16 sub, u32 reserved, *u16 class, u32 options, u32 sam, *u8 sa, *int result, *u32 disposition) : i32;
@link("advapi32") extern c fn RegCloseKey(int key) : i32;
@link("advapi32") extern c fn RegQueryValueExW(int key, *u16 name, *u32 reserved, *u32 kind, *u8 data, *u32 size) : i32;
@link("advapi32") extern c fn RegSetValueExW(int key, *u16 name, u32 reserved, u32 kind, *u8 data, u32 size) : i32;
@link("advapi32") extern c fn RegEnumKeyExW(int key, u32 index, *u16 name, *u32 nameLen, *u32 reserved, *u16 class, *u32 classLen, *u8 lastWrite) : i32;
@link("advapi32") extern c fn RegEnumValueW(int key, u32 index, *u16 name, *u32 nameLen, *u32 reserved, *u32 kind, *u8 data, *u32 dataLen) : i32;
@link("advapi32") extern c fn RegDeleteValueW(int key, *u16 name) : i32;
@link("advapi32") extern c fn RegDeleteKeyExW(int key, *u16 sub, u32 sam, u32 reserved) : i32;
@link("advapi32") extern c fn RegDeleteTreeW(int key, *u16 sub) : i32;
@link("advapi32") extern c fn RegOpenCurrentUser(u32 sam, *int result) : i32;
@link("advapi32") extern c fn RegGetValueW(int key, *u16 sub, *u16 name, u32 flags, *u32 kind, *u8 data, *u32 size) : i32;

// Value types (winnt.h)
const REG_NONE = 0;
const REG_SZ = 1;
const REG_EXPAND_SZ = 2;
const REG_BINARY = 3;
const REG_DWORD = 4;
const REG_MULTI_SZ = 7;
const REG_QWORD = 11;

const ERROR_INVALID_DATATYPE = 1629;
const KEY_WOW64_64KEY = 256;

// Root is one of the predefined keys every path starts from.
enum Root {
    ClassesRoot,    // HKEY_CLASSES_ROOT
    CurrentUser,    // HKEY_CURRENT_USER: no administrator rights needed
    LocalMachine,   // HKEY_LOCAL_MACHINE: writing needs administrator rights
    Users,          // HKEY_USERS
    CurrentConfig,  // HKEY_CURRENT_CONFIG
}

// Access is what a key is opened for.
enum Access {
    Read,           // KEY_READ: values, subkeys, enumeration
    ReadWrite,      // KEY_READ | KEY_WRITE: also setting values and creating subkeys
    All,            // KEY_ALL_ACCESS: also deleting subtrees and changing security
}

// Value is one registry value, by type.
enum Value {
    None,
    Str(str),                    // REG_SZ
    ExpandStr(str),              // REG_EXPAND_SZ, with its %VARIABLES% unexpanded
    Binary(List<u8>),            // REG_BINARY
    Dword(u32),                  // REG_DWORD
    Qword(u64),                  // REG_QWORD
    MultiStr(List<str>),         // REG_MULTI_SZ
    Other(int kind, List<u8> data),
}

// Key is an open registry key. Close it with close() (or defer); the
// handle is shared by copies.
struct Key {
    priv int h;
    priv str path;
}

// The predefined keys are HKEYs 0x80000000 and up, sign-extended.
fn rootHandle(Root r) : int {
    match r {
        ClassesRoot => -2147483648,
        CurrentUser => -2147483647,
        LocalMachine => -2147483646,
        Users => -2147483645,
        CurrentConfig => -2147483643,
    }
}

fn rootName(Root r) : str {
    match r {
        ClassesRoot => "HKEY_CLASSES_ROOT",
        CurrentUser => "HKEY_CURRENT_USER",
        LocalMachine => "HKEY_LOCAL_MACHINE",
        Users => "HKEY_USERS",
        CurrentConfig => "HKEY_CURRENT_CONFIG",
    }
}

fn samOf(Access a) : u32 {
    let base = match a {
        Read => 131097,         // KEY_READ 0x20019
        ReadWrite => 131103,    // KEY_READ | KEY_WRITE 0x2001f
        All => 983103,          // KEY_ALL_ACCESS 0xf003f
    };
    u32(base | KEY_WOW64_64KEY)
}

fn regOpen(int parent, str parentPath, str sub, Access access) : Key ! WinError unsafe {
    let w = wide(sub);
    var int h = 0;
    let r = int(RegOpenKeyExW(parent, w.asSlice().data(), 0, samOf(access), mem.addr(h)));
    let path = joinPath(parentPath, sub);
    if r != 0 { return winErr("RegOpenKeyExW {path}", r); }
    Key { h: h, path: path }
}

fn regCreate(int parent, str parentPath, str sub, Access access) : Key ! WinError unsafe {
    let w = wide(sub);
    var int h = 0;
    var u32 disp = 0;
    let r = int(RegCreateKeyExW(parent, w.asSlice().data(), 0, mem.null<u16>(), 0, samOf(access), mem.null<u8>(), mem.addr(h), mem.addr(disp)));
    let path = joinPath(parentPath, sub);
    if r != 0 { return winErr("RegCreateKeyExW {path}", r); }
    Key { h: h, path: path }
}

fn joinPath(str a, str b) : str { b.isEmpty() ? a : "{a}\\{b}" }

// openKey opens an existing key, as root\path.
fn openKey(Root root, str path, Access access = .Read) : Key ! WinError { unsafe { regOpen(rootHandle(root), rootName(root), path, access) } }

// createKey opens a key, creating it and any missing keys above it.
fn createKey(Root root, str path, Access access = .ReadWrite) : Key ! WinError { unsafe { regCreate(rootHandle(root), rootName(root), path, access) } }

// deleteKey deletes a key that has no subkeys.
fn deleteKey(Root root, str path) : void ! WinError unsafe {
    let w = wide(path);
    let r = int(RegDeleteKeyExW(rootHandle(root), w.asSlice().data(), u32(KEY_WOW64_64KEY), 0));
    if r != 0 { return winErr("RegDeleteKeyExW {rootName(root)}\\{path}", r); }
}

// deleteTree deletes a key with everything under it.
fn deleteTree(Root root, str path) : void ! WinError {
    if path.isEmpty() { return winErr("RegDeleteTreeW: refusing to empty {rootName(root)}", ERROR_INVALID_PARAMETER); }
    let k = openKey(root, path, .All)?;
    let r = unsafe { int(RegDeleteTreeW(k.h, mem.null<u16>())) };
    k.close();
    if r != 0 { return winErr("RegDeleteTreeW {rootName(root)}\\{path}", r); }
    deleteKey(root, path)
}

// openCurrentUser opens HKEY_CURRENT_USER of the user the calling OS
// thread acts for (RegOpenCurrentUser): while impersonating
// (Token.impersonate), that user's hive, which the predefined
// HKEY_CURRENT_USER does not follow in a service. Close it.
fn openCurrentUser(Access access = .Read) : Key ! WinError unsafe {
    var int h = 0;
    let r = int(RegOpenCurrentUser(samOf(access), mem.addr(h)));
    if r != 0 { return winErr("RegOpenCurrentUser", r); }
    Key { h: h, path: "HKEY_CURRENT_USER" }
}

// keyOf wraps an HKEY opened elsewhere (a predefined key's value, or one
// another API returned), with the path to name it by in errors. close()
// closes it.
fn keyOf(int hkey, str path) : Key { Key { h: hkey, path: path } }

// rootKey is a predefined key as a Key, for getValue on a path below it
// (closing it does nothing).
fn rootKey(Root root) : Key { Key { h: rootHandle(root), path: rootName(root) } }

// getValue reads root\path's value name in one call (RegGetValueW).
fn getValue(Root root, str path, str name, bool expand = false) : Value ! WinError { rootKey(root).getValue(path, name, expand) }

// keyExists reports whether root\path can be opened for reading.
fn keyExists(Root root, str path) : bool {
    match openKey(root, path) {
        Ok(k) => {
            k.close();
            true
        },
        Err(e) => false,
    }
}

impl Key {
    // path is the key's full name, starting with its root.
    fn path(view self) : str { self.path }

    // handle is the HKEY, for calls this module does not wrap.
    fn handle(view self) : int { self.h }

    fn open(view self, str sub, Access access = .Read) : Key ! WinError { unsafe { regOpen(self.h, self.path, sub, access) } }

    fn create(view self, str sub, Access access = .ReadWrite) : Key ! WinError { unsafe { regCreate(self.h, self.path, sub, access) } }

    // raw reads a value's type and bytes.
    fn raw(view self, str name) : (int, List<u8>) ! WinError unsafe {
        let w = wide(name);
        let wn = w.asSlice().data();
        var u32 kind = 0;
        var u32 size = 0;
        var r = int(RegQueryValueExW(self.h, wn, mem.null<u32>(), mem.addr(kind), mem.null<u8>(), mem.addr(size)));
        loop {
            if r != 0 { return winErr("RegQueryValueExW {self.path}\\{name}", r); }
            // room for a missing terminator on a string
            let cap = int(size) + 4;
            let p = mem.alloc<u8>(cap);
            var u32 got = u32(cap);
            r = int(RegQueryValueExW(self.h, wn, mem.null<u32>(), mem.addr(kind), p, mem.addr(got)));
            if r == 0 { return (int(kind), List<u8>.fromRaw(p, int(got), cap)); }
            mem.free(p);
            // ERROR_MORE_DATA: it grew between the calls; size it again
            if r == ERROR_MORE_DATA { r = int(RegQueryValueExW(self.h, wn, mem.null<u32>(), mem.addr(kind), mem.null<u8>(), mem.addr(size))); }
        }
    }

    // get reads a value of any type.
    fn get(view self, str name) : Value ! WinError {
        let (kind, data) = self.raw(name)?;
        decodeValue(kind, data)
    }

    // getValue reads value name of subkey sub ("" for this key) with
    // RegGetValueW, without opening the subkey first; expand turns a
    // REG_EXPAND_SZ's %VARIABLES% into their values (as a Str).
    fn getValue(view self, str sub, str name, bool expand = false) : Value ! WinError unsafe {
        let ws = wide(sub);
        let wn = wide(name);
        let sp = sub.isEmpty() ? mem.null<u16>() : ws.asSlice().data();
        // RRF_RT_ANY, and RRF_NOEXPAND unless expanding
        let flags = u32(expand ? 65535 : 65535 | 268435456);
        let what = sub.isEmpty() ? "{self.path}\\{name}" : "{self.path}\\{sub}\\{name}";
        var u32 kind = 0;
        var u32 size = 0;
        var r = int(RegGetValueW(self.h, sp, wn.asSlice().data(), flags, mem.addr(kind), mem.null<u8>(), mem.addr(size)));
        loop {
            if r != 0 { return winErr("RegGetValueW {what}", r); }
            let cap = int(size) + 4;
            let p = mem.allocZeroed<u8>(cap);
            var u32 got = u32(cap);
            r = int(RegGetValueW(self.h, sp, wn.asSlice().data(), flags, mem.addr(kind), p, mem.addr(got)));
            if r == 0 {
                let data = List<u8>.fromRaw(p, int(got), cap);
                // an expanded REG_EXPAND_SZ comes back as text, without its %
                let k = expand && int(kind) == REG_EXPAND_SZ ? REG_SZ : int(kind);
                return decodeValue(k, data);
            }
            mem.free(p);
            // it grew, or expanding it took more room than the size said
            if r == ERROR_MORE_DATA {
                size = u32.wrap(max(int(got), cap) * 2);
                r = 0;
            }
        }
    }

    // has reports whether the key has a value by this name.
    fn has(view self, str name) : bool unsafe {
        let w = wide(name);
        RegQueryValueExW(self.h, w.asSlice().data(), mem.null<u32>(), mem.null<u32>(), mem.null<u8>(), mem.null<u32>()) == 0
    }

    // getStr reads a REG_SZ (or REG_EXPAND_SZ, unexpanded).
    fn getStr(view self, str name) : str ! WinError {
        match self.get(name)? {
            Str(s) => s,
            ExpandStr(s) => s,
            _ => winErr("{self.path}\\{name}: not a string value", ERROR_INVALID_DATATYPE),
        }
    }

    fn getDword(view self, str name) : u32 ! WinError {
        match self.get(name)? {
            Dword(v) => v,
            _ => winErr("{self.path}\\{name}: not a REG_DWORD value", ERROR_INVALID_DATATYPE),
        }
    }

    fn getQword(view self, str name) : u64 ! WinError {
        match self.get(name)? {
            Qword(v) => v,
            _ => winErr("{self.path}\\{name}: not a REG_QWORD value", ERROR_INVALID_DATATYPE),
        }
    }

    // getBinary reads a value's bytes, whatever its type.
    fn getBinary(view self, str name) : List<u8> ! WinError {
        let (kind, data) = self.raw(name)?;
        data
    }

    fn getMultiStr(view self, str name) : List<str> ! WinError {
        match self.get(name)? {
            MultiStr(v) => v,
            _ => winErr("{self.path}\\{name}: not a REG_MULTI_SZ value", ERROR_INVALID_DATATYPE),
        }
    }

    // setRaw writes a value of any type from its bytes.
    fn setRaw(view self, str name, int kind, *u8 data, int n) : void ! WinError unsafe {
        let w = wide(name);
        let r = int(RegSetValueExW(self.h, w.asSlice().data(), 0, u32.wrap(kind), data, u32.wrap(n)));
        if r != 0 { return winErr("RegSetValueExW {self.path}\\{name}", r); }
    }

    fn set(view self, str name, view Value v) : void ! WinError {
        match v {
            None => unsafe { self.setRaw(name, REG_NONE, mem.null<u8>(), 0) },
            Str(s) => self.setStr(name, s),
            ExpandStr(s) => self.setExpandStr(name, s),
            Binary(b) => self.setBinary(name, b),
            Dword(x) => self.setDword(name, x),
            Qword(x) => self.setQword(name, x),
            MultiStr(xs) => self.setMultiStr(name, xs),
            Other(kind, data) => unsafe { self.setRaw(name, kind, data.asSlice().data(), data.len()) },
        }
    }

    fn setStr(view self, str name, str value) : void ! WinError unsafe {
        let w = wide(value);
        self.setRaw(name, REG_SZ, mem.cast<u8>(w.asSlice().data()), w.len() * 2)
    }

    fn setExpandStr(view self, str name, str value) : void ! WinError unsafe {
        let w = wide(value);
        self.setRaw(name, REG_EXPAND_SZ, mem.cast<u8>(w.asSlice().data()), w.len() * 2)
    }

    fn setDword(view self, str name, u32 value) : void ! WinError unsafe {
        var v = value;
        self.setRaw(name, REG_DWORD, mem.cast<u8>(mem.addr(v)), 4)
    }

    fn setQword(view self, str name, u64 value) : void ! WinError unsafe {
        var v = value;
        self.setRaw(name, REG_QWORD, mem.cast<u8>(mem.addr(v)), 8)
    }

    fn setBinary(view self, str name, view List<u8> value) : void ! WinError unsafe {
        self.setRaw(name, REG_BINARY, value.asSlice().data(), value.len())
    }

    // setMultiStr writes a REG_MULTI_SZ. Its strings cannot be empty:
    // an empty one would end the list.
    fn setMultiStr(view self, str name, view List<str> value) : void ! WinError unsafe {
        var w = List<u16>();
        for s in value {
            if s.isEmpty() { return winErr("RegSetValueExW {self.path}\\{name}: empty string in a REG_MULTI_SZ", ERROR_INVALID_PARAMETER); }
            encodeInto(ref w, s.cstr(), s.len());
            ref w.push(0);
        }
        if value.len() == 0 { ref w.push(0); }
        ref w.push(0);
        self.setRaw(name, REG_MULTI_SZ, mem.cast<u8>(w.asSlice().data()), w.len() * 2)
    }

    fn deleteValue(view self, str name) : void ! WinError unsafe {
        let w = wide(name);
        let r = int(RegDeleteValueW(self.h, w.asSlice().data()));
        if r != 0 { return winErr("RegDeleteValueW {self.path}\\{name}", r); }
    }

    // deleteSubKey deletes a subkey that has no subkeys of its own.
    fn deleteSubKey(view self, str sub) : void ! WinError unsafe {
        let w = wide(sub);
        let r = int(RegDeleteKeyExW(self.h, w.asSlice().data(), u32(KEY_WOW64_64KEY), 0));
        if r != 0 { return winErr("RegDeleteKeyExW {self.path}\\{sub}", r); }
    }

    // deleteSubTree deletes a subkey and everything under it (the key
    // needs Access.All).
    fn deleteSubTree(view self, str sub) : void ! WinError unsafe {
        let w = wide(sub);
        let r = int(RegDeleteTreeW(self.h, w.asSlice().data()));
        if r != 0 { return winErr("RegDeleteTreeW {self.path}\\{sub}", r); }
        if !sub.isEmpty() {
            // RegDeleteTreeW leaves the key itself when it had values only
            let r2 = int(RegDeleteKeyExW(self.h, w.asSlice().data(), u32(KEY_WOW64_64KEY), 0));
            if r2 != 0 && r2 != ERROR_FILE_NOT_FOUND { return winErr("RegDeleteKeyExW {self.path}\\{sub}", r2); }
        }
    }

    // subkeys lists the names of the key's subkeys.
    fn subkeys(view self) : List<str> ! WinError unsafe {
        var out = List<str>();
        var [256]u16 buf;     // key names are at most 255 characters
        let p = mem.cast<u16>(mem.addr(buf));
        var u32 i = 0;
        loop {
            var u32 n = 256;
            let r = int(RegEnumKeyExW(self.h, i, p, mem.addr(n), mem.null<u32>(), mem.null<u16>(), mem.null<u32>(), mem.null<u8>()));
            if r == ERROR_NO_MORE_ITEMS { break; }
            if r != 0 { return winErr("RegEnumKeyExW {self.path}", r); }
            ref out.push(fromWide(p, int(n)));
            i += 1;
        }
        out
    }

    // values lists the names of the key's values ("" for the default one).
    fn values(view self) : List<str> ! WinError unsafe {
        var out = List<str>();
        let p = mem.alloc<u16>(16384);    // value names are at most 16383 characters
        defer mem.free(p);
        var u32 i = 0;
        loop {
            var u32 n = 16384;
            let r = int(RegEnumValueW(self.h, i, p, mem.addr(n), mem.null<u32>(), mem.null<u32>(), mem.null<u8>(), mem.null<u32>()));
            if r == ERROR_NO_MORE_ITEMS { break; }
            if r != 0 { return winErr("RegEnumValueW {self.path}", r); }
            ref out.push(fromWide(p, int(n)));
            i += 1;
        }
        out
    }

    fn close(view self) unsafe {
        // the predefined roots are not closed
        if self.h == 0 || (self.h >= -2147483648 && self.h <= -2147483643) { return; }
        RegCloseKey(self.h);
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Key({self.path})"); }
}

// decodeValue turns a value's type and bytes into a Value.
fn decodeValue(int kind, view List<u8> data) : Value ! WinError unsafe {
    let p = data.asSlice().data();
    let n = data.len();
    if kind == REG_SZ || kind == REG_EXPAND_SZ {
        // up to the first terminator: the size RegGetValueW reports for an
        // expanded REG_EXPAND_SZ can run past the text it wrote
        let w = mem.cast<u16>(p);
        var k = 0;
        while k < n / 2 && w[k] != 0 { k += 1; }
        let s = fromWide(w, k);
        return kind == REG_SZ ? Value.Str(s) : Value.ExpandStr(s);
    }
    if kind == REG_DWORD && n >= 4 { return Value.Dword(mem.cast<u32>(p)[0]); }
    if kind == REG_QWORD && n >= 8 { return Value.Qword(mem.cast<u64>(p)[0]); }
    if kind == REG_BINARY { return Value.Binary(data); }
    if kind == REG_NONE && n == 0 { return Value.None; }
    if kind == REG_MULTI_SZ {
        var out = List<str>();
        let w = mem.cast<u16>(p);
        let k = n / 2;
        var start = 0;
        var i = 0;
        while i < k {
            if w[i] == 0 {
                if i == start { break; }    // the empty string that ends the list
                ref out.push(fromWide(mem.offset(w, start), i - start));
                start = i + 1;
            }
            i += 1;
        }
        if start < k && i == k { ref out.push(fromWide(mem.offset(w, start), k - start)); }    // no terminator
        return Value.MultiStr(out);
    }
    Value.Other(kind, data)
}
