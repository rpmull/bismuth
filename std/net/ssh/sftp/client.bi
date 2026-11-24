// The SFTP client. Requests carry ids and their answers may come in any
// order, so many can be in flight: whole-file reads and writes keep
// PIPELINE requests of CHUNK bytes going. There is no reader task: the
// caller that needs an answer reads the channel for everyone, filing
// answers that belong to others by id, while the rest wait: parked on
// waiters, woken by the reading caller once it files a packet or gives
// the channel up.

import std.net.ssh;

struct SftpCore {
    int refs;
    Sync sync;            // guards everything below but the channel's writes
    TaskLock wsync;       // one request goes out at a time; a task waiting for it parks
    ssh.Channel ch;
    int version;
    List<str> extNames;
    List<str> extValues;
    int nextId;
    Map<int, List<u8>> done;   // answers not taken yet, by request id
    bool reading;         // a caller is reading the channel
    WaitQ waiters;        // callers waiting for the reading one
    ssh.ByteQueue inb;
    bool dead;
    SftpError failure;
}

// open starts SFTP on an authenticated SSH connection: a session channel
// with the "sftp" subsystem.
async fn open(view ssh.Client client) : Sftp ! SftpError {
    let ch = await client.openSession()?;
    await ch.subsystem("sftp")?;
    await openChannel(ch)
}

// openChannel starts SFTP on a channel whose subsystem is already
// running.
async fn openChannel(ssh.Channel ch) : Sftp ! SftpError unsafe {
    let s = mem.alloc<SftpCore>(1);
    mem.write(s, 0, SftpCore {
        refs: 1, sync: core.syncNew(), wsync: TaskLock { lock: 0, locked: 0, waiters: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() } }, ch: ch, version: 0,
        extNames: List<str>(), extValues: List<str>(), nextId: 1, done: Map<int, List<u8>>(),
        reading: false, waiters: WaitQ { head: mem.null<Waiter>(), tail: mem.null<Waiter>() }, inb: ssh.ByteQueue.new(), dead: false, failure: SftpError.Protocol("closed"),
    });
    let fs = Sftp { s: s };
    var w = ssh.Writer.msg(FXP_INIT);
    ref w.uint32(VERSION);
    sendPacket(s, w)?;
    let m = readPacket(s)?;
    var r = ssh.Reader.over(m);
    if ref r.byte()? != FXP_VERSION { return SftpError.Protocol("expected SSH_FXP_VERSION"); }
    s[0].version = ref r.uint32()?;
    while !r.isEmpty() {
        ref s[0].extNames.push(ref r.text()?);
        ref s[0].extValues.push(ref r.text()?);
    }
    if s[0].version < 3 { return SftpError.Protocol("the server speaks SFTP version {s[0].version}"); }
    fs
}

// sendPacket writes one packet (its length, then w).
fn sendPacket(*SftpCore s, view ssh.Writer w) : void ! SftpError unsafe {
    var frame = ssh.Writer.withCapacity(w.len() + 4);
    ref frame.uint32(w.len());
    ref frame.rawPtr(w.rawData(), w.len());
    core.taskLockAcquire(mem.addr(s[0].wsync));
    let r = await s[0].ch.write(frame.bytes());
    core.taskLockRelease(mem.addr(s[0].wsync));
    match r {
        Ok(v) => {},
        Err(e) => { return SftpError.SshError(e); },
    }
}

// readPacket reads the next packet from the channel.
fn readPacket(*SftpCore s) : List<u8> ! SftpError unsafe {
    need(s, 4)?;
    let n = ssh.be32At(s[0].inb.data());
    if n < 1 || n > MAX_PACKET + 1024 { return SftpError.Protocol("packet of {n} bytes"); }
    need(s, 4 + n)?;
    let out = ssh.copyBytes(mem.offset(s[0].inb.data(), 4), n);
    ref s[0].inb.consume(4 + n);
    out
}

