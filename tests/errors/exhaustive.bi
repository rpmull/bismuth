// error: not exhaustive: missing [Spectator]
enum Team { Red, Blue, Spectator }
fn name(Team t) : str {
    match t {
        Red => "red",
        Blue => "blue",
    }
}
fn main() { print(name(Team.Red)); }
