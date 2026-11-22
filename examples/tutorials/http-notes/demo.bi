// demo.bi: the server on a free loopback port, called by a client in the
// same program.

import std.net;
import std.net.http;
import notes;
import server;

enum DemoError { from net.NetError, from http.HttpError }

fn show(str what, view http.Response r) {
    let body = r.body.trim();
    print(body.isEmpty() ? "{what:<26} {r.status}" : "{what:<26} {r.status}  {body}");
}

async fn run() : void ! DemoError {
    let book = Mutex<notes.Notebook>(notes.Notebook {});
    let l = net.tcpListen("127.0.0.1:0")?;
    let base = "http://127.0.0.1:{l.port()}";
    let s = spawn server.serve(l, book, { log: false });

    show("POST a note", await http.post("{base}/notes", "\{\"title\": \"buy milk\"\}", "application/json")?);
    show("POST another", await http.post("{base}/notes", "\{\"title\": \"  call <mum>  \", \"body\": \"sunday\"\}", "application/json")?);
    show("POST without a title", await http.post("{base}/notes", "\{\"title\": \" \"\}", "application/json")?);
    show("POST something else", await http.post("{base}/notes", "hello", "text/plain")?);
    show("GET /notes/2", await http.get("{base}/notes/2")?);
    show("GET /notes/abc", await http.get("{base}/notes/abc")?);
    show("DELETE /notes/1", await http.delete("{base}/notes/1")?);
    show("DELETE /notes/1 again", await http.delete("{base}/notes/1")?);
    show("GET /notes", await http.get("{base}/notes")?);

    let page = await http.get("{base}/")?;
    print("GET / gives {page.header("content-type") ?? "-"}:");
    printRaw(page.body);
}
