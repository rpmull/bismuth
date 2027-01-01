// std.window's MaxGuess: whether a window is maximized under a compositor
// that says so of every window (Hyprland), from the sizes it gives and the
// program's own maximize requests. No window is opened.
import std.window;

fn main() {
    var g = window.MaxGuess {};
    print("opened: {ref g.configured(0, 0, 0)} {ref g.configured(1200, 700, 10)}");
    ref g.maximizeAsked(1000);
    print("the old size again, then the answer: {ref g.configured(1200, 700, 1002)} {ref g.configured(2560, 1378, 1010)}");
    print("still, later: {ref g.configured(2560, 1378, 9000)}");
    print("restored: {ref g.configured(1200, 700, 9500)}, resized {ref g.configured(1300, 800, 9600)}, maximized by a key: {ref g.configured(2560, 1378, 9900)}");
    print("restored: {ref g.configured(1300, 800, 10010)}");
    ref g.maximizeAsked(20000);
    print("a resize long after a request with no answer: {ref g.configured(1400, 800, 30000)}");

    var m = window.MaxGuess {};
    ref m.maximizeAsked(5);
    print("opened maximized: {ref m.configured(1920, 1080, 10)} {ref m.configured(2560, 1378, 11)}");
    print("restored at once: {ref m.configured(1920, 1080, 200)}, and back: {ref m.configured(2560, 1378, 900)}");

    // maximized by a key before the program ever asked: not known, until
    // its request restores the window
    var k = window.MaxGuess {};
    print("a key's maximize: {ref k.configured(1200, 700, 10)} {ref k.configured(2560, 1378, 500)}");
    ref k.maximizeAsked(1000);
    print("the request restores: {ref k.configured(1200, 700, 1010)}, and the next one maximizes: {ref k.configured(2560, 1378, 2000)}");
}
