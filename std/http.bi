// http: a small HTTP/1.1 client (plain http only; https needs TLS, which
// is not implemented yet).

import net;

struct Response {
    int status;
    str body;
    List<str> headers;
}

enum HttpError {
    BadUrl(str url),
    Unsupported(str what),
    Connect(str addr),
    Io,
    BadResponse,
}

// get fetches a URL with GET.
async fn get(str url) : Response ! HttpError -> unsafe {
    if url.startsWith("https://") { return HttpError.Unsupported("https (TLS) is not implemented yet"); }
    if !url.startsWith("http://") { return HttpError.BadUrl(url); }
    let rest = url.sub(7, url.len);
    let slash = rest.find("/");
    let hostport = slash == null ? rest : rest.sub(0, slash);
    let path = slash == null ? "/" : rest.sub(slash, rest.len);
    let addr = hostport.contains(":") ? hostport : "{hostport}:80";
    var conn = match await net.connect(addr) {
        Ok(c) => c,
        Err(e) => { return HttpError.Connect(addr); },
    };
    defer ref conn.close();
    let req = "GET {path} HTTP/1.1\r\nHost: {hostport}\r\nConnection: close\r\nUser-Agent: bismuth\r\n\r\n";
    if net.sendAll(conn.rawFd(), req.cstr(), req.len).isErr() { return HttpError.Io; }
    var b = StrBuf.new();
    var [8192]u8 buf;
    loop {
        let n = net.c_recv(conn.rawFd(), mem.cast<u8>(mem.addr(buf)), 8192, 0);
        if n < 0 { return HttpError.Io; }
        if n == 0 { break; }
        ref b.writeBytes(mem.cast<u8>(mem.addr(buf)), n);
    }
    let raw = ref b.take();
    let split = raw.find("\r\n\r\n");
    if split == null { return HttpError.BadResponse; }
    let head = raw.sub(0, split).split("\r\n");
    if head.len == 0 { return HttpError.BadResponse; }
    let statusLine = head[0].split(" ");
    if statusLine.len < 2 { return HttpError.BadResponse; }
    let status = statusLine[1].parseInt().or(0);
    var headers = List<str>();
    for i, h in head {
        if i > 0 { ref headers.push(h); }
    }
    Response { status: status, body: raw.sub(split + 4, raw.len), headers: headers }
}
