// main.bi: the three ways to run it.
//
//   bic run main.bi serve --addr :7300
//   bic run main.bi join --addr 127.0.0.1:7300 --name ann
//   bic run main.bi demo

import std.cli;
import std.net;
import std.io.stdin;
import client;
import terminal;
import server;
import demo;

fn app() : cli.Command {
    var c = cli.Command.new("chat", "A small line-based chat server and client.");
    var s = cli.Command.new("serve", "Run a chat server.");
    ref s.strFlag("addr", help: "address to listen on", def: ":7300");
    ref c.command(s);
    var j = cli.Command.new("join", "Join a chat server from this terminal.");
    ref j.strFlag("addr", help: "the server", def: "127.0.0.1:7300");
    ref j.strFlag("name", short: 'n', help: "your name", required: true);
    ref c.command(j);
    ref c.command(cli.Command.new("demo", "Run a server and two scripted people here."));
    c
}

// listen prints what the server sends until it hangs up.
async fn listen(client.Conn c) {
    loop {
        match await client.next(c) {
            Ok(m) => print(terminal.show(m)),
            Err(e) => {
                print("* disconnected");
                return;
            },
        }
    }
}

async fn join(str addr, str name) : void ! client.ChatError {
    let c = await client.connect(addr, name)?;
    print("* connected as {name}, {c.online} online; {terminal.HELP}");
    let incoming = spawn listen(c);
    loop {
        // reading the keyboard blocks, so it runs off the task scheduler
        let typed = blocking(() => stdin.readLine());
        if typed == null {                          // end of input
            await client.send(c, .Quit)?;
            break;
        }
        match terminal.parse(typed) {
            Send(msg) => {
                await client.send(c, msg)?;
                match msg {
                    Quit => { break; },
                    _ => {},
                }
            },
            Help => print(terminal.HELP),
            Unknown(what) => print("! unknown command {what}; /help lists them"),
            Nothing => {},
        }
    }
    await incoming;                                 // prints the goodbyes
}

fn main() : void ! client.ChatError {
    let m = app().parseOs();
    let sub = m.sub();
    if sub == null { return; }
    match m.command {
        "serve" => {
            let l = net.tcpListen(sub.str("addr"))?;
            print("chat server on {sub.str("addr")}");
            await server.serve(l)?;
        },
        "join" => await join(sub.str("addr"), sub.str("name"))?,
        _ => await demo.run()?,
    }
}
