// Congestion control as a plug-in, the way quinn's Controller is: a
// connection tells its Controller of every packet sent, acknowledged and
// lost, and asks it how many bytes may be in flight (window) and how fast
// to send them (pacingRate). NewReno (RFC 9002 7) is the default;
// Options.congestion, a function, makes each connection's controller
// instead:
//
//   struct Fixed : quic.Controller {
//       int bytes;
//       fn onCongestionEvent(ref self, time.Instant now, time.Instant sent, bool persistent, int lostBytes) { }
//       fn window(view self) : int { self.bytes }
//   }
//   fn newFixed(time.Instant now, int mtu) : Shared<quic.Controller> { new Fixed { bytes: 64 * mtu } }
//   let opts = quic.Options { congestion: newFixed };
//
// Options holds a function rather than an object, so an Options (and the
// configs and servers holding one) can go to other tasks; a controller
// is tuned for its connection after it is made, with
// Connection.withController, which changes it under the connection's
// lock and applies its window and pacing rate at once.
// Connection.readController only reads it (as quinn's
// congestion_state()). A controller's methods run under that lock, on
// whichever task is sending or receiving at the time: they must not wait,
// and they must not call the connection.

// Rtt is a connection's round-trip time estimate (RFC 9002 5). Before
// the first sample, smoothed, latest and min are Options.initialRtt and
// variance is half that, as in quinn's RttEstimator.
struct Rtt {
    Duration smoothed;
    Duration latest;                   // the last sample
    Duration min;                      // the smallest sample
    Duration variance;                 // rttvar: the mean deviation
    bool sampled;                      // false until the first sample
}

// Controller is a connection's congestion controller. Extend it and
// override window and onCongestionEvent, and the other hooks as needed.
// Packet sizes are whole UDP payloads; only packets that count in flight
// (ack-eliciting ones) are reported.
//
// What a controller sees of a path MTU probe is what quinn's does: the
// probe counts in flight but is not passed to onSent; when it is
// acknowledged, onMtuUpdate(mtu) comes first and the probe's own onAck
// (bytes the new mtu) right after it, among the frame's other packets in
// packet number order; when it is lost, neither onLost nor
// onCongestionEvent hears of it, and only the bytes in flight drop.
struct Controller {
    // onSent: a packet of bytes bytes, number pn in its packet number
    // space, was sent at now.
    virtual fn onSent(ref self, time.Instant now, int bytes, int pn) { }

    // onAck: a packet sent at sent, of bytes bytes, was newly
    // acknowledged by an ACK received at now. The packets one ACK frame
    // acknowledges come oldest first, in ascending packet number across
    // all its ranges (as quinn's). inFlight is the bytes in flight before
    // it was taken off, which can be above the window: a probe timeout's
    // probes go whatever the window (RFC 9002 7.5), and a window that
    // shrank leaves what was sent before in flight; appLimited: the
    // sender last ran out of data while
    // the window and the pacer had room (as quinn's). rtt is the estimate
    // before this ACK's sample, which comes after the onAck calls of its
    // packets.
    virtual fn onAck(ref self, time.Instant now, time.Instant sent, int bytes, int inFlight, bool appLimited, view Rtt rtt) { }

    // onEndAcks follows the onAck calls of one ACK frame (also when it
    // acknowledged only packets that do not count in flight): the bytes
    // still in flight and the largest packet number acknowledged so far in
    // that space.
    virtual fn onEndAcks(ref self, time.Instant now, int inFlight, bool appLimited, int largestAcked) { }

    // onLost: a packet sent at sent, of bytes bytes, number pn, was
    // declared lost at now (RFC 9002 6.1), oldest first. One
    // onCongestionEvent follows the onLost calls of one round of loss
    // detection. (quinn has no per-packet loss hook; its
    // on_congestion_event is this one's.)
    virtual fn onLost(ref self, time.Instant now, time.Instant sent, int bytes, int pn) { }

    // onCongestionEvent: packets were declared lost at now, lostBytes in
    // all, the latest of them sent at sent. persistent: they span more
    // than three probe timeouts (persistent congestion, RFC 9002 7.6).
    virtual fn onCongestionEvent(ref self, time.Instant now, time.Instant sent, bool persistent, int lostBytes);

    // onMtuUpdate: the datagram size in use changed to mtu bytes (path MTU
    // discovery found a larger one).
    virtual fn onMtuUpdate(ref self, int mtu) { }

    // window is the most bytes allowed in flight.
    virtual fn window(view self) : int;

    // pacingRate is how fast to send, in bytes per second; 0 paces 5/4 of
    // the window per smoothed RTT (RFC 9002 7.7). A burst of 2 ms of it
    // (at least 16 datagrams) may go at once.
    virtual fn pacingRate(view self) : int { 0 }
}

// NewReno is RFC 9002's congestion controller, the default: slow start
// to the first loss, then a window grown by one datagram per window
// acknowledged, halved once per round trip with losses and brought down
// to two datagrams by persistent congestion. It grows only while at
// least half its window is in flight, so a sender that leaves it idle
// does not inflate it.
struct NewReno : Controller {
    int mtu = 1200;
    int cwnd = 12000;
    int ssthresh = 9223372036854775807;
    int recoveryStart = 0;             // when the current recovery began (monotonic nanoseconds), 0: none

    fn onAck(ref self, time.Instant now, time.Instant sent, int bytes, int inFlight, bool appLimited, view Rtt rtt) {
        // no growth for packets sent before the recovery started, nor
        // while the window is not what limits sending
        if sent.nanos <= self.recoveryStart || 2 * inFlight < self.cwnd { return; }
        if self.cwnd < self.ssthresh {
            self.cwnd += bytes;
        } else {
            self.cwnd += max(1, self.mtu * bytes / self.cwnd);
        }
    }

    // onCongestionEvent halves the window once per round trip.
    fn onCongestionEvent(ref self, time.Instant now, time.Instant sent, bool persistent, int lostBytes) {
        if sent.nanos > self.recoveryStart {
            self.recoveryStart = now.nanos;
            self.ssthresh = max(self.cwnd / 2, 2 * self.mtu);
            self.cwnd = self.ssthresh;
        }
        if persistent {
            self.cwnd = 2 * self.mtu;
            self.recoveryStart = 0;
        }
    }

    fn onMtuUpdate(ref self, int mtu) { self.mtu = mtu; }

    fn window(view self) : int { self.cwnd }
}

// newReno makes a NewReno controller (Options.congestion's default) for
// datagrams of mtu bytes, its window starting at RFC 9002's ten datagrams
// (at most 14720 bytes, at least two).
fn newReno(time.Instant now, int mtu) : Shared<Controller> { new NewReno { mtu: mtu, cwnd: initialWindow(mtu) } }

fn initialWindow(int mds) : int { min(10 * mds, max(14720, 2 * mds)) }

// DgQueue is the datagrams waiting to be sent, oldest first, and their
// bytes.
struct DgQueue {
    collections.Deque<List<u8>> q = collections.Deque<List<u8>>.new();
    int bytes = 0;

    fn len(view self) : int { self.q.len() }

    // frontLen is the size of the oldest, which must be there.
    fn frontLen(view self) : int unsafe { self.q.slot(0)[0].len() }

    fn push(ref self, List<u8> d) {
        self.bytes += d.len();
        ref self.q.pushBack(d);
    }

    fn pop(ref self) : List<u8> {
        let d = ref self.q.popFront() ?? List<u8>();
        self.bytes -= d.len();
        d
    }

    fn clear(ref self) {
        ref self.q.clear();
        self.bytes = 0;
    }
}
