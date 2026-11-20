// The complete program of wiki/Command-Line-Flags.md: keep the two in
// step, so the page's code is known to run as printed.
import std.cli;

fn app() : cli.Command {
    var c = cli.Command.new("resize", "Resizes images.");
    ref c.intFlag("width", short: 'w', help: "new width in pixels", required: true, valueName: "PX");
    ref c.floatFlag("quality", short: 'q', help: "JPEG quality, 0 to 1", def: 0.9);
    ref c.boolFlag("keep", short: 'k', help: "keep the originals");
    ref c.listFlag("tag", short: 't', help: "add a tag", valueName: "TAG");
    ref c.restArgs("images", help: "files to resize", required: true);
    c
}

fn main() {
    let c = app();
    // in a program: let m = c.parseOs();
    let m = c.parse(["-kw", "640", "--tag=holiday", "-t", "beach", "a.jpg", "b.jpg"]).expect("parse");
    print("width {m.int("width")}, quality {int(m.float("quality") * 100.0)}%, keep {m.bool("keep")}");
    print("tags {m.list("tag")}, images {m.list("images")}");

    match c.parse(["--widht", "640", "a.jpg"]) {
        Ok(_) => print("parsed?"),
        Err(e) => print("error: {e}\n{e.usage}"),
    }
    match c.parse(["--help"]) {
        Ok(_) => print("parsed?"),
        Err(e) => printRaw(e.message),
    }
}