fn need(*SftpCore s, int n) : void ! SftpError unsafe {
    while s[0].inb.len() < n {
        var tmp = List<u8>();
        let got = match await s[0].ch.read(ref tmp, 1048576) {
            Ok(k) => k,
            Err(e) => { return SftpError.SshError(e); },
        };
        if got == 0 { return SftpError.SshError(ssh.SshError.Closed); }
        ref s[0].inb.pushList(tmp);
    }
}

// newId takes the next request id.
fn newId(*SftpCore s) : int unsafe {
    core.syncLock(s[0].sync);
    let id = s[0].nextId;
    s[0].nextId = (s[0].nextId + 1) & 0x7fffffff;
    core.syncUnlock(s[0].sync);
    id
}

// request sends a request of type t with a fresh id and body, returning
// the id.
fn request(*SftpCore s, int t, view ssh.Writer body) : int ! SftpError unsafe {
    let id = newId(s);
    var w = ssh.Writer.withCapacity(body.len() + 5);
    ref w.byte(t);
    ref w.uint32(id);
    ref w.rawPtr(body.rawData(), body.len());
    sendPacket(s, w)?;
    id
}

// answer waits for the answer to request id: from the map when another
// caller filed it, else by reading the channel.
fn answer(*SftpCore s, int id) : List<u8> ! SftpError unsafe {
    core.syncLock(s[0].sync);
    loop {
        let got = ref s[0].done.remove(id);
        if got != null {
            core.syncUnlock(s[0].sync);
            return got;
        }
        if s[0].dead {
            let e = s[0].failure;
            core.syncUnlock(s[0].sync);
            return e;
        }
        if !s[0].reading {
            s[0].reading = true;
            core.syncUnlock(s[0].sync);
            let r = readPacket(s);
            core.syncLock(s[0].sync);
            s[0].reading = false;
            match r {
                Ok(m) => {
                    if m.len() >= 5 {
                        let rid = ssh.be32At(mem.offset(ssh.dataOf(m), 1));
                        if rid == id {
                            // another caller reads next
                            waitqWakeAll(mem.addr(s[0].waiters), WAKE_OK);
                            core.syncUnlock(s[0].sync);
                            return m;
                        }
                        ref s[0].done.set(rid, m);
                    }
                },
                Err(e) => {
                    s[0].dead = true;
                    s[0].failure = e;
                },
            }
            waitqWakeAll(mem.addr(s[0].waiters), WAKE_OK);
            continue;
        }
        if core.taskCancelled() {
            core.syncUnlock(s[0].sync);
            return SftpError.SshError(ssh.SshError.Cancelled);
        }
        var Parker p;
        var Waiter w;
        w.p = mem.addr(p);
        parkerInit(mem.addr(p));
        waitqPush(mem.addr(s[0].waiters), mem.addr(w));
        core.syncUnlock(s[0].sync);
        parkerWait(mem.addr(p), mem.null<int>(), 0, true);
        core.syncLock(s[0].sync);
        if w.linked != 0 { waitqRemove(mem.addr(s[0].waiters), mem.addr(w)); }
        parkerDone(mem.addr(p));
    }
}

// call sends a request and waits for its answer.
fn call(*SftpCore s, int t, view ssh.Writer body) : List<u8> ! SftpError {
    let id = request(s, t, body)?;
    answer(s, id)
}

// statusOf reads an SSH_FXP_STATUS answer: OK is success, others errors.
fn statusOf(view List<u8> m) : void ! SftpError unsafe {
    var r = ssh.Reader.over(m);
    let t = ref r.byte()?;
    ref r.uint32()?;
    if t != FXP_STATUS { return SftpError.Protocol("expected a status, got packet {t}"); }
    let code = ref r.uint32()?;
    if code == OK { return; }
    let mt = ref r.text();
    SftpError.Status(code, mt.or(""))
}

