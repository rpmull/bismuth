// demo.bi: a server and two scripted people in one program. Each step
// reads exactly the messages it expects, so the output is the same on
// every run.

import std.net;
import client;
import terminal;
import server;

// see reads one message and prints it as `who` would see it.
async fn see(str who, view client.Conn c) {
    match await client.next(c) {
        Ok(m) => print("{who:<4}| {terminal.show(m)}"),
        Err(e) => print("{who:<4}| (disconnected)"),
    }
}

// welcomed prints the welcome that connect read for us.
fn welcomed(str who, view client.Conn c) {
    print("{who:<4}| {terminal.show(.Welcome(c.name, c.online))}");
}

// say types a line as `who` would.
async fn say(str who, view client.Conn c, str typed) : void ! client.ChatError {
    print("{who:<4}> {typed}");
    match terminal.parse(typed) {
        Send(msg) => await client.send(c, msg)?,
        _ => {},
    }
}

async fn run() : void ! client.ChatError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let addr = "127.0.0.1:{l.port()}";
    let srv = spawn server.serve(l);

    let ann = await client.connect(addr, "ann")?;
    welcomed("ann", ann);
    let bob = await client.connect(addr, "bob")?;
    welcomed("bob", bob);
    await see("ann", ann);                         // bob joined

    await say("ann", ann, "hi bob")?;
    await see("ann", ann);
    await see("bob", bob);

    await say("bob", bob, "/nick robert")?;
    await see("bob", bob);
    await see("ann", ann);

    await say("ann", ann, "/nick robert")?;
    await see("ann", ann);                         // taken

    match await client.connect(addr, "ann") {
        Ok(_) => print("cy  | connected as ann?"),
        Err(e) => print("cy  | can't join as ann: {client.message(e)}"),
    }

    await say("bob", bob, "bye!")?;
    await say("bob", bob, "/quit")?;
    await see("ann", ann);
    await see("ann", ann);                         // robert left
    await see("bob", bob);
    await see("bob", bob);                         // the server hung up
}
