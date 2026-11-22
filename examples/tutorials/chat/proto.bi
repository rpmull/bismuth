// proto.bi: the chat protocol, imported by the server and the client so
// the two can't disagree. One message per line, a word and then its
// arguments:
//
//   client -> server   NICK ann | SAY hello there | QUIT
//   server -> client   WELCOME ann 2 | JOINED bob | LEFT bob | MSG ann hello there
//                      RENAMED bob robert | PROBLEM that name is taken
//
// Text comes in as lines and leaves as lines; everywhere in between it is
// one of the enums below.

enum ToServer {
    Nick(str name),
    Say(str text),
    Quit,
}

enum ToClient {
    Welcome(str name, int online),
    Joined(str name),
    Left(str name),
    Msg(str from, str text),
    Renamed(str from, str to),
    Problem(str why),
}

enum ProtoError {
    Empty,
    UnknownWord(str word),
    Missing(str word),
    BadNumber(str text),
}

// word splits "SAY hello there" into ("SAY", "hello there").
fn word(str line) : (str, str) {
    let t = line.trim();
    let sp = t.find(" ");
    if sp == null { return (t, ""); }
    (t.sub(0, sp), t.sub(sp + 1, t.len()).trim())
}

fn needs(str w, str arg) : str ! ProtoError {
    if arg.isEmpty() { return ProtoError.Missing(w); }
    arg
}

fn parseToServer(str line) : ToServer ! ProtoError {
    let (w, rest) = word(line);
    match w {
        "" => ProtoError.Empty,
        "NICK" => ToServer.Nick(needs(w, rest)?),
        "SAY" => ToServer.Say(needs(w, rest)?),
        "QUIT" => ToServer.Quit,
        _ => ProtoError.UnknownWord(w),
    }
}

fn encodeToServer(ToServer m) : str {
    match m {
        Nick(name) => "NICK {name}",
        Say(text) => "SAY {text}",
        Quit => "QUIT",
    }
}

fn parseToClient(str line) : ToClient ! ProtoError {
    let (w, rest) = word(line);
    match w {
        "" => ProtoError.Empty,
        "WELCOME" => {
            let (name, count) = word(needs(w, rest)?);
            match count.parseInt() {
                Ok(n) => ToClient.Welcome(name, n),
                Err(_) => ProtoError.BadNumber(count),
            }
        },
        "JOINED" => ToClient.Joined(needs(w, rest)?),
        "LEFT" => ToClient.Left(needs(w, rest)?),
        "MSG" => {
            let (from, text) = word(needs(w, rest)?);
            ToClient.Msg(from, text)
        },
        "RENAMED" => {
            let (from, to) = word(needs(w, rest)?);
            ToClient.Renamed(from, needs(w, to)?)
        },
        "PROBLEM" => ToClient.Problem(rest),
        _ => ProtoError.UnknownWord(w),
    }
}

fn encodeToClient(ToClient m) : str {
    match m {
        Welcome(name, online) => "WELCOME {name} {online}",
        Joined(name) => "JOINED {name}",
        Left(name) => "LEFT {name}",
        Msg(from, text) => "MSG {from} {text}",
        Renamed(from, to) => "RENAMED {from} {to}",
        Problem(why) => "PROBLEM {why}",
    }
}

// validName is shared too: the client can refuse a bad name before
// sending it, and the server refuses it regardless.
fn validName(str name) : bool {
    if name.isEmpty() || name.len() > 16 { return false; }
    for c in name.chars() {
        if !(c.isAlnum() || c == '_' || c == '-') { return false; }
    }
    true
}
