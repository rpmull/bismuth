// The runtime of a library in an ESP-IDF project: its C library's memory,
// files and console, its timer, and one FreeRTOS task, the one that calls
// the library's functions, for the scheduler.

extern c fn memchr(*u8 s, i32 c, int n) : *u8;
extern c fn write(i32 fd, *u8 buf, int n) : int;
extern c fn read(i32 fd, *u8 buf, int n) : int;
extern c fn strerror(i32 e) : *u8;
@cname("__errno") extern c fn idfErrno() : *i32;
@cname("esp_timer_get_time") extern c fn idfTime() : i64;
@cname("esp_random") extern c fn espRandom() : u32;
@cname("esp_get_free_heap_size") extern c fn idfHeapFree() : u32;
@cname("esp_get_minimum_free_heap_size") extern c fn idfHeapLow() : u32;
@cname("heap_caps_get_total_size") extern c fn idfHeapTotal(u32 caps) : u32;
@cname("heap_caps_get_largest_free_block") extern c fn idfHeapLargest(u32 caps) : u32;
@cname("ulTaskGenericNotifyTake") extern c fn idfTake(u32 index, i32 clear, u32 ticks) : u32;
@cname("vTaskGenericNotifyGiveFromISR") extern c fn idfGive(*u8 task, u32 index, *i32 woken);
@cname("xTaskGetCurrentTaskHandle") extern c fn idfTask() : *u8;
@cname("vTaskDelay") extern c fn idfDelay(u32 ticks);
@cname("xPortGetTickRateHz") extern c fn idfHz() : u32;
@cname("esp_restart") extern c fn espRestart() : never;
@cname("__bi_cycles") extern c fn espCycles() : u32;
@cname("__bi_cas32") extern c fn espCasRaw(*u32 p, u32 want, u32 v) : u32;

// every line is written at once
fn isatty(i32 fd) : i32 { 1 }

fn errnoPtr() : *i32 unsafe { idfErrno() }

fn sysInit() unsafe {
    let st = rtState();
    st[0] = 0;
    st[1] = 0;
}

// espEnter and espLeave keep interrupts off for a few instructions, and on
// a chip with two processors the other one out.
fn espEnter() : u32 unsafe {
    let s = espIrqSave();
    if ESP_CORES > 1 {
        let l = mem.cast<u32>(core.static<int>("rt.esplock"));
        while espCasRaw(l, 0, 1) == 0 {}
    }
    s
}

fn espLeave(u32 s) unsafe {
    if ESP_CORES > 1 { core.atomicStore(mem.cast<u32>(core.static<int>("rt.esplock")), u32(0)); }
    espIrqRestore(s);
}

fn nowNanos() : int unsafe { int(idfTime()) * 1000 }

// espDoze gives the processor to other tasks for up to ns (-1: until an
// interrupt's handler wakes this one, espWakeIsr).
fn espDoze(int ns) unsafe {
    let c = espCells();
    c[7] = core.bitcast<int>(idfTask());
    let hz = int(idfHz());
    if ns < 0 {
        // now and then it looks for itself, in case a wake went astray
        idfTake(0, 1, u32.wrap(max(hz, 1)));
        return;
    }
    let ticks = ns / (1000000000 / hz);
    // less than a tick: the clock's own wait
    if ticks > 0 { idfTake(0, 1, u32.wrap(ticks)); }
}

// espWakeIsr is pollWake for an interrupt's handler.
fn espWakeIsr() unsafe {
    pollWake();
    let t = espCells()[7];
    if t != 0 { idfGive(core.bitcast<*u8>(t), 0, mem.null<i32>()); }
}

// what std.esp and std.os tell about the heap: bytes in all, in use, the
// most that ever were, and the largest block there is
fn espHeapInfo() : (int, int, int, int) unsafe {
    // MALLOC_CAP_8BIT
    let total = int(idfHeapTotal(4));
    (total, total - int(idfHeapFree()), total - int(idfHeapLow()), int(idfHeapLargest(4)))
}
