// sftp: the SSH File Transfer Protocol, version 3
// (draft-ietf-secsh-filexfer-02, what OpenSSH speaks), over a std.net.ssh
// session: a client (client.bi) and a server that serves a directory
// (server.bi, with the file system calls per OS in fs_*.bi).
//
//   let fs = await sftp.open(client)?;            // an ssh.Client, authenticated
//   let data = await fs.read("/etc/hostname")?;   // whole files, pipelined
//   await fs.write("notes.txt", "hello".bytes())?;
//   for e in await fs.readDir(".")? { print("{e.name} {e.attrs.size}"); }
//   var f = await fs.openFile("big.iso", sftp.READ)?;
//   let n = await f.read(ref buf, 65536)?;          // or readAt, write, writeAt
//
// A server session handler hands its subsystem channel to sftp.serve:
//
//   if s.mode == "subsystem" && s.command == "sftp" { sftp.serve(s.channel, "/srv/files"); }

import std.net.ssh;

const VERSION = 3;

// Packet types.
const FXP_INIT = 1;
const FXP_VERSION = 2;
const FXP_OPEN = 3;
const FXP_CLOSE = 4;
const FXP_READ = 5;
const FXP_WRITE = 6;
const FXP_LSTAT = 7;
const FXP_FSTAT = 8;
const FXP_SETSTAT = 9;
const FXP_FSETSTAT = 10;
const FXP_OPENDIR = 11;
const FXP_READDIR = 12;
const FXP_REMOVE = 13;
const FXP_MKDIR = 14;
const FXP_RMDIR = 15;
const FXP_REALPATH = 16;
const FXP_STAT = 17;
const FXP_RENAME = 18;
const FXP_READLINK = 19;
const FXP_SYMLINK = 20;
const FXP_STATUS = 101;
const FXP_HANDLE = 102;
const FXP_DATA = 103;
const FXP_NAME = 104;
const FXP_ATTRS = 105;
const FXP_EXTENDED = 200;
const FXP_EXTENDED_REPLY = 201;

// Status codes.
const OK = 0;
const EOF = 1;
const NO_SUCH_FILE = 2;
const PERMISSION_DENIED = 3;
const FAILURE = 4;
const BAD_MESSAGE = 5;
const NO_CONNECTION = 6;
const CONNECTION_LOST = 7;
const OP_UNSUPPORTED = 8;

// Open flags (pflags).
const READ = 1;
const WRITE = 2;
const APPEND = 4;
const CREATE = 8;
const TRUNCATE = 16;
const EXCLUSIVE = 32;

// Attribute flags.
const ATTR_SIZE = 1;
const ATTR_UIDGID = 2;
const ATTR_PERMISSIONS = 4;
const ATTR_ACMODTIME = 8;
const ATTR_EXTENDED = 0x80000000;

// File type bits of permissions (POSIX st_mode).
const MODE_TYPE = 0xf000;
const MODE_DIR = 0x4000;
const MODE_FILE = 0x8000;
const MODE_LINK = 0xa000;

const MAX_PACKET = 262144;      // largest packet either side takes
const CHUNK = 32768;            // bytes per READ and WRITE request
const PIPELINE = 64;            // requests in flight for whole-file transfers

// SftpError is what the fallible calls return: the connection's error,
// a status the server sent (Status(code, message), with the codes
// above), or a broken protocol.
enum SftpError {
    from ssh.SshError,
    Status(int code, str message),
    Protocol(str why),
}

impl SftpError {
    fn message(view self) : str {
        match self {
            SshError(e) => e.message(),
            Status(c, m) => m.isEmpty() || m.toLower() == statusName(c) ? "sftp: {statusName(c)}" : "sftp: {statusName(c)}: {m}",
            Protocol(w) => "sftp: protocol error: {w}",
        }
    }

    // code is the status code, or FAILURE for other errors.
    fn code(view self) : int {
        match self {
            Status(c, m) => c,
            _ => FAILURE,
        }
    }

    // notFound reports whether the error is NO_SUCH_FILE.
    fn notFound(view self) : bool { self.code() == NO_SUCH_FILE }
}

fn statusName(int code) : str {
    match code {
        0 => "ok",
        1 => "end of file",
        2 => "no such file",
        3 => "permission denied",
        4 => "failure",
        5 => "bad message",
        6 => "no connection",
        7 => "connection lost",
        8 => "operation unsupported",
        _ => "status {code}",
    }
}

