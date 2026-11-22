// terminal.bi: what the person at the keyboard types and sees. Typing
// becomes an Input; a server message becomes a line of text. Both are
// plain functions, so the demo and a test can use them without a
// terminal.

import proto;

enum Input {
    Send(proto.ToServer msg),
    Help,
    Nothing,
    Unknown(str command),
}

const HELP = "type to talk; /nick <name> renames you, /quit leaves, /help shows this";

fn parse(str typed) : Input {
    let t = typed.trim();
    if t.isEmpty() { return Input.Nothing; }
    if !t.startsWith("/") { return Input.Send(proto.ToServer.Say(t)); }
    let (w, rest) = proto.word(t);
    match w {
        "/nick" => rest.isEmpty() ? Input.Unknown("/nick needs a name") : Input.Send(proto.ToServer.Nick(rest)),
        "/quit" => Input.Send(proto.ToServer.Quit),
        "/help" => Input.Help,
        _ => Input.Unknown(w),
    }
}

fn show(proto.ToClient m) : str {
    match m {
        Welcome(name, online) => "* welcome, {name} ({online} online)",
        Joined(name) => "* {name} joined",
        Left(name) => "* {name} left",
        Msg(from, text) => "<{from}> {text}",
        Renamed(from, to) => "* {from} is now {to}",
        Problem(why) => "! {why}",
    }
}
