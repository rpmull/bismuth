// The shell (shell32): known folders, and the recycle bin.

import std.interop.com;

@link("shell32") extern c fn SHGetKnownFolderPath(*com.Guid id, u32 flags, int token, **u16 path) : i32;
@link("shell32") extern c fn SHQueryRecycleBinW(*u16 root, *u8 info) : i32;
@link("shell32") extern c fn SHEmptyRecycleBinW(int hwnd, *u16 root, u32 flags) : i32;
@link("shell32") extern c fn SHFileOperationW(*u8 op) : i32;

// KnownFolder is a folder the shell knows by FOLDERID (KnownFolders.h).
enum KnownFolder {
    LocalAppData,       // %LOCALAPPDATA%
    LocalAppDataLow,
    RoamingAppData,     // %APPDATA%
    ProgramData,        // %ProgramData%, for every user
    Profile,            // %USERPROFILE%
    Desktop,
    Documents,
    Downloads,
    Pictures,
    Music,
    Videos,
    Programs,           // the Start menu's programs
    Startup,            // run at sign-in
    ProgramFiles,
    System,             // System32
    Windows,
    Fonts,
    Public,
}

impl KnownFolder {
    // guid is the folder's FOLDERID.
    fn guid(self) : com.Guid {
        match self {
            LocalAppData => com.Guid { a: 4055050117, b: 28602, c: 20431, d: [157, 85, 123, 142, 127, 21, 112, 145] },   // {F1B32785-6FBA-4FCF-9D55-7B8E7F157091}
            LocalAppDataLow => com.Guid { a: 2770379172, b: 6016, c: 20470, d: [189, 24, 22, 115, 67, 197, 175, 22] },   // {A520A1A4-1780-4FF6-BD18-167343C5AF16}
            RoamingAppData => com.Guid { a: 1052149211, b: 26105, c: 19702, d: [160, 58, 227, 239, 101, 114, 159, 61] },   // {3EB685DB-65F9-4CF6-A03A-E3EF65729F3D}
            ProgramData => com.Guid { a: 1655397762, b: 64961, c: 19907, d: [169, 221, 7, 13, 29, 73, 93, 151] },   // {62AB5D82-FDC1-4DC3-A9DD-070D1D495D97}
            Profile => com.Guid { a: 1584170383, b: 3618, c: 18272, d: [154, 254, 234, 51, 23, 182, 113, 115] },   // {5E6C858F-0E22-4760-9AFE-EA3317B67173}
            Desktop => com.Guid { a: 3032468538, b: 56108, c: 16972, d: [176, 41, 127, 233, 154, 135, 198, 65] },   // {B4BFCC3A-DB2C-424C-B029-7FE99A87C641}
            Documents => com.Guid { a: 4258503376, b: 9103, c: 18095, d: [173, 180, 108, 133, 72, 3, 105, 199] },   // {FDD39AD0-238F-46AF-ADB4-6C85480369C7}
            Downloads => com.Guid { a: 927851152, b: 4671, c: 17765, d: [145, 100, 57, 196, 146, 94, 70, 123] },   // {374DE290-123F-4565-9164-39C4925E467B}
            Pictures => com.Guid { a: 870482224, b: 19998, c: 18038, d: [131, 90, 152, 57, 92, 59, 195, 187] },   // {33E28130-4E1E-4676-835A-98395C3BC3BB}
            Music => com.Guid { a: 1272501617, b: 27929, c: 18643, d: [190, 151, 66, 34, 32, 8, 14, 67] },   // {4BD8D571-6D19-48D3-BE97-422220080E43}
            Videos => com.Guid { a: 412654365, b: 39349, c: 17755, d: [132, 28, 171, 124, 116, 228, 221, 252] },   // {18989B1D-99B5-455B-841C-AB7C74E4DDFC}
            Programs => com.Guid { a: 2810142071, b: 11819, c: 17603, d: [166, 162, 171, 166, 1, 5, 74, 81] },   // {A77F5D77-2E2B-44C3-A6A2-ABA601054A51}
            Startup => com.Guid { a: 3111985339, b: 62570, c: 19607, d: [186, 16, 94, 54, 8, 67, 8, 84] },   // {B97D20BB-F46A-4C97-BA10-5E3608430854}
            ProgramFiles => com.Guid { a: 2422105014, b: 49599, c: 18766, d: [178, 156, 101, 183, 50, 211, 210, 26] },   // {905E63B6-C1BF-494E-B29C-65B732D3D21A}
            System => com.Guid { a: 448876151, b: 743, c: 20061, d: [183, 68, 46, 177, 174, 81, 152, 183] },   // {1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}
            Windows => com.Guid { a: 4086035460, b: 7491, c: 17138, d: [147, 5, 103, 222, 11, 40, 252, 35] },   // {F38BF404-1D43-42F2-9305-67DE0B28FC23}
            Fonts => com.Guid { a: 4246899895, b: 44561, c: 19171, d: [134, 76, 22, 243, 145, 10, 184, 254] },   // {FD228CB7-AE11-4AE3-864C-16F3910AB8FE}
            Public => com.Guid { a: 3755964066, b: 51242, c: 19811, d: [144, 106, 86, 68, 172, 69, 115, 133] },   // {DFDF76A2-C82A-4D63-906A-5644AC457385}
        }
    }
}

