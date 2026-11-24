// std.window's client-drawn title bar hit test (hitTitleBar), which each
// OS half answers its hit test from (WM_NCHITTEST, the X11 and Wayland
// presses): the resize bands (top only, as Windows keeps its frame on the
// other sides; every side on X11 and Wayland), their corners, the window
// buttons over the caption, controls excluded from the caption, and
// points outside the window. No window is opened.
import std.window;

fn r(int x, int y, int w, int h) : window.HitRect { window.HitRect { x: x, y: y, width: w, height: h } }

fn main() {
    // an 800x600 window: a 40 pixel bar, menus at 40..240, three 46 pixel
    // buttons at the right
    let bar = window.TitleBar {
        caption: r(0, 0, 800, 40),
        minimize: r(662, 0, 46, 40),
        maximize: r(708, 0, 46, 40),
        close: r(754, 0, 46, 40),
        exclude: [r(40, 0, 200, 40)],
    };
    let hit = (int x, int y, int band, bool sides) => window.hitTitleBar(bar, x, y, 800, 600, band, 8, sides);
    print("windows, normal:");
    print("  top band {hit(400, 1, 4, false)}, corners {hit(2, 1, 4, false)} {hit(797, 1, 4, false)}");
    print("  caption {hit(300, 20, 4, false)}, menus {hit(100, 20, 4, false)}, icon {hit(10, 20, 4, false)}");
    print("  buttons {hit(680, 20, 4, false)} {hit(730, 20, 4, false)} {hit(780, 20, 4, false)}");
    print("  close under the band {hit(780, 2, 4, false)}");
    print("  body {hit(400, 300, 4, false)}, left edge {hit(1, 300, 4, false)}, bottom {hit(400, 599, 4, false)}");
    print("windows, maximized (no band):");
    print("  top {hit(400, 1, 0, false)}, close {hit(797, 1, 0, false)}");
    print("x11 and wayland, every side:");
    print("  left {hit(1, 300, 6, true)}, right {hit(798, 300, 6, true)}, bottom {hit(400, 597, 6, true)}");
    print("  corners {hit(2, 598, 6, true)} {hit(797, 598, 6, true)} {hit(3, 7, 6, true)}");
    print("  caption {hit(300, 20, 6, true)}");
    print("outside: {hit(-1, 10, 4, false)} {hit(800, 10, 4, false)} {hit(10, 600, 4, false)}");
    let empty = window.TitleBar {};
    print("no bar set: {window.hitTitleBar(empty, 10, 10, 800, 600, 0, 0, false)}");
    print("empty rect holds nothing: {r(5, 5, 0, 10).contains(5, 5)}, edges {r(5, 5, 10, 10).contains(5, 5)} {r(5, 5, 10, 10).contains(15, 5)}");
}
