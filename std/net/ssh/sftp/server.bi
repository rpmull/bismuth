// The SFTP server: serves one directory tree to a session channel, as
// OpenSSH's sftp-server does with ChrootDirectory. Paths are the client's:
// "/" is root, relative paths start there and ".." stops there. Symbolic
// links already in the tree are followed by the OS, so serve a tree
// whose links stay inside it; clients may make new links only with
// ServeOptions.symlinks, as a link's target can name any file.

import std.net.ssh;
import std.time;

// ServeOptions say what clients may change.
struct ServeOptions {
    bool readOnly = false;   // refuse every change: writes, removals, renames, setstat
    bool symlinks = false;   // let clients make symbolic links
}

const SLOT_FREE = 0;
const SLOT_FILE = 1;
const SLOT_DIR = 2;
const MAX_READ = 262144;     // the most one READ answers
const DIR_BATCH = 100;       // names per READDIR answer

// Slot is an open file or directory listing behind a handle.
struct Slot {
    int kind = SLOT_FREE;
    int fd = -1;
    *u8 dir;
    str path = "";           // the real path (a directory's, for its entries' stat)
    bool append = false;     // opened with APPEND: writes go to the end, whatever their offset
}

struct Srv {
    ssh.Channel ch;
    str root;
    ServeOptions opts;
    List<Slot> slots;
    ssh.ByteQueue inb;
}

// serve answers SFTP requests on ch from the files under root until the
// client sends EOF or closes the channel.
async fn serve(ssh.Channel ch, str root, ServeOptions opts = {}) : void ! SftpError unsafe {
    var r = root;
    while r.len() > 1 && (r.endsWith("/") || r.endsWith("\\")) { r = r.sub(0, r.len() - 1); }
    var s = Srv { ch: ch, root: r, opts: opts, slots: List<Slot>(), inb: ssh.ByteQueue.new() };
    let first = srvNext(ref s)?;
    if first == null { return; }
    if first.len() < 5 || int(first[0]) != FXP_INIT { return SftpError.Protocol("expected SSH_FXP_INIT"); }
    var v = ssh.Writer.msg(FXP_VERSION);
    ref v.uint32(VERSION);
    ref v.text("posix-rename@openssh.com");
    ref v.text("1");
    ref v.text("fsync@openssh.com");
    ref v.text("1");
    srvSend(ref s, v)?;
    loop {
        // a client pipelining requests leaves the next one ready each time
        core.yieldIfLong();
        let m = match srvNext(ref s) {
            Ok(x) => x,
            Err(e) => {
                srvCloseAll(ref s);
                return e;
            },
        };
        if m == null { break; }
        if m.len() < 5 {
            srvCloseAll(ref s);
            return SftpError.Protocol("short packet");
        }
        let reply = srvHandle(ref s, m);
        match srvSend(ref s, reply) {
            Ok(x) => {},
            Err(e) => {
                srvCloseAll(ref s);
                return e;
            },
        }
        // srvSend is safe: had the task begun to unwind, it and every
        // read after it would return at once with nothing done, and this
        // body gets no unwind checks of its own (#661)
        if core.taskUnwinding() { break; }
    }
    srvCloseAll(ref s);
}

// srvNext reads the next packet; null when the client has finished.
fn srvNext(ref Srv s) : List<u8>? ! SftpError unsafe {
    if !srvNeed(ref s, 4)? { return null; }
    let n = ssh.be32At(s.inb.data());
    if n < 1 || n > MAX_PACKET + 1024 { return SftpError.Protocol("packet of {n} bytes"); }
    if !srvNeed(ref s, 4 + n)? { return SftpError.Protocol("truncated packet"); }
    let out = ssh.copyBytes(mem.offset(s.inb.data(), 4), n);
    ref s.inb.consume(4 + n);
    out
}

fn srvNeed(ref Srv s, int n) : bool ! SftpError unsafe {
    while s.inb.len() < n {
        var tmp = List<u8>();
        let got = match await s.ch.read(ref tmp, 1048576) {
            Ok(k) => k,
            Err(e) => { return SftpError.SshError(e); },
        };
        if got == 0 { return false; }
        ref s.inb.pushList(tmp);
    }
    true
}

