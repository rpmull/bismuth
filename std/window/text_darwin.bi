// window on macOS: typed text and the input method. The window's content
// view is a BismuthView, an NSView subclass made at run time that adopts
// NSTextInputClient; while w.textInput is on, key presses go through
// [view interpretKeyEvents:], so AppKit's input context calls back:
// insertText gives Text, setMarkedText Preedit (and unmarkText commits
// it), firstRectForCharacterRange places the candidate window at
// w.setTextInputRect's box. A key the input method takes while composing
// is not reported as KeyDown.

import std.interop.dl;

struct NSRange { u64 loc; u64 len; }

const NS_NOT_FOUND = 9223372036854775807;

fn viewState(*u8 obj) : *State unsafe { mem.cast<State>(objc.tag(obj, stateKey())) }

fn hasState(*State s) : bool unsafe { !mem.isNull(mem.cast<u8>(s)) }

// nsText reads an NSString or an NSAttributedString.
fn nsText(*u8 obj) : str unsafe {
    if mem.isNull(obj) { return ""; }
    let isKind = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    var ns = obj;
    if isKind(obj, objc.sel("isKindOfClass:"), objc.cls("NSAttributedString")) != 0 { ns = objc.call(obj, "string"); }
    objc.toStr(ns)
}

fn nsLength(*u8 obj) : u64 unsafe {
    if mem.isNull(obj) { return 0; }
    let isKind = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
    var ns = obj;
    if isKind(obj, objc.sel("isKindOfClass:"), objc.cls("NSAttributedString")) != 0 { ns = objc.call(obj, "string"); }
    objc.msgRetU(ns, objc.sel("length"))
}

export c fn bicViewAcceptsFirstResponder(*u8 obj, *u8 cmd) : i8 { 1 }

export c fn bicViewHasMarkedText(*u8 obj, *u8 cmd) : i8 unsafe {
    let s = viewState(obj);
    hasState(s) && s[0].sys.markedLen > 0 ? 1 : 0
}

export c fn bicViewMarkedRange(*u8 obj, *u8 cmd) : NSRange unsafe {
    let s = viewState(obj);
    if !hasState(s) || s[0].sys.markedLen == 0 { return NSRange { loc: u64(NS_NOT_FOUND), len: 0 }; }
    NSRange { loc: 0, len: s[0].sys.markedLen }
}

export c fn bicViewSelectedRange(*u8 obj, *u8 cmd) : NSRange { NSRange { loc: 0, len: 0 } }

export c fn bicViewInsertText(*u8 obj, *u8 cmd, *u8 text, NSRange replace) unsafe {
    let s = viewState(obj);
    if !hasState(s) { return; }
    s[0].sys.markedLen = 0;
    s[0].sys.marked = "";
    pushPreedit(s, "", 0);
    let t = nsText(text);
    // control characters (Return, Tab, Escape) come as keys
    if t.len() == 1 && (t.byteAt(0) < 32 || t.byteAt(0) == 127) { return; }
    pushText(s, t);
}

export c fn bicViewSetMarkedText(*u8 obj, *u8 cmd, *u8 text, NSRange sel, NSRange replace) unsafe {
    let s = viewState(obj);
    if !hasState(s) { return; }
    let t = nsText(text);
    let n = nsLength(text);
    s[0].sys.markedLen = n;
    s[0].sys.marked = t;
    // the selection is in UTF-16 units: the caret's byte offset is the
    // UTF-8 length of the text before it
    var caret = t.len();
    if sel.loc <= n {
        var ns = text;
        let isKind = objc.send<extern c fn(*u8, *u8, *u8) : i8>();
        if isKind(text, objc.sel("isKindOfClass:"), objc.cls("NSAttributedString")) != 0 { ns = objc.call(text, "string"); }
        caret = objc.toStr(objc.msgU(ns, objc.sel("substringToIndex:"), sel.loc)).len();
    }
    pushPreedit(s, t, caret);
}

// unmarkText: the composition is accepted as it stands
export c fn bicViewUnmarkText(*u8 obj, *u8 cmd) unsafe {
    let s = viewState(obj);
    if !hasState(s) || s[0].sys.markedLen == 0 { return; }
    let t = s[0].sys.marked;
    s[0].sys.markedLen = 0;
    s[0].sys.marked = "";
    pushPreedit(s, "", 0);
    pushText(s, t);
}

export c fn bicViewValidAttributes(*u8 obj, *u8 cmd) : *u8 unsafe { objc.call(objc.cls("NSArray"), "array") }

export c fn bicViewAttributedSubstring(*u8 obj, *u8 cmd, NSRange r, *u8 actual) : *u8 unsafe { mem.null<u8>() }

export c fn bicViewCharacterIndex(*u8 obj, *u8 cmd, NSPoint p) : u64 { u64(NS_NOT_FOUND) }

export c fn bicViewDoCommand(*u8 obj, *u8 cmd, *u8 selector) {}

