// window on macOS: the clipboard is the general NSPasteboard, as
// public.utf8-plain-text (NSPasteboardTypeString).

fn pasteboardText() : *u8 unsafe { objc.nsString("public.utf8-plain-text") }

fn sysSetClipboard(*State s, str text) unsafe {
    let pool = objc.poolPush();
    let pb = objc.call(objc.cls("NSPasteboard"), "generalPasteboard");
    objc.call(pb, "clearContents");
    let set = objc.send<extern c fn(*u8, *u8, *u8, *u8) : i8>();
    set(pb, objc.sel("setString:forType:"), objc.nsString(text), pasteboardText());
    objc.poolPop(pool);
}

fn sysClipboard(*State s) : str? unsafe {
    let pool = objc.poolPush();
    let pb = objc.call(objc.cls("NSPasteboard"), "generalPasteboard");
    let ns = objc.msg1(pb, objc.sel("stringForType:"), pasteboardText());
    var str? text = null;
    if !mem.isNull(ns) { text = objc.toStr(ns); }
    objc.poolPop(pool);
    text
}
