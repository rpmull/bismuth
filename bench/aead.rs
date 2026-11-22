// ChaCha20-Poly1305 (RFC 8439) on 1400-byte packets, as a WireGuard
// device seals and opens them: 200000 packets, each sealed in place with
// a counter nonce and no associated data, then opened in place. Prints a
// checksum of the tags; with an argument, also the rate. std only: one
// ChaCha20 block at a time and Poly1305 in 64-bit limbs (u128).
use std::convert::TryInto;
use std::time::Instant;

fn le32(p: &[u8]) -> u32 { u32::from_le_bytes([p[0], p[1], p[2], p[3]]) }
fn le64(p: &[u8]) -> u64 { u64::from_le_bytes(p[0..8].try_into().unwrap()) }

fn qr(x: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize) {
    x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(16);
    x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(12);
    x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(8);
    x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(7);
}

fn chacha_block(st: &[u32; 16], out: &mut [u8; 64]) {
    let mut x = *st;
    for _ in 0..10 {
        qr(&mut x, 0, 4, 8, 12); qr(&mut x, 1, 5, 9, 13); qr(&mut x, 2, 6, 10, 14); qr(&mut x, 3, 7, 11, 15);
        qr(&mut x, 0, 5, 10, 15); qr(&mut x, 1, 6, 11, 12); qr(&mut x, 2, 7, 8, 13); qr(&mut x, 3, 4, 9, 14);
    }
    for i in 0..16 { out[4 * i..4 * i + 4].copy_from_slice(&x[i].wrapping_add(st[i]).to_le_bytes()); }
}

fn chacha_xor(st: &mut [u32; 16], mut ctr: u32, p: &mut [u8]) {
    let mut ks = [0u8; 64];
    for chunk in p.chunks_mut(64) {
        st[12] = ctr;
        ctr = ctr.wrapping_add(1);
        chacha_block(st, &mut ks);
        for (b, k) in chunk.iter_mut().zip(ks.iter()) { *b ^= k; }
    }
}

struct Poly { r0: u64, r1: u64, h0: u64, h1: u64, h2: u64, s0: u64, s1: u64 }

impl Poly {
    fn new(k: &[u8]) -> Poly {
        Poly { r0: le64(k) & 0x0ffffffc0fffffff, r1: le64(&k[8..]) & 0x0ffffffc0ffffffc, h0: 0, h1: 0, h2: 0, s0: le64(&k[16..]), s1: le64(&k[24..]) }
    }

    fn blocks(&mut self, p: &[u8], hibit: u64) {
        let (r0, r1) = (self.r0, self.r1);
        let s1 = r1 + (r1 >> 2);
        let (mut h0, mut h1, mut h2) = (self.h0, self.h1, self.h2);
        for b in p.chunks_exact(16) {
            let d0 = h0 as u128 + le64(b) as u128;
            h0 = d0 as u64;
            let d1 = h1 as u128 + (d0 >> 64) + le64(&b[8..]) as u128;
            h1 = d1 as u64;
            h2 = h2.wrapping_add((d1 >> 64) as u64 + hibit);
            let d0 = h0 as u128 * r0 as u128 + h1 as u128 * s1 as u128;
            let mut d1 = h0 as u128 * r1 as u128 + h1 as u128 * r0 as u128 + (h2 * s1) as u128;
            h2 = h2 * r0;
            h0 = d0 as u64;
            d1 += d0 >> 64;
            h1 = d1 as u64;
            h2 += (d1 >> 64) as u64;
            let mut c = (h2 >> 2) + (h2 & !3);
            h2 &= 3;
            h0 = h0.wrapping_add(c);
            c = (h0 < c) as u64;
            h1 = h1.wrapping_add(c);
            h2 += (h1 < c) as u64;
        }
        self.h0 = h0; self.h1 = h1; self.h2 = h2;
    }

    fn padded(&mut self, p: &[u8]) {
        let whole = p.len() & !15;
        self.blocks(&p[..whole], 1);
        if whole < p.len() {
            let mut b = [0u8; 16];
            b[..p.len() - whole].copy_from_slice(&p[whole..]);
            self.blocks(&b, 1);
        }
    }

    fn finish(&self) -> [u8; 16] {
        let t = self.h0 as u128 + 5;
        let g0 = t as u64;
        let t = self.h1 as u128 + (t >> 64);
        let g1 = t as u64;
        let mask = 0u64.wrapping_sub((self.h2 + (t >> 64) as u64) >> 2);
        let h0 = (self.h0 & !mask) | (g0 & mask);
        let h1 = (self.h1 & !mask) | (g1 & mask);
        let t = h0 as u128 + self.s0 as u128;
        let h1 = h1.wrapping_add(self.s1).wrapping_add((t >> 64) as u64);
        let mut tag = [0u8; 16];
        tag[..8].copy_from_slice(&(t as u64).to_le_bytes());
        tag[8..].copy_from_slice(&h1.to_le_bytes());
        tag
    }
}

fn init(key: &[u8; 32], nonce: &[u8; 12]) -> [u32; 16] {
    let mut st = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    for i in 0..8 { st[4 + i] = le32(&key[4 * i..]); }
    for i in 0..3 { st[13 + i] = le32(&nonce[4 * i..]); }
    st
}

fn tag(st: &mut [u32; 16], ct: &[u8]) -> [u8; 16] {
    let mut otk = [0u8; 64];
    chacha_xor(st, 0, &mut otk);
    let mut m = Poly::new(&otk);
    m.padded(ct);
    let mut lens = [0u8; 16];
    lens[8..].copy_from_slice(&(ct.len() as u64).to_le_bytes());
    m.blocks(&lens, 1);
    m.finish()
}

fn seal(key: &[u8; 32], nonce: &[u8; 12], p: &mut [u8], n: usize) {
    let mut st = init(key, nonce);
    chacha_xor(&mut st, 1, &mut p[..n]);
    let t = tag(&mut st, &p[..n]);
    p[n..n + 16].copy_from_slice(&t);
}

fn open(key: &[u8; 32], nonce: &[u8; 12], p: &mut [u8], n: usize) -> bool {
    let mut st = init(key, nonce);
    let t = tag(&mut st, &p[..n]);
    let mut diff = 0u8;
    for i in 0..16 { diff |= t[i] ^ p[n + i]; }
    if diff != 0 { return false; }
    chacha_xor(&mut st, 1, &mut p[..n]);
    true
}

fn main() {
    let packets = 200000;
    let size = 1400;
    let mut key = [0u8; 32];
    for i in 0..32 { key[i] = (i * 7 + 1) as u8; }
    let mut buf = vec![0u8; size + 16];
    for i in 0..size { buf[i] = (i * 31 + 7) as u8; }
    let mut nonce = [0u8; 12];
    let mut sum: u64 = 0;
    let t0 = Instant::now();
    for i in 0..packets {
        nonce[4..].copy_from_slice(&(i as u64).to_le_bytes());
        seal(&key, &nonce, &mut buf, size);
        sum = sum.rotate_left(1) ^ le64(&buf[size..]);
        if !open(&key, &nonce, &mut buf, size) { panic!("open failed"); }
    }
    let dt = t0.elapsed().as_secs_f64();
    println!("{:x} {} {} {}", sum, size, buf[0], buf[size - 1]);
    if std::env::args().len() > 1 {
        println!("seal+open {} MB/s, {} packets/s", (packets * size * 2) as f64 / dt / 1e6, packets as f64 / dt);
    }
}
