// Job objects (kernel32): a group of processes that end together. A server
// that starts helpers puts them in a job with killOnClose, so they cannot
// outlive it even when it crashes: the job closes with the last handle.

@link("kernel32") extern c fn CreateJobObjectW(*u8 attrs, *u16 name) : int;
@link("kernel32") extern c fn AssignProcessToJobObject(int job, int process) : i32;
@link("kernel32") extern c fn SetInformationJobObject(int job, i32 class, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn QueryInformationJobObject(int job, i32 class, *u8 info, u32 size, *u32 got) : i32;
@link("kernel32") extern c fn TerminateJobObject(int job, u32 code) : i32;
@link("kernel32") extern c fn IsProcessInJob(int process, int job, *i32 result) : i32;

// JOBOBJECTINFOCLASS values
const JOB_BASIC_ACCOUNTING = 1;
const JOB_BASIC_PROCESS_ID_LIST = 3;
const JOB_EXTENDED_LIMIT = 9;
// JOBOBJECT_BASIC_LIMIT_INFORMATION.LimitFlags
const JOB_OBJECT_LIMIT_ACTIVE_PROCESS = 8;
const JOB_OBJECT_LIMIT_PROCESS_MEMORY = 256;
const JOB_OBJECT_LIMIT_JOB_MEMORY = 512;
const JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION = 1024;
const JOB_OBJECT_LIMIT_BREAKAWAY_OK = 2048;
const JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK = 4096;
const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 8192;

// JobLimits are the limits setLimits applies; 0 leaves one unset.
struct JobLimits {
    bool killOnClose        = false;  // end every process when the job's last handle closes
    bool dieOnException     = false;  // no error dialog: a crash just ends the process
    bool breakawayOk        = false;  // a child started with CREATE_BREAKAWAY_FROM_JOB may leave the job
    bool silentBreakawayOk  = false;  // every child starts outside the job
    int  activeProcesses    = 0;      // at most this many processes at once
    int  processMemory      = 0;      // bytes of committed memory per process
    int  jobMemory          = 0;      // bytes of committed memory for the whole job
}

// Job is a job object. Close it with close(): with killOnClose that ends
// its processes.
struct Job {
    priv int h;
}

// createJob creates an unnamed job object, or a named one other processes
// can open.
fn createJob(str name = "") : Job ! WinError unsafe {
    let w = wide(name);
    let h = CreateJobObjectW(mem.null<u8>(), name.isEmpty() ? mem.null<u16>() : w.asSlice().data());
    if h == 0 { return lastError("CreateJobObjectW"); }
    Job { h: h }
}

impl Job {
    fn handle(view self) : int { self.h }

    // assign puts an open process in the job (it needs PROCESS_SET_QUOTA
    // and PROCESS_TERMINATE, as openProcess's defaults plus
    // PROCESS_SET_QUOTA give).
    fn assign(view self, view Process p) : void ! WinError unsafe {
        if AssignProcessToJobObject(self.h, p.handle()) == 0 { return lastError("AssignProcessToJobObject {p.pid()}"); }
    }

    // assignPid puts process pid in the job.
    fn assignPid(view self, int pid) : void ! WinError {
        let p = openProcess(pid, PROCESS_SET_QUOTA | PROCESS_TERMINATE)?;
        let r = self.assign(p);
        p.close();
        r
    }

    // setLimits sets the job's limits (JOBOBJECT_EXTENDED_LIMIT_INFORMATION).
    fn setLimits(view self, JobLimits l) : void ! WinError unsafe {
        // 144 bytes: BasicLimitInformation (LimitFlags at 16,
        // ActiveProcessLimit at 40), IoInfo (48 bytes at 64),
        // ProcessMemoryLimit (112), JobMemoryLimit (120), the peaks
        var [18]u64 raw;
        let p = mem.cast<u8>(mem.addr(raw));
        memset(p, 0, 144);
        var flags = 0;
        if l.killOnClose { flags = flags | JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE; }
        if l.dieOnException { flags = flags | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION; }
        if l.breakawayOk { flags = flags | JOB_OBJECT_LIMIT_BREAKAWAY_OK; }
        if l.silentBreakawayOk { flags = flags | JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK; }
        if l.activeProcesses > 0 {
            flags = flags | JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
            mem.cast<u32>(mem.offset(p, 40))[0] = u32.wrap(l.activeProcesses);
        }
        if l.processMemory > 0 {
            flags = flags | JOB_OBJECT_LIMIT_PROCESS_MEMORY;
            raw[14] = u64(l.processMemory);
        }
        if l.jobMemory > 0 {
            flags = flags | JOB_OBJECT_LIMIT_JOB_MEMORY;
            raw[15] = u64(l.jobMemory);
        }
        mem.cast<u32>(mem.offset(p, 16))[0] = u32.wrap(flags);
        if SetInformationJobObject(self.h, JOB_EXTENDED_LIMIT, p, 144) == 0 { return lastError("SetInformationJobObject"); }
    }

    // setKillOnClose is setLimits({ killOnClose: true }).
    fn setKillOnClose(view self) : void ! WinError { self.setLimits(JobLimits { killOnClose: true }) }

    // activeProcesses counts the job's processes that are running.
    fn activeProcesses(view self) : int ! WinError unsafe {
        // JOBOBJECT_BASIC_ACCOUNTING_INFORMATION: four times, then
        // TotalPageFaultCount, TotalProcesses, ActiveProcesses (at 40), ...
        var [6]u64 raw;
        let p = mem.cast<u8>(mem.addr(raw));
        if QueryInformationJobObject(self.h, JOB_BASIC_ACCOUNTING, p, 48, mem.null<u32>()) == 0 { return lastError("QueryInformationJobObject"); }
        int(mem.cast<u32>(mem.offset(p, 40))[0])
    }

    // processIds lists the ids of the processes in the job
    // (JobObjectBasicProcessIdList).
    fn processIds(view self) : List<int> ! WinError unsafe {
        // JOBOBJECT_BASIC_PROCESS_ID_LIST: NumberOfAssignedProcesses,
        // NumberOfProcessIdsInList, then ULONG_PTR ids from offset 8
        var cap = 64;
        loop {
            let size = 8 + cap * 8;
            let p = mem.allocZeroed<u8>(size);
            if QueryInformationJobObject(self.h, JOB_BASIC_PROCESS_ID_LIST, p, u32.wrap(size), mem.null<u32>()) == 0 {
                let e = lastError("QueryInformationJobObject");
                let assigned = int(mem.cast<u32>(p)[0]);
                mem.free(p);
                if e.code == ERROR_MORE_DATA && assigned > cap {
                    cap = assigned + 16;
                    continue;
                }
                return e;
            }
            let n = int(mem.cast<u32>(mem.offset(p, 4))[0]);
            var List<int> out = [];
            for i in 0..n { ref out.push(int(mem.cast<u64>(mem.offset(p, 8 + i * 8))[0])); }
            mem.free(p);
            return out;
        }
    }

    // contains reports whether an open process (PROCESS_QUERY_LIMITED_INFORMATION)
    // is in this job.
    fn contains(view self, view Process p) : bool ! WinError unsafe {
        var i32 r = 0;
        if IsProcessInJob(p.handle(), self.h, mem.addr(r)) == 0 { return lastError("IsProcessInJob {p.pid()}"); }
        r != 0
    }

    // terminate ends every process in the job with an exit code.
    fn terminate(view self, int code = 1) : void ! WinError unsafe {
        if TerminateJobObject(self.h, u32.wrap(code)) == 0 { return lastError("TerminateJobObject"); }
    }

    fn close(view self) unsafe {
        if !noHandle(self.h) { closeHandle(self.h); }
    }
}

// inAnyJob reports whether an open process is in a job, any job: one that
// is may only start children outside it with CREATE_BREAKAWAY_FROM_JOB,
// and only if the job has breakawayOk.
fn inAnyJob(view Process p) : bool ! WinError unsafe {
    var i32 r = 0;
    if IsProcessInJob(p.handle(), 0, mem.addr(r)) == 0 { return lastError("IsProcessInJob {p.pid()}"); }
    r != 0
}
