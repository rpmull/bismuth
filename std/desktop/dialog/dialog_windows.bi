// dialog on Windows: the common item dialogs (IFileOpenDialog,
// IFileSaveDialog) and MessageBoxW, on the calling thread in a
// single-threaded COM apartment, owned by the parent's HWND or else the
// thread's active window.

import std.interop.com;
import std.os.windows;

@link("user32") extern c fn GetActiveWindow() : int;
@link("user32") extern c fn MessageBoxW(int hwnd, *u16 text, *u16 caption, u32 kind) : i32;
@link("ole32") extern c fn CoInitializeEx(*u8 reserved, u32 model) : i32;
@link("ole32") extern c fn CoUninitialize();
@link("ole32") extern c fn CoTaskMemFree(*u8 p);
@link("shell32") extern c fn SHCreateItemFromParsingName(*u16 path, *u8 bindCtx, *com.Guid iid, **u8 out) : i32;

// {DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}
const CLSID_FILE_OPEN_DIALOG = com.Guid { a: 3692845724, b: 59530, c: 19934, d: [165, 161, 96, 248, 42, 32, 174, 247] };
// {C0B4E2F3-BA21-4773-8DBA-335EC946EB8B}
const CLSID_FILE_SAVE_DIALOG = com.Guid { a: 3233080051, b: 47649, c: 18291, d: [141, 186, 51, 94, 201, 70, 235, 139] };
// {D57C7288-D4AD-4768-BE02-9D969532D960}
const IID_IFILE_OPEN_DIALOG = com.Guid { a: 3581702792, b: 54445, c: 18280, d: [190, 2, 157, 150, 149, 50, 217, 96] };
// {84BCCD23-5FDE-4CDB-AEA4-AF64B83D78AB}
const IID_IFILE_SAVE_DIALOG = com.Guid { a: 2226965795, b: 24542, c: 19675, d: [174, 164, 175, 100, 184, 61, 120, 171] };
// {43826D1E-E718-42EE-BC55-A1E261C37BFE}
const IID_ISHELL_ITEM = com.Guid { a: 1132621086, b: 59160, c: 17134, d: [188, 85, 161, 226, 97, 195, 123, 254] };

// FILEOPENDIALOGOPTIONS
const FOS_OVERWRITEPROMPT = 2;
const FOS_NOCHANGEDIR = 8;
const FOS_PICKFOLDERS = 32;
const FOS_FORCEFILESYSTEM = 64;
const FOS_ALLOWMULTISELECT = 512;
const FOS_PATHMUSTEXIST = 2048;
const FOS_FILEMUSTEXIST = 4096;

const SIGDN_FILESYSPATH = 2147844096;    // 0x80058000
const HR_CANCELLED = -2147023673;        // HRESULT_FROM_WIN32(ERROR_CANCELLED), 0x800704C7

// IFileDialog's vtable slots (after IUnknown's three and IModalWindow's Show)
const SLOT_SHOW = 3;
const SLOT_SET_FILE_TYPES = 4;
const SLOT_SET_OPTIONS = 9;
const SLOT_GET_OPTIONS = 10;
const SLOT_SET_FOLDER = 12;
const SLOT_SET_FILE_NAME = 15;
const SLOT_SET_TITLE = 17;
const SLOT_GET_RESULT = 20;
const SLOT_SET_DEFAULT_EXTENSION = 22;
const SLOT_GET_RESULTS = 27;     // IFileOpenDialog
// IShellItem
const SLOT_GET_DISPLAY_NAME = 5;
// IShellItemArray
const SLOT_GET_COUNT = 7;
const SLOT_GET_ITEM_AT = 8;