// KF_FLAG_* for knownFolder
const KF_FLAG_CREATE = 32768;           // make it if it does not exist
const KF_FLAG_DONT_VERIFY = 16384;
const KF_FLAG_NO_ALIAS = 4096;

// knownFolder is a known folder's path (SHGetKnownFolderPath) for this
// process's user, or for another user's token (Token.handle(), while
// acting for them; the token needs TOKEN_QUERY and TOKEN_IMPERSONATE).
fn knownFolder(KnownFolder f, int flags = 0, int token = 0) : str ! WinError { knownFolderById(f.guid(), flags, token) }

// knownFolderById is knownFolder for any FOLDERID.
fn knownFolderById(com.Guid id, int flags = 0, int token = 0) : str ! WinError unsafe {
    var g = id;
    var p = mem.null<u16>();
    let hr = SHGetKnownFolderPath(mem.addr(g), u32.wrap(flags), token, mem.addr(p));
    if hr < 0 {
        com.CoTaskMemFree(mem.cast<u8>(p));
        return winErr("SHGetKnownFolderPath {id}", int(hr));
    }
    com.takeString(p)
}

// RecycleBin is what a recycle bin holds (SHQUERYRBINFO).
struct RecycleBin {
    int bytes;
    int items;
}

// recycleBin sizes the recycle bin of one drive ("C:\\") or, for "", of
// every drive.
fn recycleBin(view str root = "") : RecycleBin ! WinError unsafe {
    // SHQUERYRBINFO: cbSize, then i64Size (8) and i64NumItems (16); 24 bytes on x64
    var [3]u64 info;
    info[0] = 24;
    info[1] = 0;
    info[2] = 0;
    let w = wide(root);
    let hr = SHQueryRecycleBinW(root.isEmpty() ? mem.null<u16>() : w.asSlice().data(), mem.cast<u8>(mem.addr(info)));
    if hr < 0 { return winErr("SHQueryRecycleBinW {root}", int(hr)); }
    RecycleBin { bytes: int(info[1]), items: int(info[2]) }
}

// emptyRecycleBin empties one drive's recycle bin, or every one for "",
// with no confirmation, progress or sound.
fn emptyRecycleBin(view str root = "") : void ! WinError unsafe {
    let w = wide(root);
    // SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND
    let hr = SHEmptyRecycleBinW(0, root.isEmpty() ? mem.null<u16>() : w.asSlice().data(), 7);
    // an empty bin answers E_UNEXPECTED
    if hr < 0 && int(hr) != com.E_UNEXPECTED { return winErr("SHEmptyRecycleBinW {root}", int(hr)); }
}

// recycle moves files or folders (full paths) to the recycle bin, quietly
// (SHFileOperationW, FO_DELETE with FOF_ALLOWUNDO).
fn recycle(view List<str> paths) : void ! WinError unsafe {
    if paths.isEmpty() { return; }
    // pFrom: the paths, each NUL-terminated, then another NUL
    var List<u16> from = [];
    for p in paths {
        ref from.append(toUtf16(p));
        ref from.push(0);
    }
    ref from.push(0);
    // SHFILEOPSTRUCTW on x64: hwnd, wFunc (8), pFrom (16), pTo (24), fFlags
    // (32), fAnyOperationsAborted (36), hNameMappings (40),
    // lpszProgressTitle (48); 56 bytes
    var [7]u64 op;
    for i in 0..7 { op[i] = 0; }
    let o = mem.cast<u8>(mem.addr(op));
    // FO_DELETE
    mem.cast<u32>(mem.offset(o, 8))[0] = 3;
    mem.cast<*u16>(mem.offset(o, 16))[0] = from.asSlice().data();
    // FOF_SILENT | FOF_NOCONFIRMATION | FOF_ALLOWUNDO | FOF_NOERRORUI
    mem.cast<u16>(mem.offset(o, 32))[0] = 1108;
    let r = int(SHFileOperationW(o));
    if r != 0 { return winErr("SHFileOperationW {paths[0]}", r); }
    if mem.cast<i32>(mem.offset(o, 36))[0] != 0 { return winErr("SHFileOperationW {paths[0]}: aborted", ERROR_CANCELLED); }
}

const ERROR_CANCELLED = 1223;
