// The Wayland protocol tables std window needs beyond the core ones that
// libwayland-client exports (wl_compositor_interface and the rest, which
// wayland_linux.bi looks up with dlsym): what wayland-scanner's
// private-code output holds for xdg-shell.xml, xdg-decoration-unstable-v1.xml,
// text-input-unstable-v3.xml, relative-pointer-unstable-v1.xml and
// pointer-constraints-unstable-v1.xml, written here as data. libwayland reads
// them to marshal requests (the signature of each message) and to check
// the objects in events (the types), so they must match the XML.
//
// Each message is (name, signature, offset into its protocol's types
// array), as in the generated C. They are built once per process, in
// memory that is never freed, because proxies point at them.

// struct wl_message
struct WlMessage {
    *u8 name;
    *u8 signature;
    **WlInterface types;
}

// struct wl_interface
struct WlInterface {
    *u8 name;
    i32 version;
    i32 methodCount;
    *WlMessage methods;
    i32 eventCount;
    *WlMessage events;
}

// struct wl_array, as events carry them
struct WlArray {
    u64 size;
    u64 alloc;
    *u8 data;
}

struct WlProto {
    *WlInterface wmBase;
    *WlInterface positioner;
    *WlInterface xdgSurface;
    *WlInterface toplevel;
    *WlInterface popup;
    *WlInterface decoManager;
    *WlInterface decoration;
    *WlInterface textInputManager;
    *WlInterface textInput;
    *WlInterface output;          // libwayland-client's wl_output_interface
    *WlInterface relativeManager;
    *WlInterface relativePointer;
    *WlInterface constraints;
    *WlInterface lockedPointer;
    *WlInterface confinedPointer;
}

fn wlNewIface() : *WlInterface unsafe { mem.cast<WlInterface>(calloc(1, sizeof(WlInterface))) }

// wlTypes makes a protocol's types array: interfaces, or null for
// arguments that are not objects.
fn wlTypes(List<*WlInterface> ts) : **WlInterface unsafe {
    let p = mem.cast<*WlInterface>(calloc(ts.len() + 1, 8));
    var i = 0;
    while i < ts.len() {
        p[i] = ts[i];
        i += 1;
    }
    p
}

fn wlMessages(List<(str, str, int)> ms, **WlInterface types) : *WlMessage unsafe {
    if ms.len() == 0 { return mem.null<WlMessage>(); }
    let p = mem.cast<WlMessage>(calloc(ms.len(), sizeof(WlMessage)));
    var i = 0;
    while i < ms.len() {
        let (name, sig, off) = ms[i];
        // the names and signatures are literals: their bytes are static
        p[i] = WlMessage { name: name.cstr(), signature: sig.cstr(), types: mem.offset(types, off) };
        i += 1;
    }
    p
}

fn wlSetIface(*WlInterface it, str name, int version, List<(str, str, int)> requests, List<(str, str, int)> events, **WlInterface types) unsafe {
    it[0] = WlInterface {
        name: name.cstr(), version: i32.wrap(version),
        methodCount: i32.wrap(requests.len()), methods: wlMessages(requests, types),
        eventCount: i32.wrap(events.len()), events: wlMessages(events, types),
    };
}