// payloadOf checks an answer's type (a status there is its error) and
// returns a reader after the id.
fn payloadOf(view List<u8> m, int want) : ssh.Reader ! SftpError unsafe {
    if m.len() >= 1 && int(m[0]) == FXP_STATUS {
        statusOf(m)?;
        return SftpError.Protocol("status OK where packet {want} was expected");
    }
    var r = ssh.Reader.over(m);
    let t = ref r.byte()?;
    ref r.uint32()?;
    if t != want { return SftpError.Protocol("expected packet {want}, got {t}"); }
    r
}

fn pathBody(view str path) : ssh.Writer {
    var w = ssh.Writer.new();
    ref w.text(path);
    w
}

fn handleBody(view List<u8> handle) : ssh.Writer {
    var w = ssh.Writer.new();
    ref w.string(handle);
    w
}

// Sftp is an SFTP session. Copies share it; it ends with close() or the
// last copy.
struct Sftp {
    priv *SftpCore s;

    fn clone(view self) : Sftp unsafe {
        core.atomicAdd(mem.addr(self.s[0].refs), 1);
        Sftp { s: self.s }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.s[0].refs), -1) == 1 {
            let ignored = await self.s[0].ch.close();
            core.syncFree(self.s[0].sync);
            mem.drop(self.s, 0);
            mem.free(self.s);
        }
    }
}

impl Sftp {
    // version is the protocol version the server answered (3).
    fn version(view self) : int unsafe { self.s[0].version }

    // hasExtension reports whether the server announced an extension,
    // such as "posix-rename@openssh.com".
    fn hasExtension(view self, str name) : bool unsafe { ssh.hasName(self.s[0].extNames, name) }

    // close ends the session.
    async fn close(view self) : void ! SftpError unsafe {
        match await self.s[0].ch.close() {
            Ok(v) => {},
            Err(e) => { return SftpError.SshError(e); },
        }
    }

    // openFile opens a file with flags (READ, WRITE, APPEND, CREATE,
    // TRUNCATE, EXCLUSIVE); attrs apply to a file it creates.
    async fn openFile(view self, str path, int flags = READ, Attrs attrs = {}) : File ! SftpError unsafe {
        var w = pathBody(path);
        ref w.uint32(flags);
        writeAttrs(ref w, attrs);
        let m = call(self.s, FXP_OPEN, w)?;
        var r = payloadOf(m, FXP_HANDLE)?;
        let h = ref r.string()?;
        File { fs: self, handle: h, pos: Atomic<int>((flags & APPEND) != 0 ? -1 : 0) }
    }

    // create opens a file for writing, making it or emptying it.
    async fn create(view self, str path, int mode = 0x1a4) : File ! SftpError {
        await self.openFile(path, WRITE | CREATE | TRUNCATE, Attrs.withPermissions(mode))
    }

    // read reads a whole file.
    async fn read(view self, str path) : List<u8> ! SftpError {
        var f = await self.openFile(path, READ)?;
        let r = await f.readAll();
        let c = await f.close();
        let data = r?;
        c?;
        data
    }

    // readText reads a whole file as text.
    async fn readText(view self, str path) : str ! SftpError unsafe {
        let b = await self.read(path)?;
        core.strFromBytes(ssh.dataOf(b), b.len())
    }

    // write writes a whole file, making or replacing it.
    async fn write(view self, str path, view List<u8> data, int mode = 0x1a4) : void ! SftpError {
        var f = await self.create(path, mode)?;
        let r = await f.writeAt(0, data);
        let c = await f.close();
        r?;
        c
    }

    async fn writeText(view self, str path, str text, int mode = 0x1a4) : void ! SftpError {
        await self.write(path, text.bytes(), mode)
    }

    // stat follows symbolic links; lstat does not.
    async fn stat(view self, str path) : Attrs ! SftpError unsafe {
        let m = call(self.s, FXP_STAT, pathBody(path))?;
        var r = payloadOf(m, FXP_ATTRS)?;
        readAttrs(ref r)?
    }

    async fn lstat(view self, str path) : Attrs ! SftpError unsafe {
        let m = call(self.s, FXP_LSTAT, pathBody(path))?;
        var r = payloadOf(m, FXP_ATTRS)?;
        readAttrs(ref r)?
    }