type FnShow = extern c fn(*u8, int) : i32;
type FnSetFileTypes = extern c fn(*u8, u32, *FilterSpec) : i32;
type FnSetOptions = extern c fn(*u8, u32) : i32;
type FnGetOptions = extern c fn(*u8, *u32) : i32;
type FnSetItem = extern c fn(*u8, *u8) : i32;
type FnSetText = extern c fn(*u8, *u16) : i32;
type FnGetItem = extern c fn(*u8, **u8) : i32;
type FnDisplayName = extern c fn(*u8, u32, **u16) : i32;
type FnGetCount = extern c fn(*u8, *u32) : i32;
type FnGetItemAt = extern c fn(*u8, u32, **u8) : i32;

// COMDLG_FILTERSPEC
struct FilterSpec {
    *u16 name;
    *u16 spec;
}

// Apartment joins the thread to a single-threaded apartment for one
// dialog; leave undoes it when this call joined.
struct Apartment {
    bool joined;

    fn enter() : Apartment unsafe {
        let hr = CoInitializeEx(mem.null<u8>(), 6);   // COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE
        // RPC_E_CHANGED_MODE: the thread is in the multithreaded apartment
        // already, where the dialogs work too
        Apartment { joined: hr >= 0 }
    }

    fn leave(view self) unsafe { if self.joined { CoUninitialize(); } }
}

// owner is the parent's HWND, or the thread's active window.
fn owner(view webview.NativeHandle h) : int unsafe {
    if h.kind == webview.NATIVE_WIN32 && !mem.isNull(h.window) { return core.bitcast<int>(h.window); }
    GetActiveWindow()
}

fn failed(view str call, i32 hr) : DialogError { DialogError.Failed("{call}: {com.hrText(hr)}") }

fn sysPick(Mode mode, Options o) : List<str> ! DialogError unsafe {
    let apt = Apartment.enter();
    defer apt.leave();
    let save = mode == Mode.SaveFile;
    var i32 hr = 0;
    let d = com.create(save ? CLSID_FILE_SAVE_DIALOG : CLSID_FILE_OPEN_DIALOG, save ? IID_IFILE_SAVE_DIALOG : IID_IFILE_OPEN_DIALOG, ref hr, com.CLSCTX_INPROC_SERVER);
    if hr < 0 || mem.isNull(d) { return failed("CoCreateInstance(FileDialog)", hr); }
    defer com.release(d);

    var u32 opts = 0;
    com.method<FnGetOptions>(d, SLOT_GET_OPTIONS)(d, mem.addr(opts));
    let more = FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST | match mode {
        OpenFile => FOS_FILEMUSTEXIST | (o.multiple ? FOS_ALLOWMULTISELECT : 0),
        OpenFolder => FOS_PICKFOLDERS | (o.multiple ? FOS_ALLOWMULTISELECT : 0),
        SaveFile => FOS_OVERWRITEPROMPT,
    };
    hr = com.method<FnSetOptions>(d, SLOT_SET_OPTIONS)(d, opts | u32(more));
    if hr < 0 { return failed("IFileDialog::SetOptions", hr); }

    if !o.title.isEmpty() {
        let t = windows.wide(o.title);
        com.method<FnSetText>(d, SLOT_SET_TITLE)(d, t.asSlice().data());
    }
    if save && !o.fileName.isEmpty() {
        let n = windows.wide(o.fileName);
        com.method<FnSetText>(d, SLOT_SET_FILE_NAME)(d, n.asSlice().data());
    }

    // the filters' strings live until Show returns
    var List<List<u16>> texts = [];
    if mode != Mode.OpenFolder && !o.filters.isEmpty() {
        for f in o.filters {
            ref texts.push(windows.wide(f.name));
            ref texts.push(windows.wide(patterns(f).join(";")));
        }
        let specs = mem.alloc<FilterSpec>(o.filters.len());
        defer mem.free(specs);
        for i in 0..o.filters.len() {
            specs[i] = FilterSpec { name: texts[i * 2].asSlice().data(), spec: texts[i * 2 + 1].asSlice().data() };
        }
        com.method<FnSetFileTypes>(d, SLOT_SET_FILE_TYPES)(d, u32.wrap(o.filters.len()), specs);
        if save {
            // the first filter's first extension is added to a bare name
            let first = o.filters[0].extensions.isEmpty() ? "" : o.filters[0].extensions[0];
            if !first.isEmpty() && first != "*" {
                let e = windows.wide(first.startsWith(".") ? first.sub(1, first.len()) : first);
                com.method<FnSetText>(d, SLOT_SET_DEFAULT_EXTENSION)(d, e.asSlice().data());
            }
        }
    }

    if !o.directory.isEmpty() {
        let w = windows.wide(o.directory.replace("/", "\\"));
        var iid = IID_ISHELL_ITEM;
        var folder = mem.null<u8>();
        if SHCreateItemFromParsingName(w.asSlice().data(), mem.null<u8>(), mem.addr(iid), mem.addr(folder)) >= 0 && !mem.isNull(folder) {
            com.method<FnSetItem>(d, SLOT_SET_FOLDER)(d, folder);
            com.release(folder);
        }
    }

    hr = com.method<FnShow>(d, SLOT_SHOW)(d, owner(handleOf(o.parent)));
    if hr == i32(HR_CANCELLED) { return List<str>(); }
    if hr < 0 { return failed("IFileDialog::Show", hr); }

    var out = List<str>();
    if save || !o.multiple {
        var item = mem.null<u8>();
        hr = com.method<FnGetItem>(d, SLOT_GET_RESULT)(d, mem.addr(item));
        if hr < 0 { return failed("IFileDialog::GetResult", hr); }
        defer com.release(item);
        ref out.push(itemPath(item)?);
        return out;
    }
    var arr = mem.null<u8>();
    hr = com.method<FnGetItem>(d, SLOT_GET_RESULTS)(d, mem.addr(arr));
    if hr < 0 { return failed("IFileOpenDialog::GetResults", hr); }
    defer com.release(arr);
    var u32 n = 0;
    com.method<FnGetCount>(arr, SLOT_GET_COUNT)(arr, mem.addr(n));
    for i in 0..int(n) {
        var item = mem.null<u8>();
        if com.method<FnGetItemAt>(arr, SLOT_GET_ITEM_AT)(arr, u32.wrap(i), mem.addr(item)) < 0 { continue; }
        let p = itemPath(item);
        com.release(item);
        ref out.push(p?);
    }
    out
}