fn srvSend(ref Srv s, view ssh.Writer w) : void ! SftpError {
    var frame = ssh.Writer.withCapacity(w.len() + 4);
    ref frame.uint32(w.len());
    unsafe { ref frame.rawPtr(w.rawData(), w.len()); }
    match await s.ch.write(frame.bytes()) {
        Ok(v) => {},
        Err(e) => { return SftpError.SshError(e); },
    }
}

fn srvCloseAll(ref Srv s) unsafe {
    for i in 0..s.slots.len() { srvFree(ref s, i); }
}

fn srvFree(ref Srv s, int i) unsafe {
    let sl = s.slots[i];
    if sl.kind == SLOT_FILE { osClose(sl.fd); }
    if sl.kind == SLOT_DIR { osCloseDir(sl.dir); }
    s.slots[i] = Slot { dir: mem.null<u8>() };
}

fn status(int id, int code, view str msg) : ssh.Writer {
    var w = ssh.Writer.msg(FXP_STATUS);
    ref w.uint32(id);
    ref w.uint32(code);
    ref w.text(msg.isEmpty() ? statusName(code) : msg);
    ref w.text("");
    w
}

fn errnoReply(int id) : ssh.Writer unsafe {
    let code = osErrnoStatus(osErrno());
    status(id, code, statusName(code))
}

// virtualPath is the client's path made absolute and normal, never
// above "/".
fn virtualPath(view str p) : str {
    var parts = List<str>();
    for seg in p.replace("\\", "/").split("/") {
        if seg.isEmpty() || seg == "." { continue; }
        if seg == ".." {
            let ignored = ref parts.pop();
            continue;
        }
        ref parts.push(seg);
    }
    "/".concat(parts.asSlice().join("/"))
}

fn realOf(view Srv s, view str p) : str {
    let v = virtualPath(p);
    if v == "/" { return s.root; }
    s.root == "/" ? v : s.root.concat(v)
}

// handleOf finds the slot a handle names, of the kind wanted.
fn handleOf(view Srv s, view List<u8> h, int kind) : int {
    if h.len() != 4 { return -1; }
    let i = (int(h[0]) << 24) | (int(h[1]) << 16) | (int(h[2]) << 8) | int(h[3]);
    if i < 0 || i >= s.slots.len() || s.slots[i].kind != kind { return -1; }
    i
}

fn newHandle(ref Srv s, Slot sl) : List<u8> {
    var i = -1;
    for k in 0..s.slots.len() {
        if s.slots[k].kind == SLOT_FREE {
            i = k;
            break;
        }
    }
    if i < 0 {
        ref s.slots.push(sl);
        i = s.slots.len() - 1;
    } else {
        s.slots[i] = sl;
    }
    var h = List<u8>();
    ref h.push(u8.wrap(i >> 24));
    ref h.push(u8.wrap(i >> 16));
    ref h.push(u8.wrap(i >> 8));
    ref h.push(u8.wrap(i));
    h
}

fn attrsReply(int id, view Attrs a) : ssh.Writer {
    var w = ssh.Writer.msg(FXP_ATTRS);
    ref w.uint32(id);
    writeAttrs(ref w, a);
    w
}

fn nameReply(int id, view str name) : ssh.Writer {
    var w = ssh.Writer.msg(FXP_NAME);
    ref w.uint32(id);
    ref w.uint32(1);
    ref w.text(name);
    ref w.text(name);
    ref w.uint32(0);
    w
}

fn handleReply(int id, view List<u8> h) : ssh.Writer {
    var w = ssh.Writer.msg(FXP_HANDLE);
    ref w.uint32(id);
    ref w.string(h);
    w
}

// srvHandle answers one request; a malformed one gets BAD_MESSAGE.
fn srvHandle(ref Srv s, view List<u8> m) : ssh.Writer unsafe {
    let id = ssh.be32At(mem.offset(ssh.dataOf(m), 1));
    match srvDispatch(ref s, m, id) {
        Ok(w) => w,
        Err(e) => status(id, BAD_MESSAGE, "bad message"),
    }
}

