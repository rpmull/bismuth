// std.esp.watchdog: a clock that restarts the chip when the program stops
// winding it, so that a program that hangs doesn't hang for ever. In an
// ESP-IDF project it is the project's task watchdog.
//
//     watchdog.start(5.s);
//     loop { work(); watchdog.feed(); }

@cname("esp_task_wdt_reconfigure") extern c fn idfSet(*u32 config) : i32;
@cname("esp_task_wdt_init") extern c fn idfInit(*u32 config) : i32;
@cname("esp_task_wdt_add") extern c fn idfAdd(*u8 task) : i32;
@cname("esp_task_wdt_delete") extern c fn idfDelete(*u8 task) : i32;
@cname("esp_task_wdt_reset") extern c fn idfReset() : i32;

// start has the chip restart unless feed is called at least every limit.
fn start(Duration limit) unsafe {
    // esp_task_wdt_config_t: milliseconds, no idle tasks watched, panic
    var [3]u32 c;
    c[0] = u32.wrap(max(limit.nanos / 1000000, 1));
    c[2] = 1;
    if idfInit(mem.addr(c[0])) != 0 { idfSet(mem.addr(c[0])); }
    idfAdd(mem.null<u8>());
}

// feed winds it up again.
fn feed() { idfReset(); }

fn stop() unsafe { idfDelete(mem.null<u8>()); }