// wlProto returns the tables, building them on first use from the core
// interfaces they refer to.
fn wlProto(*WlInterface surface, *WlInterface seat, *WlInterface output, *WlInterface pointer, *WlInterface region) : *WlProto unsafe {
    let p = core.static<WlProto>("window.wl.proto");
    if !mem.isNull(p[0].wmBase) { return p; }
    let n = mem.null<WlInterface>();
    let wmBase = wlNewIface();
    let positioner = wlNewIface();
    let xdgSurface = wlNewIface();
    let toplevel = wlNewIface();
    let popup = wlNewIface();

    // xdg-shell.xml, version 7
    let xt = wlTypes([n, n, n, n, positioner, xdgSurface, surface, toplevel, popup, xdgSurface,
        positioner, toplevel, seat, n, n, n, seat, n, seat, n, n, output, seat, n, positioner, n]);
    wlSetIface(wmBase, "xdg_wm_base", 7, [
        ("destroy", "", 0), ("create_positioner", "n", 4), ("get_xdg_surface", "no", 5), ("pong", "u", 0),
    ], [("ping", "u", 0)], xt);
    wlSetIface(positioner, "xdg_positioner", 7, [
        ("destroy", "", 0), ("set_size", "ii", 0), ("set_anchor_rect", "iiii", 0), ("set_anchor", "u", 0),
        ("set_gravity", "u", 0), ("set_constraint_adjustment", "u", 0), ("set_offset", "ii", 0),
        ("set_reactive", "3", 0), ("set_parent_size", "3ii", 0), ("set_parent_configure", "3u", 0),
    ], [], xt);
    wlSetIface(xdgSurface, "xdg_surface", 7, [
        ("destroy", "", 0), ("get_toplevel", "n", 7), ("get_popup", "n?oo", 8),
        ("set_window_geometry", "iiii", 0), ("ack_configure", "u", 0),
    ], [("configure", "u", 0)], xt);
    wlSetIface(toplevel, "xdg_toplevel", 7, [
        ("destroy", "", 0), ("set_parent", "?o", 11), ("set_title", "s", 0), ("set_app_id", "s", 0),
        ("show_window_menu", "ouii", 12), ("move", "ou", 16), ("resize", "ouu", 18),
        ("set_max_size", "ii", 0), ("set_min_size", "ii", 0), ("set_maximized", "", 0),
        ("unset_maximized", "", 0), ("set_fullscreen", "?o", 21), ("unset_fullscreen", "", 0),
        ("set_minimized", "", 0),
    ], [
        ("configure", "iia", 0), ("close", "", 0), ("configure_bounds", "4ii", 0), ("wm_capabilities", "5a", 0),
    ], xt);
    wlSetIface(popup, "xdg_popup", 7, [
        ("destroy", "", 0), ("grab", "ou", 22), ("reposition", "3ou", 24),
    ], [("configure", "iiii", 0), ("popup_done", "", 0), ("repositioned", "3u", 0)], xt);

    // xdg-decoration-unstable-v1.xml
    let decoManager = wlNewIface();
    let decoration = wlNewIface();
    let dt = wlTypes([n, decoration, toplevel]);
    wlSetIface(decoManager, "zxdg_decoration_manager_v1", 1, [
        ("destroy", "", 0), ("get_toplevel_decoration", "no", 1),
    ], [], dt);
    wlSetIface(decoration, "zxdg_toplevel_decoration_v1", 1, [
        ("destroy", "", 0), ("set_mode", "u", 0), ("unset_mode", "", 0),
    ], [("configure", "u", 0)], dt);

    // text-input-unstable-v3.xml
    let textInputManager = wlNewIface();
    let textInput = wlNewIface();
    let tt = wlTypes([n, n, n, n, surface, surface, textInput, seat]);
    wlSetIface(textInput, "zwp_text_input_v3", 1, [
        ("destroy", "", 0), ("enable", "", 0), ("disable", "", 0), ("set_surrounding_text", "sii", 0),
        ("set_text_change_cause", "u", 0), ("set_content_type", "uu", 0),
        ("set_cursor_rectangle", "iiii", 0), ("commit", "", 0),
    ], [
        ("enter", "o", 4), ("leave", "o", 5), ("preedit_string", "?sii", 0), ("commit_string", "?s", 0),
        ("delete_surrounding_text", "uu", 0), ("done", "u", 0),
    ], tt);
    wlSetIface(textInputManager, "zwp_text_input_manager_v3", 1, [
        ("destroy", "", 0), ("get_text_input", "no", 6),
    ], [], tt);

    // relative-pointer-unstable-v1.xml
    let relativeManager = wlNewIface();
    let relativePointer = wlNewIface();
    let rt = wlTypes([n, n, n, n, n, n, relativePointer, pointer]);
    wlSetIface(relativeManager, "zwp_relative_pointer_manager_v1", 1, [
        ("destroy", "", 0), ("get_relative_pointer", "no", 6),
    ], [], rt);
    wlSetIface(relativePointer, "zwp_relative_pointer_v1", 1, [("destroy", "", 0)], [
        ("relative_motion", "uuffff", 0),
    ], rt);

    // pointer-constraints-unstable-v1.xml
    let constraints = wlNewIface();
    let lockedPointer = wlNewIface();
    let confinedPointer = wlNewIface();
    let ct = wlTypes([n, n, lockedPointer, surface, pointer, region, n, confinedPointer, surface, pointer, region, n, region, region]);
    wlSetIface(constraints, "zwp_pointer_constraints_v1", 1, [
        ("destroy", "", 0), ("lock_pointer", "noo?ou", 2), ("confine_pointer", "noo?ou", 7),
    ], [], ct);
    wlSetIface(lockedPointer, "zwp_locked_pointer_v1", 1, [
        ("destroy", "", 0), ("set_cursor_position_hint", "ff", 0), ("set_region", "?o", 12),
    ], [("locked", "", 0), ("unlocked", "", 0)], ct);
    wlSetIface(confinedPointer, "zwp_confined_pointer_v1", 1, [
        ("destroy", "", 0), ("set_region", "?o", 13),
    ], [("confined", "", 0), ("unconfined", "", 0)], ct);

    p[0] = WlProto {
        wmBase: wmBase, positioner: positioner, xdgSurface: xdgSurface, toplevel: toplevel, popup: popup,
        decoManager: decoManager, decoration: decoration,
        textInputManager: textInputManager, textInput: textInput, output: output,
        relativeManager: relativeManager, relativePointer: relativePointer,
        constraints: constraints, lockedPointer: lockedPointer, confinedPointer: confinedPointer,
    };
    p
}
