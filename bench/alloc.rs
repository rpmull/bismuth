use std::sync::mpsc::{channel, Receiver, Sender};
use std::thread;
const WORKERS: usize = 8;
const ROUNDS: i64 = 200000;
const WINDOW: usize = 512;
const SEND_EVERY: i64 = 16;
struct Batch { strs: Vec<String>, lists: Vec<Vec<i64>> }
fn rnext(s: &mut u64) -> i64 { *s ^= *s >> 12; *s ^= *s << 25; *s ^= *s >> 27; (s.wrapping_mul(0x2545f4914f6cdd1d) >> 33) as i64 }
fn size(r: &mut u64) -> i64 { let k = rnext(r) % 100; if k < 70 { return 8 + rnext(r) % 56; } if k < 97 { return 64 + rnext(r) % 960; } 4096 + rnext(r) % 28672 }
fn make_str(r: &mut u64, i: i64) -> String { let n = size(r) as usize; let mut s = format!("w{}:", i); while s.len() < n { s.push_str("abcdefghijklmnopqrstuvwxyz0123456789"); } s }
fn make_list(r: &mut u64) -> Vec<i64> { let n = 1 + rnext(r) % 200; let mut l = Vec::new(); for i in 0..n { l.push(i); } l }
fn worker(id: i64, inbox: Receiver<Batch>, outbox: Sender<Batch>) -> i64 {
    let mut r = ((id + 1) as u64).wrapping_mul(0x9e3779b97f4a7c15);
    let mut window: Vec<String> = Vec::new(); let mut lists: Vec<Vec<i64>> = Vec::new(); let mut sum = 0i64;
    let mut batch = Batch { strs: Vec::new(), lists: Vec::new() };
    for round in 0..ROUNDS {
        let s = make_str(&mut r, round); sum += s.len() as i64;
        if window.len() < WINDOW { window.push(s); } else { let at = (rnext(&mut r) % WINDOW as i64) as usize; window[at] = s; }
        let l = make_list(&mut r); sum += l.len() as i64;
        if round % 3 == 0 { batch.lists.push(l); } else if lists.len() < 64 { lists.push(l); } else { let at = (rnext(&mut r) % 64) as usize; lists[at] = l; }
        let t = format!("tmp-{}-{}", round, id); sum += t.len() as i64;
        batch.strs.push(make_str(&mut r, id));
        if round % SEND_EVERY == SEND_EVERY - 1 { outbox.send(std::mem::replace(&mut batch, Batch { strs: Vec::new(), lists: Vec::new() })).unwrap(); }
        while let Ok(got) = inbox.try_recv() { sum += got.strs.len() as i64; }
    }
    drop(outbox);
    for got in inbox.iter() { sum += got.strs.len() as i64; }
    sum
}
fn main() {
    let mut txs = Vec::new(); let mut rxs = Vec::new();
    for _ in 0..WORKERS { let (tx, rx) = channel::<Batch>(); txs.push(Some(tx)); rxs.push(Some(rx)); }
    let mut hs = Vec::new();
    for i in 0..WORKERS { let rx = rxs[i].take().unwrap(); let tx = txs[(i + 1) % WORKERS].take().unwrap(); hs.push(thread::spawn(move || worker(i as i64, rx, tx))); }
    let total: i64 = hs.into_iter().map(|h| h.join().unwrap()).sum();
    println!("{}", total);
}
