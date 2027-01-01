// window on Linux, Wayland: window state and monitors. Maximize, minimize
// and fullscreen are xdg_toplevel requests (libdecor's when it decorates
// the window), and the state comes back in each configure: maximized,
// fullscreen, and suspended (xdg-shell 6), which stands for minimized as
// Wayland tells no client that. Hyprland says maximized of every window, so
// there MaxGuess (window.bi) works it out from the sizes. Monitors are the wl_outputs the compositor
// announced: their geometry, modes (most compositors send only the
// current one), scale and name. A client can't place its window, learn
// where it is, switch an output's mode or un-minimize itself.

fn wlStateOf(bool maxed, bool full, bool suspended) : WindowState {
    if suspended { return WindowState.Minimized; }
    if full { return WindowState.Fullscreen; }
    if maxed { return WindowState.Maximized; }
    WindowState.Normal
}

fn wlToplevelRequest(*State s, u32 opcode) unsafe {
    let w = wlOf(s);
    if mem.isNull(w[0].toplevel) { return; }
    w[0].marshal(w[0].toplevel, opcode, wlNone(), wlV(w, w[0].toplevel), 0);
    w[0].flush(w[0].display);
}

fn wlMinimize(*State s) unsafe {
    let w = wlOf(s);
    if !mem.isNull(w[0].frame) {
        w[0].frameSetMin(w[0].frame);
        w[0].flush(w[0].display);
    } else {
        wlToplevelRequest(s, 13);       // set_minimized
    }
}

fn wlMaximize(*State s) unsafe {
    let w = wlOf(s);
    if !mem.isNull(w[0].frame) {
        w[0].frameSetMax(w[0].frame);
        w[0].flush(w[0].display);
    } else {
        // Hyprland would restore a window that is maximized already
        if w[0].alwaysMaxed && s[0].state == WindowState.Maximized { return; }
        ref w[0].maxGuess.maximizeAsked(core.nowNanos() / 1000000);
        wlToplevelRequest(s, 9);        // set_maximized
    }
}

// wlRestore un-maximizes; Wayland has no request to un-minimize.
fn wlRestore(*State s) unsafe {
    if s[0].state != WindowState.Maximized { return; }
    let w = wlOf(s);
    if !mem.isNull(w[0].frame) {
        w[0].frameUnsetMax(w[0].frame);
        w[0].flush(w[0].display);
    } else {
        wlToplevelRequest(s, 10);       // unset_maximized
    }
}

// wlSetFullscreen asks for fullscreen on the output the window is on (the
// compositor's choice when it isn't on one yet); an exclusive mode is
// borderless here, as compositors don't let clients switch modes.
fn wlSetFullscreen(*State s, Fullscreen f) : bool unsafe {
    let w = wlOf(s);
    if mem.isNull(w[0].toplevel) && mem.isNull(w[0].frame) { return false; }
    let on = match f {
        Off => false,
        _ => true,
    };
    var out = mem.null<u8>();
    for i in 0..WL_OUTPUTS {
        let o = w[0].outs[i];
        if mem.isNull(out) && !mem.isNull(o.proxy) && o.entered { out = o.proxy; }
    }
    if !mem.isNull(w[0].frame) {
        if on { w[0].frameSetFull(w[0].frame, out); } else { w[0].frameUnsetFull(w[0].frame); }
    } else if on {
        w[0].marshal(w[0].toplevel, 11, wlNone(), wlV(w, w[0].toplevel), 0, out);     // set_fullscreen
    } else {
        w[0].marshal(w[0].toplevel, 12, wlNone(), wlV(w, w[0].toplevel), 0);          // unset_fullscreen
    }
    w[0].flush(w[0].display);
    true
}

fn wlMonitorOf(*Wl w, int i, bool first) : Monitor unsafe {
    let o = w[0].outs[i];
    let k = max(o.scale, 1);
    // the logical size: the mode turned (transforms 1, 3, 5, 7 are a
    // quarter turn) and divided by the scale
    let turned = o.transform % 2 == 1;
    let lw = (turned ? o.curH : o.curW) / k;
    let lh = (turned ? o.curW : o.curH) / k;
    let cur = VideoMode { width: o.curW, height: o.curH, refresh: f32(o.curR) / 1000.0 };
    var modes = List<VideoMode>();
    for j in 0..o.modeCount {
        ref modes.push(VideoMode { width: o.modeW[j], height: o.modeH[j], refresh: f32(o.modeR[j]) / 1000.0 });
    }
    if modes.len() == 0 { ref modes.push(cur); }
    let name = mem.cast<u8>(mem.addr(w[0].outs[i].name));
    Monitor {
        name: core.strFromBytes(name, core.strlen(name)),
        x: o.x, y: o.y, width: lw, height: lh,
        workX: o.x, workY: o.y, workWidth: lw, workHeight: lh,
        scale: f32(k), primary: first, mode: cur, modes: sortModes(modes),
    }
}

// wlMonitors lists the outputs; Wayland has no primary one, so the first
// announced is.
fn wlMonitors(*State s) : List<Monitor> unsafe {
    let w = wlOf(s);
    var ms = List<Monitor>();
    for i in 0..WL_OUTPUTS {
        if !mem.isNull(w[0].outs[i].proxy) { ref ms.push(wlMonitorOf(w, i, ms.len() == 0)); }
    }
    ms
}

// wlMonitor is the first output the window's surface entered.
fn wlMonitor(*State s) : Monitor? unsafe {
    let w = wlOf(s);
    var first = true;
    for i in 0..WL_OUTPUTS {
        let o = w[0].outs[i];
        if mem.isNull(o.proxy) { continue; }
        if o.entered { return wlMonitorOf(w, i, first); }
        first = false;
    }
    null
}

fn wlDesktopSize(*State s) : (int, int) unsafe {
    let w = wlOf(s);
    (w[0].logW, w[0].logH)
}

// wlSetSize picks the window's size, which a Wayland client does itself
// while it is neither maximized nor fullscreen (a tiling or kiosk
// compositor's next configure may say otherwise).
fn wlSetSize(*State s, int width, int height) unsafe {
    let w = wlOf(s);
    if s[0].state == WindowState.Maximized || s[0].state == WindowState.Fullscreen { return; }
    let k = w[0].bufScale;
    let lw = max(width / k, 1);
    let lh = max(height / k, 1);
    w[0].logW = lw;
    w[0].logH = lh;
    w[0].winW = lw;
    w[0].winH = lh;
    if w[0].fixed {
        if !mem.isNull(w[0].frame) {
            w[0].frameSetMinSize(w[0].frame, i32.wrap(lw), i32.wrap(lh));
            w[0].frameSetMaxSize(w[0].frame, i32.wrap(lw), i32.wrap(lh));
        } else {
            let tv = wlV(w, w[0].toplevel);
            w[0].marshal(w[0].toplevel, 7, wlNone(), tv, 0, i32.wrap(lw), i32.wrap(lh));   // set_max_size
            w[0].marshal(w[0].toplevel, 8, wlNone(), tv, 0, i32.wrap(lw), i32.wrap(lh));   // set_min_size
        }
    }
    if !mem.isNull(w[0].frame) {
        // libdecor draws the frame around the new content size
        let st = w[0].stateNewDecor(i32.wrap(lw), i32.wrap(lh));
        w[0].frameCommit(w[0].frame, st, mem.null<u8>());
        w[0].stateFree(st);
    }
    pushResize(s, lw * k, lh * k);
    if !w[0].handedOff { wlShowBuffer(s); }
    w[0].flush(w[0].display);
}
