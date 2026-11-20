// Declaring a flag changes the Command, so the call is marked with ref.
// error: boolFlag mutates app: mark the call with ref
import std.cli;

fn main() {
    var app = cli.Command.new("tool");
    app.boolFlag("verbose", short: 'v');
    let m = app.parse(["-v"]);
}
