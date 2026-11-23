// windowstate on Windows: the virtual screen (every monitor's bounding
// box), in the logical pixels std.webview uses (96 DPI).

@link("user32") extern c fn GetSystemMetrics(i32 index) : i32;
@link("user32") extern c fn GetDpiForSystem() : u32;

const SM_XVIRTUALSCREEN = 76;
const SM_YVIRTUALSCREEN = 77;
const SM_CXVIRTUALSCREEN = 78;
const SM_CYVIRTUALSCREEN = 79;

fn screenBounds() : (int, int, int, int)? unsafe {
    let w = int(GetSystemMetrics(i32(SM_CXVIRTUALSCREEN)));
    let h = int(GetSystemMetrics(i32(SM_CYVIRTUALSCREEN)));
    if w <= 0 || h <= 0 { return null; }
    let x = int(GetSystemMetrics(i32(SM_XVIRTUALSCREEN)));
    let y = int(GetSystemMetrics(i32(SM_YVIRTUALSCREEN)));
    let dpi = max(int(GetDpiForSystem()), 96);
    (x * 96 / dpi, y * 96 / dpi, w * 96 / dpi, h * 96 / dpi)
}

const CLAMP_NEGATIVE = false;