    // exists reports whether path names anything (a dangling link too).
    async fn exists(view self, str path) : bool ! SftpError {
        match await self.lstat(path) {
            Ok(a) => true,
            Err(e) => {
                if e.notFound() { return false; }
                e
            },
        }
    }

    // setstat changes the attributes whose flags are set: size,
    // owner, permissions, times.
    async fn setstat(view self, str path, Attrs attrs) : void ! SftpError unsafe {
        var w = pathBody(path);
        writeAttrs(ref w, attrs);
        statusOf(call(self.s, FXP_SETSTAT, w)?)
    }

    // readDir lists a directory, without "." and "..".
    async fn readDir(view self, str path) : List<DirEntry> ! SftpError unsafe {
        let m = call(self.s, FXP_OPENDIR, pathBody(path))?;
        var r = payloadOf(m, FXP_HANDLE)?;
        let h = ref r.string()?;
        var out = List<DirEntry>();
        var failed = SftpError.Protocol("");
        var bad = false;
        loop {
            let a = match call(self.s, FXP_READDIR, handleBody(h)) {
                Ok(x) => x,
                Err(e) => {
                    failed = e;
                    bad = true;
                    break;
                },
            };
            if a.len() >= 1 && int(a[0]) == FXP_STATUS {
                match statusOf(a) {
                    Ok(v) => {},
                    Err(e) => {
                        if e.code() != EOF {
                            failed = e;
                            bad = true;
                        }
                    },
                }
                break;
            }
            match namesOf(a) {
                Ok(names) => {
                    for n in names {
                        if n.name != "." && n.name != ".." { ref out.push(n); }
                    }
                },
                Err(e) => {
                    failed = e;
                    bad = true;
                    break;
                },
            }
        }
        let closed = call(self.s, FXP_CLOSE, handleBody(h));
        if bad { return failed; }
        statusOf(closed?)?;
        out
    }

    async fn mkdir(view self, str path, int mode = 0x1ed) : void ! SftpError unsafe {
        var w = pathBody(path);
        writeAttrs(ref w, Attrs.withPermissions(mode));
        statusOf(call(self.s, FXP_MKDIR, w)?)
    }

    async fn rmdir(view self, str path) : void ! SftpError unsafe { statusOf(call(self.s, FXP_RMDIR, pathBody(path))?) }

    // remove deletes a file (not a directory).
    async fn remove(view self, str path) : void ! SftpError unsafe { statusOf(call(self.s, FXP_REMOVE, pathBody(path))?) }

    // rename renames; version 3 servers refuse when to exists, see
    // posixRename.
    async fn rename(view self, str from, str to) : void ! SftpError unsafe {
        var w = pathBody(from);
        ref w.text(to);
        statusOf(call(self.s, FXP_RENAME, w)?)
    }

    // posixRename renames over an existing to, with OpenSSH's
    // posix-rename@openssh.com where the server has it (else rename).
    async fn posixRename(view self, str from, str to) : void ! SftpError unsafe {
        if !self.hasExtension("posix-rename@openssh.com") { return await self.rename(from, to); }
        var w = ssh.Writer.new();
        ref w.text("posix-rename@openssh.com");
        ref w.text(from);
        ref w.text(to);
        statusOf(call(self.s, FXP_EXTENDED, w)?)
    }

    // realpath makes a path absolute and canonical on the server ("." is
    // the starting directory).
    async fn realpath(view self, str path) : str ! SftpError unsafe {
        let m = call(self.s, FXP_REALPATH, pathBody(path))?;
        let names = namesOf(m)?;
        if names.len() != 1 { return SftpError.Protocol("realpath answered {names.len()} names"); }
        names[0].name
    }

    async fn readlink(view self, str path) : str ! SftpError unsafe {
        let m = call(self.s, FXP_READLINK, pathBody(path))?;
        let names = namesOf(m)?;
        if names.len() != 1 { return SftpError.Protocol("readlink answered {names.len()} names"); }
        names[0].name
    }