// firstRectForCharacterRange: w.setTextInputRect's box in screen
// coordinates (points, origin at the bottom left)
export c fn bicViewFirstRect(*u8 obj, *u8 cmd, NSRange r, *u8 actual) : NSRect unsafe {
    let s = viewState(obj);
    if !hasState(s) { return NSRect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 }; }
    let t = s[0].textRect;
    let k = scale(s);
    let c = contentRect(s);
    let inView = NSRect {
        x: f64(t[0]) / k, y: c.h - f64(t[1] + t[3]) / k,
        w: f64(t[2]) / k, h: f64(t[3]) / k,
    };
    let toScreen = objc.sendStret<extern c fn(*u8, *u8, NSRect) : NSRect>();
    toScreen(s[0].sys.win, objc.sel("convertRectToScreen:"), inView)
}

// textView makes the BismuthView that becomes the window's content view.
fn textView(*State s, NSRect frame) : *u8 unsafe {
    var ms = List<(str, *u8, str)>();
    ref ms.push(("acceptsFirstResponder", core.fnAddr(bicViewAcceptsFirstResponder), "c@:"));
    ref ms.push(("hasMarkedText", core.fnAddr(bicViewHasMarkedText), "c@:"));
    ref ms.push(("markedRange", core.fnAddr(bicViewMarkedRange), r"{_NSRange=QQ}@:"));
    ref ms.push(("selectedRange", core.fnAddr(bicViewSelectedRange), r"{_NSRange=QQ}@:"));
    ref ms.push(("insertText:replacementRange:", core.fnAddr(bicViewInsertText), r"v@:@{_NSRange=QQ}"));
    ref ms.push(("setMarkedText:selectedRange:replacementRange:", core.fnAddr(bicViewSetMarkedText), r"v@:@{_NSRange=QQ}{_NSRange=QQ}"));
    ref ms.push(("unmarkText", core.fnAddr(bicViewUnmarkText), "v@:"));
    ref ms.push(("validAttributesForMarkedText", core.fnAddr(bicViewValidAttributes), "@@:"));
    ref ms.push(("attributedSubstringForProposedRange:actualRange:", core.fnAddr(bicViewAttributedSubstring), r"@@:{_NSRange=QQ}^{_NSRange=QQ}"));
    ref ms.push(("characterIndexForPoint:", core.fnAddr(bicViewCharacterIndex), r"Q@:{CGPoint=dd}"));
    ref ms.push(("firstRectForCharacterRange:actualRange:", core.fnAddr(bicViewFirstRect), r"{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}"));
    ref ms.push(("doCommandBySelector:", core.fnAddr(bicViewDoCommand), "v@::"));
    accessViewMethods(ref ms);      // access_darwin.bi
    let cls = objc.subclass("BismuthView", "NSView", ms);
    // AppKit gives an input context only to views that adopt the protocol
    let rt = dl.open("/usr/lib/libobjc.A.dylib");
    if rt != null {
        let lib = rt;
        let getProtocol = lib.sym("objc_getProtocol");
        let addProtocol = lib.sym("class_addProtocol");
        if !mem.isNull(getProtocol) && !mem.isNull(addProtocol) {
            let proto = core.bitcast<extern c fn(*u8) : *u8>(getProtocol)("NSTextInputClient".cstr());
            if !mem.isNull(proto) { core.bitcast<extern c fn(*u8, *u8) : i8>(addProtocol)(cls, proto); }
        }
    }
    let initFrame = objc.send<extern c fn(*u8, *u8, NSRect) : *u8>();
    let vw = initFrame(objc.call(cls, "alloc"), objc.sel("initWithFrame:"), frame);
    objc.setTag(vw, stateKey(), mem.cast<u8>(s));
    vw
}

// macKeyDown reports a key press, through the input method while text
// input is on.
fn macKeyDown(*State s, *u8 e, int code) unsafe {
    let vw = s[0].sys.content;
    if !s[0].textInput || mem.isNull(vw) {
        pushKey(s, code, true);
        return;
    }
    // a key pressed while composing is the input method's
    let composing = s[0].sys.markedLen > 0;
    if !composing { pushKey(s, code, true); }
    let arr = objc.msg1(objc.cls("NSArray"), objc.sel("arrayWithObject:"), e);
    objc.msg1(vw, objc.sel("interpretKeyEvents:"), arr);
}

fn sysTextInput(*State s, bool on) unsafe {
    let vw = s[0].sys.content;
    if on || mem.isNull(vw) || s[0].sys.markedLen == 0 { return; }
    let pool = objc.poolPush();
    let ctx = objc.call(vw, "inputContext");
    if !mem.isNull(ctx) { objc.call(ctx, "discardMarkedText"); }
    s[0].sys.markedLen = 0;
    s[0].sys.marked = "";
    objc.poolPop(pool);
}

fn sysTextRect(*State s) unsafe {
    let vw = s[0].sys.content;
    if !s[0].textInput || mem.isNull(vw) { return; }
    let pool = objc.poolPush();
    let ctx = objc.call(vw, "inputContext");
    if !mem.isNull(ctx) { objc.call(ctx, "invalidateCharacterCoordinates"); }
    objc.poolPop(pool);
}
