// rt_run: the language's own tests (a port of tests/bismuth_test.go):
//
//   tests/run/*.bi     programs whose output must match the .out file
//                      (name_windows.bi and the like run on that OS only;
//                      name.<os>.out replaces name.out on that OS)
//   tests/errors/*.bi  programs that must fail with the "// error:" text
//                      (bic check, or bic shader with "// run: bic shader")
//
// Programs run natively, or with BIC_INTERP=1 through the IR interpreter
// (then only the interpOnly list: the others need threads, files or
// sockets), or with BIC_WEB=1 as WebAssembly under node (all but what
// webSkip names; name.web.out replaces name.out there), or with
// BIC_ESP=riscv32|xtensa on QEMU's machine for that CPU of the ESP32s (all
// but what espSkip names; name.riscv32.out, name.xtensa.out or name.esp.out replaces
// name.out there, and name_esp.bi runs only there).

import rt;

fn interpOnly(view str name) : bool {
    for n in ["basics.bi", "features.bi", "voidresults.bi",
        "collections_set.bi", "collections_seq.bi", "collections_sorted.bi",
        "collections_drops.bi", "linq_ops.bi", "linq_sources.bi", "temps.bi",
        "fmtfill.bi", "refcall_try.bi", "result_nullable.bi", "core_fields.bi", "partial_typeargs.bi", "structlit_heads.bi", "narrowing.bi", "narrowpaths.bi",
        "nullable_result.bi", "safe_method_prop.bi", "drop_zero_values.bi", "simd_u32x4.bi", "simd_u32x8.bi", "simd_u64.bi", "simd_int.bi", "simd_shuffle.bi", "int_bits.bi", "f32_math.bi",
        "float_trunc.bi", "stable_sort.bi", "list_drain.bi", "shared_as_view.bi", "shared_ptr_eq.bi", "include_str.bi"] {
        if n == name { return true; }
    }
    false
}

// webSkip is why a program can't run on the web, or null: the page has no
// sockets, processes, scheduler threads, C libraries or signals, and its memory
// grows but is never given back.
fn webSkip(view str name) : str? {
    let n = rt.trimSuffix(name, ".bi");
    for p in ["http_", "http3_", "net_", "quic_", "ssh_", "tls_", "ws_"] {
        if n.startsWith(p) { return "needs sockets"; }
    }
    for x in ["netio", "desktop_updater", "reg_stdlib_core", "reg_stdlib_formats", "stream_utils", "task_cancel_servers"] {
        if n == x { return "needs sockets"; }
    }
    for x in ["io_stdin", "process_close_stdout", "process_options", "process_run", "wiki_process"] {
        if n == x { return "needs processes"; }
    }
    for x in ["set_workers", "sched_busy_yield", "sched_quiet_handoff"] {
        if n == x { return "needs several scheduler threads (the web's scheduler has one)"; }
    }
    for x in ["cfnptr", "cfnptr_variadic", "sqlite_basics", "sqlite_tx", "wiki_sqlite"] {
        if n == x { return "needs C code"; }
    }
    for x in ["heap_bismuth_huge", "heap_reclaim", "heap_counters", "os_mem_stats"] {
        if n == x { return "gives memory back (WebAssembly memory only grows)"; }
    }
    match n {
        "gamepad_pads" => "needs inotify",
        "panic_trap" | "unwrap_place" => "recovers a panic (no longjmp on the web)",
        "fiber_stack_trim" => "grows a task's stack past the web's 256 KiB",
        "os_exe_path" => "the executable is node",
        _ => null,
    }
}

// espSkip is why a program can't run on an ESP32, or null: a program of its
// own there has no operating system, C library, network or threads, and a
// few hundred kilobytes of memory. What needs a file or a module of an
// operating system says so itself (runProgram).
fn espSkip(view str name, bool xtensa) : str? {
    let n = rt.trimSuffix(name, ".bi");
    for p in ["http_", "http3_", "net_", "quic_", "ssh_channel", "ssh_connection", "ssh_session", "tls_loop", "ws_"] {
        if n.startsWith(p) { return "needs sockets"; }
    }
    for x in ["netio", "reg_stdlib_core", "reg_stdlib_formats", "ssh_loopback", "ssh_sftp", "stream_utils", "task_cancel_servers"] {
        if n == x { return "needs sockets"; }
    }
    for x in ["toml_values", "yaml_suite"] {
        if n == x { return "reads files"; }
    }
    for x in ["set_workers", "sched_busy_yield", "sched_quiet_handoff", "thread_stack", "thread_sync"] {
        if n == x { return "needs several threads"; }
    }
    for x in ["cinterop", "slp_if_join_phis"] {
        if n == x { return "needs a C library"; }
    }
    for x in ["heap_bismuth", "heap_bismuth_huge", "heap_counters", "heap_reclaim", "fiber_stack_trim", "stack_alloc", "web_heap_reuse"] {
        if n == x { return "needs megabytes of memory"; }
    }
    // QEMU's Xtensa core has no multiply-high instruction, which a trap
    // does for it
    if xtensa {
        for x in ["crypto_25519", "crypto_keys", "crypto_p256", "crypto_p384", "crypto_rsa", "deflate_roundtrip", "json_big", "map_churn", "rand_dist", "ssh_keys", "tls_rfc8448", "x509_verify"] {
            if n == x { return "takes minutes in QEMU"; }
        }
    }
    match n {
        "float_parse" => "strtod reads no hexadecimal floats here",
        "json_float_shortest" => "takes minutes in QEMU",
        "os_exe_path" => "the program is no file",
        "os_mem_stats" => "the system keeps no count of a program's memory",
        "os_target" => "a list of operating systems",
        "time_civil" | "time_zones" => "no clock with the date, and no time zones",
        _ => null,
    }
}

