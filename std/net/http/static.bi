// Static files: serveFile answers with one file, serveDir with a file
// under a directory (Server.static mounts one). Both stream the file in
// 64 KiB pieces, answer Range requests (one range: 206 with Content-Range,
// or 416 when it lies past the end), send Accept-Ranges, a Content-Type by
// extension and a Content-Length, and keep requests inside the directory.
//
// The file calls (fileOpen, fileSize, fileSeek, fileClose, isDir) are per
// OS: static_unix.bi and static_windows.bi.

// serveDir answers req with the file its path names under root: the rest
// of the path matched by a route's trailing "*", or the whole path. A path
// with ".." or a backslash is 404; a directory gives its index.html (and a
// redirect to the path with a "/" added, so links in it resolve).
fn serveDir(view Request req, str root) : Response {
    if req.method != "GET" && req.method != "HEAD" { return Response.text(405, "method not allowed\n").withHeader("Allow", "GET, HEAD"); }
    var rest = req.param("*") ?? req.path;
    if rest.startsWith("/") { rest = rest.sub(1, rest.len); }
    for seg in rest.split("/") {
        if seg == ".." || seg == "." || seg.contains("\\") || seg.contains(":") || seg.contains("\u{0}") { return Response.text(404, "not found\n"); }
    }
    let base = root.endsWith("/") ? root.sub(0, root.len - 1) : root;
    let path = rest.isEmpty() ? base : "{base}/{rest}";
    if isDir(path) {
        if !rest.isEmpty() && !rest.endsWith("/") && !req.path.endsWith("/") {
            let q = req.query.isEmpty() ? "" : "?{req.query}";
            return Response.redirect("{req.path}/{q}", 301);
        }
        let idx = path.endsWith("/") ? "{path}index.html" : "{path}/index.html";
        return serveFile(req, idx);
    }
    serveFile(req, path)
}

// serveFile answers req with the file at path (404 if there is none).
fn serveFile(view Request req, str path) : Response unsafe {
    if isDir(path) { return Response.text(404, "not found\n"); }
    let fd = fileOpen(path);
    if fd < 0 { return Response.text(404, "not found\n"); }
    defer fileClose(fd);
    let size = fileSize(fd);
    if size < 0 { return Response.text(500, "cannot read file\n"); }
    var start = 0;
    var end = size;             // exclusive
    var status = 200;
    var head = Response.new(200);
    ref head.fields.set("Content-Type", contentTypeFor(path));
    ref head.fields.set("Accept-Ranges", "bytes");
    let range = req.headers.get("range");
    if range != null && (req.method == "GET" || req.method == "HEAD") {
        let (ok, a, b) = parseRange(range, size);
        if ok && a < 0 {
            var r = Response.text(416, "range not satisfiable\n");
            ref r.fields.set("Content-Range", "bytes */{size}");
            return r;
        }
        if ok {
            start = a;
            end = b + 1;
            status = 206;
            ref head.fields.set("Content-Range", "bytes {a}-{b}/{size}");
        }
    }
    head.status = status;
    ref head.fields.set("Content-Length", "{end - start}");
    if start > 0 && !fileSeek(fd, start) { return Response.text(500, "cannot read file\n"); }
    req.stream(head, w => sendFile(w, fd, end - start))
}

// sendFile writes n bytes from fd's current position.
fn sendFile(BodyWriter w, i32 fd, int n) : void ! HttpError unsafe {
    let buf = core.malloc(65536);
    defer core.free(buf);
    var left = n;
    while left > 0 {
        let k = core.read(fd, buf, left < 65536 ? left : 65536);
        if k <= 0 { return HttpError.Io; }
        await w.writeRaw(buf, k)?;
        left -= k;
    }
}

// parseRange reads a Range value for a file of size bytes: (true, first,
// last) for one satisfiable range, (true, -1, -1) for an unsatisfiable
// one, (false, ..) for anything to ignore (another unit, several ranges,
// bad syntax), which serves the whole file.
fn parseRange(str value, int size) : (bool, int, int) {
    let v = value.trim();
    if !v.startsWith("bytes=") { return (false, 0, 0); }
    let spec = v.sub(6, v.len).trim();
    if spec.contains(",") { return (false, 0, 0); }
    let dash = spec.find("-");
    if dash == null { return (false, 0, 0); }
    let a = spec.sub(0, dash).trim();
    let b = spec.sub(dash + 1, spec.len).trim();
    if a.isEmpty() {
        // the last b bytes
        let n = parseLength(b);
        if n < 0 { return (false, 0, 0); }
        if n == 0 || size == 0 { return (true, -1, -1); }
        let k = n > size ? size : n;
        return (true, size - k, size - 1);
    }
    let first = parseLength(a);
    if first < 0 { return (false, 0, 0); }
    var last = size - 1;
    if !b.isEmpty() {
        last = parseLength(b);
        if last < 0 || last < first { return (false, 0, 0); }
        if last > size - 1 { last = size - 1; }
    }
    if first >= size { return (true, -1, -1); }
    (true, first, last)
}

// contentTypeFor guesses a Content-Type from a file name's extension.
fn contentTypeFor(str path) : str {
    let dot = path.rfind(".");
    let slash = path.rfind("/");
    if dot == null || (slash != null && dot < slash) { return "application/octet-stream"; }
    let ext = path.sub(dot + 1, path.len).toLower();
    match ext {
        "html" => "text/html; charset=utf-8",
        "htm" => "text/html; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "js" => "text/javascript; charset=utf-8",
        "mjs" => "text/javascript; charset=utf-8",
        "json" => "application/json",
        "txt" => "text/plain; charset=utf-8",
        "md" => "text/markdown; charset=utf-8",
        "csv" => "text/csv; charset=utf-8",
        "xml" => "application/xml",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" => "image/jpeg",
        "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "ico" => "image/x-icon",
        "wasm" => "application/wasm",
        "pdf" => "application/pdf",
        "zip" => "application/zip",
        "gz" => "application/gzip",
        "tar" => "application/x-tar",
        "mp3" => "audio/mpeg",
        "ogg" => "audio/ogg",
        "wav" => "audio/wav",
        "mp4" => "video/mp4",
        "webm" => "video/webm",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        _ => "application/octet-stream",
    }
}