    // symlink makes link point at target. The arguments go out in
    // OpenSSH's order (target first), which every common server expects;
    // the draft has them the other way round.
    async fn symlink(view self, str target, str link) : void ! SftpError unsafe {
        var w = pathBody(target);
        ref w.text(link);
        statusOf(call(self.s, FXP_SYMLINK, w)?)
    }
}

// namesOf reads an SSH_FXP_NAME answer.
fn namesOf(view List<u8> m) : List<DirEntry> ! SftpError unsafe {
    var r = payloadOf(m, FXP_NAME)?;
    let n = ref r.uint32()?;
    if n > 100000 { return SftpError.Protocol("{n} names"); }
    var out = List<DirEntry>();
    for i in 0..n {
        let name = ref r.text()?;
        let long = ref r.text()?;
        let attrs = readAttrs(ref r)?;
        ref out.push(DirEntry { name: name, longname: long, attrs: attrs });
    }
    out
}

// File is an open remote file. Reads and writes go at its position (or
// at an offset with readAt and writeAt).
struct File {
    Sftp fs;
    List<u8> handle;
    priv Atomic<int> pos;  // shared by copies; -1 when opened with APPEND

    // position is where the next read or write goes.
    fn position(view self) : int { max(self.pos.load(), 0) }

    fn seek(view self, int pos) { self.pos.store(pos); }

    // read appends up to max bytes at the position to buf and returns how
    // many: 0 at the end of the file.
    async fn read(view self, ref List<u8> buf, int max = CHUNK) : int ! SftpError {
        let at = self.position();
        let n = await self.readAt(at, ref buf, max)?;
        self.pos.store(at + n);
        n
    }

    // readAt appends up to max bytes from offset to buf; 0 at the end.
    async fn readAt(view self, int offset, ref List<u8> buf, int max = CHUNK) : int ! SftpError unsafe {
        let id = readRequest(self.fs.s, self.handle, offset, min(max, MAX_PACKET - 1024))?;
        readAnswer(self.fs.s, id, ref buf)
    }

    // readAll reads from the position to the end, with PIPELINE
    // requests in flight.
    async fn readAll(view self) : List<u8> ! SftpError unsafe {
        var out = ssh.ByteQueue.new();
        let s = self.fs.s;
        var next = self.position();
        var ids = List<int>();
        var offs = List<int>();
        var head = 0;
        var eof = false;
        var err = SftpError.Protocol("");
        var bad = false;
        loop {
            while !eof && !bad && ids.len() - head < PIPELINE {
                match readRequest(s, self.handle, next, CHUNK) {
                    Ok(id) => {
                        ref ids.push(id);
                        ref offs.push(next);
                        next += CHUNK;
                    },
                    Err(e) => {
                        err = e;
                        bad = true;
                    },
                }
            }
            if head == ids.len() { break; }
            let id = ids[head];
            let off = offs[head];
            head += 1;
            if eof || bad {
                // drain answers no longer wanted
                let ignored = answer(s, id);
                continue;
            }
            match readAnswerInto(s, id, ref out) {
                Ok(n) => {
                    if n == 0 {
                        eof = true;
                    } else if n < CHUNK {
                        // a short read: fetch the rest of this chunk before
                        // the next one's bytes are appended
                        var at = off + n;
                        while at < off + CHUNK {
                            let id2 = readRequest(s, self.handle, at, off + CHUNK - at)?;
                            let k = readAnswerInto(s, id2, ref out)?;
                            if k == 0 {
                                eof = true;
                                break;
                            }
                            at += k;
                        }
                    }
                },
                Err(e) => {
                    err = e;
                    bad = true;
                },
            }
        }
        if bad { return err; }
        self.pos.store(self.position() + out.len());
        ssh.copyBytes(out.data(), out.len())
    }

    // write writes all of data at the position.
    async fn write(view self, view List<u8> data) : void ! SftpError {
        let at = self.position();
        await self.writeAt(at, data)?;
        if self.pos.load() >= 0 { self.pos.store(at + data.len()); }
    }

