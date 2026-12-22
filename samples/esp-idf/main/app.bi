import std.esp;
import std.esp.gpio;
import std.net.http;

const LED = 4;

// in wifi.c; it blocks, so no other task runs until it returns
@cname("wifi_start") extern c fn wifiStart(i32 limitMs) : bool;

async fn blink() {
    let led = gpio.output(LED);
    loop {
        led.toggle();
        sleep(500.ms);
    }
}

// ESP-IDF calls app_main on its main task. The Bismuth program lives on
// that one task: its own tasks (spawn, async) share it.
@cname("app_main") export c fn appMain() {
    print("Bismuth on an {esp.chip()}, {esp.heap().total - esp.heap().used} bytes free");
    // TLS needs more than a task's usual 6 KB of stack
    esp.setTaskStack(32.kb);
    let online = wifiStart(20000);
    let light = spawn blink();
    if !online {
        print("no network: set one with idf.py menuconfig, under Bismuth app");
        light.wait();
        return;
    }
    loop {
        match await http.get("http://example.com/") {
            Ok(r) => print("{r.status}, {r.body.len()} bytes"),
            Err(e) => print("{e}"),
        }
        sleep(10.s);
    }
}
