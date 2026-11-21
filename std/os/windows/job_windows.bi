// Job objects (kernel32): a group of processes that end together. A server
// that starts helpers puts them in a job with killOnClose, so they cannot
// outlive it even when it crashes: the job closes with the last handle.

@link("kernel32") extern c fn CreateJobObjectW(*u8 attrs, *u16 name) : int;
@link("kernel32") extern c fn AssignProcessToJobObject(int job, int process) : i32;
@link("kernel32") extern c fn SetInformationJobObject(int job, i32 class, *u8 info, u32 size) : i32;
@link("kernel32") extern c fn QueryInformationJobObject(int job, i32 class, *u8 info, u32 size, *u32 got) : i32;
@link("kernel32") extern c fn TerminateJobObject(int job, u32 code) : i32;

// JOBOBJECTINFOCLASS values
const JOB_BASIC_ACCOUNTING = 1;
const JOB_EXTENDED_LIMIT = 9;
// JOBOBJECT_BASIC_LIMIT_INFORMATION.LimitFlags
const JOB_OBJECT_LIMIT_ACTIVE_PROCESS = 8;
const JOB_OBJECT_LIMIT_PROCESS_MEMORY = 256;
const JOB_OBJECT_LIMIT_JOB_MEMORY = 512;
const JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION = 1024;
const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 8192;

// JobLimits are the limits setLimits applies; 0 leaves one unset.
struct JobLimits {
    bool killOnClose        = false;  // end every process when the job's last handle closes
    bool dieOnException     = false;  // no error dialog: a crash just ends the process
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

    // terminate ends every process in the job with an exit code.
    fn terminate(view self, int code = 1) : void ! WinError unsafe {
        if TerminateJobObject(self.h, u32.wrap(code)) == 0 { return lastError("TerminateJobObject"); }
    }

    fn close(view self) unsafe {
        if !noHandle(self.h) { closeHandle(self.h); }
    }
}
