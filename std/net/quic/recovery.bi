// Loss detection and congestion control (RFC 9002): RTT estimation from
// ACKs, packet and time thresholds for declaring packets lost, the probe
// timeout, the calls to the connection's congestion Controller
// (congestion.bi), the pacer, and the connection's timers.

const K_PACKET_THRESHOLD = 3;
const K_GRANULARITY = 1000000;            // 1 ms
const K_PERSISTENT_CONGESTION = 3;

impl Core {
    // maxAckDelayNs is the peer's max_ack_delay.
    fn maxAckDelayNs(view self) : int { self.havePeerParams ? self.peer.maxAckDelay * 1000000 : 25000000 }

    // rtt is the RTT estimate as controllers see it.
    fn rtt(view self) : Rtt {
        Rtt {
            smoothed: Duration { nanos: self.smoothedRtt }, latest: Duration { nanos: self.latestRtt }, min: Duration { nanos: self.minRtt },
            variance: Duration { nanos: self.rttVar }, sampled: self.rttSampled,
        }
    }

    // ccSync takes the controller's window (at least one datagram) and
    // pacing rate.
    fn ccSync(ref self) {
        self.cwnd = max(self.cc.window(), self.mds);
        let r = self.cc.pacingRate();
        self.paceRate = r <= 0 ? 0 : r.clampTo(16, 90000000000);
    }

    // ptoBase is one probe timeout without backoff.
    fn ptoBase(view self) : int { self.smoothedRtt + max(4 * self.rttVar, K_GRANULARITY) + self.maxAckDelayNs() }

    // updateRtt takes an RTT sample (RFC 9002 5).
    fn updateRtt(ref self, int sample, int ackDelay0) {
        var ackDelay = ackDelay0;
        self.latestRtt = sample;
        if !self.rttSampled {
            self.rttSampled = true;
            self.minRtt = sample;
            self.smoothedRtt = sample;
            self.rttVar = sample / 2;
            return;
        }
        self.minRtt = min(self.minRtt, sample);
        if self.hsConfirmed { ackDelay = min(ackDelay, self.maxAckDelayNs()); }
        var adjusted = sample;
        if sample >= self.minRtt + ackDelay { adjusted = sample - ackDelay; }
        self.rttVar = (3 * self.rttVar + abs(self.smoothedRtt - adjusted)) / 4;
        self.smoothedRtt = (7 * self.smoothedRtt + adjusted) / 8;
    }

    // recvAck processes an ACK frame for a space (RFC 9002 A.7). The
    // frame's ranges come largest first; all of them are read and checked
    // before any packet is taken as acknowledged, and the packets newly
    // acknowledged then go to onAcked oldest first, in ascending packet
    // number across every range, as quinn's on_ack_received does. The RTT
    // sample (from the largest, when newly acknowledged) and loss detection
    // follow, after the controller's onEndAcks.
    fn recvAck(ref self, int level, ref tls.Rd r, bool ecn, int now) : void ! ConnError unsafe {
        let largest = getVarint(ref r);
        let delay = getVarint(ref r);
        let count = getVarint(ref r);
        let first = getVarint(ref r);
        if r.bad || first > largest { return connErr(FRAME_ENCODING_ERROR, FT_ACK, "a malformed ACK frame"); }
        let sp = self.spaces.slot(level);
        if largest >= sp[0].nextPn { return connErr(PROTOCOL_VIOLATION, FT_ACK, "an ACK of packet {largest}, never sent"); }
        // the ranges as [lo, hi] pairs, largest first
        ref self.ackRanges.clear();
        var hi = largest;
        var lo = largest - first;
        var i = 0;
        loop {
            ref self.ackRanges.push(lo);
            ref self.ackRanges.push(hi);
            if i == count { break; }
            let gap = getVarint(ref r);
            let len = getVarint(ref r);
            if r.bad { return connErr(FRAME_ENCODING_ERROR, FT_ACK, "a malformed ACK frame"); }
            hi = lo - gap - 2;
            lo = hi - len;
            if hi < 0 || lo < 0 { return connErr(FRAME_ENCODING_ERROR, FT_ACK, "an ACK range below zero"); }
            i += 1;
        }
        if ecn {
            for k in 0..3 { let ignored = getVarint(ref r); }
            if r.bad { return connErr(FRAME_ENCODING_ERROR, FT_ACK_ECN, "a malformed ACK frame"); }
        }
        var newLargest = false;
        var anyAe = false;
        var anyAcked = false;
        var largestTime = 0;
        let rtt = self.rtt();
        // oldest first: the lowest range first, each from its lowest packet up
        var k = self.ackRanges.len() - 2;
        while k >= 0 {
            let a = max(self.ackRanges[k], sp[0].sentBase);
            let b = min(self.ackRanges[k + 1], sp[0].sentBase + sp[0].sent.len() - 1);
            var pn = a;
            while pn <= b {
                let pk = sp[0].packet(pn);
                if pk[0].state == PKT_INFLIGHT {
                    if pn == largest {
                        newLargest = true;
                        largestTime = pk[0].time;
                    }
                    if pk[0].ackEliciting { anyAe = true; }
                    anyAcked = true;
                    ref self.onAcked(level, pk, now, rtt);
                }
                pn += 1;
            }
            k -= 2;
        }
        if largest > sp[0].largestAcked { sp[0].largestAcked = largest; }
        if anyAcked {
            ref self.cc.onEndAcks(time.Instant { nanos: now }, self.inFlight, self.appLimited, sp[0].largestAcked);
            ref self.ccSync();
        }
        if newLargest && anyAe {
            let ackDelay = level == LEVEL_APP ? (delay << (self.havePeerParams ? self.peer.ackDelayExponent : 3)) * 1000 : 0;
            ref self.updateRtt(now - largestTime, ackDelay);
        }
        if newLargest || anyAe {
            ref self.detectLost(level, now);
            // the client keeps backing off until it knows the server can send
            if self.server || self.hsComplete || level != LEVEL_INITIAL { self.ptoCount = 0; }
            ref self.setLossTimer(now);
        }
        ref sp[0].trim();
    }

