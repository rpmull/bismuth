// OS services on OSMX: process info, working directory, environment
// overlay, executable lookup, and memory stats via SLOT_PROC and SLOT_VFS.

@cname("__bi_cpu_syscall") unsafe extern c fn osmOsSyscall(*u64 regs);

const OS = "osmx";

const OSM_OS_SYS_CALL = 2;
const OSM_OS_SLOT_PROC = 2;
const OSM_OS_SLOT_VFS = 5;
const OSM_OS_START_ADDR = 549755879424;   // 0x0000008000010000

// the thread's IPC buffer, which std's runtime keeps (no system call)
fn osmDynIpcBuf_OSM_OS_IPCBUF_ADDR() : int unsafe { core.osmIpcBufAddr() }
const OSM_OS_BYTES_AT = 64;
const OSM_OS_BYTES_MAX = 3776;

const OSM_PROC_GETPID = 5;
const OSM_PROC_MEMINFO = 12;
const OSM_VFS_CHDIR = 12;
const OSM_VFS_GETCWD = 13;

struct OsmEnvStore {
    List<str> keys;
    List<str> vals;
}

// The first caller reads the environment the loader passed; a caller that comes in meanwhile waits
// for the full lists (two threads that both start with a read would else see an empty environment).
fn osmEnvStore() : *OsmEnvStore unsafe {
    let s = core.static<OsmEnvStore>("os.osmx.env");
    let ready = core.static<int>("os.osmx.env.ready");      // 0 unread, 1 being read, 2 read
    if core.atomicLoad(ready) == 2 { return s; }
    if !core.atomicCas(ready, 0, 1) {
        while core.atomicLoad(ready) != 2 { yieldNow(); }
        return s;
    }
    s[0].keys = List<str>();
    s[0].vals = List<str>();
    let t = core.bitcast<*int>(OSM_OS_START_ADDR);
    if !mem.isNull(mem.cast<u8>(t)) && t[0] == 3544425623529736514 {
        let envp = core.bitcast<*int>(t[11]);
        if !mem.isNull(mem.cast<u8>(envp)) {
            var i = 0;
            while envp[i] != 0 {
                let p = core.bitcast<*u8>(envp[i]);
                let entry = core.strFromBytes(p, core.strlen(p));
                let eq = entry.find("=");
                if eq != null {
                    ref s[0].keys.push(entry.sub(0, eq));
                    ref s[0].vals.push(entry.sub(eq + 1, entry.len()));
                }
                i += 1;
            }
        }
    }
    core.atomicStore(ready, 2);
    s
}

fn osmOsInfo(int label, int length) : int { (label << 16) | (length & 4095) }

fn osmOsCall(int slot, int label, int w0, int nWords, ref [8]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_OS_SYS_CALL);
    r[1] = u64.wrap(slot);
    r[2] = u64.wrap(osmOsInfo(label, nWords));
    r[3] = u64.wrap(w0);
    osmOsSyscall(mem.addr(r[0]));
    let st = core.bitcast<int>(r[0]);
    for i in 0..8 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    if st != 0 { return -38; }
    outMr[0]
}

fn sysPid() : int unsafe {
    var [8]int mr = [0; 8];
    let r = osmOsCall(OSM_OS_SLOT_PROC, OSM_PROC_GETPID, 0, 0, ref mr);
    r < 0 ? 1 : r
}

fn sysHostname() : str { "osmx" }

fn sysEnv(view str name) : str? unsafe {
    let s = osmEnvStore();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] == name { return s[0].vals[i]; }
    }
    null
}

fn sysSetEnv(view str name, view str value) : bool unsafe {
    let s = osmEnvStore();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] == name {
            s[0].vals[i] = "{value}";
            return true;
        }
    }
    ref s[0].keys.push("{name}");
    ref s[0].vals.push("{value}");
    true
}

fn sysUnsetEnv(view str name) : bool unsafe {
    let s = osmEnvStore();
    var nk = List<str>();
    var nv = List<str>();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] != name {
            ref nk.push(s[0].keys[i]);
            ref nv.push(s[0].vals[i]);
        }
    }
    s[0].keys = nk;
    s[0].vals = nv;
    true
}

fn sysEnvVars() : List<(str, str)> unsafe {
    let s = osmEnvStore();
    var out = List<(str, str)>();
    for i in 0..s[0].keys.len() {
        ref out.push((s[0].keys[i], s[0].vals[i]));
    }
    out
}

fn sysCurrentDir() : str ! fs.IoError unsafe {
    var [8]int mr = [0; 8];
    let n = osmOsCall(OSM_OS_SLOT_VFS, OSM_VFS_GETCWD, 0, 0, ref mr);
    if n < 0 { return fs.IoError.Other("getcwd: error {-n}"); }
    let k = n > OSM_OS_BYTES_MAX ? OSM_OS_BYTES_MAX : n;
    core.strFromBytes(core.bitcast<*u8>(osmDynIpcBuf_OSM_OS_IPCBUF_ADDR() + OSM_OS_BYTES_AT), k)
}

fn sysSetCurrentDir(view str path) : void ! fs.IoError unsafe {
    if path.len() > OSM_OS_BYTES_MAX {
        return fs.IoError.Other("{path}: name too long");
    }
    let n = path.len();
    let words = (n + 7) / 8;
    let dst = core.bitcast<*u8>(osmDynIpcBuf_OSM_OS_IPCBUF_ADDR() + OSM_OS_BYTES_AT);
    if n > 0 { core.memcpy(dst, path.cstr(), n); }
    var i = n;
    while i < words * 8 {
        dst[i] = u8(0);
        i += 1;
    }
    var [8]int mr = [0; 8];
    let r = osmOsCall(OSM_OS_SLOT_VFS, OSM_VFS_CHDIR, 0, 8 + words, ref mr);
    if r < 0 {
        let e = -r;
        if e == 2 { return fs.IoError.NotFound("{path}"); }
        if e == 1 || e == 13 { return fs.IoError.PermissionDenied("{path}"); }
        return fs.IoError.Other("{path}: chdir failed ({e})");
    }
}

fn sysExePath() : str ! fs.IoError {
    let a = args();
    if a.len() == 0 || a[0] == "" { return fs.IoError.NotFound("argv[0]"); }
    let p = a[0];
    if p.startsWith("/") { return p; }
    if p.contains("/") {
        let cwd = sysCurrentDir()?;
        return cwd == "/" ? "/{p}" : "{cwd}/{p}";
    }
    let pathEnv = sysEnv("PATH") ?? "/bin";
    for dir in pathEnv.split(":") {
        if dir == "" { continue; }
        let cand = dir.endsWith("/") ? "{dir}{p}" : "{dir}/{p}";
        if fs.exists(cand) { return cand; }
    }
    p
}

fn sysMemStats() : MemStats unsafe {
    var [8]int mr = [0; 8];
    let r = osmOsCall(OSM_OS_SLOT_PROC, OSM_PROC_MEMINFO, 0, 0, ref mr);
    if r < 0 { return MemStats { resident: 0, peakResident: 0, cHeapInUse: 0, cHeapMapped: 0 }; }
    let used = mr[1] - mr[2];
    MemStats { resident: used > 0 ? used : 0, peakResident: used > 0 ? used : 0, cHeapInUse: 0, cHeapMapped: 0 }
}