fn testRun(ref rt.Ctx c, ref rt.T t) {
    for f in rt.glob("{c.tests}/run", ".bi") {
        let name = rt.base(f);
        let maybe = rt.sub(ref c, t, name);
        if maybe == null { continue; }
        var s = maybe;
        runProgram(ref c, ref s, f);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn runProgram(ref rt.Ctx c, ref rt.T t, str f) {
    // name.<os>.out, where the output differs on this OS
    let target = c.web ? "web" : c.esp != "" ? "esp" : c.goos;
    let want = rt.readText("{rt.trimSuffix(f, ".bi")}.{c.esp}.out") ?? rt.readText("{rt.trimSuffix(f, ".bi")}.{target}.out") ?? rt.readText("{rt.trimSuffix(f, ".bi")}.out");
    if want == null {
        ref t.skip("no .out file");
        return;
    }
    let o = rt.programOS(f);
    if o != "" && o != target {
        ref t.skip("runs on {o} only");
        return;
    }
    var argv = List<str>();
    ref argv.push(c.bic);
    ref argv.push("run");
    if c.interp {
        if !interpOnly(rt.base(f)) {
            ref t.skip("needs native code (threads, files or sockets)");
            return;
        }
        ref argv.push("--interp");
    }
    if c.web {
        let why = webSkip(rt.base(f));
        if why != null {
            ref t.skip(why);
            return;
        }
        ref argv.push("--target");
        ref argv.push("web");
    }
    if c.esp != "" {
        let why = espSkip(rt.base(f), c.esp == "xtensa");
        if why != null {
            ref t.skip(why);
            return;
        }
        ref argv.push("--target");
        ref argv.push(c.esp == "xtensa" ? "qemuxtensa" : "qemurv32");
    }
    ref argv.push("--no-lint");
    ref argv.push(rt.base(f));
    var cm = rt.cmd(argv);
    cm.dir = rt.dirOf(f);
    let r = rt.combined(cm);
    if c.web && !r.ok() && r.out.contains("needs JavaScript Promise Integration") {
        ref t.skip("tasks need a node with JavaScript Promise Integration (Node 24 or later; $BIC_NODE names it)");
        return;
    }
    if c.esp != "" && r.out.contains("an ESP32 has no file system") {
        ref t.skip("needs files");
        return;
    }
    if c.esp != "" && !r.ok() && r.out.contains(" an operating system: no part of std for ") {
        ref t.skip("needs an operating system");
        return;
    }
    if !r.ok() {
        ref t.fatal("{r.status()}\n{r.out}");
        return;
    }
    if r.out != want {
        ref t.errorf("output mismatch\n--- got\n{r.out}--- want\n{want}");
    }
}

fn testErrors(ref rt.Ctx c, ref rt.T t) {
    for f in rt.glob("{c.tests}/errors", ".bi") {
        let maybe = rt.sub(ref c, t, rt.base(f));
        if maybe == null { continue; }
        var s = maybe;
        checkError(ref c, ref s, f);
        rt.endSub(ref c, ref t, ref s);
    }
}

fn checkError(ref rt.Ctx c, ref rt.T t, str f) {
    let src = rt.readText(f) ?? "";
    var wants = List<str>();
    for line in src.split("\n") {
        let i = line.find("// error:");
        if i != null { ref wants.push(line.sub(i + 9, line.len()).trim()); }
    }
    // a file with a "// run: bic shader" line is compiled by bic shader
    let List<str> argv = src.contains("// run: bic shader")
        ? [c.bic, "shader", "--no-lint", "-o", rt.tempDir(ref c), f]
        : [c.bic, "check", "--no-lint", f];
    let r = rt.combined(rt.cmd(argv));
    if !r.started {
        ref t.fatal(r.err);
        return;
    }
    if r.code == 0 {
        ref t.fatal("expected a compile error, got success");
        return;
    }
    for w in wants {
        if !r.out.contains(w) { ref t.errorf("missing error {rt.quote(w)} in:\n{r.out}"); }
    }
}
