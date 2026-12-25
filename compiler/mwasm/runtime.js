// The Bismuth web runtime: loads the program's WebAssembly module and
// provides the C library calls std makes (on Linux's terms: the module
// was built against std's Linux and Unix files where it has no web file),
// in a browser or in node. Pointers are 32-bit; a pointer in memory takes
// 8 bytes (the low 4 hold it). 64-bit integers cross as BigInt.
//
// Embedding: before this script, set
//   var Bismuth = { arguments: [...], canvas: el, print: s => ..., printErr: s => ..., onExit: code => ... };
// any of which may be left out. Bismuth.ready is a promise for the exit code.
(function () {
'use strict';
var isNode = typeof process === 'object' && process.versions != null && process.versions.node != null && typeof window === 'undefined';
var B = (typeof Bismuth === 'object' && Bismuth) ? Bismuth : {};
if (typeof globalThis === 'object') { globalThis.Bismuth = B; }
var nodeFs = isNode ? require('fs') : null;
var nodeTty = isNode ? require('tty') : null;
// a thread the program started (startThread, #796) runs in a Worker of its
// own, with this script: node's worker_threads, or a browser's Worker
var nodeWT = isNode ? require('worker_threads') : null;
var threadData = (nodeWT && !nodeWT.isMainThread && nodeWT.workerData && nodeWT.workerData.biThread) || null;
var inBrowserWorker = !isNode && typeof importScripts === 'function' && typeof document === 'undefined';
var isThread = threadData !== null || inBrowserWorker;
var BI_SCRIPT = (!isNode && typeof document !== 'undefined' && document.currentScript) ? document.currentScript.src : null;
function toMain(m) { if (nodeWT && !nodeWT.isMainThread) nodeWT.parentPort.postMessage(m); else postMessage(m); }

var inst = null, memory = null, table = null, exports = null;
var u8 = new Uint8Array(0), dv = new DataView(new ArrayBuffer(8));
function views() {
  if (u8.buffer !== memory.buffer) { u8 = new Uint8Array(memory.buffer); dv = new DataView(memory.buffer); }
}
var utf8d = new TextDecoder('utf-8'), utf8e = new TextEncoder();
function cstr(p) {
  views(); p >>>= 0; var e = p; while (u8[e] !== 0) e++;
  return utf8d.decode(u8.slice(p, e));
}
function bytes(p, n) { views(); p >>>= 0; return u8.subarray(p, p + n); }
function rdI64(p) { views(); return dv.getBigInt64(p >>> 0, true); }
function rdF64(p) { views(); return dv.getFloat64(p >>> 0, true); }
function wrI32(p, v) { views(); dv.setInt32(p >>> 0, v, true); }
function wrI64(p, v) { views(); dv.setBigInt64(p >>> 0, BigInt(v), true); }
function wrPtr(p, v) { views(); dv.setBigUint64(p >>> 0, BigInt(v >>> 0), true); }
function N(x) { return typeof x === 'bigint' ? Number(x) : x; }

function BiExit(code) { this.code = code; this.name = 'BiExit'; }

// ---------------------------------------------------------------- output
var lineBuf = ['', ''];
function emit(fd, s) {
  if (isNode) { nodeFs.writeSync(fd, s); return; }
  if (inBrowserWorker) { toMain({ biOut: fd, s: s }); return; }
  var t = lineBuf[fd - 1] + s, nl;
  while ((nl = t.indexOf('\n')) >= 0) {
    var line = t.slice(0, nl); t = t.slice(nl + 1);
    if (fd === 1) { (B.print || console.log)(line); } else { (B.printErr || console.error)(line); }
  }
  lineBuf[fd - 1] = t;
}
function flush() {
  if (isNode) return;
  for (var fd = 1; fd <= 2; fd++) {
    if (lineBuf[fd - 1] !== '') { var t = lineBuf[fd - 1]; lineBuf[fd - 1] = ''; emit(fd, t + '\n'); }
  }
}
var outDec = [new TextDecoder('utf-8'), new TextDecoder('utf-8')];

// ---------------------------------------------------------------- memory (mmap)
// The runtime's own state lives in the module's memory, in the page at
// __heap_base (RS), so that every thread's runtime (a Worker each, on the
// same shared memory) sees one heap: RS words: [0] the lock, [1] brk, [3 +
// k] the first free block of malloc's class k (free runs: below),
// [20] and [21] the chunk malloc carves blocks from and what is left of it,
// [22] a thread's exit status + 1 once a thread ended the program.
var PAGE = 65536, OSPAGE = 4096;
var RS = 0, i32 = new Int32Array(0);
function rsViews() { views(); if (i32.buffer !== memory.buffer) i32 = new Int32Array(memory.buffer); }
function rsGet(k) { return i32[(RS >>> 2) + k] >>> 0; }
function rsSet(k, v) { i32[(RS >>> 2) + k] = v; }
function rd32(p) { return i32[p >>> 2] >>> 0; }
function wr32(p, v) { i32[p >>> 2] = v; }
// exitRequested ends the first thread's program once another thread has
// exited or failed: it looks whenever it waits, as it may never get to
// the thread's message.
function exitRequested() {
  if (isThread || RS === 0 || !memory) return;
  rsViews();
  var x = Atomics.load(i32, (RS >>> 2) + 22);
  if (x !== 0) throw new BiExit(x - 1);
}
function rtLock() { rsViews(); while (Atomics.compareExchange(i32, RS >>> 2, 0, 1) !== 0) { /* held briefly */ } }
function rtUnlock() { Atomics.store(i32, RS >>> 2, 0); }
function growTo(end) {
  var have = memory.buffer.byteLength;
  if (end <= have) return true;
  try { memory.grow(Math.ceil((end - have) / PAGE)); } catch (e) { return false; }
  rsViews();
  return true;
}
function mapRun(len) { rtLock(); try { return mapRunLocked(len); } finally { rtUnlock(); } }
// The free runs: a sorted array of [address, length] pairs (8 bytes each)
// at RS word 23, RS[24] of them, room for RS[25]; it starts in RS's page
// and moves to pages of its own when it fills. Nothing is written into a
// run that was freed (a program may still read what it unmapped).
function runAt(i) { return rd32(rsGet(23) + 8 * i); }
function runLen(i) { return rd32(rsGet(23) + 8 * i + 4); }
function runSet(i, a, n) { wr32(rsGet(23) + 8 * i, a); wr32(rsGet(23) + 8 * i + 4, n); }
function runsShift(i, by) {
  // entries from i move by entries (by > 0: opens a gap; < 0: closes one)
  var base = rsGet(23), n = rsGet(24);
  rsViews(); u8.copyWithin(base + 8 * (i + by), base + 8 * i, base + 8 * n);
  rsSet(24, n + by);
}
function runsRoom() {
  if (rsGet(24) < rsGet(25)) return true;
  var cap = rsGet(25) * 2, bytes = Math.ceil(cap * 8 / OSPAGE) * OSPAGE, at = rsGet(1);
  if (at + bytes > 4294967296 - PAGE || !growTo(at + bytes)) return false;
  rsSet(1, at + bytes);
  u8.copyWithin(at, rsGet(23), rsGet(23) + 8 * rsGet(24));
  rsSet(23, at); rsSet(25, cap);
  return true;
}
// mapRunLocked maps len bytes, which read as zeros (the heap doesn't clear
// what it maps), or returns -1. Memory past the top is new and zero, except
// where the top was once higher: unmapRun lowers it, but the memory never
// shrinks, so what lies below its size may hold what was there.
function mapRunLocked(len) {
  len = Math.ceil(len / OSPAGE) * OSPAGE;
  var n = rsGet(24);
  for (var i = 0; i < n; i++) {
    var rl = runLen(i);
    if (rl >= len) {
      var r = runAt(i);
      if (rl === len) runsShift(i + 1, -1); else runSet(i, r + len, rl - len);
      rsViews(); u8.fill(0, r, r + len);
      return r;
    }
  }
  rsViews();
  var a = rsGet(1), had = memory.buffer.byteLength;
  if (a + len > 4294967296 - PAGE || !growTo(a + len)) return -1;
  rsSet(1, a + len);
  if (a < had) { rsViews(); u8.fill(0, a, Math.min(a + len, had)); }
  return a;
}
// unmapRun frees the pages [a, a + len) (a page-aligned, as munmap's);
// pages already free are left as they are.
function unmapRun(a, len) {
  a >>>= 0; len = Math.ceil(len / OSPAGE) * OSPAGE;
  if (len <= 0 || a % OSPAGE !== 0) return;
  rtLock();
  try {
    var top = rsGet(1);
    if (a >= top) return;
    if (a + len > top) len = top - a;
    var n = rsGet(24), i = 0;
    while (i < n && runAt(i) < a) i++;
    if ((i < n && a + len > runAt(i)) || (i > 0 && runAt(i - 1) + runLen(i - 1) > a)) return;
    var joinPrev = i > 0 && runAt(i - 1) + runLen(i - 1) === a;
    var joinNext = i < n && a + len === runAt(i);
    if (joinPrev && joinNext) {
      runSet(i - 1, runAt(i - 1), runLen(i - 1) + len + runLen(i));
      runsShift(i + 1, -1);
    } else if (joinPrev) {
      runSet(i - 1, runAt(i - 1), runLen(i - 1) + len);
    } else if (joinNext) {
      runSet(i, a, len + runLen(i));
    } else {
      if (!runsRoom()) return;
      runsShift(i, 1);
      runSet(i, a, len);
    }
    // the run at the top goes back to brk
    n = rsGet(24);
    if (n > 0 && runAt(n - 1) + runLen(n - 1) === rsGet(1)) {
      rsSet(1, runAt(n - 1));
      rsSet(24, n - 1);
    }
  } finally { rtUnlock(); }
}

// ---------------------------------------------------------------- printf
function padTo(s, width, left, zero) {
  if (s.length >= width) return s;
  if (left) return s + ' '.repeat(width - s.length);
  if (zero) {
    var sign = (s[0] === '-' || s[0] === '+' || s[0] === ' ') ? s[0] : '';
    var rest = sign ? s.slice(1) : s;
    var pre = '';
    if (/^0[xX]/.test(rest)) { pre = rest.slice(0, 2); rest = rest.slice(2); }
    return sign + pre + '0'.repeat(width - s.length) + rest;
  }
  return ' '.repeat(width - s.length) + s;
}
// exactDec is a finite a > 0 as its exact decimal digits d (no leading
// zero) and the count p of digits before the point (may be <= 0).
var f64buf = new DataView(new ArrayBuffer(8));
function exactDec(a) {
  f64buf.setFloat64(0, a);
  var hi = f64buf.getUint32(0), lo = f64buf.getUint32(4);
  var ex = (hi >>> 20) & 2047;
  var m = (BigInt(hi & 0xfffff) << 32n) | BigInt(lo);
  if (ex === 0) ex = 1; else m |= 1n << 52n;
  var e = ex - 1075, d;
  if (e >= 0) { d = (m << BigInt(e)).toString(); return { d: d, p: d.length }; }
  d = (m * 5n ** BigInt(-e)).toString();
  var p = d.length + e;
  d = d.replace(/0+$/, '');
  return { d: d, p: p };
}
// roundDec keeps the first keep digits of x, rounding half to even on
// the exact value.
function roundDec(x, keep) {
  var d = x.d, p = x.p;
  if (keep >= d.length) return { d: d, p: p };
  if (keep < 0) return { d: '', p: p };
  var next = d.charCodeAt(keep) - 48;
  var rest = d.length > keep + 1;
  var last = keep > 0 ? d.charCodeAt(keep - 1) - 48 : 0;
  var up = next > 5 || (next === 5 && (rest || (last & 1) === 1));
  d = d.slice(0, keep);
  if (up) {
    var i = d.length - 1, arr = d.split('');
    while (i >= 0 && arr[i] === '9') { arr[i] = '0'; i--; }
    if (i < 0) { arr.unshift('1'); p++; } else { arr[i] = String.fromCharCode(arr[i].charCodeAt(0) + 1); }
    d = arr.join('');
  }
  return { d: d, p: p };
}
function digitAt(x, i) { return i >= 0 && i < x.d.length ? x.d[i] : '0'; }
function fixedOf(a, prec) {
  var x = { d: '', p: 1 };
  if (a !== 0) { var e = exactDec(a); x = roundDec(e, e.p + prec); }
  var ip = '';
  for (var i = 0; i < x.p; i++) ip += digitAt(x, i);
  if (ip === '') ip = '0';
  var fp = '';
  for (var j = 0; j < prec; j++) fp += digitAt(x, x.p + j);
  return prec > 0 ? ip + '.' + fp : ip;
}
function expOf(a, prec) {
  var x = a === 0 ? { d: '', p: 1 } : roundDec(exactDec(a), prec + 1);
  var s = digitAt(x, 0);
  if (prec > 0) { s += '.'; for (var i = 1; i <= prec; i++) s += digitAt(x, i); }
  var X = a === 0 ? 0 : x.p - 1;
  return s + 'e' + (X < 0 ? '-' : '+') + (Math.abs(X) < 10 ? '0' : '') + Math.abs(X);
}
function fmtFloat(v, conv, prec, alt) {
  var lc = conv.toLowerCase();
  var s;
  if (!isFinite(v)) {
    s = isNaN(v) ? 'nan' : (v < 0 ? '-inf' : 'inf');
    return conv === lc ? s : s.toUpperCase();
  }
  if (prec < 0) prec = 6;
  var neg = v < 0 || (v === 0 && 1 / v < 0);
  var a = Math.abs(v);
  // JS rounds to nearest like C, except at an exact tie (half up, where C
  // rounds half to even): only a double whose binary exponent is small
  // can sit exactly on a tie at these precisions
  f64buf.setFloat64(0, a);
  var bexp = ((f64buf.getUint32(0) >>> 20) & 2047) - 1075;
  var tieFree = prec <= 40 && (bexp < -140 || bexp > 140);
  if (lc === 'f' && tieFree && a < 1e21) {
    s = a.toFixed(prec);
    if (alt && prec === 0) s += '.';
  } else if (lc === 'e' && tieFree) {
    s = a.toExponential(prec).replace(/e([+-])(\d)$/, 'e$10$2');
    if (alt && prec === 0) s = s.replace('e', '.e');
  } else if (lc === 'f') {
    s = fixedOf(a, prec);
    if (alt && prec === 0) s += '.';
  } else if (lc === 'e') {
    s = expOf(a, prec);
    if (alt && prec === 0) s = s.replace('e', '.e');
  } else { // g
    var P = prec === 0 ? 1 : prec;
    if (tieFree) {
      var X = a === 0 ? 0 : parseInt(a.toExponential(P - 1).split('e')[1], 10);
      s = (P > X && X >= -4 && a < 1e21) ? a.toFixed(P - 1 - X) : a.toExponential(P - 1).replace(/e([+-])(\d)$/, 'e$10$2');
    } else {
      var X2 = a === 0 ? 0 : roundDec(exactDec(a), P).p - 1;
      s = (P > X2 && X2 >= -4) ? fixedOf(a, P - 1 - X2) : expOf(a, P - 1);
    }
    if (!alt) {
      if (s.indexOf('e') >= 0) {
        var parts = s.split('e');
        if (parts[0].indexOf('.') >= 0) parts[0] = parts[0].replace(/\.?0+$/, '');
        s = parts[0] + 'e' + parts[1];
      } else if (s.indexOf('.') >= 0) {
        s = s.replace(/\.?0+$/, '');
      }
    }
  }
  if (conv !== lc) s = s.toUpperCase();
  return (neg ? '-' : '') + s;
}
// format is C's printf over a format string at fmt and variadic slots at va.
function format(fmt, va) {
  var f = cstr(fmt), out = '', i = 0, slot = 0;
  function nextI64() { var x = rdI64(va + 8 * slot); slot++; return x; }
  function nextF64() { var x = rdF64(va + 8 * slot); slot++; return x; }
  while (i < f.length) {
    var c = f[i++];
    if (c !== '%') { out += c; continue; }
    if (f[i] === '%') { out += '%'; i++; continue; }
    var left = false, plus = false, space = false, zero = false, alt = false;
    for (;;) {
      var fl = f[i];
      if (fl === '-') left = true; else if (fl === '+') plus = true; else if (fl === ' ') space = true;
      else if (fl === '0') zero = true; else if (fl === '#') alt = true; else break;
      i++;
    }
    var width = 0, prec = -1;
    if (f[i] === '*') { width = Number(BigInt.asIntN(32, nextI64())); i++; if (width < 0) { left = true; width = -width; } }
    else while (f[i] >= '0' && f[i] <= '9') width = width * 10 + (f.charCodeAt(i++) - 48);
    if (f[i] === '.') {
      i++; prec = 0;
      if (f[i] === '*') { prec = Number(BigInt.asIntN(32, nextI64())); i++; }
      else while (f[i] >= '0' && f[i] <= '9') prec = prec * 10 + (f.charCodeAt(i++) - 48);
    }
    var len = '';
    while ('hlLqjzt'.indexOf(f[i]) >= 0 && i < f.length) len += f[i++];
    var conv = f[i++], s = '';
    switch (conv) {
      case 'd': case 'i': {
        var v = nextI64();
        if (len === '' || len === 'h' || len === 'hh') v = BigInt.asIntN(len === 'hh' ? 8 : len === 'h' ? 16 : 32, v);
        s = (v < 0n ? -v : v).toString();
        if (prec >= 0) { s = s.padStart(prec, '0'); if (prec === 0 && v === 0n) s = ''; zero = false; }
        s = (v < 0n ? '-' : plus ? '+' : space ? ' ' : '') + s;
        break;
      }
      case 'u': case 'x': case 'X': case 'o': {
        var u = nextI64();
        u = BigInt.asUintN(len === '' ? 32 : len === 'h' ? 16 : len === 'hh' ? 8 : 64, u);
        s = u.toString(conv === 'u' ? 10 : conv === 'o' ? 8 : 16);
        if (conv === 'X') s = s.toUpperCase();
        if (prec >= 0) { s = s.padStart(prec, '0'); if (prec === 0 && u === 0n) s = ''; zero = false; }
        if (alt && u !== 0n) { if (conv === 'x') s = '0x' + s; else if (conv === 'X') s = '0X' + s; else if (conv === 'o') s = '0' + s; }
        break;
      }
      case 'p': s = '0x' + BigInt.asUintN(32, nextI64()).toString(16); break;
      case 'c': s = String.fromCharCode(Number(nextI64() & 255n)); break;
      case 's': {
        var p = Number(BigInt.asUintN(32, nextI64()));
        s = p === 0 ? '(null)' : cstr(p);
        if (prec >= 0) s = s.slice(0, prec);
        zero = false;
        break;
      }
      case 'f': case 'F': case 'e': case 'E': case 'g': case 'G': case 'a': case 'A': {
        var d = nextF64();
        if (conv === 'a' || conv === 'A') { s = d.toString(16); break; }
        s = fmtFloat(d, conv, prec, alt);
        if (s[0] !== '-' && (plus || space)) s = (plus ? '+' : ' ') + s;
        if (!isFinite(d)) zero = false;
        break;
      }
      case 'n': slot++; break;
      default: s = '%' + (conv || '');
    }
    out += padTo(s, width, left, zero && !left);
  }
  return out;
}
function putStr(buf, n, s) {
  var b = utf8e.encode(s);
  if (n > 0) {
    views();
    var k = Math.min(b.length, n - 1);
    u8.set(b.subarray(0, k), buf >>> 0);
    u8[(buf >>> 0) + k] = 0;
  }
  return b.length;
}

// ---------------------------------------------------------------- strtod
var floatRe = /^[ \t\n\v\f\r]*([+-]?)(?:(inf(?:inity)?)|(nan)(?:\([0-9A-Za-z_]*\))?|0[xX]((?:[0-9a-fA-F]+\.?[0-9a-fA-F]*|\.[0-9a-fA-F]+)(?:[pP][+-]?[0-9]+)?)|((?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?))/i;
function hexFloat(s) {
  var m = /^([0-9a-fA-F]*)\.?([0-9a-fA-F]*)(?:[pP]([+-]?[0-9]+))?$/.exec(s);
  var v = 0, i;
  for (i = 0; i < m[1].length; i++) v = v * 16 + parseInt(m[1][i], 16);
  var sc = 1 / 16;
  for (i = 0; i < m[2].length; i++) { v += parseInt(m[2][i], 16) * sc; sc /= 16; }
  return v * Math.pow(2, m[3] ? parseInt(m[3], 10) : 0);
}
function strtod(p, endp) {
  views(); p >>>= 0;
  var e = p; while (u8[e] !== 0 && e - p < 4096) e++;
  var s = String.fromCharCode.apply(null, u8.subarray(p, e));
  var m = floatRe.exec(s), v = 0, used = 0;
  if (m) {
    used = m[0].length;
    if (m[2]) v = Infinity; else if (m[3]) v = NaN; else if (m[4] !== undefined) v = hexFloat(m[4]); else v = parseFloat(m[5]);
    if (m[1] === '-') v = -v;
  }
  if (endp >>> 0) wrPtr(endp, p + used);
  return v;
}

// ---------------------------------------------------------------- time
var t0 = (typeof performance === 'object') ? performance.now() : Date.now();
var epoch0 = Date.now() * 1e6;
function monoNs() {
  if (isNode) return process.hrtime.bigint();
  return BigInt(Math.round((performance.now() - t0) * 1e6)) + 1000000000n;
}
var sleepCell = (typeof SharedArrayBuffer === 'function') ? new Int32Array(new SharedArrayBuffer(4)) : null;
function sleepMs(ms) {
  exitRequested();
  if (ms <= 0) return;
  if (sleepCell && (isNode || typeof importScripts === 'function')) { Atomics.wait(sleepCell, 0, 0, ms); return; }
  var end = Date.now() + ms; while (Date.now() < end) { /* the main thread cannot block */ }
}

// ---------------------------------------------------------------- the C library
var keys = [], nextKey = 1;
function unsupported(name) {
  return function () { throw new Error('bismuth web runtime: ' + name + ' is not available on the web'); };
}
var env = {
  write: function (fd, buf, n) {
    n = N(n);
    var h = fdOf(fd);
    if (h) {
      if (h.nfd !== undefined) {
        try {
          var w = nodeFs.writeSync(h.nfd, bytes(buf, n), 0, n, h.append ? null : h.pos);
          if (!h.append) h.pos += w;
          return BigInt(w);
        } catch (e) { return BigInt(failOf(e)); }
      }
      var mn = h.mem;
      if (h.append) h.pos = mn.size;
      mgrow(mn, h.pos + n);
      if (h.pos > mn.size) mn.data.fill(0, mn.size, h.pos);
      mn.data.set(bytes(buf, n), h.pos);
      h.pos += n; if (h.pos > mn.size) mn.size = h.pos;
      mn.mtime = Date.now();
      return BigInt(n);
    }
    if (fd === 1 || fd === 2) {
      var b = bytes(buf, n);
      if (isNode) { nodeFs.writeSync(fd, b); return BigInt(n); }
      emit(fd, outDec[fd - 1].decode(b.slice(), { stream: true }));
      return BigInt(n);
    }
    return -1n;
  },
  read: function (fd, buf, n) {
    n = N(n);
    var h = fdOf(fd);
    if (h) {
      if (h.nfd !== undefined) {
        try { var r = nodeFs.readSync(h.nfd, bytes(buf, n), 0, n, h.pos); h.pos += r; return BigInt(r); }
        catch (e) { return BigInt(failOf(e)); }
      }
      if (h.mem.kind === 'dir') return BigInt(fail(ERR.EISDIR));
      var k = Math.max(0, Math.min(n, h.mem.size - h.pos));
      views(); u8.set(h.mem.data.subarray(h.pos, h.pos + k), buf >>> 0);
      h.pos += k;
      return BigInt(k);
    }
    if (fd === 0 && isNode) {
      try { return BigInt(nodeFs.readSync(0, bytes(buf, n), 0, n, null)); } catch (e) { return e.code === 'EAGAIN' ? -1n : 0n; }
    }
    return 0n;
  },
  isatty: function (fd) { return isNode ? (nodeTty.isatty(fd) ? 1 : 0) : 0; },
  snprintf: function (buf, n, fmt, va) { return putStr(buf, N(n), format(fmt, va)); },
  printf: function (fmt, va) { var s = format(fmt, va); emit(1, s); return utf8e.encode(s).length; },
  strtod: strtod,
  abort: function () { flush(); throw new BiExit(134); },
  exit: function (code) { throw new BiExit(code); },
  _exit: function (code) { throw new BiExit(code); },
  clock_gettime: function (clk, ts) {
    var ns = clk === 0 ? BigInt(Date.now()) * 1000000n : monoNs();
    wrI64(ts, ns / 1000000000n); wrI64(ts + 8, ns % 1000000000n);
    return 0;
  },
  nanosleep: function (req) {
    var ms = Number(rdI64(req)) * 1000 + Number(rdI64(req + 8)) / 1e6;
    sleepMs(ms);
    return 0;
  },
  sched_yield: function () { return 0; },
  sysconf: function (name) {
    if (name === 30) return BigInt(OSPAGE);     // _SC_PAGESIZE
    if (name === 84 || name === 83) return 1n;  // _SC_NPROCESSORS_ONLN/CONF
    return -1n;
  },
  sched_getaffinity: function () { return -1; },
  // one thread: locks are free, keys a table
  pthread_mutex_init: function () { return 0; },
  pthread_mutex_lock: function () { return 0; },
  pthread_mutex_unlock: function () { return 0; },
  pthread_cond_init: function () { return 0; },
  pthread_cond_broadcast: function () { return 0; },
  pthread_cond_signal: function () { return 0; },
  pthread_cond_wait: unsupported('waiting on a condition (one thread, nothing to wake it)'),
  pthread_cond_timedwait: function (cv, mu, abs) {
    var ns = rdI64(abs) * 1000000000n + rdI64(abs + 8);
    var now = BigInt(Date.now()) * 1000000n;
    if (ns > now) sleepMs(Number(ns - now) / 1e6);
    return 110; // ETIMEDOUT
  },
  pthread_key_create: function (k) { var id = nextKey++; keys[id] = 0; wrI32(k, id); return 0; },
  pthread_getspecific: function (k) { return keys[Number(k)] | 0; },
  pthread_setspecific: function (k, v) { keys[Number(k)] = v; return 0; },
  pthread_attr_init: function () { return 0; },
  pthread_attr_setstacksize: function () { return 0; },
  pthread_attr_destroy: function () { return 0; },
  pthread_detach: function () { return 0; },
  pthread_create: unsupported('a thread'),
  mmap: function (addr, len, prot, flags, fd, off) {
    if (fd !== -1) return -1;
    var a = mapRun(N(len));
    return a;
  },
  munmap: function (addr, len) {
    if ((addr >>> 0) % OSPAGE !== 0) { setErrno(ERR.EINVAL); return -1; }
    unmapRun(addr, N(len)); return 0;
  },
  madvise: function (addr, len, advice) {
    if (advice === 4) { views(); u8.fill(0, addr >>> 0, (addr >>> 0) + N(len)); } // MADV_DONTNEED: reads as zero
    return 0;
  },
  mprotect: function () { return 0; },
  mincore: function (addr, len, vec) { views(); u8.fill(1, vec >>> 0, (vec >>> 0) + Math.ceil(N(len) / OSPAGE)); return 0; },
  getrandom: function (buf, n) { fillRandom(buf, N(n)); return n; },
  getentropy: function (buf, n) { fillRandom(buf, N(n)); return 0; },
  syscall: function (nr, a) {
    if (nr === 318n) { fillRandom(N(a), N(arguments[2])); return arguments[2]; } // getrandom
    return -38n; // ENOSYS
  },
  getenv: function (name) { return 0; },
  _setjmp: function () { return 0; },
  _longjmp: unsupported('longjmp (a recovered panic or a task switch)'),
  getcontext: unsupported('a task (ucontext)'),
  makecontext: unsupported('a task (ucontext)'),
  setcontext: unsupported('a task (ucontext)'),
};
function fillRandom(p, n) {
  var b = bytes(p, n);
  if (typeof crypto === 'object' && crypto.getRandomValues) {
    // not into a shared memory's bytes, which browsers refuse
    for (var i = 0; i < n; i += 65536) {
      var t = new Uint8Array(Math.min(n, i + 65536) - i);
      crypto.getRandomValues(t);
      b.set(t, i);
    }
  } else if (isNode) {
    require('crypto').randomFillSync(b);
  }
}

// ---------------------------------------------------------------- C heap (malloc)
// Size classes of 16 << k bytes, each block led by 16 bytes holding its
// class; blocks over 1 MiB are pages of their own. A free block holds the
// next free block of its class (RS words 3 + k: the first).
function cMalloc(n) {
  n = Math.max(1, n);
  if (n > 1048576 - 16) {
    var big = mapRun(n + 16);
    if (big < 0) return 0;
    wrI32(big, -1); wrI32(big + 4, Math.ceil((n + 16) / OSPAGE) * OSPAGE);
    return big + 16;
  }
  var k = 0; while ((16 << k) < n) k++;
  rtLock();
  try {
    var p = rsGet(3 + k);
    if (p !== 0) { rsSet(3 + k, rd32(p)); u8.fill(0, p, p + (16 << k)); return p; }
    var size = (16 << k) + 16;
    if (rsGet(21) < size) {
      var c = mapRunLocked(1048576 + 16 + (16 << 16)); // room for the largest class
      if (c < 0) return 0;
      rsSet(20, c); rsSet(21, 1048576 + 16 + (16 << 16));
    }
    var b = rsGet(20); rsSet(20, b + size); rsSet(21, rsGet(21) - size);
    wr32(b, k);
    return b + 16;
  } finally { rtUnlock(); }
}
function cFree(p) {
  p >>>= 0;
  if (p === 0) return;
  views();
  var k = dv.getInt32(p - 16, true);
  if (k === -1) { unmapRun(p - 16, dv.getInt32(p - 12, true)); return; }
  rtLock();
  wr32(p, rsGet(3 + k)); rsSet(3 + k, p);
  rtUnlock();
}
function cSize(p) {
  views();
  var k = dv.getInt32((p >>> 0) - 16, true);
  return k === -1 ? dv.getInt32((p >>> 0) - 12, true) - 16 : (16 << k);
}
function cRealloc(p, n) {
  if ((p >>> 0) === 0) return cMalloc(n);
  if (n <= cSize(p)) return p;
  var q = cMalloc(n);
  if (q === 0) return 0;
  views(); u8.copyWithin(q, p >>> 0, (p >>> 0) + cSize(p));
  cFree(p);
  return q;
}
function cString(s) {
  var b = utf8e.encode(s), p = cMalloc(b.length + 1);
  views(); u8.set(b, p); u8[p + b.length] = 0;
  return p;
}

// ---------------------------------------------------------------- errno
var errnoCell = 0;
var ERR = { EPERM: 1, ENOENT: 2, EIO: 5, EBADF: 9, EAGAIN: 11, ENOMEM: 12, EACCES: 13, EEXIST: 17, EXDEV: 18, ENOTDIR: 20,
  EISDIR: 21, EINVAL: 22, EMFILE: 24, ENOSPC: 28, ESPIPE: 29, EROFS: 30, EPIPE: 32, ENAMETOOLONG: 36, ENOSYS: 38,
  ENOTEMPTY: 39, ELOOP: 40, ENOTSUP: 95, ETIMEDOUT: 110 };
var ERRMSG = { 1: 'Operation not permitted', 2: 'No such file or directory', 5: 'Input/output error', 9: 'Bad file descriptor',
  11: 'Resource temporarily unavailable', 12: 'Cannot allocate memory', 13: 'Permission denied', 17: 'File exists',
  18: 'Invalid cross-device link', 20: 'Not a directory', 21: 'Is a directory', 22: 'Invalid argument', 24: 'Too many open files',
  28: 'No space left on device', 29: 'Illegal seek', 30: 'Read-only file system', 32: 'Broken pipe', 36: 'File name too long',
  38: 'Function not implemented', 39: 'Directory not empty', 40: 'Too many levels of symbolic links', 95: 'Operation not supported',
  110: 'Connection timed out' };
function setErrno(e) { if (errnoCell) wrI32(errnoCell, e); }
function fail(e, r) { setErrno(e); return r === undefined ? -1 : r; }
function failOf(err, r) { return fail(ERR[err && err.code] || ERR.EIO, r); }

// ---------------------------------------------------------------- environment
var ENV = {};
if (isNode) { Object.keys(process.env).forEach(function (k) { ENV[k] = process.env[k]; }); }
else { ENV = { HOME: '/home/web_user', USER: 'web_user', LOGNAME: 'web_user', PATH: '/', PWD: '/', LANG: 'C.UTF-8', TMPDIR: '/tmp' }; }
if (B.environment) { Object.keys(B.environment).forEach(function (k) { ENV[k] = B.environment[k]; }); }
var envStrs = {}, environCell = 0;
function buildEnviron() {
  var keys = Object.keys(ENV);
  var arr = cMalloc(8 * (keys.length + 1));
  keys.forEach(function (k, i) { wrPtr(arr + 8 * i, cString(k + '=' + ENV[k])); });
  wrPtr(arr + 8 * keys.length, 0);
  if (!environCell) environCell = cMalloc(8);
  wrPtr(environCell, arr);
}

// ---------------------------------------------------------------- files
// node: the real file system, through descriptors of this table; the
// browser: an in-memory one (MEMFS), with /tmp and a home directory.
var cwd = isNode ? process.cwd() : '/home/web_user';
function absPath(p) {
  if (p[0] !== '/') p = cwd + '/' + p;
  var out = [];
  p.split('/').forEach(function (seg) {
    if (seg === '' || seg === '.') return;
    if (seg === '..') out.pop(); else out.push(seg);
  });
  return '/' + out.join('/');
}
var inoNext = 2;
function mnode(kind, mode) { return { kind: kind, mode: mode, data: new Uint8Array(0), size: 0, ino: inoNext++, kids: kind === 'dir' ? new Map() : null, mtime: Date.now(), atime: Date.now(), target: '' }; }
var mroot = mnode('dir', 493);
['tmp', 'home', 'home/web_user', 'dev'].forEach(function (d) { mlookup('/' + d, true, true); });
function mlookup(path, create, dir) {
  var parts = absPath(path).split('/').filter(Boolean), n = mroot, depth = 0;
  for (var i = 0; i < parts.length; i++) {
    if (n.kind === 'link') { n = mlookup(n.target); if (!n) return null; }
    if (n.kind !== 'dir') return null;
    var k = n.kids.get(parts[i]);
    if (!k) {
      if (!create || i !== parts.length - 1 && !dir) return null;
      k = mnode(dir || i !== parts.length - 1 ? 'dir' : 'file', dir || i !== parts.length - 1 ? 493 : 420);
      n.kids.set(parts[i], k);
    }
    n = k;
    if (++depth > 64) return null;
  }
  return n;
}
function mparent(path) {
  var a = absPath(path), i = a.lastIndexOf('/');
  return { dir: mlookup(a.slice(0, i) || '/'), name: a.slice(i + 1) };
}
var fds = [null, null, null], fdFree = [];
function newFd(h) { var fd = fdFree.length ? fdFree.pop() : fds.length; fds[fd] = h; return fd; }
function fdOf(fd) { return fd >= 3 && fd < fds.length ? fds[fd] : null; }

function statInto(buf, st) {
  views();
  u8.fill(0, buf >>> 0, (buf >>> 0) + 256);
  dv.setUint32(buf, 2047, true);
  dv.setUint32(buf + 4, 4096, true);
  dv.setUint32(buf + 16, st.nlink, true);
  dv.setUint32(buf + 20, st.uid, true);
  dv.setUint32(buf + 24, st.gid, true);
  dv.setUint16(buf + 28, st.mode, true);
  dv.setBigUint64(buf + 32, BigInt(st.ino), true);
  dv.setBigUint64(buf + 40, BigInt(st.size), true);
  dv.setBigUint64(buf + 48, (BigInt(st.size) + 511n) / 512n, true);
  [[64, st.atimeNs], [80, st.mtimeNs], [96, st.mtimeNs], [112, st.mtimeNs]].forEach(function (t) {
    var ns = BigInt(t[1]);
    dv.setBigInt64(buf + t[0], ns / 1000000000n, true);
    dv.setUint32(buf + t[0] + 8, Number(ns % 1000000000n), true);
  });
  dv.setUint32(buf + 136, Number(BigInt(st.dev) >> 32n) >>> 0, true);
  dv.setUint32(buf + 140, Number(BigInt(st.dev) & 0xffffffffn), true);
}
function nodeSt(s) {
  return { nlink: Number(s.nlink), uid: Number(s.uid), gid: Number(s.gid), mode: Number(s.mode), ino: s.ino, size: s.size,
    atimeNs: s.atimeNs, mtimeNs: s.mtimeNs, dev: s.dev };
}
function memSt(n) {
  var type = n.kind === 'dir' ? 0o040000 : n.kind === 'link' ? 0o120000 : 0o100000;
  return { nlink: 1, uid: 0, gid: 0, mode: type | n.mode, ino: n.ino, size: n.kind === 'link' ? n.target.length : n.size,
    atimeNs: BigInt(n.atime) * 1000000n, mtimeNs: BigInt(n.mtime) * 1000000n, dev: 1 };
}
function mgrow(n, size) {
  if (size > n.data.length) { var d = new Uint8Array(Math.max(size, n.data.length * 2)); d.set(n.data.subarray(0, n.size)); n.data = d; }
}

var posix = {
  __errno_location: function () { return errnoCell; },
  malloc: function (n) { return cMalloc(N(n)); },
  calloc: function (a, b) { return cMalloc(N(a) * N(b)); },
  realloc: function (p, n) { return cRealloc(p, N(n)); },
  free: function (p) { cFree(p); },
  getenv: function (name) {
    var k = cstr(name);
    if (!(k in ENV)) return 0;
    var key = k + '=' + ENV[k];
    return envStrs[key] || (envStrs[key] = cString(ENV[k]));
  },
  setenv: function (name, val, over) { var k = cstr(name); if (over || !(k in ENV)) ENV[k] = cstr(val); buildEnviron(); return 0; },
  unsetenv: function (name) { delete ENV[cstr(name)]; buildEnviron(); return 0; },
  dlsym: function (h, name) { return cstr(name) === 'environ' ? environCell : 0; },
  dlopen: function () { return 0; },
  dlerror: function () { return 0; },
  getcwd: function (buf, size) {
    var b = utf8e.encode(cwd);
    if (b.length + 1 > N(size)) return fail(ERR.ERANGE || 34, 0);
    views(); u8.set(b, buf >>> 0); u8[(buf >>> 0) + b.length] = 0;
    return buf;
  },
  chdir: function (p) {
    var a = absPath(cstr(p));
    if (isNode) { try { process.chdir(a); } catch (e) { return failOf(e); } cwd = a; return 0; }
    var n = mlookup(a); if (!n || n.kind !== 'dir') return fail(n ? ERR.ENOTDIR : ERR.ENOENT);
    cwd = a; return 0;
  },
  realpath: function (p, out) {
    var a;
    if (isNode) { try { a = nodeFs.realpathSync(absPath(cstr(p))); } catch (e) { return failOf(e, 0); } }
    else { a = absPath(cstr(p)); if (!mlookup(a)) return fail(ERR.ENOENT, 0); }
    if ((out >>> 0) === 0) return cString(a);
    putStr(out, 4096, a);
    return out;
  },
  open: function (p, flags, va) {
    var path = absPath(cstr(p)), mode = va ? Number(rdI64(va)) & 4095 : 420;
    var acc = flags & 3, creat = flags & 64, excl = flags & 128, trunc = flags & 512, append = flags & 1024, dir = flags & 65536;
    if (isNode) {
      try {
        var C = nodeFs.constants;
        var nf = acc | (creat ? C.O_CREAT : 0) | (excl ? C.O_EXCL : 0) | (trunc ? C.O_TRUNC : 0) | (append ? C.O_APPEND : 0) | (dir ? (C.O_DIRECTORY || 0) : 0);
        var nfd = nodeFs.openSync(path, nf, mode);
        return newFd({ nfd: nfd, pos: 0, append: !!append, path: path });
      } catch (e) { return failOf(e); }
    }
    var n = mlookup(path);
    if (n && creat && excl) return fail(ERR.EEXIST);
    if (!n) {
      if (!creat) return fail(ERR.ENOENT);
      var pp = mparent(path);
      if (!pp.dir || pp.dir.kind !== 'dir') return fail(ERR.ENOENT);
      n = mnode('file', mode); pp.dir.kids.set(pp.name, n);
    }
    while (n.kind === 'link') { n = mlookup(n.target); if (!n) return fail(ERR.ENOENT); }
    if (n.kind === 'dir' && acc !== 0) return fail(ERR.EISDIR);
    if (dir && n.kind !== 'dir') return fail(ERR.ENOTDIR);
    if (trunc && acc !== 0) { n.size = 0; n.mtime = Date.now(); }
    return newFd({ mem: n, pos: 0, append: !!append, path: path });
  },
  close: function (fd) {
    var h = fdOf(fd);
    if (!h) return fd <= 2 ? 0 : fail(ERR.EBADF);
    if (h.nfd !== undefined) { try { nodeFs.closeSync(h.nfd); } catch (e) { /* closed */ } }
    fds[fd] = null; fdFree.push(fd);
    return 0;
  },
  lseek: function (fd, off, whence) {
    var h = fdOf(fd); if (!h) return BigInt(fail(fd <= 2 ? ERR.ESPIPE : ERR.EBADF));
    var size = h.nfd !== undefined ? Number(nodeFs.fstatSync(h.nfd).size) : h.mem.size;
    var p = whence === 0 ? N(off) : whence === 1 ? h.pos + N(off) : size + N(off);
    if (p < 0) return BigInt(fail(ERR.EINVAL));
    h.pos = p;
    return BigInt(p);
  },
  fsync: function (fd) { var h = fdOf(fd); if (h && h.nfd !== undefined) { try { nodeFs.fsyncSync(h.nfd); } catch (e) { /* ok */ } } return 0; },
  ftruncate: function (fd, n) {
    var h = fdOf(fd); if (!h) return fail(ERR.EBADF);
    if (h.nfd !== undefined) { try { nodeFs.ftruncateSync(h.nfd, N(n)); } catch (e) { return failOf(e); } return 0; }
    mgrow(h.mem, N(n)); if (N(n) > h.mem.size) h.mem.data.fill(0, h.mem.size, N(n)); h.mem.size = N(n); return 0;
  },
  statx: function (dirfd, p, flags, mask, buf) {
    var path = cstr(p), follow = (flags & 256) === 0;
    if (path === '' && (flags & 4096)) { // AT_EMPTY_PATH: the descriptor
      var h = fdOf(dirfd);
      if (!h) {
        if (dirfd <= 2) { statInto(buf, { nlink: 1, uid: 0, gid: 0, mode: 0o020620, ino: dirfd + 1, size: 0, atimeNs: 0, mtimeNs: 0, dev: 0 }); return 0; }
        return fail(ERR.EBADF);
      }
      if (h.nfd !== undefined) { statInto(buf, nodeSt(nodeFs.fstatSync(h.nfd, { bigint: true }))); return 0; }
      statInto(buf, memSt(h.mem)); return 0;
    }
    var a = absPath(path);
    if (isNode) {
      try { statInto(buf, nodeSt(follow ? nodeFs.statSync(a, { bigint: true }) : nodeFs.lstatSync(a, { bigint: true }))); return 0; }
      catch (e) { return failOf(e); }
    }
    var n = follow ? mlookup(a) : (function () { var pp = mparent(a); return pp.dir && pp.dir.kids ? (pp.name === '' ? pp.dir : pp.dir.kids.get(pp.name)) : null; })();
    if (follow) while (n && n.kind === 'link') n = mlookup(n.target);
    if (!n) return fail(ERR.ENOENT);
    statInto(buf, memSt(n)); return 0;
  },
  access: function (p, mode) {
    var a = absPath(cstr(p));
    if (isNode) { try { nodeFs.accessSync(a, mode); return 0; } catch (e) { return failOf(e); } }
    return mlookup(a) ? 0 : fail(ERR.ENOENT);
  },
  unlink: function (p) {
    var a = absPath(cstr(p));
    if (isNode) { try { nodeFs.unlinkSync(a); return 0; } catch (e) { return failOf(e); } }
    var pp = mparent(a), n = pp.dir && pp.dir.kids && pp.dir.kids.get(pp.name);
    if (!n) return fail(ERR.ENOENT);
    if (n.kind === 'dir') return fail(ERR.EISDIR);
    pp.dir.kids.delete(pp.name); return 0;
  },
  mkdir: function (p, mode) {
    var a = absPath(cstr(p));
    if (isNode) { try { nodeFs.mkdirSync(a, { mode: mode }); return 0; } catch (e) { return failOf(e); } }
    var pp = mparent(a);
    if (!pp.dir || pp.dir.kind !== 'dir') return fail(ERR.ENOENT);
    if (pp.dir.kids.has(pp.name)) return fail(ERR.EEXIST);
    pp.dir.kids.set(pp.name, mnode('dir', mode & 4095)); return 0;
  },
  rmdir: function (p) {
    var a = absPath(cstr(p));
    if (isNode) { try { nodeFs.rmdirSync(a); return 0; } catch (e) { return failOf(e); } }
    var pp = mparent(a), n = pp.dir && pp.dir.kids && pp.dir.kids.get(pp.name);
    if (!n) return fail(ERR.ENOENT);
    if (n.kind !== 'dir') return fail(ERR.ENOTDIR);
    if (n.kids.size) return fail(ERR.ENOTEMPTY);
    pp.dir.kids.delete(pp.name); return 0;
  },
  rename: function (from, to) {
    var a = absPath(cstr(from)), b = absPath(cstr(to));
    if (isNode) { try { nodeFs.renameSync(a, b); return 0; } catch (e) { return failOf(e); } }
    var pa = mparent(a), n = pa.dir && pa.dir.kids && pa.dir.kids.get(pa.name);
    if (!n) return fail(ERR.ENOENT);
    var pb = mparent(b);
    if (!pb.dir || pb.dir.kind !== 'dir') return fail(ERR.ENOENT);
    pa.dir.kids.delete(pa.name); pb.dir.kids.set(pb.name, n); return 0;
  },
  symlink: function (target, p) {
    var t = cstr(target), a = absPath(cstr(p));
    if (isNode) { try { nodeFs.symlinkSync(t, a); return 0; } catch (e) { return failOf(e); } }
    var pp = mparent(a);
    if (!pp.dir || pp.dir.kind !== 'dir') return fail(ERR.ENOENT);
    if (pp.dir.kids.has(pp.name)) return fail(ERR.EEXIST);
    var n = mnode('link', 511); n.target = t[0] === '/' ? t : absPath(a.slice(0, a.lastIndexOf('/')) + '/' + t); n.text = t;
    pp.dir.kids.set(pp.name, n); return 0;
  },
  readlink: function (p, buf, n) {
    var a = absPath(cstr(p)), t;
    if (isNode) { try { t = nodeFs.readlinkSync(a); } catch (e) { return BigInt(failOf(e)); } }
    else {
      if (a === '/proc/self/exe') t = '/' + (B.programName || BI_WASM.replace(/\.wasm$/, ''));
      else { var pp = mparent(a), l = pp.dir && pp.dir.kids && pp.dir.kids.get(pp.name); if (!l || l.kind !== 'link') return BigInt(fail(l ? ERR.EINVAL : ERR.ENOENT)); t = l.text; }
    }
    var b = utf8e.encode(t), k = Math.min(b.length, N(n));
    views(); u8.set(b.subarray(0, k), buf >>> 0);
    return BigInt(k);
  },
  chmod: function (p, mode) {
    var a = absPath(cstr(p));
    if (isNode) { try { nodeFs.chmodSync(a, mode); return 0; } catch (e) { return failOf(e); } }
    var n = mlookup(a); if (!n) return fail(ERR.ENOENT); n.mode = mode & 4095; return 0;
  },
  chown: function () { return 0; },
  utimensat: function (dirfd, p, times, flags) {
    var a = absPath(cstr(p)), at = Date.now() / 1000, mt = at;
    if (times >>> 0) {
      at = Number(rdI64(times)) + Number(rdI64(times + 8)) / 1e9;
      mt = Number(rdI64(times + 16)) + Number(rdI64(times + 24)) / 1e9;
    }
    if (isNode) { try { nodeFs.utimesSync(a, at, mt); return 0; } catch (e) { return failOf(e); } }
    var n = mlookup(a); if (!n) return fail(ERR.ENOENT); n.atime = at * 1000; n.mtime = mt * 1000; return 0;
  },
  opendir: function (p) {
    var a = absPath(cstr(p)), names;
    if (isNode) { try { names = nodeFs.readdirSync(a, { withFileTypes: true }).map(function (d) { return [d.name, d.isDirectory() ? 4 : d.isSymbolicLink() ? 10 : d.isFile() ? 8 : 0]; }); } catch (e) { return failOf(e, 0); } }
    else {
      var n = mlookup(a); if (!n) return fail(ERR.ENOENT, 0); if (n.kind !== 'dir') return fail(ERR.ENOTDIR, 0);
      names = []; n.kids.forEach(function (k, name) { names.push([name, k.kind === 'dir' ? 4 : k.kind === 'link' ? 10 : 8]); });
    }
    names.unshift(['.', 4], ['..', 4]);
    var d = cMalloc(512);
    dirs.set(d, { names: names, i: 0 });
    return d;
  },
  readdir: function (d) {
    var h = dirs.get(d >>> 0); if (!h || h.i >= h.names.length) return 0;
    var e = h.names[h.i++], ent = (d >>> 0) + 16;
    views(); u8.fill(0, ent, ent + 280);
    dv.setBigUint64(ent, BigInt(h.i + 1), true);
    dv.setUint16(ent + 16, 280, true);
    u8[ent + 18] = e[1];
    putStr(ent + 19, 256, e[0]);
    return ent;
  },
  closedir: function (d) { dirs.delete(d >>> 0); cFree(d); return 0; },
  memchr: function (p, c, n) {
    views(); p >>>= 0; var end = p + N(n); c &= 255;
    for (var i = p; i < end; i++) if (u8[i] === c) return i;
    return 0;
  },
  strcmp: function (a, b) {
    views(); a >>>= 0; b >>>= 0;
    for (;;) { var x = u8[a++], y = u8[b++]; if (x !== y || x === 0) return x - y; }
  },
  strncmp: function (a, b, n) {
    views(); a >>>= 0; b >>>= 0; n = N(n);
    for (var i = 0; i < n; i++) { var x = u8[a + i], y = u8[b + i]; if (x !== y || x === 0) return x - y; }
    return 0;
  },
  strerror: function (e) { var k = 'E' + e; return envStrs[k] || (envStrs[k] = cString(ERRMSG[e] || ('Unknown error ' + e))); },
  strtoll: function (p, endp, base) {
    views(); var s = cstr(p), m = /^[ \t\n\v\f\r]*([+-]?)(0[xX])?([0-9a-zA-Z]*)/.exec(s);
    var b = base || (m[2] ? 16 : /^0[0-7]/.test(m[3]) ? 8 : 10), digits = '', i;
    if (b === 16 && !m[2] && /^0[xX]/.test(s.trim())) b = 16;
    for (i = 0; i < m[3].length; i++) { var dg = parseInt(m[3][i], 36); if (isNaN(dg) || dg >= b) break; digits += m[3][i]; }
    var v = 0n;
    for (i = 0; i < digits.length; i++) v = v * BigInt(b) + BigInt(parseInt(digits[i], 36));
    if (m[1] === '-') v = -v;
    if (endp >>> 0) wrPtr(endp, (p >>> 0) + (digits.length ? m[0].length - m[3].length + digits.length : 0));
    return BigInt.asIntN(64, v);
  },
  getpid: function () { return isNode ? process.pid : 1; },
  getppid: function () { return isNode ? process.ppid : 0; },
  getuid: function () { return isNode && process.getuid ? process.getuid() : 0; },
  geteuid: function () { return isNode && process.geteuid ? process.geteuid() : 0; },
  getgid: function () { return isNode && process.getgid ? process.getgid() : 0; },
  getegid: function () { return isNode && process.getegid ? process.getegid() : 0; },
  gethostname: function (buf, n) { putStr(buf, N(n), isNode ? require('os').hostname() : (typeof location === 'object' ? location.hostname : 'localhost') || 'localhost'); return 0; },
  uname: function (buf) {
    views(); u8.fill(0, buf >>> 0, (buf >>> 0) + 390);
    ['Linux', 'localhost', '6.0.0-web', '#1', 'wasm32', ''].forEach(function (f, i) { putStr(buf + 65 * i, 65, f); });
    return 0;
  },
  gettimeofday: function (tv) { var ms = Date.now(); wrI64(tv, Math.floor(ms / 1000)); wrI64(tv + 8, (ms % 1000) * 1000); return 0; },
  getrlimit: function (r, rl) { wrI64(rl, -1); wrI64(rl + 8, -1); return 0; },
  setrlimit: function () { return 0; },
  getrusage: function (who, ru) { views(); u8.fill(0, ru >>> 0, (ru >>> 0) + 144); return 0; },
  sysinfo: function () { return fail(ERR.ENOSYS); },
  fcntl: function () { return 0; },
  ioctl: function () { return fail(ERR.ENOTSUP); },
  poll: function (fds_, n) { return N(n); },
  pipe: function () { return fail(ERR.ENOSYS); },
  pipe2: function () { return fail(ERR.ENOSYS); },
  dup2: function () { return fail(ERR.ENOSYS); },
  signal: function () { return 0; },
  sigprocmask: function () { return 0; },
  sigemptyset: function () { return 0; },
  sigaddset: function () { return 0; },
  kill: function () { return fail(ERR.EPERM); },
  epoll_create1: unsupported('tasks and timers (the scheduler)'),
  readv: function (fd, iov, cnt) {
    var total = 0n;
    for (var i = 0; i < cnt; i++) {
      var base = Number(rdI64(iov + 16 * i)), len = rdI64(iov + 16 * i + 8);
      var r = env.read(fd, base, len); if (r < 0n) return total ? total : r;
      total += r; if (r < len) break;
    }
    return total;
  },
  writev: function (fd, iov, cnt) {
    var total = 0n;
    for (var i = 0; i < cnt; i++) {
      var r = env.write(fd, Number(rdI64(iov + 16 * i)), rdI64(iov + 16 * i + 8));
      if (r < 0n) return total ? total : r; total += r;
    }
    return total;
  },
  posix_spawnp: function () { return ERR.ENOSYS; },
  posix_spawn_file_actions_init: function () { return 0; },
  posix_spawn_file_actions_destroy: function () { return 0; },
  posix_spawn_file_actions_adddup2: function () { return 0; },
  posix_spawn_file_actions_addopen: function () { return 0; },
  posix_spawn_file_actions_addchdir_np: function () { return 0; },
  posix_spawn_file_actions_addinherit_np: function () { return 0; },
  posix_spawnattr_init: function () { return 0; },
  posix_spawnattr_destroy: function () { return 0; },
  posix_spawnattr_setflags: function () { return 0; },
  posix_spawnattr_setsigmask: function () { return 0; },
  posix_spawnattr_setsigdefault: function () { return 0; },
  waitpid: function () { return fail(10); }, // ECHILD
};
var dirs = new Map();
// the C math library
['sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sinh', 'cosh', 'tanh', 'asinh', 'acosh', 'atanh', 'exp', 'log', 'log10', 'log2',
  'cbrt', 'expm1', 'log1p'].forEach(function (n) {
  posix[n] = Math[n];
  posix[n + 'f'] = function (x) { return Math.fround(Math[n](x)); };
});
posix.exp2 = function (x) { return Math.pow(2, x); };
posix.exp2f = function (x) { return Math.fround(Math.pow(2, x)); };
posix.pow = Math.pow; posix.powf = function (a, b) { return Math.fround(Math.pow(a, b)); };
posix.atan2 = Math.atan2; posix.atan2f = function (a, b) { return Math.fround(Math.atan2(a, b)); };
posix.hypot = Math.hypot; posix.hypotf = function (a, b) { return Math.fround(Math.hypot(a, b)); };
posix.fmod = function (a, b) { return a % b; }; posix.fmodf = function (a, b) { return Math.fround(a % b); };
posix.ldexp = function (x, e) { return x * Math.pow(2, e); };
Object.keys(posix).forEach(function (k) { env[k] = posix[k]; });
B.env = env;

// ---------------------------------------------------------------- tasks
// Fibers on JavaScript Promise Integration: main and every fiber are
// suspendable calls (WebAssembly.promising), and the switches are imports
// that suspend them (WebAssembly.Suspending). The worker (main's thread
// running tasks) waits in __bi_fiber_switch_in until the fiber it resumed
// switches out (sched_web.bi).
// a thread's Worker runs its function straight through (it may block): no
// JSPI there
var JSPI = !isThread && typeof WebAssembly.Suspending === 'function' && typeof WebAssembly.promising === 'function';
var fiberResume = new Map();   // a switched-out fiber's address: what resumes it
var entries = new Map();       // a table slot: its promising function
var workerResolve = null, workerReject = null;
var idleWake = null, wakePending = false;
function needJspi(what) {
  throw new Error('bismuth web runtime: ' + what + ' needs JavaScript Promise Integration ' +
    '(Node 24 or later, Chrome 137 or later)');
}
function workerWait() {
  return new Promise(function (res, rej) { workerResolve = res; workerReject = rej; });
}
function workerWake(err) {
  var res = workerResolve, rej = workerReject;
  workerResolve = workerReject = null;
  if (err !== undefined) { if (rej) rej(err); } else if (res) res();
}
var suspending = {
  __bi_fiber_switch_in: function (f, entry, top, started) {
    if (!JSPI) needJspi('spawn');
    var w = workerWait();
    if (started) {
      var r = fiberResume.get(f);
      fiberResume.delete(f);
      r();
    } else {
      var fn = entries.get(entry);
      if (!fn) { fn = WebAssembly.promising(table.get(entry)); entries.set(entry, fn); }
      exports.__stack_pointer.value = top;
      fn().then(function () { workerWake(new Error('bismuth web runtime: a fiber returned')); },
        function (e) { workerWake(e); });
    }
    return w;
  },
  __bi_fiber_switch_out: function (f) {
    return new Promise(function (res) {
      fiberResume.set(f, res);
      workerWake();
    });
  },
  // __bi_idle waits up to ns nanoseconds (negative: until woken) for a
  // timer or the page
  __bi_idle: function (ns) {
    exitRequested();
    ns = Number(ns);
    if (wakePending || ns === 0) { wakePending = false; return; }
    if (!JSPI) { sleepMs(ns < 0 ? 1000 : ns / 1e6); return; }
    if (ns < 0 && isNode) {
      throw new Error('bismuth web runtime: every task waits and nothing is left to wake them');
    }
    return new Promise(function (res) {
      var t = ns > 0 ? setTimeout(done, Math.ceil(ns / 1e6)) : null;
      idleWake = done;
      function done() {
        if (t !== null) clearTimeout(t);
        idleWake = null;
        res();
      }
    });
  },
};
env.__bi_idle_wake = function () { if (idleWake) idleWake(); else wakePending = true; };
env.__bi_fiber_drop = function (f) { fiberResume.delete(f); };
env.__bi_sp_get = function () { return exports.__stack_pointer.value; };
env.__bi_sp_set = function (v) { exports.__stack_pointer.value = v; };

var win = null;   // the window (std.window), when the program opened one
// @section win
// ---------------------------------------------------------------- window
// std.window on the page: its canvas (Bismuth.canvas, or #canvas, or one
// made for it) is the window. Input events queue here as records of five
// 32-bit words (kind, a, b, x, y) that __bi_win_poll copies out
// (window_web.bi reads them); each wakes a program waiting for events.
var EVDEV = {
  Escape: 1, Digit1: 2, Digit2: 3, Digit3: 4, Digit4: 5, Digit5: 6, Digit6: 7, Digit7: 8, Digit8: 9, Digit9: 10, Digit0: 11,
  Minus: 12, Equal: 13, Backspace: 14, Tab: 15, KeyQ: 16, KeyW: 17, KeyE: 18, KeyR: 19, KeyT: 20, KeyY: 21, KeyU: 22,
  KeyI: 23, KeyO: 24, KeyP: 25, BracketLeft: 26, BracketRight: 27, Enter: 28, ControlLeft: 29, KeyA: 30, KeyS: 31,
  KeyD: 32, KeyF: 33, KeyG: 34, KeyH: 35, KeyJ: 36, KeyK: 37, KeyL: 38, Semicolon: 39, Quote: 40, Backquote: 41,
  ShiftLeft: 42, Backslash: 43, KeyZ: 44, KeyX: 45, KeyC: 46, KeyV: 47, KeyB: 48, KeyN: 49, KeyM: 50, Comma: 51,
  Period: 52, Slash: 53, ShiftRight: 54, NumpadMultiply: 55, AltLeft: 56, Space: 57, CapsLock: 58, F1: 59, F2: 60,
  F3: 61, F4: 62, F5: 63, F6: 64, F7: 65, F8: 66, F9: 67, F10: 68, NumLock: 69, ScrollLock: 70, Numpad7: 71,
  Numpad8: 72, Numpad9: 73, NumpadSubtract: 74, Numpad4: 75, Numpad5: 76, Numpad6: 77, NumpadAdd: 78, Numpad1: 79,
  Numpad2: 80, Numpad3: 81, Numpad0: 82, NumpadDecimal: 83, IntlBackslash: 86, F11: 87, F12: 88, NumpadEnter: 96,
  ControlRight: 97, NumpadDivide: 98, PrintScreen: 99, AltRight: 100, Home: 102, ArrowUp: 103, PageUp: 104,
  ArrowLeft: 105, ArrowRight: 106, End: 107, ArrowDown: 108, PageDown: 109, Insert: 110, Delete: 111, Pause: 119,
  MetaLeft: 125, MetaRight: 126, ContextMenu: 127,
};
var CURSORS = ['default', 'text', 'pointer', 'crosshair', 'ew-resize', 'ns-resize', 'nwse-resize', 'nesw-resize', 'move', 'not-allowed', 'wait', 'none'];
var f32cell = new Float32Array(1), i32cell = new Int32Array(f32cell.buffer);
function fbits(x) { f32cell[0] = x; return i32cell[0]; }
function winPush(kind, a, b, x, y) {
  win.q.push(kind, a | 0, b | 0, fbits(x || 0), fbits(y || 0));
  env.__bi_idle_wake();
}
function winMeasure() {
  var c = win.canvas, dpr = (typeof devicePixelRatio === 'number' && devicePixelRatio > 0) ? devicePixelRatio : 1;
  var w = Math.max(1, Math.round(c.clientWidth * dpr)), h = Math.max(1, Math.round(c.clientHeight * dpr));
  if (c.clientWidth === 0 || c.clientHeight === 0) { w = win.w0; h = win.h0; }
  if (c.width !== w) c.width = w;
  if (c.height !== h) c.height = h;
  if (dpr !== win.scale) { win.scale = dpr; winPush(11, 0, 0, dpr, 0); }
  if (w !== win.w || h !== win.h) { win.w = w; win.h = h; winPush(1, w, h); }
}
function winButton(b) { return b === 0 ? 0 : b === 2 ? 1 : b === 1 ? 2 : 3; }
env.__bi_win_open = function (w, h, title, tlen, out) {
  if (typeof document === 'undefined') return 0;
  var c = B.canvas || document.getElementById('canvas');
  if (!c) {
    c = document.createElement('canvas');
    c.style.width = w + 'px'; c.style.height = h + 'px';
    document.body.appendChild(c);
  }
  if (!c.hasAttribute('tabindex')) c.setAttribute('tabindex', '0');
  document.body.classList.add('gfx');
  document.title = utf8d.decode(bytes(title, tlen).slice());
  win = { canvas: c, q: [], w: -1, h: -1, w0: w, h0: h, scale: -1, text: false, locked: false, listeners: [] };
  winMeasure();
  win.q.length = 0;
  function on(t, kind, f, opts) { t.addEventListener(kind, f, opts); win.listeners.push([t, kind, f, opts]); }
  if (typeof ResizeObserver === 'function') {
    win.ro = new ResizeObserver(function () { if (win) winMeasure(); });
    win.ro.observe(c);
  } else {
    on(window, 'resize', function () { winMeasure(); });
  }
  on(c, 'keydown', function (e) {
    var code = EVDEV[e.code] || 0;
    winPush(2, code, e.repeat ? 1 : 0);
    var mod = e.ctrlKey || e.metaKey;
    if (win.text && !mod && e.key.length > 0 && Array.from(e.key).length === 1) winPush(10, e.key.codePointAt(0), 0);
    if (!(mod || e.code === 'F5' || e.code === 'F11' || e.code === 'F12')) e.preventDefault();
  });
  on(c, 'keyup', function (e) { winPush(3, EVDEV[e.code] || 0, 0); e.preventDefault(); });
  on(c, 'pointermove', function (e) {
    var dpr = win.scale > 0 ? win.scale : 1;
    if (win.locked) winPush(5, 0, 0, e.movementX * dpr, e.movementY * dpr);
    else winPush(4, 0, 0, e.offsetX * dpr, e.offsetY * dpr);
  });
  on(c, 'pointerdown', function (e) { c.focus(); winPush(6, winButton(e.button), 0); });
  on(c, 'pointerup', function (e) { winPush(7, winButton(e.button), 0); });
  on(c, 'wheel', function (e) {
    var k = e.deltaMode === 0 ? 100 : e.deltaMode === 1 ? 3 : 1;
    winPush(8, 0, 0, -e.deltaX / k, -e.deltaY / k);
    e.preventDefault();
  }, { passive: false });
  on(c, 'contextmenu', function (e) { e.preventDefault(); });
  on(c, 'focus', function () { winPush(9, 1, 0); });
  on(c, 'blur', function () { winPush(9, 0, 0); });
  on(document, 'pointerlockchange', function () { win.locked = document.pointerLockElement === c; });
  on(document, 'fullscreenchange', function () { winPush(13, document.fullscreenElement === c ? 1 : 0, 0); });
  c.focus();
  wrI32(out, win.w); wrI32(out + 4, win.h); views(); dv.setFloat32(out + 8, win.scale, true);
  return 1;
};
env.__bi_win_poll = function (buf, cap) {
  if (!win) return 0;
  var n = Math.min(cap, win.q.length / 5);
  views();
  for (var i = 0; i < n * 5; i++) dv.setInt32(buf + 4 * i, win.q[i], true);
  win.q.splice(0, n * 5);
  return n;
};
suspending.__bi_win_wait = function (ms) {
  if (win && win.q.length) return;
  return suspending.__bi_idle(Number(ms) * 1e6);
};
env.__bi_win_title = function (p, n) { if (typeof document !== 'undefined') document.title = utf8d.decode(bytes(p, n).slice()); };
env.__bi_win_cursor = function (k) { if (win) win.canvas.style.cursor = CURSORS[k] || 'default'; };
env.__bi_win_text = function (on) { if (win) win.text = !!on; };
env.__bi_win_lock = function (on) {
  if (!win) return 0;
  try {
    if (on) { var r = win.canvas.requestPointerLock(); if (r && r.catch) r.catch(function () {}); } else if (document.pointerLockElement) document.exitPointerLock();
  } catch (e) { return 0; }
  return 1;
};
env.__bi_win_fullscreen = function (on) {
  if (!win) return 0;
  try {
    var r = on ? win.canvas.requestFullscreen() : (document.fullscreenElement ? document.exitFullscreen() : null);
    if (r && r.catch) r.catch(function () {});
  } catch (e) { return 0; }
  return 1;
};
env.__bi_win_set_clipboard = function (p, n) {
  var s = utf8d.decode(bytes(p, n).slice());
  win.clip = s;
  if (typeof navigator === 'object' && navigator.clipboard) navigator.clipboard.writeText(s).catch(function () {});
};
// __bi_win_clipboard: the text the program last set (the page may not
// read the system clipboard without a paste); -1 when it set none
env.__bi_win_clipboard = function (buf, cap) {
  if (!win || win.clip === undefined) return -1;
  var b = utf8e.encode(win.clip);
  views(); u8.set(b.subarray(0, Math.min(cap, b.length)), buf);
  return b.length;
};
env.__bi_win_screen = function (out) {
  var dpr = (typeof devicePixelRatio === 'number' && devicePixelRatio > 0) ? devicePixelRatio : 1;
  var s = typeof screen === 'object' ? screen : { width: 1920, height: 1080 };
  wrI32(out, Math.round(s.width * dpr)); wrI32(out + 4, Math.round(s.height * dpr));
};
env.__bi_win_close = function () {
  if (!win) return;
  win.listeners.forEach(function (l) { l[0].removeEventListener(l[1], l[2], l[3]); });
  if (win.ro) win.ro.disconnect();
  document.body.classList.remove('gfx');
  win = null;
};
// @end win

// @section audio
// ---------------------------------------------------------------- audio
// std.audio on Web Audio (audio/audio_web.bi): one device, each period an
// AudioBuffer started at the frame the one before it ends at.
var A = null;
var AEVENTS = ['pointerdown', 'pointerup', 'touchend', 'keydown'];
env.__bi_audio_open = function (rate, channels) {
  var AC = typeof AudioContext === 'function' ? AudioContext : typeof webkitAudioContext === 'function' ? webkitAudioContext : null;
  if (!AC || A) return 0;
  var ctx;
  try { ctx = new AC({ sampleRate: rate, latencyHint: 'interactive' }); } catch (e) { return 0; }
  // a page may play once it has been clicked, touched or typed in, and a
  // phone stops it again when the page was away
  var wake = function () { if (ctx.state !== 'running' && ctx.state !== 'closed') ctx.resume().catch(function () {}); };
  AEVENTS.forEach(function (n) { addEventListener(n, wake, true); });
  wake();
  A = { ctx: ctx, rate: rate, channels: channels, next: 0, wake: wake };
  return 1;
};
function audioNow() { return Math.ceil(A.ctx.currentTime * A.rate); }
env.__bi_audio_waiting = function () { return Math.max(0, A.next - audioNow()); };
env.__bi_audio_write = function (p, frames) {
  if (A.ctx.state === 'closed') return;
  var b = A.ctx.createBuffer(A.channels, frames, A.rate);
  views();
  var src = new Float32Array(memory.buffer, p, frames * A.channels);
  for (var c = 0; c < A.channels; c++) {
    var d = b.getChannelData(c);
    for (var i = 0, k = c; i < frames; i++, k += A.channels) d[i] = src[k];
  }
  // (it ran dry, or starts: a little ahead of the clock, which moves on
  // while this is on its way)
  var now = audioNow();
  if (A.next < now) A.next = now + Math.ceil(A.rate / 100);
  var n = A.ctx.createBufferSource();
  n.buffer = b;
  n.connect(A.ctx.destination);
  n.start(A.next / A.rate);
  A.next += frames;
};
env.__bi_audio_close = function () {
  AEVENTS.forEach(function (n) { removeEventListener(n, A.wake, true); });
  A.ctx.close().catch(function () {});
  A = null;
};
// @end audio

// @section gpu
// ---------------------------------------------------------------- gpu
// std.gfx on WebGPU (gfx/sys_web.bi): objects live in a handle table, a
// pass arrives as one command list that is replayed here, and the
// waits a frame has (device, pipelines, readbacks, the next animation
// frame) suspend the program.
var G = null, gtext = '';
var GFMT = [null, null, 'rgba8unorm', 'bgra8unorm', 'r8unorm', 'rgba16float', 'rgba32float', 'depth32float', 'r16float',
  'rg16float', 'r32float', 'rg32float', 'rgba16unorm', 'rgba8unorm-srgb', 'bgra8unorm-srgb', 'depth16unorm',
  'depth24plus-stencil8', 'r32uint', 'bc1-rgba-unorm', 'bc3-rgba-unorm', 'bc5-rg-unorm', 'bc7-rgba-unorm'];
var GVFMT = [null, 'float32', 'float32x2', 'float32x3', 'float32x4', 'sint32', 'sint32x2', 'sint32x3', 'sint32x4',
  'uint32', 'uint32x2', 'uint32x3', 'uint32x4', 'unorm8x4', 'unorm8x2', 'snorm8x2', 'snorm8x4', 'uint8x2', 'uint8x4',
  'sint8x2', 'sint8x4', 'unorm16x2', 'unorm16x4', 'snorm16x2', 'snorm16x4', 'uint16x2', 'uint16x4', 'sint16x2',
  'sint16x4', 'float16x2', 'float16x4', 'unorm10-10-10-2'];
var GBF = ['zero', 'one', 'src', 'one-minus-src', 'src-alpha', 'one-minus-src-alpha', 'dst', 'one-minus-dst', 'dst-alpha',
  'one-minus-dst-alpha', 'src-alpha-saturated', 'constant', 'one-minus-constant'];
var GBO = ['add', 'subtract', 'reverse-subtract', 'min', 'max'];
var GCMP = ['never', 'less', 'equal', 'less-equal', 'greater', 'not-equal', 'greater-equal', 'always'];
var GTOP = ['triangle-list', 'triangle-strip', 'line-list', 'line-strip', 'point-list'];
var GWRAP = ['clamp-to-edge', 'repeat', 'mirror-repeat', 'clamp-to-edge'];
var GFEATURES = ['texture-compression-bc', 'float32-filterable', 'float32-blendable', 'indirect-first-instance',
  'depth-clip-control', 'rg11b10ufloat-renderable', 'texture-formats-tier1'];
var GLIMITS = ['maxTextureDimension2D', 'maxTextureArrayLayers', 'maxBindGroups', 'maxBindingsPerBindGroup',
  'maxDynamicUniformBuffersPerPipelineLayout', 'maxSampledTexturesPerShaderStage', 'maxSamplersPerShaderStage',
  'maxStorageBuffersPerShaderStage', 'maxUniformBuffersPerShaderStage', 'maxUniformBufferBindingSize',
  'maxStorageBufferBindingSize', 'maxVertexBuffers', 'maxBufferSize', 'maxVertexAttributes', 'maxColorAttachments',
  'maxComputeWorkgroupStorageSize', 'maxComputeInvocationsPerWorkgroup', 'maxComputeWorkgroupSizeX',
  'maxComputeWorkgroupSizeY', 'maxComputeWorkgroupSizeZ', 'maxComputeWorkgroupsPerDimension'];
function isBc(f) { return f >= 18 && f <= 21; }
function isDepthFmt(f) { return f === 7 || f === 15 || f === 16; }
function gput(o) { var h = G.free.length ? G.free.pop() : G.objs.length; G.objs[h] = o; o.id = ++G.made; return h; }
function gget(h) { return G.objs[h]; }
function gerr(msg) { gtext = msg; return 0; }
function gstr(p, n) { return utf8d.decode(bytes(p, n).slice()); }
function gwords(p, n) { views(); return new Uint32Array(memory.buffer.slice(p, p + 4 * n)); }
function align(x, a) { return Math.ceil(x / a) * a; }
env.__bi_gpu_text = function (buf, cap) {
  var b = utf8e.encode(gtext);
  views(); u8.set(b.subarray(0, Math.min(cap, b.length)), buf);
  return Math.min(cap, b.length);
};
suspending.__bi_gpu_open = function (windowed, samples, out) {
  if (typeof navigator !== 'object' || !navigator.gpu) {
    gtext = 'this ' + (isNode ? 'node' : 'browser') + ' has no WebGPU (navigator.gpu)';
    return -1;
  }
  if (windowed && !win) { gtext = 'no window: open the window first'; return -1; }
  // the program's devices share one GPUDevice (and its handles)
  if (G) {
    G.refs++;
    if (windowed && !gconfigure()) return -1;
    gtext = G.name;
    wrI32(out, G.format === 'rgba8unorm' ? 2 : 3);
    return 0;
  }
  return navigator.gpu.requestAdapter({ powerPreference: 'high-performance' }).then(function (ad) {
    if (!ad) { gtext = 'WebGPU has no adapter here'; return -1; }
    var feats = GFEATURES.filter(function (f) { return ad.features.has(f); });
    var limits = {};
    GLIMITS.forEach(function (k) { if (ad.limits[k] !== undefined) limits[k] = ad.limits[k]; });
    return ad.requestDevice({ requiredFeatures: feats, requiredLimits: limits }).then(function (dev) {
      G = { refs: 1, name: '', gpuMs: -1, frameT0: -1, adapter: ad, device: dev, queue: dev.queue, objs: [null], free: [], feats: new Set(feats), ctx: null,
        format: 'bgra8unorm', samples: samples, cur: null, msaa: null, depth: null, ring: null, ringSize: 0, ringGen: 0, enc: null, unif: null, unifAt: 0,
        made: 0, bgs: new Map(), nbgs: 0, bgls: new Map(), nbgl: 0, empty: new Map(), mips: new Map(), lost: false };
      dev.onuncapturederror = function (e) {
        var m = e.error && e.error.message ? e.error.message : String(e.error);
        emit(2, 'gfx: WebGPU: ' + m + '\n');
      };
      var g = G;
      dev.lost.then(function (info) {
        g.lost = true;
        if (info.reason !== 'destroyed' && !g.closed) emit(2, 'gfx: the WebGPU device was lost: ' + info.message + '\n');
      });
      if (windowed && !gconfigure()) return -1;
      var info = ad.info || {};
      G.name = gtext = [info.vendor, info.architecture, info.description].filter(function (x) { return x; }).join(' ') || 'a WebGPU adapter';
      wrI32(out, G.format === 'rgba8unorm' ? 2 : 3);
      return 0;
    });
  }).catch(function (e) { gtext = 'WebGPU: ' + (e && e.message ? e.message : e); return -1; });
};
env.__bi_gpu_supports = function (f, target) {
  if (isBc(f)) return !target && G.feats.has('texture-compression-bc') ? 1 : 0;
  if (f === 12) return G.feats.has('texture-formats-tier1') ? 1 : 0;
  if (target && f === 6 && !G.feats.has('float32-blendable')) return 1;
  return GFMT[f] ? 1 : 0;
};
// buffer usage bits: 1 vertex, 2 index, 4 storage, 8 indirect, 16 uniform
env.__bi_gpu_buffer = function (size, usage, data, n) {
  var u = GPUBufferUsage.COPY_DST | GPUBufferUsage.COPY_SRC;
  if (usage & 1) u |= GPUBufferUsage.VERTEX;
  if (usage & 2) u |= GPUBufferUsage.INDEX;
  if (usage & 4) u |= GPUBufferUsage.STORAGE;
  if (usage & 8) u |= GPUBufferUsage.INDIRECT;
  if (usage & 16) u |= GPUBufferUsage.UNIFORM;
  var sz = Math.max(4, align(size, 4));
  var b = G.device.createBuffer({ size: sz, usage: u, mappedAtCreation: n > 0 });
  if (n > 0) { new Uint8Array(b.getMappedRange()).set(bytes(data, n)); b.unmap(); }
  return gput({ buf: b, size: sz, usage: u, gen: 0 });
};
env.__bi_gpu_buffer_write = function (h, off, data, n) {
  var o = gget(h);
  gflush();
  if (off + n > o.size) {
    // a dynamic buffer outgrew itself: a bigger one takes its handle
    var sz = o.size;
    while (sz < off + n) sz *= 2;
    o.buf.destroy();
    o.buf = G.device.createBuffer({ size: sz, usage: o.usage });
    o.size = sz; o.gen++;
  }
  if ((n & 3) || (off & 3)) {
    var a = off & ~3, t = new Uint8Array(align(off + n, 4) - a);
    t.set(bytes(data, n), off - a);
    G.queue.writeBuffer(o.buf, a, t);
  } else if (n > 0) {
    views(); G.queue.writeBuffer(o.buf, off, memory.buffer, data, n);
  }
};
env.__bi_gpu_destroy = function (h) {
  var o = gget(h);
  if (!o) return;
  if (o.buf || o.tex || o.staging) gflush();
  if (o.buf) o.buf.destroy();
  if (o.tex) o.tex.destroy();
  if (o.staging) o.staging.destroy();
  G.objs[h] = null; G.free.push(h);
};
// texture flags: 1 render target, 2 storage; kind: 0 2d, 1 cube, 2 array
env.__bi_gpu_texture = function (w, h, f, flags, mips, samples, kind, layers) {
  var fmt = GFMT[f];
  var u = GPUTextureUsage.COPY_DST | GPUTextureUsage.COPY_SRC;
  if (samples === 1) u |= GPUTextureUsage.TEXTURE_BINDING;
  var renderable = !isBc(f);
  if ((flags & 1) || (mips > 1 && renderable && f !== 17 && !isDepthFmt(f))) u |= GPUTextureUsage.RENDER_ATTACHMENT;
  if (flags & 2) u |= GPUTextureUsage.STORAGE_BINDING;
  var t = G.device.createTexture({ size: { width: w, height: h, depthOrArrayLayers: layers }, format: fmt, usage: u,
    mipLevelCount: mips, sampleCount: samples, dimension: '2d' });
  var dim = kind === 1 ? 'cube' : kind === 2 ? '2d-array' : '2d';
  var o = { tex: t, w: w, h: h, f: f, fmt: fmt, kind: kind, layers: layers, mips: mips, gen: 0, rt: {} };
  o.view = t.createView({ dimension: dim, aspect: f === 16 ? 'depth-only' : 'all' });
  return gput(o);
};
function texCopySize(o, w, h, nlayers) {
  if (isBc(o.f)) { w = align(w, 4); h = align(h, 4); }
  return { width: w, height: h, depthOrArrayLayers: nlayers };
}
env.__bi_gpu_texture_write = function (h, x, y, w, hh, level, layer, nlayers, rowBytes, rows, data, n) {
  var o = gget(h);
  gflush();
  views();
  G.queue.writeTexture({ texture: o.tex, mipLevel: level, origin: { x: x, y: y, z: layer } }, memory.buffer,
    { offset: data, bytesPerRow: rowBytes, rowsPerImage: rows }, texCopySize(o, w, hh, nlayers));
};
// the view a pass draws into: one level and layer of a render target
function rtView(o, layer) {
  var v = o.rt[layer];
  if (!v) { v = o.rt[layer] = o.tex.createView({ dimension: '2d', baseArrayLayer: layer, arrayLayerCount: 1, baseMipLevel: 0, mipLevelCount: 1 }); }
  return v;
}
env.__bi_gpu_sampler = function (minF, magF, mipF, wu, wv, ww, cmp, aniso, lodMin, lodMax) {
  var d = { minFilter: minF ? 'linear' : 'nearest', magFilter: magF ? 'linear' : 'nearest',
    mipmapFilter: mipF === 2 ? 'linear' : 'nearest', addressModeU: GWRAP[wu], addressModeV: GWRAP[wv], addressModeW: GWRAP[ww],
    lodMinClamp: lodMin, lodMaxClamp: mipF === 0 ? lodMin : Math.min(lodMax, 32) };
  if (cmp) d.compare = GCMP[cmp];
  if (aniso > 1 && minF && magF && mipF === 2) d.maxAnisotropy = aniso;
  var o = { smp: G.device.createSampler(d), gen: 0, nearest: null };
  // what a pipeline sampling an unfilterable image binds in its place
  if (minF || magF || mipF === 2) {
    var n = Object.assign({}, d, { minFilter: 'nearest', magFilter: 'nearest', mipmapFilter: 'nearest' });
    delete n.maxAnisotropy;
    o.nearest = G.device.createSampler(n);
  }
  return gput(o);
};
var ENTRY_RE = /@(vertex|fragment|compute)[^\n]*\nfn\s+(\w+)/;
env.__bi_gpu_shader = function (p, n) {
  var code = gstr(p, n);
  var m = ENTRY_RE.exec(code);
  return gput({ code: code, mod: G.device.createShaderModule({ code: code }), entry: m ? m[2] : 'main' });
};
// resources parses a stage's resource declarations into bind group layout
// entries, by group
var RES_RE = /@group\((\d+)\)\s*@binding\((\d+)\)\s*var(<[^>]*>)?\s+\w+\s*:\s*([^;]+);/g;
function resources(code, vis, groups) {
  var m;
  RES_RE.lastIndex = 0;
  while ((m = RES_RE.exec(code)) !== null) {
    var g = +m[1], b = +m[2], q = m[3] || '', t = m[4].trim(), e = { binding: b, visibility: vis };
    if (q.indexOf('uniform') >= 0) e.buffer = { type: 'uniform', hasDynamicOffset: true };
    else if (q.indexOf('storage') >= 0) e.buffer = { type: q.indexOf('read_write') >= 0 ? 'storage' : 'read-only-storage' };
    else if (t.indexOf('sampler_comparison') === 0) e.sampler = { type: 'comparison' };
    else if (t.indexOf('sampler') === 0) e.sampler = { type: 'filtering' };
    else if (t.indexOf('texture_depth') === 0) e.texture = { sampleType: 'depth', viewDimension: t.indexOf('array') > 0 ? '2d-array' : t.indexOf('cube') > 0 ? 'cube' : '2d' };
    else if (t.indexOf('texture_storage_2d') === 0) {
      var a = /texture_storage_2d<\s*(\w+)\s*,\s*(\w+)/.exec(t);
      e.storageTexture = { format: a[1], access: a[2] === 'read_write' ? 'read-write' : a[2] === 'read' ? 'read-only' : 'write-only' };
    } else if (t.indexOf('texture_') === 0) {
      e.texture = { sampleType: t.indexOf('<u32>') > 0 ? 'uint' : t.indexOf('<i32>') > 0 ? 'sint' : (G.feats.has('float32-filterable') ? 'float' : 'unfilterable-float'),
        viewDimension: t.indexOf('cube') > 0 ? 'cube' : t.indexOf('array') > 0 ? '2d-array' : '2d' };
    } else continue;
    if (e.texture && e.texture.sampleType === 'unfilterable-float') e.texture.sampleType = 'float';
    var gm = groups[g] || (groups[g] = new Map());
    var have = gm.get(b);
    if (have) have.visibility |= vis; else gm.set(b, e);
  }
}
function bglOf(entries) {
  var key = JSON.stringify(entries);
  var x = G.bgls.get(key);
  if (!x) {
    x = { bgl: G.device.createBindGroupLayout({ entries: entries }), id: ++G.nbgl, n: entries.length };
    G.bgls.set(key, x);
  }
  return x;
}
// layoutOf is the bind group layouts of a pipeline's stages; down (by
// group, optional) names texture bindings bound to images WebGPU can't
// filter (depth, and 32-bit floats without float32-filterable), which a
// variant of the pipeline takes as unfilterable, with its group's
// samplers non-filtering
function specOf(stages) {
  var groups = [];
  stages.forEach(function (s) { resources(s[0].code, s[1], groups); });
  return groups;
}
function layoutOf(spec, down) {
  var ls = [];
  for (var g = 0; g < spec.length; g++) {
    var es = spec[g] ? Array.from(spec[g].values()).sort(function (a, b) { return a.binding - b.binding; }) : [];
    var dn = down && down[g];
    if (dn) {
      es = es.map(function (e) {
        if (e.texture && dn.indexOf(',' + e.binding + ',') >= 0) return { binding: e.binding, visibility: e.visibility, texture: { sampleType: 'unfilterable-float', viewDimension: e.texture.viewDimension } };
        if (e.sampler && e.sampler.type === 'filtering') return { binding: e.binding, visibility: e.visibility, sampler: { type: 'non-filtering' } };
        return e;
      });
    }
    ls.push(bglOf(es));
  }
  return ls;
}
function unfilterable(f) { return isDepthFmt(f) || ((f === 6 || f === 10 || f === 11) && !G.feats.has('float32-filterable')); }
// variant is pipe as a pipeline taking the images down names unfilterable
function variant(pipe, down) {
  var key = down.join(';');
  if (key.replace(/;/g, '') === '') return pipe;
  var v = pipe.variants.get(key);
  if (!v) {
    var ls = layoutOf(pipe.spec, down), d = Object.assign({}, pipe.desc);
    d.layout = G.device.createPipelineLayout({ bindGroupLayouts: ls.map(function (l) { return l.bgl; }) });
    v = { pipe: pipe.compute ? G.device.createComputePipeline(d) : G.device.createRenderPipeline(d), layouts: ls, compute: pipe.compute, index: pipe.index };
    pipe.variants.set(key, v);
  }
  return v;
}
suspending.__bi_gpu_pipeline = function (p, n) {
  var w = gwords(p, n), fw = new Float32Array(w.buffer);
  var dev = G.device;
  if (w[0] === 1) {
    var cs = gget(w[1]);
    var spec = specOf([[cs, GPUShaderStage.COMPUTE]]), ls = layoutOf(spec, null);
    var cd = { compute: { module: cs.mod, entryPoint: cs.entry } };
    return dev.createComputePipelineAsync(Object.assign({
      layout: dev.createPipelineLayout({ bindGroupLayouts: ls.map(function (l) { return l.bgl; }) }) }, cd)
    ).then(function (pipe) { return gput({ pipe: pipe, layouts: ls, compute: true, spec: spec, desc: cd, variants: new Map() }); },
      function (e) { return gerr(e.message || String(e)); });
  }
  var vs = gget(w[1]), fs = gget(w[2]);
  var i = 15, targets = [];
  for (var t = 0; t < w[15]; t++) {
    var b = 16 + 9 * t;
    var ct = { format: GFMT[w[b]], writeMask: w[b + 8] };
    if (w[b + 1]) {
      ct.blend = { color: { srcFactor: GBF[w[b + 2]], dstFactor: GBF[w[b + 3]], operation: GBO[w[b + 4]] },
        alpha: { srcFactor: GBF[w[b + 5]], dstFactor: GBF[w[b + 6]], operation: GBO[w[b + 7]] } };
      if (ct.blend.color.operation === 'min' || ct.blend.color.operation === 'max') { ct.blend.color.srcFactor = ct.blend.color.dstFactor = 'one'; }
      if (ct.blend.alpha.operation === 'min' || ct.blend.alpha.operation === 'max') { ct.blend.alpha.srcFactor = ct.blend.alpha.dstFactor = 'one'; }
    }
    targets.push(ct);
  }
  i = 16 + 9 * w[15];
  var nb = w[i++], bufs = [];
  for (var k = 0; k < nb; k++) { bufs.push({ arrayStride: w[i], stepMode: w[i + 1] ? 'instance' : 'vertex', attributes: [] }); i += 2; }
  var na = w[i++];
  for (var k2 = 0; k2 < na; k2++) {
    var vb = bufs[w[i + 1]];
    if (vb) vb.attributes.push({ shaderLocation: w[i], offset: w[i + 2], format: GVFMT[w[i + 3]] });
    i += 4;
  }
  var spec2 = specOf([[vs, GPUShaderStage.VERTEX], [fs, GPUShaderStage.FRAGMENT]]), ls2 = layoutOf(spec2, null);
  var topo = GTOP[w[3]];
  var d = {
    vertex: { module: vs.mod, entryPoint: vs.entry, buffers: bufs },
    fragment: { module: fs.mod, entryPoint: fs.entry, targets: targets },
    primitive: { topology: topo, cullMode: ['none', 'back', 'front'][w[5]], frontFace: w[6] ? 'cw' : 'ccw' },
    multisample: { count: w[13], alphaToCoverageEnabled: !!w[14] },
  };
  if (topo === 'triangle-strip' || topo === 'line-strip') d.primitive.stripIndexFormat = w[4] ? 'uint32' : 'uint16';
  if (GFMT[w[7]]) {
    var test = w[9] !== 7 || w[8];
    d.depthStencil = { format: GFMT[w[7]], depthWriteEnabled: !!(test && w[8]), depthCompare: test ? GCMP[w[9]] : 'always',
      depthBias: Math.round(fw[10]), depthBiasSlopeScale: fw[11], depthBiasClamp: fw[12] };
  }
  var full = Object.assign({ layout: dev.createPipelineLayout({ bindGroupLayouts: ls2.map(function (l) { return l.bgl; }) }) }, d);
  var made = { pipe: null, layouts: ls2, compute: false, index: w[4] ? 'uint32' : 'uint16', spec: spec2, desc: d, variants: new Map(), why: '' };
  var done = dev.createRenderPipelineAsync(full).then(function (pipe) { made.pipe = pipe; },
    function (e) { made.why = e.message || String(e); });
  if (w[0] === 2) return gput(made);
  return done.then(function () { return made.pipe ? gput(made) : gerr(made.why); });
};
env.__bi_gpu_pipeline_ready = function (h) {
  var o = gget(h);
  if (o.why) { gtext = o.why; return -1; }
  return o.pipe ? 1 : 0;
};
// A frame's passes and copies go into one encoder, and their uniform data
// one after another into the ring: gflush submits them, before anything that
// takes effect at once (a write, a destroy) and at the end of the frame.
function genc() { return G.enc || (G.enc = G.device.createCommandEncoder()); }
function gflush() {
  if (!G.enc) return;
  if (G.unifAt > 0) G.queue.writeBuffer(G.ring, 0, G.unif, 0, G.unifAt);
  G.queue.submit([G.enc.finish()]);
  G.enc = null; G.unifAt = 0;
}
// gring gives n bytes of uniform data a place in the ring
function gring(data, n) {
  var len = align(n, 256);
  if (G.unifAt + len > G.ringSize) {
    gflush();
    var sz = Math.max(65536, G.ringSize < 1048576 ? G.ringSize * 2 : G.ringSize);
    while (sz < len) sz *= 2;
    if (sz > G.ringSize) {
      if (G.ring) G.ring.destroy();
      G.ring = G.device.createBuffer({ size: sz, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      G.unif = new Uint8Array(sz);
      G.ringSize = sz; G.ringGen++;
    }
  }
  var at = G.unifAt;
  G.unif.set(bytes(data, n), at);
  G.unifAt = at + len;
  return at;
}
function emptyGroup(l) {
  var bg = G.empty.get(l.id);
  if (!bg) { bg = G.device.createBindGroup({ layout: l.bgl, entries: [] }); G.empty.set(l.id, bg); }
  return bg;
}
// bindGroup is the bind group of layout l for the n entries at c[j] (each
// its binding, kind, object, offset and size); nearest: one of its images
// can't be filtered. Groups are kept, and as every draw looks its own up,
// they are found by a hash of those numbers and by comparing them: G.bgs
// has the first group of each hash, linked by next, G.nbgs in all.
function bindGroup(c, j, n, l, nearest) {
  var end = j + 5 * n, h = Math.imul(l.id, 31) + G.ringGen | 0, i, k, o, x;
  for (i = j; i < end; i += 5) {
    o = c[i + 2] ? gget(c[i + 2]) : null;
    h = Math.imul(h ^ (o ? o.id : 0), 0x9e3779b1);
    h = Math.imul(h ^ (h >>> 15) ^ (o ? o.gen | 0 : 0), 0x85ebca6b);
    h = Math.imul(h ^ (h >>> 13) ^ c[i + 3], 0xc2b2ae35) + c[i + 4] | 0;
  }
  var first = G.bgs.get(h);
  next: for (x = first; x; x = x.next) {
    var key = x.key;
    if (key.length !== 3 + 6 * n || key[0] !== l.id || key[1] !== G.ringGen || key[2] !== nearest) continue;
    for (i = j, k = 3; i < end; i += 5, k += 6) {
      o = c[i + 2] ? gget(c[i + 2]) : null;
      if (key[k] !== c[i] || key[k + 1] !== c[i + 1] || key[k + 2] !== (o ? o.id : 0) || key[k + 3] !== (o ? o.gen | 0 : 0) ||
        key[k + 4] !== c[i + 3] || key[k + 5] !== c[i + 4]) continue next;
    }
    return x.group;
  }
  var made = [l.id, G.ringGen, nearest], entries = [];
  for (i = j; i < end; i += 5) {
    var off = c[i + 3], size = c[i + 4], r;
    o = c[i + 2] ? gget(c[i + 2]) : null;
    made.push(c[i], c[i + 1], o ? o.id : 0, o ? o.gen | 0 : 0, off, size);
    switch (c[i + 1]) {
      case 0: r = { buffer: G.ring, offset: 0, size: size }; break;
      case 1: r = { buffer: o.buf, offset: off, size: size ? size : o.size - off }; break;
      case 2: r = o.view; break;
      case 3: r = nearest && o.nearest ? o.nearest : o.smp; break;
      default: r = o.tex.createView({ baseMipLevel: 0, mipLevelCount: 1, dimension: '2d' });
    }
    entries.push({ binding: c[i], resource: r });
  }
  var group = G.device.createBindGroup({ layout: l.bgl, entries: entries });
  if (G.nbgs > 4096) { G.bgs.clear(); G.nbgs = 0; first = undefined; }
  G.bgs.set(h, { key: made, group: group, next: first });
  G.nbgs++;
  return group;
}
function swapTexture() {
  if (!G.cur) G.cur = G.ctx.getCurrentTexture();
  return G.cur;
}
function winTarget(kind, f) {
  var cur = swapTexture(), w = cur.width, h = cur.height;
  var x = G[kind];
  if (!x || x.width !== w || x.height !== h || x.f !== f) {
    if (x) { gflush(); x.tex.destroy(); }
    var t = G.device.createTexture({ size: { width: w, height: h }, format: kind === 'msaa' ? G.format : GFMT[f],
      sampleCount: G.samples, usage: GPUTextureUsage.RENDER_ATTACHMENT });
    x = G[kind] = { tex: t, view: t.createView(), width: w, height: h, f: f };
  }
  return x.view;
}
// __bi_gpu_pass records a pass: d is its description, cmds its
// commands (gfx/sys_web.bi writes both), unif the uniform data its
// commands' dynamic offsets point into.
// the words of command j when it is one that a pipeline still being made
// has no use for (its groups, its draws), else 0
function needsPipeline(c, j) {
  switch (c[j]) {
    case 2: return 3 + 5 * c[j + 2];
    case 3: return 3 + c[j + 2];
    case 6: return 5;
    case 7: return 6;
    case 12: case 13: return 3;
  }
  return 0;
}
env.__bi_gpu_pass = function (d, nd, cmds, nc, unif, nu) {
  var dw = gwords(d, nd), df = new Float32Array(dw.buffer), dev = G.device;
  if (G.frameT0 < 0) G.frameT0 = performance.now();
  var pass, compute = dw[0] === 1, at = 0, shown = false;
  if (compute) {
    if (nu > 0) at = gring(unif, nu);
    pass = genc().beginComputePass();
  } else {
    var nco = dw[1], colors = [], i = 2;
    for (var k = 0; k < nco; k++) {
      var h = dw[i] | 0, ca = { loadOp: dw[i + 3] === 1 ? 'load' : 'clear', storeOp: 'store',
        clearValue: { r: df[i + 4], g: df[i + 5], b: df[i + 6], a: df[i + 7] } };
      if (h === -1) {
        shown = true;
        if (G.samples > 1) { ca.view = winTarget('msaa', 0); ca.resolveTarget = swapTexture().createView(); ca.storeOp = 'discard'; } else ca.view = swapTexture().createView();
      } else {
        ca.view = rtView(gget(h), dw[i + 1]);
        var r = dw[i + 2] | 0;
        if (r > 0) { ca.resolveTarget = rtView(gget(r), 0); ca.storeOp = 'discard'; }
      }
      colors.push(ca);
      i += 8;
    }
    var rp = { colorAttachments: colors };
    var dh = dw[i] | 0;
    if (dh !== 0) {
      var f = dw[i + 4];
      var da = { view: dh === -1 ? winTarget('depth', f) : rtView(gget(dh), dw[i + 1]),
        depthLoadOp: dw[i + 2] === 1 ? 'load' : 'clear', depthStoreOp: 'store', depthClearValue: df[i + 3] };
      if (f === 16) { da.stencilLoadOp = 'clear'; da.stencilStoreOp = 'store'; da.stencilClearValue = 0; }
      rp.depthStencilAttachment = da;
    }
    if (nu > 0) at = gring(unif, nu);
    pass = genc().beginRenderPass(rp);
  }
  var c = gwords(cmds, nc), cf = new Float32Array(c.buffer);
  var pipe = null, base = null, down = [], groups = [], j = 0, o;
  while (j < nc) {
    if (pipe && !pipe.pipe) {
      var skip = needsPipeline(c, j);
      if (skip) { j += skip; continue; }
    }
    switch (c[j]) {
      case 1:
        base = gget(c[j + 1]); down = []; pipe = base;
        if (!pipe.pipe) { j += 2; break; }
        pass.setPipeline(pipe.pipe);
        for (var g = 0; g < pipe.layouts.length; g++) if (pipe.layouts[g].n === 0) pass.setBindGroup(g, emptyGroup(pipe.layouts[g]));
        j += 2; break;
      case 2: {
        var gi = c[j + 1], ne = c[j + 2], at0 = j + 3, dn = ',';
        j = at0 + 5 * ne;
        for (var e = at0; e < j; e += 5) {
          if (c[e + 1] === 2 && unfilterable(gget(c[e + 2]).f)) {
            var se = base.spec[gi] && base.spec[gi].get(c[e]);
            if (se && se.texture && se.texture.sampleType === 'float') dn += c[e] + ',';
          }
        }
        if (dn === ',') dn = '';
        if ((down[gi] || '') !== dn) {
          down[gi] = dn;
          var vp = variant(base, down);
          if (vp !== pipe) { pipe = vp; pass.setPipeline(pipe.pipe); }
        }
        groups[gi] = bindGroup(c, at0, ne, pipe.layouts[gi], dn !== '');
        break;
      }
      case 3: {
        var g3 = c[j + 1], n3 = c[j + 2];
        for (var u3 = 0; u3 < n3; u3++) c[j + 3 + u3] += at;
        pass.setBindGroup(g3, groups[g3], c.subarray(j + 3, j + 3 + n3));
        j += 3 + n3; break;
      }
      case 4: o = gget(c[j + 2]); pass.setVertexBuffer(c[j + 1], o.buf, c[j + 3]); j += 4; break;
      case 5: o = gget(c[j + 1]); pass.setIndexBuffer(o.buf, c[j + 2] ? 'uint32' : 'uint16', c[j + 3]); j += 4; break;
      case 6: pass.draw(c[j + 1], c[j + 2], c[j + 3], c[j + 4]); j += 5; break;
      case 7: pass.drawIndexed(c[j + 1], c[j + 2], c[j + 3], c[j + 4] | 0, c[j + 5]); j += 6; break;
      case 8: pass.dispatchWorkgroups(c[j + 1], c[j + 2], c[j + 3]); j += 4; break;
      case 9: pass.setScissorRect(c[j + 1], c[j + 2], c[j + 3], c[j + 4]); j += 5; break;
      case 10: pass.setViewport(c[j + 1] | 0, c[j + 2] | 0, c[j + 3], c[j + 4], 0, 1); j += 5; break;
      case 11: pass.setBlendConstant({ r: cf[j + 1], g: cf[j + 2], b: cf[j + 3], a: cf[j + 4] }); j += 5; break;
      case 12: pass.drawIndirect(gget(c[j + 1]).buf, c[j + 2]); j += 3; break;
      case 13: pass.drawIndexedIndirect(gget(c[j + 1]).buf, c[j + 2]); j += 3; break;
      case 14: pass.dispatchWorkgroupsIndirect(gget(c[j + 1]).buf, c[j + 2]); j += 3; break;
      default: throw new Error('gfx: corrupt web command list (' + c[j] + ')');
    }
  }
  pass.end();
  // (the canvas's texture is gone once the page has painted)
  if (shown) gflush();
};
// __bi_gpu_present ends a frame: what was drawn into the canvas shows
// when the page next paints, which the program waits for
// (timing: the frame's GPU time is the time from its first submit until
// the queue has done its work, which a headless device waits for)
suspending.__bi_gpu_present = function (windowed, timing) {
  gflush();
  G.cur = null;
  var done = null;
  if (timing && G.frameT0 >= 0) {
    var t0 = G.frameT0;
    done = G.queue.onSubmittedWorkDone().then(function () { if (G) G.gpuMs = performance.now() - t0; });
  }
  G.frameT0 = -1;
  if (!windowed) return timing ? done : undefined;
  return new Promise(function (res) { requestAnimationFrame(function () { res(); }); });
};
env.__bi_gpu_ms = function () { return G.gpuMs; };
suspending.__bi_gpu_finish = function () { gflush(); return G.queue.onSubmittedWorkDone(); };
function stagingCopy(enc, kind, w) {
  // kind 0: buffer h, offset, n; kind 1: texture h, x, y, w, h, level, layer, layers, rowBytes, rows
  var st;
  if (kind === 0) {
    var a = w[1] & ~3, end = align(w[1] + w[2], 4);
    st = G.device.createBuffer({ size: Math.max(4, end - a), usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST });
    enc.copyBufferToBuffer(gget(w[0]).buf, a, st, 0, end - a);
    return { st: st, skip: w[1] - a, n: w[2], rowBytes: 0 };
  }
  var o = gget(w[0]), row = align(w[8], 256), rows = w[9], layers = w[7];
  st = G.device.createBuffer({ size: row * rows * layers, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST });
  enc.copyTextureToBuffer({ texture: o.tex, mipLevel: w[5], origin: { x: w[1], y: w[2], z: w[6] } },
    { buffer: st, bytesPerRow: row, rowsPerImage: rows }, texCopySize(o, w[3], w[4], layers));
  return { st: st, skip: 0, n: w[8] * rows * layers, rowBytes: w[8], stride: row, rows: rows * layers };
}
function stagingBytes(x) {
  var m = new Uint8Array(x.st.getMappedRange());
  var out = new Uint8Array(x.n);
  if (!x.rowBytes) out.set(m.subarray(x.skip, x.skip + x.n));
  else for (var r = 0; r < x.rows; r++) out.set(m.subarray(r * x.stride, r * x.stride + x.rowBytes), r * x.rowBytes);
  x.st.unmap(); x.st.destroy();
  return out;
}
function readStart(kind, p, n) {
  var x = stagingCopy(genc(), kind, gwords(p, n));
  gflush();
  x.done = x.st.mapAsync(GPUMapMode.READ).then(function () { x.data = stagingBytes(x); });
  return x;
}
// __bi_gpu_read copies a buffer range or an image region back to out,
// waiting for it
suspending.__bi_gpu_read = function (kind, p, n, out) {
  var x = readStart(kind, p, n);
  return x.done.then(function () { views(); u8.set(x.data, out); return 0; },
    function (e) { gtext = e.message || String(e); return -1; });
};
env.__bi_gpu_readback = function (kind, p, n) {
  var x = readStart(kind, p, n);
  x.done.catch(function (e) { x.err = e.message || String(e); });
  return gput({ rb: x, gen: 0 });
};
env.__bi_gpu_readback_ready = function (h) { return gget(h).rb.data ? 1 : 0; };
suspending.__bi_gpu_readback_take = function (h, out) {
  var x = gget(h).rb;
  return x.done.then(function () { views(); u8.set(x.data, out); return 0; },
    function () { gtext = x.err || 'readback failed'; return -1; });
};
env.__bi_gpu_copy_texture = function (a, ax, ay, al, alayer, b, bx, by, bl, blayer, w, h) {
  var oa = gget(a);
  genc().copyTextureToTexture({ texture: oa.tex, mipLevel: al, origin: { x: ax, y: ay, z: alayer } },
    { texture: gget(b).tex, mipLevel: bl, origin: { x: bx, y: by, z: blayer } }, texCopySize(oa, w, h, 1));
};
var MIP_WGSL = 'struct O { @builtin(position) p: vec4f, @location(0) uv: vec2f };\n' +
  '@group(0) @binding(0) var src: texture_2d<f32>;\n@group(0) @binding(1) var smp: sampler;\n' +
  '@vertex fn vs(@builtin(vertex_index) i: u32) -> O {\n  var o: O;\n  let uv = vec2f(f32((i << 1u) & 2u), f32(i & 2u));\n' +
  '  o.p = vec4f(uv * vec2f(2.0, -2.0) + vec2f(-1.0, 1.0), 0.0, 1.0);\n  o.uv = uv;\n  return o;\n}\n' +
  '@fragment fn fs(i: O) -> @location(0) vec4f { return textureSampleLevel(src, smp, i.uv, 0.0); }\n';
// __bi_gpu_mipmaps fills levels 1 and on of each layer from the one above,
// drawing it scaled down with a linear filter
env.__bi_gpu_mipmaps = function (h) {
  var o = gget(h), dev = G.device, p = G.mips.get(o.fmt);
  if (!p) {
    var mod = dev.createShaderModule({ code: MIP_WGSL });
    p = dev.createRenderPipeline({ layout: 'auto', vertex: { module: mod, entryPoint: 'vs' },
      fragment: { module: mod, entryPoint: 'fs', targets: [{ format: o.fmt }] }, primitive: { topology: 'triangle-list' } });
    G.mips.set(o.fmt, p);
  }
  if (!G.mipSampler) G.mipSampler = dev.createSampler({ minFilter: 'linear', magFilter: 'linear' });
  var enc = genc();
  for (var layer = 0; layer < o.layers; layer++) {
    for (var lv = 1; lv < o.mips; lv++) {
      var src = o.tex.createView({ dimension: '2d', baseMipLevel: lv - 1, mipLevelCount: 1, baseArrayLayer: layer, arrayLayerCount: 1 });
      var dst = o.tex.createView({ dimension: '2d', baseMipLevel: lv, mipLevelCount: 1, baseArrayLayer: layer, arrayLayerCount: 1 });
      var bg = dev.createBindGroup({ layout: p.getBindGroupLayout(0), entries: [{ binding: 0, resource: src }, { binding: 1, resource: G.mipSampler }] });
      var pass = enc.beginRenderPass({ colorAttachments: [{ view: dst, loadOp: 'clear', storeOp: 'store', clearValue: { r: 0, g: 0, b: 0, a: 0 } }] });
      pass.setPipeline(p); pass.setBindGroup(0, bg); pass.draw(3); pass.end();
    }
  }
};
function gconfigure() {
  if (G.ctx) return true;
  G.ctx = win.canvas.getContext('webgpu');
  if (!G.ctx) { gtext = 'the canvas has no WebGPU context'; return false; }
  G.format = navigator.gpu.getPreferredCanvasFormat();
  G.ctx.configure({ device: G.device, format: G.format, alphaMode: 'opaque' });
  return true;
}
env.__bi_gpu_close = function (windowed) {
  if (!G) return;
  if (windowed && G.ctx) { G.ctx.unconfigure(); G.ctx = null; G.cur = null; }
  if (--G.refs > 0) return;
  G.closed = true;
  G.device.destroy();
  G = null;
};
env.__bi_gpu_limit = function (k) {
  var l = G.device.limits;
  return [l.maxComputeWorkgroupStorageSize, l.maxComputeInvocationsPerWorkgroup][k] | 0;
};
// @end gpu

// the imports that wait (above) suspend the program where it has JSPI
Object.keys(suspending).forEach(function (k) {
  env[k] = JSPI ? new WebAssembly.Suspending(suspending[k]) : suspending[k];
});
B.jspi = JSPI;

// ---------------------------------------------------------------- start
function argvOf(args) {
  // argv: 8-byte pointer slots, then the strings, on the shadow stack's top
  var strs = args.map(function (a) { return utf8e.encode(a + '\0'); });
  var size = 8 * (args.length + 1);
  strs.forEach(function (s) { size += s.length; });
  size = (size + 15) & ~15;
  var sp = (exports.__stack_pointer.value >>> 0) - size;
  exports.__stack_pointer.value = sp;
  var p = sp + 8 * (args.length + 1);
  views();
  for (var i = 0; i < strs.length; i++) {
    wrPtr(sp + 8 * i, p);
    u8.set(strs[i], p);
    p += strs[i].length;
  }
  wrPtr(sp + 8 * args.length, 0);
  return sp;
}
function finish(code) {
  flush();
  threads.forEach(function (w) { w.terminate(); });
  threads = [];
  if (B.onExit) B.onExit(code);
  // a task's pending timer must not keep the program alive: it ends
  // when main does, as a native one does
  if (isNode) process.exit(code);
  return code;
}
function importsFor(module) {
  var imports = { env: {} };
  WebAssembly.Module.imports(module).forEach(function (imp) {
    if (imp.kind === 'memory') { imports.env.memory = memory; return; }
    if (imp.kind !== 'function') return;
    var f = env[imp.name] || (B.env && B.env !== env && B.env[imp.name]);
    imports.env[imp.name] = f || unsupported(imp.name);
  });
  return imports;
}
function run(module) {
  // a program that starts threads imports a shared memory
  var shared = WebAssembly.Module.imports(module).some(function (imp) { return imp.kind === 'memory'; });
  if (shared) {
    if (typeof SharedArrayBuffer !== 'function') {
      var why = 'bismuth web runtime: this program starts threads, which need SharedArrayBuffer: serve the page cross-origin isolated ' +
        '(Cross-Origin-Opener-Policy: same-origin, Cross-Origin-Embedder-Policy: require-corp)';
      (B.printErr || console.error)(why);
      return finish(1);
    }
    memory = new WebAssembly.Memory({ initial: BI_PAGES, maximum: 65536, shared: true });
  }
  B.module = module;
  // (a page may not make an instance of a big module while it waits: Chrome
  // allows 8 MB)
  if (!isNode) return WebAssembly.instantiate(module, importsFor(module)).then(start);
  return start(new WebAssembly.Instance(module, importsFor(module)));
}
function start(instance) {
  inst = instance;
  exports = inst.exports; memory = exports.memory; table = exports.__indirect_function_table;
  B.instance = inst; B.memory = memory; B.exports = exports;
  if (exports.__wasm_init_memory) exports.__wasm_init_memory();
  RS = Math.ceil((exports.__heap_base.value >>> 0) / OSPAGE) * OSPAGE;
  growTo(RS + OSPAGE);
  rsViews(); u8.fill(0, RS, RS + OSPAGE);
  rsSet(1, RS + OSPAGE);
  rsSet(23, RS + 128); rsSet(24, 0); rsSet(25, (OSPAGE - 128) / 8);
  errnoCell = cMalloc(4);
  buildEnviron();
  // linked C objects' constructors (#797)
  if (exports.__wasm_call_ctors) exports.__wasm_call_ctors();
  var args = [B.programName || BI_WASM.replace(/\.wasm$/, '')].concat(B.arguments || (isNode ? process.argv.slice(2) : []));
  var argv = argvOf(args);
  function failed(e) {
    if (e instanceof BiExit) return finish(e.code);
    flush();
    var msg = (e && e.stack) ? e.stack : String(e);
    if (isNode) { nodeFs.writeSync(2, 'bismuth: ' + msg + '\n'); } else { console.error(e); }
    return finish(e instanceof WebAssembly.RuntimeError ? 134 : 1);
  }
  if (B.onStart) B.onStart();
  try {
    // main is suspendable where the engine has JSPI: tasks, sleeps and
    // frames then wait for the page instead of blocking it
    if (JSPI) return WebAssembly.promising(exports.main)(args.length, argv).then(finish, failed);
    return finish(exports.main(args.length, argv));
  } catch (e) {
    return failed(e);
  }
}
function load() {
  if (isNode) {
    var path = require('path').join(__dirname, BI_WASM);
    return Promise.resolve(run(new WebAssembly.Module(nodeFs.readFileSync(path))));
  }
  var url = B.wasmUrl || (document.currentScript ? new URL(BI_WASM, document.currentScript.src).href : BI_WASM);
  var res = fetch(url);
  var mod = WebAssembly.compileStreaming ? WebAssembly.compileStreaming(res).catch(function () {
    return fetch(url).then(function (r) { return r.arrayBuffer(); }).then(function (b) { return WebAssembly.compile(b); });
  }) : res.then(function (r) { return r.arrayBuffer(); }).then(function (b) { return WebAssembly.compile(b); });
  return mod.then(run);
}
// ---------------------------------------------------------------- threads
// __bi_thread_spawn starts a Worker that runs entry(arg) (a table slot) on
// the same module and memory, with its data stack [stack, stack + size)
// and thread-local block tls; the runtime's state is RS in that memory.
// What the thread prints and how it ends come back as messages.
var threads = [];
env.__bi_thread_spawn = function (entry, arg, stack, size, tls) {
  if (typeof SharedArrayBuffer !== 'function' || !(memory.buffer instanceof SharedArrayBuffer)) return 1;
  var d = { module: B.module, memory: memory, rs: RS, entry: entry, arg: arg, stack: stack, sp: (stack >>> 0) + N(size), tls: tls };
  var w;
  if (isNode) {
    // the thread's machine stack as big as its data stack (deep recursion)
    var mb = Math.max(4, Math.ceil(N(size) / 1048576));
    w = new nodeWT.Worker(__filename, { workerData: { biThread: d }, resourceLimits: { stackSizeMb: mb } });
    w.on('message', fromThread);
    w.on('error', function (e) { emit(2, 'bismuth: thread: ' + ((e && e.stack) || e) + '\n'); finish(134); });
  } else {
    if (typeof Worker !== 'function' || !BI_SCRIPT) return 1;
    w = new Worker(BI_SCRIPT);
    w.onmessage = function (e) { fromThread(e.data); };
    w.onerror = function (e) { emit(2, 'bismuth: thread: ' + (e.message || e) + '\n'); finish(134); };
    w.postMessage({ biThread: d });
  }
  threads.push(w);
  return 0;
};
function fromThread(m) {
  if (!m) return;
  if (m.biOut !== undefined) emit(m.biOut, m.s);
  if (m.biExit !== undefined) finish(m.biExit);
}
function runThread(d) {
  memory = d.memory; RS = d.rs;
  inst = new WebAssembly.Instance(d.module, importsFor(d.module));
  exports = inst.exports; table = exports.__indirect_function_table;
  exports.__stack_pointer.value = d.sp;
  exports.__bi_tls_base.value = d.tls;
  errnoCell = cMalloc(4);
  var code = -1;
  try {
    table.get(d.entry)(d.arg);
  } catch (e) {
    if (e instanceof BiExit) { code = e.code; } else {
      emit(2, 'bismuth: ' + ((e && e.stack) || e) + '\n');
      code = e instanceof WebAssembly.RuntimeError ? 134 : 1;
    }
  }
  cFree(errnoCell); cFree(d.tls); cFree(d.stack);
  if (code >= 0) {
    rsViews();
    Atomics.store(i32, (RS >>> 2) + 22, code + 1);
    toMain({ biExit: code });
  }
  if (inBrowserWorker) close();
}
if (threadData) {
  runThread(threadData);
} else if (inBrowserWorker) {
  onmessage = function (e) { if (e.data && e.data.biThread) runThread(e.data.biThread); };
} else {
  B.ready = load();
}
})();