    // onAcked handles one newly acknowledged packet.
    fn onAcked(ref self, int level, *SentPacket pk, int now, view Rtt rtt) unsafe {
        pk[0].state = PKT_ACKED;
        let sp = self.spaces.slot(level);
        if pk[0].ackEliciting { sp[0].aeInFlight -= 1; }
        // a path MTU probe, as quinn's: onMtuUpdate, then its onAck
        if pk[0].mtuProbe {
            self.mds = pk[0].size;
            self.mtuProbePn = -1;
            ref self.cc.onMtuUpdate(self.mds);
        }
        if pk[0].inFlight {
            let before = self.inFlight;
            self.inFlight -= pk[0].size;
            ref self.cc.onAck(time.Instant { nanos: now }, time.Instant { nanos: pk[0].time }, pk[0].size, before, self.appLimited, rtt);
        }
        for f in pk[0].frames {
            match f {
                Stream(id, off, len, fin) => {
                    let st = self.streams.get(id);
                    if st != null {
                        ref st[0].ackRange(off, len, fin);
                        ref self.maybeRemoveStream(id);
                    }
                },
                Reset(id) => {
                    let st = self.streams.get(id);
                    if st != null {
                        st[0].resetAcked = true;
                        ref self.maybeRemoveStream(id);
                    }
                },
                _ => {},
            }
        }
    }

    // detectLost declares packets lost by the packet and time thresholds
    // (RFC 9002 6.1) and arms the loss time for the rest.
    fn detectLost(ref self, int level, int now) unsafe {
        let sp = self.spaces.slot(level);
        if sp[0].largestAcked < 0 { return; }
        let lossDelay = max(9 * max(self.latestRtt, self.smoothedRtt) / 8, K_GRANULARITY);
        let lostBefore = now - lossDelay;
        sp[0].lossTime = 0;
        var lostAny = false;
        var lostBytes = 0;
        var lastLostTime = 0;
        var firstLostTime = 0;
        var i = 0;
        while i < sp[0].sent.len() {
            let pk = sp[0].sent.at(i);
            if pk[0].pn > sp[0].largestAcked { break; }
            if pk[0].state == PKT_INFLIGHT {
                if pk[0].time <= lostBefore || sp[0].largestAcked >= pk[0].pn + K_PACKET_THRESHOLD {
                    let wasInFlight = pk[0].inFlight && !pk[0].mtuProbe;
                    ref self.onLost(level, pk, now);
                    if wasInFlight {
                        if !lostAny { firstLostTime = pk[0].time; }
                        lostAny = true;
                        lostBytes += pk[0].size;
                        lastLostTime = pk[0].time;
                    }
                } else {
                    let t = pk[0].time + lossDelay;
                    if sp[0].lossTime == 0 || t < sp[0].lossTime { sp[0].lossTime = t; }
                }
            }
            i += 1;
        }
        if lostAny {
            // persistent congestion: losses spanning several PTOs (RFC 9002 7.6)
            let span = (self.smoothedRtt + max(4 * self.rttVar, K_GRANULARITY) + self.maxAckDelayNs()) * K_PERSISTENT_CONGESTION;
            let persistent = self.rttSampled && lastLostTime - firstLostTime > span;
            ref self.cc.onCongestionEvent(time.Instant { nanos: now }, time.Instant { nanos: lastLostTime }, persistent, lostBytes);
            ref self.ccSync();
        }
        ref sp[0].trim();
    }

