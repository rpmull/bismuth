// Packet number spaces (RFC 9000 12.3) and what each sent packet
// carried, for acknowledgements and loss recovery (RFC 9002).

// Sent is something a packet carried that must be sent again (as it is
// now) if the packet is lost.
enum Sent {
    Stream(int id, int off, int len, bool fin),
    Crypto(int off, int len),
    MaxData,
    MaxStreamData(int id),
    MaxStreams(bool bidi),
    Reset(int id),
    StopSending(int id),
    HandshakeDone,
    NewCid(int seq),
    RetireCid(int seq),
    Ping,
}

const PKT_INFLIGHT = 0;
const PKT_ACKED = 1;
const PKT_LOST = 2;

// SentPacket is a packet sent and not yet acknowledged or declared lost.
struct SentPacket {
    int pn;
    int time;
    int size;
    bool ackEliciting;
    bool inFlight;                 // counted in bytes in flight
    bool mtuProbe = false;
    int state = PKT_INFLIGHT;
    List<Sent> frames;
}

// Held is a packet that arrived before the keys to read it.
struct Held {
    int level;
    List<u8> data;
}

// Space is one packet number space: what was received (for ACKs), what
// was sent (for recovery), the CRYPTO stream of its level and its keys.
struct Space {
    int level;
    Keys rx = Keys.none();
    Keys tx = Keys.none();
    bool discarded = false;
    // receiving
    Ranges recvd = Ranges.new();
    int largestRecv = -1;
    int largestRecvTime = 0;
    bool ackNow = false;           // an ACK should go in the next packet
    int unacked = 0;               // ack-eliciting packets received since the last ACK sent
    int ackDeadline = 0;           // when a delayed ACK is due (1-RTT)
    // sending
    int nextPn = 0;
    SentRing sent = SentRing.new();   // the packet at i has number sentBase + i
    int sentBase = 0;
    int largestAcked = -1;
    int lossTime = 0;
    int lastAckEliciting = 0;
    int aeInFlight = 0;            // ack-eliciting packets in flight
    int probes = 0;                // probe packets the PTO asks for
    // the CRYPTO stream
    tls.Buf cryptoOut = tls.Buf.new();   // every byte queued at this level, from offset 0
    int cryptoNext = 0;
    Ranges cryptoRetx = Ranges.new();
    ByteQueue cryptoIn = ByteQueue.new();   // received in order, not yet taken by TLS
    Reasm cryptoReasm = Reasm {};

    fn new(int level) : Space { Space { level: level } }

    fn cryptoPending(view self) : bool { self.cryptoNext < self.cryptoOut.len() || !self.cryptoRetx.isEmpty() }

    // packet is the record of packet pn, or null.
    fn packet(view self, int pn) : *SentPacket unsafe {
        let i = pn - self.sentBase;
        if i < 0 || i >= self.sent.len() { return mem.null<SentPacket>(); }
        self.sent.at(i)
    }

    // trim drops acknowledged and lost packets from the front.
    fn trim(ref self) unsafe {
        while self.sent.len() > 0 && self.sent.at(0)[0].state != PKT_INFLIGHT {
            ref self.sent.dropFront();
            self.sentBase += 1;
        }
    }
}

// SentRing is a queue of sent packets: pushed at the back, dropped from
// the front, reached by position, without copying their frame lists.
struct SentRing {
    priv *SentPacket p;
    priv int head;
    priv int count;
    priv int cap;

    fn new() : SentRing { SentRing { p: mem.null<SentPacket>(), head: 0, count: 0, cap: 0 } }

    fn len(view self) : int { self.count }

    unsafe fn at(view self, int i) : *SentPacket { mem.offset(self.p, (self.head + i) & (self.cap - 1)) }

    fn push(ref self, SentPacket pkt) unsafe {
        if self.count == self.cap {
            let nc = self.cap == 0 ? 64 : self.cap * 2;
            let q = mem.alloc<SentPacket>(nc);
            for i in 0..self.count { mem.write(q, i, mem.read(self.p, (self.head + i) & (self.cap - 1))); }
            if !mem.isNull(self.p) { mem.free(self.p); }
            self.p = q;
            self.head = 0;
            self.cap = nc;
        }
        mem.write(self.p, (self.head + self.count) & (self.cap - 1), mem.take(pkt));
        self.count += 1;
    }

    fn dropFront(ref self) unsafe {
        if self.count == 0 { return; }
        mem.drop(self.p, self.head);
        self.head = (self.head + 1) & (self.cap - 1);
        self.count -= 1;
    }

    fn clear(ref self) unsafe { while self.count > 0 { ref self.dropFront(); } }

    fn clone(view self) : SentRing unsafe {
        var r = SentRing.new();
        for i in 0..self.count { ref r.push(self.at(i)[0]); }
        r
    }

    fn drop(ref self) unsafe {
        ref self.clear();
        if !mem.isNull(self.p) { mem.free(self.p); }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("SentRing({self.count})"); }
}