    // writeAt writes all of data at offset (in chunks, PIPELINE at a
    // time).
    async fn writeAt(view self, int offset, view List<u8> data) : void ! SftpError unsafe {
        let s = self.fs.s;
        var ids = List<int>();
        var head = 0;
        var sent = 0;
        var err = SftpError.Protocol("");
        var bad = false;
        while sent < data.len() || head < ids.len() {
            while !bad && sent < data.len() && ids.len() - head < PIPELINE {
                let k = min(CHUNK, data.len() - sent);
                var w = ssh.Writer.withCapacity(k + 64);
                ref w.string(self.handle);
                ref w.uint64(offset + sent);
                ref w.stringPtr(mem.offset(ssh.dataOf(data), sent), k);
                match request(s, FXP_WRITE, w) {
                    Ok(id) => ref ids.push(id),
                    Err(e) => {
                        err = e;
                        bad = true;
                    },
                }
                sent += k;
            }
            if head == ids.len() { break; }
            let id = ids[head];
            head += 1;
            match answer(s, id) {
                Ok(m) => {
                    match statusOf(m) {
                        Ok(v) => {},
                        Err(e) => {
                            if !bad { err = e; }
                            bad = true;
                        },
                    }
                },
                Err(e) => {
                    if !bad { err = e; }
                    bad = true;
                },
            }
        }
        if bad { return err; }
    }

    async fn writeText(view self, str s) : void ! SftpError { await self.write(s.bytes()) }

    // stat is the open file's attributes (SSH_FXP_FSTAT).
    async fn stat(view self) : Attrs ! SftpError unsafe {
        let m = call(self.fs.s, FXP_FSTAT, handleBody(self.handle))?;
        var r = payloadOf(m, FXP_ATTRS)?;
        readAttrs(ref r)?
    }

    async fn setstat(view self, Attrs attrs) : void ! SftpError unsafe {
        var w = handleBody(self.handle);
        writeAttrs(ref w, attrs);
        statusOf(call(self.fs.s, FXP_FSETSTAT, w)?)
    }

    // sync asks the server to flush the file to disk
    // (fsync@openssh.com), where it has the extension.
    async fn sync(view self) : void ! SftpError unsafe {
        if !self.fs.hasExtension("fsync@openssh.com") { return SftpError.Status(OP_UNSUPPORTED, "fsync@openssh.com"); }
        var w = ssh.Writer.new();
        ref w.text("fsync@openssh.com");
        ref w.string(self.handle);
        statusOf(call(self.fs.s, FXP_EXTENDED, w)?)
    }

    async fn close(view self) : void ! SftpError unsafe { statusOf(call(self.fs.s, FXP_CLOSE, handleBody(self.handle))?) }
}

fn readRequest(*SftpCore s, view List<u8> handle, int offset, int len) : int ! SftpError {
    var w = ssh.Writer.withCapacity(handle.len() + 20);
    ref w.string(handle);
    ref w.uint64(offset);
    ref w.uint32(len);
    request(s, FXP_READ, w)
}

// readAnswer takes a READ's answer: data appended to buf, or 0 at the
// end of the file.
fn readAnswer(*SftpCore s, int id, ref List<u8> buf) : int ! SftpError unsafe {
    var q = ssh.ByteQueue.new();
    let n = readAnswerInto(s, id, ref q)?;
    ssh.appendRaw(ref buf, q.data(), n);
    n
}

fn readAnswerInto(*SftpCore s, int id, ref ssh.ByteQueue q) : int ! SftpError unsafe {
    let m = answer(s, id)?;
    if m.len() >= 1 && int(m[0]) == FXP_STATUS {
        match statusOf(m) {
            Ok(v) => { return SftpError.Protocol("status OK for a read"); },
            Err(e) => {
                if e.code() == EOF { return 0; }
                return e;
            },
        }
    }
    var r = payloadOf(m, FXP_DATA)?;
    let (p, n) = ref r.stringPtr()?;
    ref q.push(p, n);
    n
}