    // onLost handles one lost packet: what it carried is sent again.
    fn onLost(ref self, int level, *SentPacket pk, int now) unsafe {
        pk[0].state = PKT_LOST;
        let sp = self.spaces.slot(level);
        if pk[0].ackEliciting { sp[0].aeInFlight -= 1; }
        if pk[0].inFlight {
            self.inFlight -= pk[0].size;
            // a lost path MTU probe says nothing of congestion: as quinn,
            // which leaves it out of on_congestion_event, the controller is
            // not told of it
            if !pk[0].mtuProbe { ref self.cc.onLost(time.Instant { nanos: now }, time.Instant { nanos: pk[0].time }, pk[0].size, pk[0].pn); }
        }
        if pk[0].mtuProbe {
            self.mtuProbePn = -1;
            return;
        }
        self.packetsLost += 1;
        ref self.requeue(level, pk);
    }

    // requeue arranges for a packet's frames to be sent again.
    fn requeue(ref self, int level, *SentPacket pk) unsafe {
        let sp = self.spaces.slot(level);
        for f in pk[0].frames {
            match f {
                Crypto(off, len) => ref sp[0].cryptoRetx.add(off, off + len),
                Stream(id, off, len, fin) => {
                    let st = self.streams.get(id);
                    if st != null {
                        ref st[0].lostRange(off, len, fin);
                        ref self.queueStream(id, st);
                    }
                },
                MaxData => { self.maxDataPending = true; },
                MaxStreamData(id) => {
                    let st = self.streams.get(id);
                    if st != null && st[0].finalSize < 0 && !st[0].maxDataPending {
                        st[0].maxDataPending = true;
                        ref self.ctlPending.push(id);
                    }
                },
                MaxStreams(bidi) => {
                    if bidi { self.maxStreamsBidiPending = true; } else { self.maxStreamsUniPending = true; }
                },
                Reset(id) => {
                    let st = self.streams.get(id);
                    if st != null && !st[0].resetAcked && !st[0].resetPending {
                        st[0].resetPending = true;
                        ref self.ctlPending.push(id);
                    }
                },
                StopSending(id) => {
                    let st = self.streams.get(id);
                    if st != null && st[0].finalSize < 0 && !st[0].stopPending {
                        st[0].stopPending = true;
                        ref self.ctlPending.push(id);
                    }
                },
                HandshakeDone => { self.handshakeDonePending = true; },
                NewCid(seq) => {
                    for c in self.ourCids {
                        if c.seq == seq && !c.retired { ref self.newCidPending.push(seq); }
                    }
                },
                RetireCid(seq) => ref self.retirePending.push(seq),
                Ping => {},
            }
        }
    }

    // paceRefill adds the pacer's credit since it last ran (RFC 9002 7.7):
    // the controller's pacing rate, else 5/4 of the window per smoothed
    // RTT; a burst of up to 2 ms of it (the timers' resolution) or 16
    // datagrams.
    fn paceRefill(ref self, int now) {
        if self.paceRate > 0 {
            // time too short to earn a byte counts at the next refill
            let gained = min(now - self.paceLast, 100000000) * self.paceRate / 1000000000;
            if gained <= 0 { return; }
            self.paceLast = now;
            self.paceTokens = min(self.paceTokens + gained, max(16 * self.mds, self.paceRate / 500));
            return;
        }
        let elapsed = min(now - self.paceLast, 10000000);
        self.paceLast = now;
        let srtt = max(self.smoothedRtt, 100000);
        let cap = max(16 * self.mds, 2000000 * self.cwnd / srtt * 5 / 4);
        if elapsed > 0 { self.paceTokens += elapsed * self.cwnd / srtt * 5 / 4; }
        if self.paceTokens > cap { self.paceTokens = cap; }
    }

    // paceWait is how long until the pacer has room for a datagram.
    fn paceWait(view self) : int {
        let need = self.mds - self.paceTokens;
        if need <= 0 { return 0; }
        if self.paceRate > 0 { return max(need * 1000000000 / self.paceRate, 100000); }
        let srtt = max(self.smoothedRtt, 100000);
        max(need * srtt / max(1, self.cwnd) * 4 / 5, 100000)
    }

    // setLossTimer arms the loss detection timer (RFC 9002 A.8): the
    // earliest loss time, else the probe timeout.
    fn setLossTimer(ref self, int now) unsafe {
        var t = 0;
        for l in 0..3 {
            let lt = self.spaces.slot(l)[0].lossTime;
            if lt != 0 && (t == 0 || lt < t) { t = lt; }
        }
        if t != 0 {
            self.lossTimer = t;
            return;
        }
        self.lossTimer = ref self.ptoTime(now);
    }

