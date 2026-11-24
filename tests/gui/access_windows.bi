// UI Automation: a std.ui window's accessibility tree read and driven by
// tests/gui/access_windows.ps1 (System.Windows.Automation, as Narrator's
// client side), which tools/ci/check-gui.sh runs beside this program in
// the desktop session. The program runs its frames until the script has
// pressed Save, or 30 seconds, printing each Event.Access it gets and the
// values the GUI ends with; the script prints what it read (access_windows.out).
import std.window;
import std.ui;
import std.time;

fn main() {
    let w = window.open({ title: "Bismuth access test", width: 400, height: 300 }).expect("open");
    let gui = ui.new();
    gui.bindWindow(w);
    gui.setAccessName("Bismuth access test");
    var sound = false;
    var volume = 3;
    var name = "ab";
    var saved = false;
    let start = time.now();
    while !saved && start.elapsed().nanos < 30000000000 {
        for e in w {
            match e {
                Access(node, action, value) => print("access {action} {value:?}"),
                Close => { saved = true; },
                _ => {},
            }
            gui.feed(e);
        }
        gui.beginFrame(w.width(), w.height());
        if gui.beginWindow("Settings", ui.Rect.new(10.0, 10.0, 360.0, 260.0)) {
            gui.label("Audio");
            gui.checkbox("Sound", ref sound);
            gui.sliderInt("Volume", ref volume, 0, 10);
            gui.textField("Name", ref name);
            if gui.treeNode("Details") {
                gui.label("Version 1");
                gui.treePop();
            }
            if gui.button("Save") { saved = true; }
            gui.endWindow();
        }
        gui.endFrame();
        time.sleep(10.ms);
    }
    print("the GUI's values: sound {sound}, volume {volume}, name {name:?}, saved {saved}");
    w.close();
}
