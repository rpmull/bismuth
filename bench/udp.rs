// UDP over loopback, as a userspace WireGuard device's sockets carry it:
// one thread sends 200000 datagrams of 1400 bytes to another, which
// receives them. The receiver acknowledges every 16th datagram and the
// sender keeps at most 64 unacknowledged, so the socket buffer never
// overflows and nothing is lost (a missed acknowledgement times out and
// the sender goes on). Prints the count received; with an argument, also
// the rate. std only.
use std::net::UdpSocket;
use std::thread;
use std::time::{Duration, Instant};

const PACKETS: usize = 200000;
const SIZE: usize = 1400;
const ACK_EVERY: usize = 16;
const WINDOW: usize = 64;

fn main() {
    let rx = UdpSocket::bind("127.0.0.1:0").unwrap();
    let tx = UdpSocket::bind("127.0.0.1:0").unwrap();
    let to = rx.local_addr().unwrap();
    tx.set_read_timeout(Some(Duration::from_millis(200))).unwrap();
    rx.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
    let mut pkt = vec![0u8; SIZE];
    for i in 0..SIZE { pkt[i] = i as u8; }
    let t0 = Instant::now();
    let r = thread::spawn(move || {
        let mut buf = vec![0u8; 65536];
        let mut got = 0;
        while got < PACKETS {
            match rx.recv_from(&mut buf) {
                Ok((n, from)) => {
                    if n == SIZE {
                        got += 1;
                        if got % ACK_EVERY == 0 { rx.send_to(&[1], from).unwrap(); }
                    }
                }
                Err(_) => break,
            }
        }
        got
    });
    let mut ack = [0u8; 16];
    let (mut sent, mut acked) = (0, 0);
    while sent < PACKETS {
        while sent - acked * ACK_EVERY >= WINDOW {
            match tx.recv(&mut ack) {
                Ok(_) => acked += 1,
                Err(_) => acked = sent / ACK_EVERY,
            }
        }
        pkt[0] = sent as u8;
        tx.send_to(&pkt, to).unwrap();
        sent += 1;
    }
    let got = r.join().unwrap();
    let dt = t0.elapsed().as_secs_f64();
    println!("received {} of {}", got, PACKETS);
    if std::env::args().len() > 1 {
        println!("{} packets/s, {} Gbit/s", got as f64 / dt, (got * SIZE * 8) as f64 / dt / 1e9);
    }
}