    // ptoTime is when the probe timeout fires, 0 for not armed.
    fn ptoTime(ref self, int now) : int unsafe {
        let backoff = 1 << min(self.ptoCount, 16);
        let base = (self.smoothedRtt + max(4 * self.rttVar, K_GRANULARITY)) * backoff;
        var anyInFlight = false;
        for l in 0..3 { if self.spaces.slot(l)[0].aeInFlight > 0 { anyInFlight = true; } }
        if !anyInFlight {
            // a client keeps probing until the server has validated its
            // address, so the server's amplification limit cannot deadlock
            if self.server || self.hsComplete { return 0; }
            return now + base;
        }
        var t = 0;
        for l in 0..3 {
            let sp = self.spaces.slot(l);
            if sp[0].aeInFlight <= 0 || sp[0].discarded { continue; }
            var d = base;
            if l == LEVEL_APP {
                if !self.hsComplete { continue; }
                d += self.maxAckDelayNs() * backoff;
            }
            let at = sp[0].lastAckEliciting + d;
            if t == 0 || at < t { t = at; }
        }
        t
    }

    // onLossTimer runs the loss detection timer.
    fn onLossTimer(ref self, int now) unsafe {
        // a loss time first
        var level = -1;
        var t = 0;
        for l in 0..3 {
            let lt = self.spaces.slot(l)[0].lossTime;
            if lt != 0 && (t == 0 || lt < t) {
                t = lt;
                level = l;
            }
        }
        if level >= 0 {
            ref self.detectLost(level, now);
            ref self.setLossTimer(now);
            return;
        }
        // the probe timeout: send one or two probes in the space it is for
        var any = false;
        for l in 0..3 {
            let sp = self.spaces.slot(l);
            if sp[0].aeInFlight > 0 && !sp[0].discarded && (l != LEVEL_APP || self.hsComplete) {
                ref self.probe(l);
                any = true;
            }
        }
        if !any && !self.server && !self.hsComplete {
            // the anti-deadlock probe: Handshake if its keys are there, else Initial
            let l = self.spaces.slot(LEVEL_HANDSHAKE)[0].tx.ready() ? LEVEL_HANDSHAKE : LEVEL_INITIAL;
            ref self.probe(l);
        }
        self.ptoCount += 1;
        ref self.setLossTimer(now);
    }

    // probe asks for two ack-eliciting packets in a space, sending again
    // what its oldest packets in flight carried.
    fn probe(ref self, int level) unsafe {
        let sp = self.spaces.slot(level);
        sp[0].probes = 2;
        var found = 0;
        var i = 0;
        while i < sp[0].sent.len() && found < 2 {
            let pk = sp[0].sent.at(i);
            if pk[0].state == PKT_INFLIGHT && pk[0].ackEliciting && !pk[0].mtuProbe {
                ref self.requeue(level, pk);
                found += 1;
            }
            i += 1;
        }
    }

    // nextTimeout is when onTimeout should run next (0: no timer).
    fn nextTimeout(view self) : int unsafe {
        if self.state == ST_CLOSED { return 0; }
        if self.state >= ST_CLOSING { return self.closeDeadline; }
        var t = self.idleDeadline;
        if self.lossTimer != 0 && self.lossTimer < t { t = self.lossTimer; }
        let ad = self.spaces.slot(LEVEL_APP)[0].ackDeadline;
        if ad != 0 && ad < t { t = ad; }
        if self.paceAt != 0 && self.paceAt < t { t = self.paceAt; }
        if self.opts.keepAlive.nanos > 0 && self.hsComplete {
            let k = self.lastSendAe + self.opts.keepAlive.nanos;
            if k < t { t = k; }
        }
        t
    }

    // onTimeout runs whatever timers are due.
    fn onTimeout(ref self, int now) unsafe {
        if self.state == ST_CLOSED { return; }
        if self.state >= ST_CLOSING {
            if now >= self.closeDeadline { self.state = ST_CLOSED; }
            return;
        }
        if now >= self.idleDeadline {
            ref self.terminate(self.hsComplete ? QuicError.IdleTimeout : QuicError.Timeout);
            return;
        }
        if self.lossTimer != 0 && now >= self.lossTimer { ref self.onLossTimer(now); }
        if self.paceAt != 0 && now >= self.paceAt { self.paceAt = 0; }
        let sp = self.spaces.slot(LEVEL_APP);
        if sp[0].ackDeadline != 0 && now >= sp[0].ackDeadline {
            sp[0].ackNow = true;
            sp[0].ackDeadline = 0;
        }
        if self.opts.keepAlive.nanos > 0 && self.hsComplete && now >= self.lastSendAe + self.opts.keepAlive.nanos {
            self.pingPending = true;
        }
    }
}