// Attrs are a file's attributes. Each part is there only when its flag
// is set in flags (ATTR_SIZE, ATTR_UIDGID, ATTR_PERMISSIONS,
// ATTR_ACMODTIME); setstat changes only those.
struct Attrs {
    int flags = 0;
    int size = 0;
    int uid = 0;
    int gid = 0;
    int permissions = 0;    // the mode, file type bits included
    int atime = 0;          // Unix seconds
    int mtime = 0;
    List<str> extNames = [];
    List<str> extValues = [];

    fn isDir(view self) : bool { (self.flags & ATTR_PERMISSIONS) != 0 && (self.permissions & MODE_TYPE) == MODE_DIR }
    fn isFile(view self) : bool { (self.flags & ATTR_PERMISSIONS) != 0 && (self.permissions & MODE_TYPE) == MODE_FILE }
    fn isSymlink(view self) : bool { (self.flags & ATTR_PERMISSIONS) != 0 && (self.permissions & MODE_TYPE) == MODE_LINK }

    // withSize, withPermissions and withTimes give attributes for
    // setstat, open and mkdir.
    fn withSize(int size) : Attrs { Attrs { flags: ATTR_SIZE, size: size } }
    fn withPermissions(int mode) : Attrs { Attrs { flags: ATTR_PERMISSIONS, permissions: mode } }
    fn withTimes(int atime, int mtime) : Attrs { Attrs { flags: ATTR_ACMODTIME, atime: atime, mtime: mtime } }
}

fn writeAttrs(ref ssh.Writer w, view Attrs a) {
    ref w.uint32(a.flags);
    if (a.flags & ATTR_SIZE) != 0 { ref w.uint64(a.size); }
    if (a.flags & ATTR_UIDGID) != 0 {
        ref w.uint32(a.uid);
        ref w.uint32(a.gid);
    }
    if (a.flags & ATTR_PERMISSIONS) != 0 { ref w.uint32(a.permissions); }
    if (a.flags & ATTR_ACMODTIME) != 0 {
        ref w.uint32(a.atime);
        ref w.uint32(a.mtime);
    }
    if (a.flags & ATTR_EXTENDED) != 0 {
        ref w.uint32(a.extNames.len());
        for i in 0..a.extNames.len() {
            ref w.text(a.extNames[i]);
            ref w.text(a.extValues[i]);
        }
    }
}

fn readAttrs(ref ssh.Reader r) : Attrs ! ssh.SshError {
    var a = Attrs {};
    a.flags = ref r.uint32()?;
    if (a.flags & ATTR_SIZE) != 0 { a.size = ref r.uint64()?; }
    if (a.flags & ATTR_UIDGID) != 0 {
        a.uid = ref r.uint32()?;
        a.gid = ref r.uint32()?;
    }
    if (a.flags & ATTR_PERMISSIONS) != 0 { a.permissions = ref r.uint32()?; }
    if (a.flags & ATTR_ACMODTIME) != 0 {
        a.atime = ref r.uint32()?;
        a.mtime = ref r.uint32()?;
    }
    if (a.flags & ATTR_EXTENDED) != 0 {
        let n = ref r.uint32()?;
        if n > 1024 { return ssh.SshError.Protocol("{n} extended attributes"); }
        for i in 0..n {
            ref a.extNames.push(ref r.text()?);
            ref a.extValues.push(ref r.text()?);
        }
    }
    a
}

// DirEntry is one name from readDir: the name, the server's ls -l style
// line for it, and its attributes.
struct DirEntry {
    str name;
    str longname;
    Attrs attrs;
}

// modeString is the ls -l form of a mode: "drwxr-xr-x".
fn modeString(int mode) : str {
    var b = StrBuf.new();
    let t = mode & MODE_TYPE;
    ref b.writeByte(t == MODE_DIR ? 100 : (t == MODE_LINK ? 108 : (t == 0x2000 ? 99 : (t == 0x6000 ? 98 : (t == 0x1000 ? 112 : (t == 0xc000 ? 115 : 45))))));
    let chars = "rwxrwxrwx";
    for i in 0..9 {
        let bit = 1 << (8 - i);
        ref b.writeByte((mode & bit) != 0 ? chars.byteAt(i) : 45);
    }
    ref b.take()
}
