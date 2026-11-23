// opener on Windows: ShellExecuteW, and SHOpenFolderAndSelectItems for
// reveal.

import std.io.fs;
import std.os;
import std.os.windows;

@link("shell32") extern c fn ShellExecuteW(int hwnd, *u16 verb, *u16 file, *u16 params, *u16 dir, i32 show) : int;
@link("shell32") extern c fn ILCreateFromPathW(*u16 path) : *u8;
@link("shell32") extern c fn ILFree(*u8 pidl);
@link("shell32") extern c fn SHOpenFolderAndSelectItems(*u8 folder, u32 n, **u8 items, u32 flags) : i32;
@link("ole32") extern c fn CoInitializeEx(*u8 reserved, u32 model) : i32;
@link("ole32") extern c fn CoUninitialize();

const SW_SHOWNORMAL = 1;

fn sysOpen(str target, bool isPath) : void ! OpenError {
    let r = shellOpen(target);
    if r <= 32 { return OpenError.Failed("ShellExecuteW {target}: error {r}"); }
}

fn shellOpen(view str target) : int unsafe {
    // ShellExecute may use COM (shell extensions): an apartment for the call
    let hr = CoInitializeEx(mem.null<u8>(), 6);   // COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE
    let verb = windows.wide("open");
    let file = windows.wide(target);
    let r = ShellExecuteW(0, verb.asSlice().data(), file.asSlice().data(), mem.null<u16>(), mem.null<u16>(), i32(SW_SHOWNORMAL));
    if hr >= 0 { CoUninitialize(); }
    r
}

fn sysReveal(str path) : void ! OpenError {
    let ok = unsafe {
        let hr = CoInitializeEx(mem.null<u8>(), 6);
        let w = windows.wide(path.replace("/", "\\"));
        let pidl = ILCreateFromPathW(w.asSlice().data());
        var shown = false;
        if !mem.isNull(pidl) {
            shown = SHOpenFolderAndSelectItems(pidl, 0, mem.null<*u8>(), 0) >= 0;
            ILFree(pidl);
        }
        if hr >= 0 { CoUninitialize(); }
        shown
    };
    if ok { return; }
    let dir = fs.isDirPath(path) ? path : desktop.parentDir(path);
    sysOpen(dir, true)
}