// itemPath is a shell item's file system path.
fn itemPath(*u8 item) : str ! DialogError unsafe {
    var name = mem.null<u16>();
    let hr = com.method<FnDisplayName>(item, SLOT_GET_DISPLAY_NAME)(item, u32(SIGDN_FILESYSPATH), mem.addr(name));
    if hr < 0 { return failed("IShellItem::GetDisplayName", hr); }
    let s = windows.fromWideZ(name);
    CoTaskMemFree(mem.cast<u8>(name));
    s
}

// MessageBox types and answers
const MB_OK = 0;
const MB_OKCANCEL = 1;
const MB_YESNO = 4;
const MB_ICONERROR = 16;
const MB_ICONQUESTION = 32;
const MB_ICONWARNING = 48;
const MB_ICONINFORMATION = 64;
const MB_SETFOREGROUND = 65536;
const IDOK = 1;
const IDYES = 6;

fn sysMessage(str title, str text, Level level, int kind, webview.NativeHandle parent) : bool ! DialogError unsafe {
    let buttons = kind == 0 ? MB_OK : kind == 1 ? MB_OKCANCEL : MB_YESNO;
    let icon = match level {
        Info => kind == 0 ? MB_ICONINFORMATION : MB_ICONQUESTION,
        Warning => MB_ICONWARNING,
        Error => MB_ICONERROR,
    };
    let t = windows.wide(text);
    let c = windows.wide(title);
    let r = int(MessageBoxW(owner(parent), t.asSlice().data(), c.asSlice().data(), u32(buttons | icon | MB_SETFOREGROUND)));
    if r == 0 { return DialogError.Failed("MessageBoxW: error {windows.lastError("MessageBoxW").code}"); }
    r == IDOK || r == IDYES
}
