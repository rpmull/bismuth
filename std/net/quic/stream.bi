// Stream state (RFC 9000 2, 3, 4): the send side's buffer of bytes not
// yet acknowledged with the ranges lost and to send again, the receive
// side's reassembly of out-of-order frames, and flow control on each.

// Stream IDs: bit 0 is the initiator (1: server), bit 1 the direction
// (1: unidirectional).
fn isUniId(int id) : bool { (id & 2) != 0 }
fn isServerId(int id) : bool { (id & 1) != 0 }

// Chunk is a piece of data that arrived ahead of what can be read.
struct Chunk {
    int off;
    List<u8> data;
}

// Reasm puts data back in order: next is the offset everything before
// has been delivered up to; chunks after it wait, sorted.
struct Reasm {
    int next = 0;
    List<Chunk> pending = List<Chunk>();

    // add takes n bytes at offset off and appends to out whatever can now
    // be delivered in order. Data already delivered is ignored.
    fn add(ref self, int off, *u8 p, int n, ref ByteQueue out) unsafe {
        var o = off;
        var q = p;
        var k = n;
        if o + k <= self.next { return; }
        if o < self.next {
            let skip = self.next - o;
            q = mem.offset(q, skip);
            k -= skip;
            o = self.next;
        }
        if o > self.next {
            ref self.hold(o, q, k);
            return;
        }
        ref out.push(q, k);
        self.next += k;
        while self.pending.len() > 0 && self.pending[0].off <= self.next {
            let c = ref self.pending.remove(0);
            let end = c.off + c.data.len();
            if end > self.next {
                let skip = self.next - c.off;
                ref out.push(mem.offset(c.data.asSlice().data(), skip), end - self.next);
                self.next = end;
            }
        }
    }

    // hold keeps a chunk that is not next, unless held data covers it.
    priv fn hold(ref self, int off, *u8 p, int n) unsafe {
        let end = off + n;
        var i = 0;
        while i < self.pending.len() && self.pending[i].off < off { i += 1; }
        if i > 0 {
            let prev = self.pending[i - 1];
            if prev.off + prev.data.len() >= end { return; }
        }
        if i < self.pending.len() && self.pending[i].off == off && self.pending[i].data.len() >= n { return; }
        ref self.pending.insert(i, Chunk { off: off, data: Slice<u8>.fromRaw(p, n).toList() });
    }

    // held is the number of bytes waiting out of order.
    fn held(view self) : int {
        var t = 0;
        for c in self.pending { t += c.data.len(); }
        t
    }
}

// Strm is one stream's state in both directions.
struct Strm {
    int id;
    bool canSend;
    bool canRecv;
    bool opened = false;             // peer streams: handed to acceptStream
    // send side
    ByteQueue sendBuf = ByteQueue.new();   // bytes from sendBase on, not all acknowledged
    int sendBase = 0;
    int sendNext = 0;                // the first offset never sent
    int sendMax = 0;                 // the peer's MAX_STREAM_DATA
    bool fin = false;                // the application finished writing
    bool finSent = false;
    bool finAcked = false;
    bool finRetx = false;            // a lost FIN to send again
    Ranges retx = Ranges.new();      // lost ranges to send again
    Ranges acked = Ranges.new();     // acknowledged ranges above sendBase
    int resetCode = -1;              // this side reset the stream (RESET_STREAM)
    bool resetPending = false;
    bool resetAcked = false;
    int stopCode = -1;               // the peer sent STOP_SENDING
    bool blockedAt = false;          // STREAM_DATA_BLOCKED pending
    bool queued = false;             // in the connection's list of streams with data to send
    // receive side
    ByteQueue rbuf = ByteQueue.new();      // in-order bytes not yet read
    Reasm reasm = Reasm {};
    int readOff = 0;                 // bytes the application has read
    int recvHighest = 0;             // the highest offset received
    int finalSize = -1;
    int recvMax = 0;                 // the MAX_STREAM_DATA we allowed
    int recvWindow = 0;
    bool maxDataPending = false;
    int peerResetCode = -1;          // the peer reset its side (RESET_STREAM)
    int stopSendingCode = -1;        // this side asked the peer to stop (STOP_SENDING)
    bool stopPending = false;
    bool readDone = false;           // the application saw the end (or the reset)
    int handles = 0;                 // Stream values of the application's for it

    // sendDone: nothing more will happen on the send side: everything
    // up to the FIN acknowledged, or the reset.
    fn sendDone(view self) : bool { !self.canSend || self.resetAcked || (self.finAcked && self.sendBuf.len() == 0) }

    // recvDone: the application is done reading, and a STOP_SENDING was
    // answered (by RESET_STREAM or the end of the data).
    fn recvDone(view self) : bool { !self.canRecv || (self.readDone && (self.stopSendingCode < 0 || self.finalSize >= 0)) }

    // unsent is what the application wrote that was never sent.
    fn unsent(view self) : int { self.sendBase + self.sendBuf.len() - self.sendNext }

    // hasData: there is something (new, lost, a FIN) the stream could send.
    fn hasData(view self) : bool {
        if self.resetCode >= 0 { return false; }
        self.unsent() > 0 || !self.retx.isEmpty() || (self.fin && !self.finSent) || self.finRetx
    }

    // ackRange records [off, off + len) as acknowledged and frees the
    // bytes no longer needed.
    fn ackRange(ref self, int off, int len, bool fin) {
        if fin { self.finAcked = true; }
        if len > 0 { ref self.acked.add(off, off + len); }
        if !self.acked.isEmpty() && self.acked.min() <= self.sendBase {
            let upTo = self.acked.hi(0);
            if upTo > self.sendBase {
                ref self.sendBuf.consume(upTo - self.sendBase);
                self.sendBase = upTo;
            }
            ref self.acked.removeBelow(self.sendBase);
            ref self.retx.removeBelow(self.sendBase);
        }
    }

    // lostRange marks [off, off + len) to be sent again, minus what was
    // acknowledged since.
    fn lostRange(ref self, int off, int len, bool fin) {
        if self.resetCode >= 0 { return; }
        if fin && !self.finAcked { self.finRetx = true; }
        let lo = max(off, self.sendBase);
        let hi = off + len;
        if lo >= hi { return; }
        ref self.retx.add(lo, hi);
        // ranges acknowledged in between stay acknowledged
        var i = 0;
        while i < self.acked.count() {
            ref self.retx.remove(self.acked.lo(i), self.acked.hi(i));
            i += 1;
        }
    }
}