fn srvDispatch(ref Srv s, view List<u8> m, int id) : ssh.Writer ! ssh.SshError unsafe {
    var r = ssh.Reader.over(m);
    let t = ref r.byte()?;
    ref r.uint32()?;
    let ro = s.opts.readOnly;
    if t == FXP_OPEN {
        let path = ref r.text()?;
        let flags = ref r.uint32()?;
        let a = readAttrs(ref r)?;
        if ro && (flags & (WRITE | APPEND | CREATE | TRUNCATE)) != 0 { return status(id, PERMISSION_DENIED, ""); }
        let mode = (a.flags & ATTR_PERMISSIONS) != 0 ? a.permissions & 0xfff : 0x1b6;
        let real = realOf(s, path);
        let fd = osOpen(real, flags, mode);
        if fd < 0 { return errnoReply(id); }
        return handleReply(id, newHandle(ref s, Slot { kind: SLOT_FILE, fd: fd, dir: mem.null<u8>(), path: real, append: (flags & APPEND) != 0 }));
    }
    if t == FXP_CLOSE {
        let h = ref r.string()?;
        var i = handleOf(s, h, SLOT_FILE);
        if i < 0 { i = handleOf(s, h, SLOT_DIR); }
        if i < 0 { return status(id, FAILURE, "bad handle"); }
        srvFree(ref s, i);
        return status(id, OK, "");
    }
    if t == FXP_READ {
        let h = ref r.string()?;
        let off = ref r.uint64()?;
        let len = ref r.uint32()?;
        let i = handleOf(s, h, SLOT_FILE);
        if i < 0 { return status(id, FAILURE, "bad handle"); }
        let n = min(len, MAX_READ);
        var w = ssh.Writer.withCapacity(n + 16);
        ref w.byte(FXP_DATA);
        ref w.uint32(id);
        let buf = mem.alloc<u8>(max(n, 1));
        defer mem.free(buf);
        let got = osPread(s.slots[i].fd, buf, n, off);
        if got < 0 { return errnoReply(id); }
        if got == 0 && n > 0 { return status(id, EOF, ""); }
        ref w.stringPtr(buf, got);
        return w;
    }
    if t == FXP_WRITE {
        let h = ref r.string()?;
        let off = ref r.uint64()?;
        let (p, n) = ref r.stringPtr()?;
        let i = handleOf(s, h, SLOT_FILE);
        if i < 0 { return status(id, FAILURE, "bad handle"); }
        if ro { return status(id, PERMISSION_DENIED, ""); }
        // an append handle's offset is ignored, as OpenSSH does: Linux's
        // pwrite appends to an O_APPEND file anyway, macOS's writes at it
        let put = s.slots[i].append ? osAppend(s.slots[i].fd, p, n) : osPwrite(s.slots[i].fd, p, n, off);
        if put != n { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_STAT || t == FXP_LSTAT {
        let path = ref r.text()?;
        var a = Attrs {};
        if !osStat(realOf(s, path), t == FXP_STAT, ref a) { return errnoReply(id); }
        return attrsReply(id, a);
    }
    if t == FXP_FSTAT {
        let h = ref r.string()?;
        let i = handleOf(s, h, SLOT_FILE);
        if i < 0 { return status(id, FAILURE, "bad handle"); }
        var a = Attrs {};
        if !osFstat(s.slots[i].fd, ref a) { return errnoReply(id); }
        return attrsReply(id, a);
    }
    if t == FXP_SETSTAT || t == FXP_FSETSTAT {
        var path = "";
        var fd = -1;
        if t == FXP_SETSTAT {
            path = realOf(s, ref r.text()?);
        } else {
            let i = handleOf(s, ref r.string()?, SLOT_FILE);
            if i < 0 { return status(id, FAILURE, "bad handle"); }
            fd = s.slots[i].fd;
        }
        let a = readAttrs(ref r)?;
        if ro { return status(id, PERMISSION_DENIED, ""); }
        if !osSetstat(path, fd, a) { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_OPENDIR {
        let path = ref r.text()?;
        let real = realOf(s, path);
        let d = osOpenDir(real);
        if mem.isNull(d) { return errnoReply(id); }
        return handleReply(id, newHandle(ref s, Slot { kind: SLOT_DIR, fd: -1, dir: d, path: real }));
    }
    if t == FXP_READDIR {
        let h = ref r.string()?;
        let i = handleOf(s, h, SLOT_DIR);
        if i < 0 { return status(id, FAILURE, "bad handle"); }
        var names = List<str>();
        while names.len() < DIR_BATCH {
            let n = osReadDir(s.slots[i].dir);
            if n == null { break; }
            ref names.push(n);
        }
        if names.len() == 0 { return status(id, EOF, ""); }
        var w = ssh.Writer.msg(FXP_NAME);
        ref w.uint32(id);
        ref w.uint32(names.len());
        let dir = s.slots[i].path;
        let now = time.Timestamp.now().secs;
        for n in names {
            var a = Attrs {};
            let ignored = osStat("{dir}/{n}", false, ref a);
            ref w.text(n);
            ref w.text(longName(n, a, now));
            writeAttrs(ref w, a);
        }
        return w;
    }
    if t == FXP_REMOVE || t == FXP_RMDIR {
        let path = ref r.text()?;
        if ro { return status(id, PERMISSION_DENIED, ""); }
        let ok = t == FXP_REMOVE ? osRemove(realOf(s, path)) : osRmdir(realOf(s, path));
        if !ok { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_MKDIR {
        let path = ref r.text()?;
        let a = readAttrs(ref r)?;
        if ro { return status(id, PERMISSION_DENIED, ""); }
        let mode = (a.flags & ATTR_PERMISSIONS) != 0 ? a.permissions & 0xfff : 0x1ff;
        if !osMkdir(realOf(s, path), mode) { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_REALPATH {
        let path = ref r.text()?;
        return nameReply(id, virtualPath(path));
    }
    if t == FXP_RENAME {
        let from = ref r.text()?;
        let to = ref r.text()?;
        if ro { return status(id, PERMISSION_DENIED, ""); }
        if !osRename(realOf(s, from), realOf(s, to), false) { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_READLINK {
        let path = ref r.text()?;
        let target = osReadlink(realOf(s, path));
        if target == null { return errnoReply(id); }
        return nameReply(id, target);
    }
    if t == FXP_SYMLINK {
        // OpenSSH's order: the target first, then the link
        let target = ref r.text()?;
        let link = ref r.text()?;
        if ro || !s.opts.symlinks { return status(id, PERMISSION_DENIED, ""); }
        if !osSymlink(target, realOf(s, link)) { return errnoReply(id); }
        return status(id, OK, "");
    }
    if t == FXP_EXTENDED {
        let name = ref r.text()?;
        if name == "posix-rename@openssh.com" {
            let from = ref r.text()?;
            let to = ref r.text()?;
            if ro { return status(id, PERMISSION_DENIED, ""); }
            if !osRename(realOf(s, from), realOf(s, to), true) { return errnoReply(id); }
            return status(id, OK, "");
        }
        if name == "fsync@openssh.com" {
            let i = handleOf(s, ref r.string()?, SLOT_FILE);
            if i < 0 { return status(id, FAILURE, "bad handle"); }
            if !osFsync(s.slots[i].fd) { return errnoReply(id); }
            return status(id, OK, "");
        }
        return status(id, OP_UNSUPPORTED, "unsupported extension {name}");
    }
    status(id, OP_UNSUPPORTED, "unsupported request {t}")
}

// longName is an ls -l style line, as OpenSSH's server writes it.
fn longName(view str name, view Attrs a, int now) : str {
    let when = time.DateTime.fromUnix(a.mtime, 0);
    // within six months: the time of day, else the year
    let recent = a.mtime <= now + 3600 && now - a.mtime < 15724800;
    let date = recent ? when.strftime("%b %e %H:%M") : when.strftime("%b %e  %Y");
    "{modeString(a.permissions)}    1 {padRight("{a.uid}", 8)} {padRight("{a.gid}", 8)} {a.size:8} {date} {name}"
}

fn padRight(view str s, int n) : str { s.len() >= n ? s : s.concat(" ".repeat(n - s.len())) }
