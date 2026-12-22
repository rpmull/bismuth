// mesp.image: the program as the file esptool writes to the flash (the
// ESP-IDF's application image format, esp_app_format.h): a header, the
// segments, a checksum and the SHA-256 of all of it.

import std.crypto;
import mesp.asm32;
import mesp.chip;

struct Seg {
    int addr;
    List<u8> data;
    bool flash;
}

const PAGE = 0x10000;

fn text(ref List<u8> o, view str s, int n) {
    for i in 0..n { ref o.push(if i < s.len() && i < n - 1 { s.byteAt(i) } else { u8(0) }); }
}

// appDesc is the esp_app_desc_t the bootloader looks for at the start of
// the first segment.
fn appDesc(view str name, view str version) : List<u8> {
    var o = List<u8>();
    asm32.put(ref o, 0xABCD5432, 4);
    asm32.put(ref o, 0, 12);
    text(ref o, version, 32);
    text(ref o, name, 32);
    // no build time: the same program gives the same bytes
    text(ref o, "", 32);
    text(ref o, "bismuth", 32);
    text(ref o, "", 32);
    // any revision of the chip's eFuse block; flash pages of 2^16 bytes
    asm32.put(ref o, 0, 2);
    asm32.put(ref o, 0xFFFF, 2);
    asm32.put(ref o, 16, 4);
    while o.len() < 256 { ref o.push(u8(0)); }
    o
}

fn putSeg(ref List<u8> o, int addr, view List<u8> data, int from, int to, ref int sum) {
    asm32.put(ref o, addr, 4);
    asm32.put(ref o, to - from, 4);
    for i in from..to {
        ref o.push(data[i]);
        sum = sum ^ int(data[i]);
    }
}

// build is the image of the segments: those in flash at offsets that are
// their addresses modulo a page, with the others, or padding, between.
fn build(view chip.Chip c, int entry, view List<Seg> segs) : List<u8> {
    var o = List<u8>();
    for b in [0xE9, 0, 2, 0x20] { ref o.push(u8(b)); }   // DIO, 40 MHz, 4 MB: esptool changes them
    asm32.put(ref o, entry, 4);
    for b in [0xEE, 0, 0, 0] { ref o.push(u8(b)); }
    asm32.put(ref o, c.id, 2);
    asm32.put(ref o, 0, 3);
    asm32.put(ref o, 0xFFFF, 2);
    asm32.put(ref o, 0, 4);
    ref o.push(u8(1));
    var n = 0;
    var sum = 0xEF;
    // the segments in memory, cut to fill the space before one in flash
    var ram = List<int>();
    for i, s in segs {
        if !s.flash && s.data.len() > 0 { ref ram.push(i); }
    }
    var at = 0;
    var done = 0;
    var zeros = List<u8>.withCapacity(PAGE);
    for i in 0..PAGE { ref zeros.push(u8(0)); }
    for s in segs {
        if !s.flash { continue; }
        loop {
            let gap = (s.addr - (o.len() + 8)) & (PAGE - 1);
            if gap == 0 { break; }
            // the space a segment header and its data can take
            let room = if gap < 8 { gap + PAGE - 8 } else { gap - 8 };
            if at < ram.len() && room > 0 {
                let r = ram[at];
                let k = min(room, segs[r].data.len() - done);
                putSeg(ref o, segs[r].addr + done, segs[r].data, done, done + k, ref sum);
                done += k;
                if done == segs[r].data.len() {
                    at += 1;
                    done = 0;
                }
            } else {
                putSeg(ref o, 0, zeros, 0, room, ref sum);
            }
            n += 1;
        }
        putSeg(ref o, s.addr, s.data, 0, s.data.len(), ref sum);
        n += 1;
    }
    while at < ram.len() {
        let r = ram[at];
        putSeg(ref o, segs[r].addr + done, segs[r].data, done, segs[r].data.len(), ref sum);
        n += 1;
        at += 1;
        done = 0;
    }
    while o.len() % 16 != 15 { ref o.push(u8(0)); }
    ref o.push(u8(sum));
    o[1] = u8(n);
    let h = crypto.sha256(o);
    for b in h { ref o.push(b); }
    o
}
