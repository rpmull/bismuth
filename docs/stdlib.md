# Bismuth standard library

The standard library is written in Bismuth (`std/`) on top of libc. There is
no C runtime: string building, formatting, hashing, panics, the thread pool
behind `parallel for` and tasks are ordinary Bismuth code, so the optimizer
sees and inlines all of it. On Windows "libc" is the Universal C Runtime
(`ucrtbase.dll`) plus kernel32 and Winsock; per-OS files (`*_linux.bi`,
`*_darwin.bi`, `*_windows.bi`, `*_unix.bi`) hold the parts that differ, so
every module below works the same on Linux, Windows and macOS.

Following the "library, not language" rule, only primitives (`bool`, the
integer and float types, `char`, `str`), structs, enums, tuples, fixed
arrays, pointers, nullables and results are native. Everything below is a
library type.

## Prelude (`std.core`, always visible)

| Area | Items |
|---|---|
| Results | `Result<T, E>` (`T ! E`): `isOk` `isErr` `or` `orElse` `expect` `unwrap` `ok` `err` |
| Errors | `RangeError` (from `T.check`), `DecodeError` (from `fromBytes`/`core.decode`), `ParseError` |
| Output | `print(str)`, `eprint(str)`, `printRaw(str)`; stdout is buffered (line-flushed on a terminal) |
| Panics | `panic(msg) : never`, `assert(cond, msg)`, `unreachable()`, `todo()` |
| Strings | `str`: `len` `isEmpty` `byteAt` `sub` `find` `rfind` `contains` `startsWith` `endsWith` `split` `lines` `trim` `trimStart` `trimEnd` `toUpper` `toLower` `replace` `repeat` `concat` `chars` `charCount` `bytes` `parseInt` `parseFloat` `cstr` |
| | `StrBuf`: `new` `withCapacity` `write` `writeByte` `writeChar` `writeBytes` `take` `str` `len` `clear` |
| | `char`: `isDigit` `isAlpha` `isAlnum` `isSpace` `isUpper` `isLower` `toUpper` `toLower` `code` |
| Collections | `List<T>`: `new`/`List<T>()` `withCapacity` `len` `push` `pop` `get` `set` `first` `last` `insert` `remove` `swapRemove` `clear` `truncate` `append` `reverse` `sort` `sortByInPlace` `asSlice`, plus every `Slice` method |
| | `Slice<T>`: `len` `sub` `toList` `count` `countWhere` `filter` `map` `each` `fold` `find` `findIndex` `any` `all` `contains` `indexOf` `sum` `min` `max` `sortBy` (copy) `sorted` `reversed` `join` `reverseInPlace` `sortInPlace` |
| | `Map<K, V>`: `new` `len` `set` `get` `has` `remove` `keys` `values` `slotOf` `clear`; `for k, v in map` |
| Memory | `Shared<T>` (what `new T { }` makes; fields reached through it), `Weak<T>` (`s.weak()`, `w.get()`), `Arena` (`Arena(4.mb)`, `alloc<T>(n)`, `reset`, `free`, `used`, `capacity`), `ArenaSlice<T>` (what `alloc` returns: `len`, indexing, `for`, `live`, `asSlice` and through it every `Slice` method; each access panics with "arena slice used after reset/free" once the arena was reset or freed, except with `--unchecked`) |
| Numbers | blanket methods on every integer type: `abs` `min` `max` `clampTo` `sign` `isEven` `isOdd` `pow`; `f32`/`f64`: `abs` `sqrt` `floor` `ceil` `round` `pow` `min` `max` `clampTo` `isNan` (+ `exp` `ln` `log2` `log10` on f64); generic `min` `max` `clamp` `abs` `sqrt` `lerp` `swap`; `PI` `TAU` `E` |
| Units | `90.deg` `1.57.rad` → `Angle`; `2.s` `16.ms` `5.us` `100.ns` `3.minutes` → `Duration`; `4.kb` `4.mb` `1.gb` → `int` |
| Angles | `Angle` with operators; `sin` `cos` `tan` take an `Angle`; `asin` `acos` `atan2` return one |
| Vectors | `vec2` `vec3` `vec4` `ivec2` `ivec3`: constructors (`vec3(1, 2, 3)`, `vec3(0)`, `vec4(v.zyx, 1.0)`), `+ - * /` with vectors and scalars, unary `-`, `dot` `cross` `length` `lengthSq` `normalized` `distance` `lerp` `abs` `min` `max`, all 2- and 3-component swizzles (`v.xz`, `v.zyx`) |
| Matrices | `mat4`: `identity` `translate` `scale` `rotateX/Y/Z` `perspective`, `m * m`, `m * vec4`, `transposed`; `quat`: `identity` `axisAngle`, `q * q`, `q * vec3`, `conjugate` |
| Concurrency | `Task<T>` (`spawn`, `await`, `done`, `cancel`), `all` `join` `race` `timeout`, `sleep(d)`, `Atomic<T>` (`load` `store` `add` `sub` `swap` `compareSwap`), `Mutex<T>` (`lock(fn(ref T))` `get` `set`), `Chan<T>` (`send` `recv` `tryRecv` `close`, `for x in ch`) |

## Namespaces (`import std.<name>;`)

Every module outside the prelude lives in a namespace under `std`, written
with dots as in C#: `import std.net.http;`, then `http.get(url)`. The last
part of the name is what the code uses, or `as` picks another
(`import std.net.http as web;`). A namespace that only groups others
(`std.io`, `std.interop`) has nothing to import itself.

| Namespace | Contents |
|---|---|
| `std.os` | `args()`, `env(name) : str?`, `exit(code)`, `pid()`, `hostname()`, `cpuCount()` |
| `std.os.process` | `run(argv, opts) : Output ! ProcessError` (exit status, stdout, stderr), `start(argv, opts) : Child`; `Options { stdin, stdout, stderr, cwd, clearEnv, env }` with `setEnv` `removeEnv`, `Stdio` `.inherit` `.pipe` `.discard`; `Child.pid` `writeStdin` `writeStdinBytes` `closeStdin` `readStdout` `readStderr` `readStdoutText` `readStderrText` `output(input)` `wait` `tryWait` `kill`; `ExitStatus { code, signal }` with `success()`. See [Processes](#processes) |
| `std.io.fs` | `read(path) : List<u8> ! IoError`, `readText`, `write`, `append`, `writeBytes`, `exists`, `remove`, `setExecutable`, `makeDir`, `listDir`, `open(path, mode) : File` with `read` `readAll` `write` `close` |
| `std.io.stdin` | standard input: `readLine() : str?` (no line ending; null at the end of input), `prompt(question) : str?`, `lines()` (`for line in stdin.lines()`), `readAll() : str`; one shared buffer, so they mix without losing input |
| `std.time` | `now() : Instant` (`elapsed`, `-`), `unixMillis()`, `sleep(d)`; calendar `Date`, `Time`, `DateTime`, wall-clock `Timestamp`, `Zone` (UTC, fixed offsets, IANA TZif files, POSIX TZ rules, `localZone()`), `ZonedDateTime`, RFC 3339 and `strftime`; see [below](#time) |
| `std.cli` | command-line flags: `Command.new(name, about)` with `boolFlag` `intFlag` `floatFlag` `strFlag` `listFlag` `arg` `restArgs` `command`; `parse(args) : Matches ! CliError`, `parseOrExit`, `parseOs`, `help`, `usage`; see [below](#cli) |
| `std.rand` | `Rng.new(seed)` / `Rng.fromTime()` with `next` `next32` `below(n)` `range(lo, hi)` `index(n)` (unbiased, Lemire's method) `float` `float32` `uniform` `chance` `bernoulli` `normal` `exponential` `poisson` `shuffle` `choose` `inCircle` `onCircle` `inSphere` `onSphere` `inDisc`; `Weighted.new(weights) : Weighted ! WeightError` with `sample(ref rng)` (alias method); global `rand.range(lo, hi)`, `rand.float()`, `rand.seed(s)`; see [below](#rand) |
| `std.noise` | `Noise.new(seed)` with `perlin` `simplex` (OpenSimplex2) `simplexXY` `value` `cellular(.., Metric, jitter) : Cell` (`f1` `f2` `id` `value()`) `fbm` `ridged` `turbulence` (`Fractal { basis, octaves, lacunarity, gain }`), in 2D and 3D; see [below](#noise) |
| `std.collision` | `Aabb2` `Aabb3` `Circle` `Sphere` `Capsule2` `Capsule3` `Segment2` `Segment3` `Triangle` `Plane` with `overlaps` `contains` `closestPoint`; `Ray2`/`Ray3.cast(shape, maxT) : Hit?`; `Segment2.intersect`, `closestPoints`; `pointInPolygon`, `sat(a, b) : Contact2?`, `closestPointOnPolygon`; `Grid<B>` and `AabbTree<B>` broadphases; see [below](#collision) |
| `std.net` | Messages: `listen(addr, opts) : Server`, `connect(addr, opts) : Conn` (async), `Conn.send/recv/request` (async), `Server.messages<T>()`, `receive<T>`, `broadcast`, `accept`, `port`; `ListenOptions { proto, reliable, compress, maxClients, timeoutMs, ... }`. Byte streams: `tcpConnect(addr, timeout) : Stream`, `tcpListen(addr) : Listener` (`accept(timeout)`, `port`, `localAddr`, `close`), `Stream.read` `readExact` `readExactText` `readLine` `readAll` `readText` `write` `writeAll` `writeText` `waitReadable` `setReadTimeout` `setWriteTimeout` `setTimeout` `setNoDelay` `setKeepAlive` `shutdown` `localAddr` `peerAddr` `isTls` `tlsVersion` `close`. Datagrams: `udpBind(addr) : UdpSocket` (`sendTo(bytes, Addr)`, `recvFrom(timeout) : Datagram`, `setBroadcast`, `port`). Names: `lookup(host) : List<str>`, `resolveAddr(addr) : Addr` (`ip` `port` `isV6` `str`, IPv6 as RFC 5952 text) |
| `std.net.tls` (also `net.tls` after `import std.net;`) | TLS 1.3 and 1.2 written in Bismuth (no OpenSSL): `connect(addr, Options { verify, caFile, caDir, roots, systemRoots, verifier, serverName, alpn, certFile, keyFile, clientCert, minVersion, maxVersion, cipherSuites, groups, timeout }) : net.Stream` (async), `client(stream, host, opts)` (TLS on a connected stream); `serverConfig(certFile, keyFile)`, `serverConfigPem`, `ServerConfig.new(ServerOptions { certs, resolve, alpn, clientAuth, clientRoots, ... })` with `accept(stream)`, `update`, `setCertificate`; `CertifiedKey`, `Verifier` (`standard` `pinned` `custom` `none`), `info(stream)` (version, suite, ALPN, SNI, peer certificates), `keyUpdate(stream)`; see [TLS](#tls) |
| `std.net.http` (also `net.http` after `import std.net;`) | Client: `get(url) : Response ! HttpError`, `head`, `delete`, `post(url, body, contentType)`, `put`, `patch`, `send(Request { method, url, headers, body, timeout, maxRedirects, tlsOptions, proxy })`; `Client.new()` (keep-alive) with the same methods; http and https. Server: `Server.new()`, `route(method, pattern, handler)`, `get` `post` `put` `delete` `patch` `any` `websocket`, `handle`, `listen(addr)`, `serve(listener)`, `serveTls(listener, cfg)`; `serve(addr, handler)`. `Request` (`header` `param` `queryParam` `form`), `Response` (`status` `reason` `body` `fields` `header`; `Response.text/html/json/new/redirect`, `withHeader`), `Headers`, `Url` (`parseUrl`, `resolve`, `hostPort`, `target`), `urlEncode`, `urlDecode`, `parseQuery`, `formEncode`, `basicAuth` |
| `std.net.quic` | QUIC v1 (RFC 9000, 9001, 9002) with datagrams (RFC 9221), in Bismuth on `std.net.tls`: `connect(addr, ClientConfig { tls, transport }) : Connection`, `listen(addr, ServerConfig { tls, transport, retry, maxConnections }) : Endpoint`, `endpoint(addr)`; `Endpoint.connect` `accept(timeout)` `port` `localAddr` `connectionCount`; `Connection.openStream` `openUniStream` `acceptStream` `acceptUniStream` `sendDatagram` `recvDatagram` `maxDatagramSize` `close(code, reason)` `closed` `isClosed` `remoteAddr` `alpn` `info` `stats` `keyUpdate`; `Stream.read` `readAll` `readExact` `readText` `write` `writeAll` `writeText` `finish` `flush` `reset(code)` `stopSending(code)` `setReadTimeout` `setWriteTimeout`; `Options { idleTimeout, keepAlive, handshakeTimeout, maxStreamsBidi, maxStreamsUni, streamWindow, connectionWindow, sendBuffer, maxDatagramSize, datagramQueue, mtuDiscovery }`, `QuicError`; see [QUIC](#quic) |
| `std.net.http3` | HTTP/3 (RFC 9114) with QPACK (RFC 9204) and WebTransport: client `connect(addr, ClientConfig { tls, transport, http })` → `Client` (`send` `get` `post` `open` → `Exchange` with `write` `writeText` `finish` `response` `read` `readAll` `cancel`; `webtransport(path)`), server `Server.new(fn(ref ServerRequest))` / `Server.routes(http.Server)` with `webtransport(pattern, fn(Session))`, `listen(addr, ServerConfig)`, `serve(endpoint)`; `ServerRequest` (`head`, `read` `readAll` `respond` `write` `finish` `send`); `Session` (`acceptStream` `acceptUniStream` `openStream` `openUniStream` `sendDatagram` `recvDatagram` `close`); `Options { qpackTableCapacity, maxFieldSectionSize, webtransport, maxBodyBytes }`, `H3Error`; QPACK's `encodeFields`, `Decoder`, `huffmanEncode`/`huffmanDecode`; see [HTTP/3](#http3-and-webtransport) |
| `std.net.ws` | WebSocket (RFC 6455): `connect(url, Options) : Socket` (ws:// and wss://), `Socket.send(text)` `sendBinary(bytes)` `recv() : Message` `ping` `close(code, reason)`; servers through `http.Server.websocket` |
| `std.db.sqlite` | SQLite databases through the system's library, loaded at run time: `open(path, Options { readOnly, create, uri, busyTimeout, cacheSize }) : Db ! SqlError`; `Db.exec(sql, ...)`, `query<T>(sql, ...) : List<T>` (rows into a struct by column name), `rows(sql, ...) : List<Row>`, `prepare(sql) : Stmt`, `begin() : Tx`, `lastInsertId` `changes` `inTransaction` `close`; `Row` (`int` `f64` `str` `blob` `bool` and their `...OrNull` forms by index or name, `value`, `columns`), `Value`, `SqlError { code, message }`; `available()`, `version()`; see [below](#sqlite) |
| `std.crypto` | hashes `sha1` `sha224` `sha256` `sha384` `sha512` `sha512t256`, `hash(Hash, bytes)`, `Hasher` (`new(Hash)` `update` `updateStr` `finish` `reset`), BLAKE2b (`blake2b`, `Blake2b`); `hmac`, `Hmac`; `hkdf` `hkdfExtract` `hkdfExpand`; `pbkdf2`; `constantTimeEqual`; AEADs `ChaCha20Poly1305`, `XChaCha20Poly1305`, `AesGcm` (`seal` `open`), `ChaCha20`, `Poly1305`, `Aes`; X25519 (`X25519Key`, `x25519`), Ed25519 (`Ed25519Key`, `ed25519Verify`, ctx and ph), P-256 ECDSA and ECDH (`P256Key`, `P256PublicKey`), RSA PKCS#1 v1.5 and PSS signatures (`RsaPublicKey`, `RsaPrivateKey`); `PrivateKey` (PKCS#8, SEC1, PEM) and `PublicKey` (SubjectPublicKeyInfo, PKCS#1, PEM); `randomBytes(n)` `randomFill` `randomU64` `randomRange` from the OS; see [below](#crypto) |
| `std.crypto.x509` | X.509 certificates: `parse(der)`, `parsePem`, `parsePemAll` → `Certificate` (`subject` `issuer` `notBefore` `notAfter` `dnsNames` `ipAddresses` `isCa` `pathLen` `keyUsage` `extKeyUsage` ..., `publicKey()` `spkiSha256()` `fingerprint()` `encodePem()`); `verify(leaf, intermediates, Roots, VerifyOptions { name, time, purpose })` (chain building to trust anchors, signatures, validity, path length, key usage, name constraints), `verifyName(cert, hostOrIp)` (RFC 6125); `Roots` (`new` `fromPem` `add` `addPem`), `systemRoots()` (SSL_CERT_FILE/SSL_CERT_DIR, the Linux CA bundle, macOS Security.framework, the Windows ROOT store); `Template` with `selfSigned(t, key)` and `issue(t, pub, issuer, issuerKey)`, `csr(subject, dnsNames, key)` and `parseCsr` (PKCS#10); see [below](#x509-certificates) |
| `std.encoding.der` | ASN.1 DER: `Reader` (`readSequence` `readInt` `readUnsigned` `readOid` `readBitString` `readOctetString` `readString` `readExplicit` ... `finish`), `Element`, `Writer` (`begin` `end` `writeInt` `writeOid` ... `take`), tag constants, `DerError`; see [below](#der-and-pem) |
| `std.encoding.pem` | RFC 7468 armor: `encode(label, bytes)`, `decode(text) : Block ! ParseError`, `decodeAll(text)`; `Block { label, bytes }` |
| `std.encoding.hex` | `encode(bytes) : str` (lowercase), `encodeUpper`, `decode(text) : List<u8> ! ParseError` |
| `std.encoding.base64` | RFC 4648: `encode` (standard, padded), `encodeRaw` (no padding), `encodeUrl`, `encodeUrlRaw`, `encodedLen(n, pad)`, `decode(text) : List<u8> ! ParseError` (any of the four) |
| `std.uuid` | `v4()`, `v7()`, `parse(text) : Uuid ! ParseError`, `nil()`, `max()`; `Uuid` (`str` `bytes` `fromBytes` `version` `unixMillis` `isNil`, `==`, `<`, hashable, `{id}` and `{id:X}`) |
| `std.io.compression.lz4` | the LZ4 block format: `compress(bytes)`, `decompress(block, size) : List<u8> ! DecodeError`, `maxCompressedSize(n)` |
| `std.io.compression.deflate` | deflate (RFC 1951) with zlib and gzip framing: `compress(bytes, level = 6, format = Format.Raw)`, `decompress(bytes, format) : List<u8> ! DecodeError`; streams with `Inflater` (`write(chunk) : List<u8> ! DecodeError`, `finish`, `done`) and `Deflater` (`write(chunk) : List<u8>`, `finish`); `crc32` `crc32Update` `adler32` `adler32Update`; see [below](#deflate-zlib-and-gzip) |
| `std.io.compression.zlib` | `compress(bytes, level = 6)`, `decompress(bytes) : List<u8> ! DecodeError` (RFC 1950) |
| `std.io.compression.gzip` | `compress(bytes, level = 6)`, `decompress(bytes) : List<u8> ! DecodeError` (every member), `isGzip(bytes)` (RFC 1952) |
| `std.gfx.image` | `Image.new(w, h)`, `img[x, y]`, `normalAt`, `savePpm`, `Color.gray/rgbf/new`; PNG: `Image.decodePng(bytes)`, `Image.loadPng(path) : Image ! PngError`, `encodePng(color = PngColor.Auto, level = 6)`, `savePng(path)`; `rgba()`, `Image.fromRgba(w, h, bytes)`; see [below](#png) |
| `std.gfx.model` | 3D models, as Assimp reads them: `load(path, Options { format, steps, obj, fbx, stl }) : Scene ! ModelError`, `loadBytes`, `process(ref scene, Steps)`; FBX 7.1-7.7 (binary and ASCII), OBJ with MTL, STL (ASCII and binary); `Scene` (`nodes` `meshes` `materials` `textures` `animations` `cameras` `lights` `meta`, `findNode` `globalTransform` `pose` `skin` `bounds`), `Mesh`, `Material`, `Bone`, `MorphTarget`, `Animation`; the 32 post-processing steps (`Steps { triangulate, genSmoothNormals, calcTangentSpace, joinIdenticalVertices, ... }`, `Steps.realtimeQuality()`); `save`, `encodeObj`, `encodeStl`, `encodeStlAscii`; see [below](#model) |
| `std.encoding.json` | JSON (RFC 8259): `parse(text) : Value ! JsonError`, `parseBytes`, `stringify(v)`, `pretty(v, indent)`, `object()`, `array()`; `Value` (`Null` `Bool` `Int` `Float` `Str` `Array` `Object`) with `v["key"]`, `v[i]`, `for x in v`, `bool` `int` `float` `str` (each `T?`), `isNull` `isInt` `isNumber` ... `kind` `len` `has` `keys` `items` `members` `set` `push` `remove` `toJson`; `encode(value)`, `encodePretty`, `decode<T>(text) : T ! JsonError`, `decodeBytes<T>`; `Writer` and `Reader` for streaming; see [below](#json) |
| `std.window` | `open(Options { title, width, height, resizable }) : Window ! WindowError`; `for e in w` gives `Event`s (`Close`, `Resize`, `KeyDown(Key, repeat)`, `KeyUp`, `MouseMove`, `MouseDown`/`MouseUp(MouseButton)`, `Scroll`, `Focus`, `Text(str)` after `textInput(true)`); `width` `height` `setTitle` `textInput` `native` `close`. Wayland (xdg-shell, with libdecor or server-side decorations) or X11 (xcb) on Linux, picked at run time (`BISMUTH_WINDOW=x11\|wayland` overrides), Win32, Cocoa; `Text` comes on Wayland so far; see [graphics.md](graphics.md) |
| `std.gamepad` | `open(Options { deadzones, devices, mappings }) : Gamepads ! GamepadError`; `for e in pads` gives `Event`s (`Connected(pad)`, `Disconnected`, `ButtonDown(pad, Button)`, `ButtonUp`, `AxisMove(pad, Axis, value)`); `down` `axis` `leftStick` `rightStick` `state` `rawState` `count` `list` `name` `guid` `rumble` `canRumble` `setDeadzones` `addMappings` `addVirtual` `setVirtual` `removeVirtual` `update` `close`; `radial`, `linear`, `parseMapping`. evdev on Linux, XInput on Windows, not yet on macOS; see [below](#gamepad) |
| `std.audio` | `open(Options { backend, rate, channels, sample, periodFrames, bufferFrames, name, device }) : Device ! AudioError`, `offline(rate, channels, sample)`, `openWith(backends, opts)`; `Device.play(sound, PlayOptions { volume, pan, pitch, looping, interp, paused }) : Voice`, `queue(channels, rate) : Stream`, `stream(channels, rate, feed) : Stream`, `setVolume` `stopAll` `playing` `format` `backend` `frames` `error` `render(frames)` `output()` `close`; `Voice`: `stop` `pause` `resume` `setVolume` `setPan` `setPitch` `setLoop` `seek` `position` `isPlaying`; `Stream`: `push(samples)` `queued` `finish` and the voice methods; `Sound.fromSamples`, `decodeWav`, `decode`, `load`; `Backend` (extend it for a new output), `Offline`. PulseAudio then ALSA on Linux, WASAPI on Windows; see [below](#audio) |
| `std.gfx` | `open(window, Options { backend, vsync, depth, debug }) : Device ! GfxError`, `headless(Options)`; objects from descriptors: `buffer` `image` `sampler` `shader` `pipeline` `pipelineWith` `bindings`, with `update` `updateImage` `readImage` and `destroyBuffer` … `destroyBindings`; `beginPass(PassDesc { clear, action, color, depth })` `encoder` `endPass` `commit`; `Encoder`: `setPipeline` `setBindings` `setUniforms` `setScissor` `setViewport` `draw` `drawIndexed`; `bytes(list)`, `rgb` `rgba`, `stats`; built-in shaders `colorVs`/`colorFs`, `spriteVs`/`spriteFs`, `uiVs`/`uiFs`. Vulkan (Linux on Wayland or X11, Windows), Direct3D 12 and 11 (Windows), Metal (macOS), loaded at run time; see [docs/graphics.md](graphics.md#the-api-as-built-16) |
| `std.ui` | an immediate-mode GUI: `new()`, `Ui` with `beginFrame` `endFrame : DrawData` `feed(window.Event)`, windows, layout, `label` `button` `checkbox` `sliderInt` `sliderFloat` `textField` `progressBar` `collapsingHeader` `treeNode` tables, `gpu(dev)` (draw through `gfx`), `render` (CPU); TrueType text; see [below](#ui) |
| `std.text.regex` | regular expressions in linear time: `compile(pattern) : Regex ! RegexError`; `isMatch` `find` `findAt` `findAll` `captures` `capturesAt` `capturesAll` `replace` `replaceAll` `replaceN` `replaceAllWith` `split` `splitN` `groupCount` `groupNames` `groupIndex` `fresh`; `Match`, `Captures`, `escape`; see [below](#regex) |
| `std.interop.dl` | `open(name) : Lib?`, `c()` (the C runtime), `Lib.sym(name) : *u8`, `has`, `close`: shared libraries and their symbols at run time, for `extern c fn` pointer types |
| `std.interop.com` | COM objects through their vtables: `Guid`, `guid(...)`, `method<T>(obj, slot)`, `release`, `query`, `failed`, `hex`; on Windows `create(clsid, iid, ref hr)`, `CoInitializeEx`, `CoUninitialize`, `CoTaskMemFree` |
| `std.interop.objc` | the Objective-C runtime (macOS): `load` `cls` `sel` `send<T>` `sendStret<T>` `msg0` `msg1` `msgU` `msgB` `msgRetU` `msgRetF` `call` `nsString` `toStr` `subclass` `setTag` `tag` `poolPush` `poolPop` |
| `std.collections` | `Set<T>`, `Deque<T>`, `Queue<T>`, `Stack<T>`, `PriorityQueue<T>`, `LinkedList<T>`, `SortedMap<K, V>`, `SortedSet<T>`, `BitSet`, `Counter<T>`, `MultiMap<K, V>`; see [below](#collections) |
| `std.encoding.csv` | CSV (RFC 4180): `parse(text, Options { delimiter, quote, header, mode, crlf }) : Reader`, `fromFile(file, opts)`, `readAll(text, opts) : List<List<str>> ! CsvError`; `Reader` (`read` `next` `err` `header` `column` `line`), `Row` (`row[i]` `get` `field(name)` `len` `line` `toList`), `Field` views (`str` `eq` `parseInt` `parseFloat` `len`); `writer(opts) : Writer` (`field` `value` `endRow` `writeRow` `str` `take` `flush`); see [below](#csv) |
| `std.encoding.toml` | TOML 1.0: `parse(text) : Table ! TomlError`, `encode(table) : str`; `Table` (`get` `at(path)` `set` `has` `getStr` `getInt` `getFloat` `getBool` `getDateTime` `getArray` `getTable` `keys`, `for k, v in t`, `equals` `deepCopy`), `Array`, `Value` (`String` `Integer` `Float` `Boolean` `DateTime` `Array` `Table`; `asStr` ... `typeName` `str`), `DateTime` on `std.time`'s `Date` and `Time`; see [below](#toml) |
| `std.linq` | lazy queries: `xs.query().where(...).orderBy(...).select(...).toList()` over List, Slice, Map and every collection; see [below](#linq) |

## collections

`import std.collections;` then `collections.Set<int>()` (or
`import std.collections as c;`). The types are written in Bismuth on `mem.*`, as List
and Map are, and keep their discipline: mutating calls move elements in,
every element is dropped exactly once (when it is removed, replaced, or
the collection is dropped or cleared), copying a collection copies its
elements with their own copy glue, and reads (`get`, `front`, `first`,
iteration) return copies. Changing a collection while iterating it is not
allowed. `==` on two collections compares their storage, as it does for
List and Map; use `equals` to compare elements. They live outside the
prelude to keep programs that don't use them compiling fast. A file named
`collections.bi` beside your program shadows this module, as it would any
std module.

| Type | What | Methods |
|---|---|---|
| `Set<T>` | hash set (open addressing, `core.hash` and `==`, like Map's keys); `for x in s` in table order | `new`/`Set<T>()` `fromList` `len` `isEmpty` `add` (reports if new) `remove` (reports if present) `has` `contains` `addAll` `union` `intersect` `difference` `symmetricDifference` `isSubset` `isSuperset` `isDisjoint` `equals` `toList` `iter` `clear` `clone` |
| `Deque<T>` | ring buffer, O(1) at both ends and by index; `dq[i]`, `for i, x in dq` | `new` `withCapacity` `fromList` `len` `isEmpty` `capacity` `pushBack` `pushFront` `popFront` `popBack` `front` `back` `get` `set` `contains` `toList` `iter` `clear` `clone` |
| `Queue<T>` | FIFO on a Deque; iterates oldest first | `new` `len` `isEmpty` `push` `pop` `peek` `contains` `toList` `iter` `clear` `clone` |
| `Stack<T>` | LIFO on a List; iterates bottom first; `asSlice` gives every Slice method | `new` `len` `isEmpty` `push` `pop` `peek` `contains` `asSlice` `toList` `iter` `clear` `clone` |
| `PriorityQueue<T>` | binary heap: `new()` pops the smallest (by `<`), `maxFirst()` the largest, `withComparator((a, b) => ...)` by any "a pops first" test; iteration is heap order | `new` `maxFirst` `withComparator` `fromList` (O(n) heapify) `len` `isEmpty` `push` `pop` `peek` `contains` `toList` `toSortedList` `iter` `clear` `clone` |
| `LinkedList<T>` | doubly linked; `for x in ll`, `for x in ll.iterBack()` | `new` `fromList` `len` `isEmpty` `pushFront` `pushBack` `popFront` `popBack` `front` `back` `get` `set` `insert` `remove` `removeWhere` `contains` `indexOf` `reverse` `splice` (O(1) move of another list) `toList` `iter` `iterBack` `clear` `clone` |
| `SortedMap<K, V>` | ordered map (AVL tree; keys compare with `<` and `==`), O(log n); `for k, v in m` ascending | `new` `len` `isEmpty` `set` `get` `has` `slotOf` `remove` `first` `last` `firstKey` `lastKey` `floor` (≤) `ceiling` (≥) `lower` (<) `higher` (>) `popFirst` `popLast` `range(lo, hi)` ([lo, hi)) `rangeFrom` `rangeTo` `countRange` `iter` `iterDesc` `keys` `values` `height` `clear` `clone`; entries are `(K, V)?`, so `m.floor(k)?.0` is a key |
| `SortedSet<T>` | ordered set on a SortedMap | `new` `fromList` `len` `isEmpty` `add` `remove` `has` `contains` `first` `last` `floor` `ceiling` `lower` `higher` `popFirst` `popLast` `range` `rangeFrom` `rangeTo` `countRange` `iter` `iterDesc` `union` `intersect` `difference` `isSubset` `equals` `toList` `clear` `clone` |
| `BitSet` | set of small non-negative ints, one bit each, growing as needed; `for i in bits` ascending | `new` `withCapacity` `fromList` `capacity` `add` `remove` `toggle` `has` `contains` `count` (members) `len` `isEmpty` `first` `last` `union` `intersect` `difference` `symmetricDifference` (copies) `unionWith` `intersectWith` `differenceWith` `symmetricDifferenceWith` (in place) `isSubset` `equals` `toList` `iter` `clear` `clone`; also `popCount(u64)` `trailingZeros(u64)` |
| `Counter<T>` | counts occurrences; `for x, n in c` | `new` `fromList` `add` `addCount` (n may be negative) `get` (0 if absent) `has` `remove` `len` (distinct) `total` `isEmpty` `keys` `mostCommon(n)` (count descending, then element) `iter` `clear` `clone` |
| `MultiMap<K, V>` | key to a List of values in insertion order; `for k, vs in mm` | `new` `add` `get` (copy, empty if absent) `countOf` `has` `remove` (returns the values) `removeValue` `len` (values) `keyCount` `isEmpty` `keys` `iter` `clear` `clone` |

## linq

`import std.linq;` adds `query()` to `Slice`, `List`, `Map` (pairs `(K, V)`)
and every collection (`SortedMap`, `Counter` and `MultiMap` give pairs;
the iterators `range`, `iterDesc` and `iterBack` have `query()` too), and
starts queries from `linq.range(start, count)`, `linq.rangeStep(start,
end, step)`, `linq.repeat(x, n)`, `linq.empty<T>()`, `linq.from(slice)`
and `linq.fromIter<T, I>(it)` (any struct with `next(ref self) : T?`).

```bismuth
import std.linq;

let names = people.query()
    .where(p => p.age >= 18)
    .orderBy(p => p.city)
    .thenByDescending(p => p.age)
    .select(p => p.name)
    .toList();
for g in people.query().groupBy(p => p.city) { print("{g.key}: {g.len()}"); }
```

A `Query<I, T>` is a struct around an iterator. The lazy operators wrap it
in another struct and return at once; nothing runs until a terminal
operator or a `for x in query` loop pulls elements through, and only as
many as it needs (`first`, `take`, `any` stop early). Since every adapter
is a plain struct and std is compiled with the program, a pipeline such as
`where`/`select`/`take`/`sum` inlines into one loop, with the lambdas
inlined too and no heap allocation per element. Terminal operators push
elements through the adapters (each has a `walk(f)` beside `next()`), which
compiles to the loop one would write by hand: summing a filtered,
mapped million-element List takes the same 1.8 ms as the hand-written
`for`. A `for x in query` loop pulls with `next()` instead, which is
correct but about twice as slow on such tiny bodies; `query.each(x => ...)`
is the fast form.

Elements reach lambdas as views and are copied only where something keeps
them (`toList`, a `for` loop's variable, `distinct`'s Set); the source is
not changed, and what a query holds is dropped with it.

| Kind | Operators |
|---|---|
| Lazy, streaming | `where` `select` `indexed` (`(i, x)` pairs) `selectMany` (lambda returns a List) `flatten` (a query of Lists) `take` `skip` `takeWhile` `skipWhile` `distinct` `distinctBy` (keep a Set of what was seen) `concat` `zip` (pairs, or `zip(other, (a, b) => ...)`) `scan` `chunk(n)` |
| Lazy, buffered on the first pull | `orderBy` `orderByDescending` `thenBy` `thenByDescending` (stable merge sort; `thenBy` exists only on an ordered query) `order` `orderWith(less)` `reverse` `groupBy` (yields `Grouping { key, items }` in order of first appearance) `join(inner, outerKey, innerKey, result)` (inner equi-join; inner read into a Map) |
| Elements | `first` `last` `single` `elementAt` (panic when missing) and `firstOrNull` `lastOrNull` `singleOrNull` `elementAtOrNull`; `first`, `last`, `single` and their `OrNull` forms also take a predicate |
| Aggregates | `count` `count(pred)` `any` `any(pred)` `all` `contains` `sequenceEqual` `sum` `sum(f)` (from `T(0)`: numbers, vectors) `min` `max` `minBy` `maxBy` (`T?`, null when empty) `average` `average(f)` (`f64?`) `aggregate(seed, f)` `aggregate(f)` `joinStr(sep)` `each(f)` |
| Collecting | `toList` `toSet` `toSortedSet` `toMap(key)` `toMap(key, value)` (later keys win) `toLookup(key)` (a `MultiMap`) |

Two lifetimes matter, because neither is checked yet. Lambdas capture
local variables by reference, so a query must run while the variables its
lambdas use are alive: build and consume it in one function, or return
only queries whose lambdas capture nothing. And a query reads its source
in place, so the source must outlive it and stay unchanged while it runs.
A temporary source lives until the end of its statement, or until the
loop ends for a `for` loop's iterable, so `for w in s.split(" ").query()`
and `let n = s.split(" ").query().count();` are fine.
This is also why `selectMany` takes a lambda that returns a List rather
than a query: a query built inside that lambda would hold lambdas
capturing the lambda's own parameter.

## ui

`import std.ui;` is an immediate-mode GUI in the style of Dear ImGui,
written in Bismuth: the interface is code that runs every frame, and a
widget draws itself and says what happened to it in one call. A frame
ends as a `DrawData` (vertices, indices, draw commands): `ui.gpu(dev)`
draws it through `gfx`, and `render` draws it into a `std.gfx.image` on
the CPU. The design is in
[graphics.md §5](graphics.md#std-ui-the-first-slice).

```bismuth
let gui = ui.new();                                   // ui.new(theme: ui.Theme.light(), scale: 2.0)
gui.beginFrame(width, height);
if gui.beginWindow("Settings", ui.Rect.new(20.0, 20.0, 300.0, 200.0)) {
    gui.sliderInt("Volume", ref volume, 0, 100);
    if gui.button("Save") { save(); }
    gui.endWindow();                                  // only when beginWindow returned true
}
let frame = gui.endFrame();
gui.render(frame, ref img);
```

| Area | API |
|---|---|
| Context | `new(theme, scale)`, `withFont(ttf, theme, scale) : Ui ! FontError`; `Ui` is a handle (copies share the context) |
| Frames | `beginFrame(width, height)`, `endFrame() : DrawData`, `render(frame, ref image.Image)` |
| Input | `feed(window.Event)`; or `mouseMove(x, y)`, `mouseDown(b)`, `mouseUp(b)`, `wheel(dy)`, `keyDown(k)`, `keyUp(k)`, `key(k)`, `typeText(s)` |
| Windows and regions | `beginWindow(title, Rect) : bool` / `endWindow()` (dragged by the title, collapsed by its arrow, resized by the grip, raised by a click, scrolled by the wheel and scrollbar); `beginScroll(label, height)` / `endScroll()` |
| Layout | lines top to bottom; `sameLine()`, `separator()`, `spacing()`, `columns(n)` / `endColumns()`, `beginTable(label, headers)` / `endTable()`, `pushId(s)` / `popId()` |
| Widgets | `label(text)`, `labelColored(text, Rgba8)`, `button(label) : bool`, `checkbox(label, ref bool) : bool`, `sliderInt(label, ref int, lo, hi) : bool`, `sliderFloat(label, ref f32, lo, hi, decimals) : bool`, `textField(label, ref str) : bool`, `progressBar(fraction, overlay)`, `collapsingHeader(label, defaultOpen) : bool`, `treeNode(label, defaultOpen) : bool` / `treePop()` |
| State | `id(label)`, `hotId()`, `activeId()`, `focusId()`, `itemRect()`, `itemHovered()`, `windowRect(title) : Rect?`, `windowScroll(title)`, `caret() : (int, int)` |
| Look | `Theme` (colors, padding, spacing, font size; `windowRounding` `frameRounding` `grabRounding` `scrollbarRounding`, `frameBorderSize` `frameBorder`, `windowShadow*` and `buttonShadow*` (size, X, Y, color), `titleText`; `Theme.dark()`, `Theme.light()`), `theme()`, `setTheme(t)`, `pushTheme(t)` / `popTheme()`, `scale()`, `setScale(s)`, `measure(text)`, `lineHeight()`; `hex(0xRRGGBB, alpha)`, `mixColor(a, b, t)`, `withAlpha(c, a)` |
| Custom widgets | `reserve(w, h) : Rect`, `interact(label, rect) : Interaction { hovered, pressed, held, clicked }`, `isVisible(r)`, `isHovered(r)`, `contentRect()`, `mousePos()`, `isMouseDown(b)` `isMousePressed(b)` `isMouseReleased(b)`; `beginOverlay(label, rect, input)` / `endOverlay()` above every window (tooltips, dropdowns, popups) |
| Drawing | into the current window, anti-aliased: `fillRect(r, c, rounding, corners)`, `strokeRect(r, c, rounding, thickness, corners)`, `fillRectGradient(r, from, to, horizontal, rounding, corners)`, `fillCircle` `strokeCircle`, `line`, `polyline(points, c, thickness, closed)`, `fillConvex(points, c)`, `fillTriangle`, `shadow(r, c, blur, dx, dy, rounding, spread, hollow)`, `drawText(x, y, text, c)`, `pushClip(r)` / `popClip()`; `Corners` (`all` `top` `bottom` `left` `right` `none`, or fields); the same on `DrawList` |
| Output | `DrawData { width, height, vertices: List<gfx.UiVertex>, indices: List<u32>, cmds: List<DrawCmd>, atlasWidth, atlasHeight, atlasVersion }`, `DrawCmd { clip, texture, indexOffset, indexCount }`; `atlas() : Atlas` (`width`, `height`, `pixels` one byte each, `version`, `rgba()`); `renderFrame(frame, atlas, ref img)`, `imageChecksum(img)` |
| GPU | `gpu(dev, format) : Gpu ! gfx.GfxError` (format: the window's by default, or a render target's); `Gpu.upload(gui, frame)` once a frame before the pass, `Gpu.draw(ref enc, frame)` inside it, `Gpu.destroy()`; see `examples/ui` |
| Text | `Font.parse(bytes) : Font ! FontError` (`glyphIndex`, `advance`, `leftBearing`, `box`, `outline`, `scaleForPixelHeight`), `rasterize(font, glyph, scale) : GlyphBitmap`, `Typeface.new(font, size)` (`glyph(cp)`, `measure(s)`, `atlas`), `defaultFontData()`; `utf8Decode`, `utf8Next`, `utf8Prev`, `utf8Write`, `utf8Count` |

A label's text after `##` is not shown, only hashed into the id
(`"Delete##3"`). Ids are unique per window, tree node, table and
`pushId`. Text fields edit a copy while focused and write each change
back: click or Tab to focus, arrows (with ctrl, by word), Home, End,
Backspace, Delete, ctrl+A, shift or a mouse drag to select; Enter or a
click elsewhere ends editing, Escape restores the text from before. Not
yet: kerning, the clipboard, IME composition, keyboard navigation other
than Tab, images in the GUI, built-in menus and tab bars (overlays and
custom widgets make them: `samples/editor_chrome.bi`).

The built-in font is a Latin subset of Instrument Sans (SIL Open Font
License, `std/ui/fonts/`).

## gamepad

`import std.gamepad;` reads game controllers in one standard layout, named
after an Xbox pad: `Button` (`A` `B` `X` `Y` `Back` `Guide` `Start`
`LeftStick` `RightStick` `LeftShoulder` `RightShoulder` `DpadUp`
`DpadDown` `DpadLeft` `DpadRight`) and `Axis` (`LeftX` `LeftY` `RightX`
`RightY` `LeftTrigger` `RightTrigger`). `A` is the bottom face button on
every pad. Sticks read -1..1 with y positive down, as window coordinates
are; triggers read 0..1. It is a module of its own rather than part of
`std.window`, because pads need no window (a server, a tool, a test), but
it follows the same event model: iterating `Gamepads` reads the devices
once and yields what changed, without blocking.

```bismuth
let pads = gamepad.open()?;
defer pads.close();
for e in pads {
    match e {
        Connected(p) => print("pad {p}: {pads.name(p)}"),
        ButtonDown(p, b) => if b == gamepad.Button.A { pads.rumble(p, 0.3, 0.6, 150.ms); },
        _ => {},
    }
}
let move = pads.leftStick(0);    // vec2, after the deadzone; (0, 0) without pad 0
```

Pads are numbered from 0 as they connect, taking the lowest free number
(up to 8); pads already plugged in arrive as `Connected` events on the
first read. A `Connected` pad's state is taken as it is, so a button held
while plugging in is down without a `ButtonDown`. `AxisMove` carries the
value after deadzones and only comes when that value changes. Programs that
only poll state call `update()` once a frame instead of iterating.

| Platform | Backend | Hotplug | Rumble |
|---|---|---|---|
| Linux | evdev: every `/dev/input/event*` with joystick or gamepad buttons, through the `EVIOCG*` ioctls | inotify on `/dev/input`, else a listing once a second | `FF_RUMBLE`, where the driver has it (xpad, hid-playstation, hid-nintendo, ...) |
| Windows | XInput, loaded at run time (`xinput1_4.dll`, else `xinput9_1_0.dll`); `XInputGetStateEx` for the Guide button | connected slots every read, empty ones once a second | both motors; the duration is kept by the reads |
| macOS | not yet: `open` returns `GamepadError.Unsupported` | | |

**Deadzones.** `Deadzones { left = 0.24, right = 0.27, trigger = 0.12,
outer = 0.98 }` (XInput's recommended thresholds) is set with `open` or
`setDeadzones`. Sticks get a radial deadzone: inside the radius they read
(0, 0), and beyond it the length is rescaled from radius..outer to 0..1
with the direction kept, so the smallest move past the deadzone is small,
and a stick's square corners are clamped to the unit circle. Triggers
get the same on one axis. `gamepad.radial(v, inner, outer)`,
`gamepad.linear(x, inner, outer)` and `applyDeadzones(frame, dz)` are the
functions behind it. `rawState(pad)` gives a frame before deadzones.

**Mappings (Linux).** A pad whose driver follows the kernel's gamepad
layout (`BTN_SOUTH` is A, `BTN_EAST` B, `BTN_X` X, `BTN_Y` Y, `ABS_X`/`ABS_Y`
the left stick, `ABS_RX`/`ABS_RY` the right, `ABS_Z`/`ABS_RZ` the triggers,
`ABS_HAT0X`/`Y` the d-pad), as xpad's Xbox pads do, needs no mapping. Others
are mapped by lines in SDL's [GameControllerDB](https://github.com/mdqinc/SDL_GameControllerDB)
format, found by the pad's GUID (bus, vendor, product and version): first
the program's (`Options.mappings`, `addMappings(text)`, which takes a whole
`gamecontrollerdb.txt`, and the `SDL_GAMECONTROLLERCONFIG` variable), then a
small built-in subset of the database for PlayStation 3, 4 and 5 pads, the
Switch Pro controller, 8BitDo pads, the Logitech Dual Action and the Steam
Deck (`std/gamepad/mappings_db.bi`, under the database's zlib licence,
quoted there). A line with version 0 matches any version, and the name CRC
of newer SDL GUIDs is ignored. Joystick-style pads (`BTN_TRIGGER`,
`BTN_THUMB`, ...) without a line get a guess. `gamepad.parseMapping(line) :
Mapping ! GamepadError` reads one line; `Mapping.str()` writes it back.

**Virtual pads.** `open({ devices: false })` reads no devices (and works on
every OS); `addVirtual(name)` adds a pad that `setVirtual(pad, frame)`
drives, with the same events and deadzones as a device, for replays, tests
and on-screen pads. `Frame` has `down`, `axis`, `leftStick`, `rightStick`,
`press`, `release` and `set`.

**Translators.** The parts that turn raw input into frames are pure code,
compiled on every OS and tested on all of them: `Evdev` (from a
`DeviceInfo` and its `RawEvent`s: `feed` returns true when a `SYN_REPORT`
completes a frame; after `SYN_DROPPED` it sets `resync`) and
`fromXInput(XInputState) : Frame`.

Errors are `GamepadError.Unsupported(why)` (no backend on this OS, or no
XInput DLL), `Failed(why)` (out of pad numbers) and `BadMapping(why)`.
Reading `/dev/input` needs the access logind gives the seat's user to
joysticks, or the `input` group; nodes that can't be read are skipped and
tried again when their permissions change.

## rand

`import std.rand;`, then `var rng = rand.Rng.new(seed);` and call its
methods with `ref`. The generator is xoshiro256** seeded through
splitmix64. Everything in the module uses integer arithmetic and IEEE
`+ - * /` and square roots only: `ln` and `exp` are fdlibm's algorithms
written out in the module rather than the C library's, so a seed gives
the same numbers on Linux, Windows and macOS, on x86-64 and arm64, and at
every optimization level.

| Method | What |
|---|---|
| `below(n) : u64` | uniform in [0, n), with no modulo bias (Lemire's multiply-and-reject; one 64-bit multiply when n fits in 32 bits) |
| `range(lo, hi) : int`, `index(n) : int` | uniform in [lo, hi] (both ends), and in [0, n); `below`, `range` and `index` panic on an empty range |
| `float() : f64`, `float32() : f32`, `uniform(lo, hi) : f64` | uniform in [0, 1) from 53 or 24 random bits, and in [lo, hi) |
| `chance(p)`, `bernoulli(p)` | true with probability p |
| `normal(mean = 0, sd = 1) : f64` | Marsaglia's polar form of Box-Muller; the second value of each pair is kept for the next call |
| `exponential(rate = 1) : f64` | mean 1 / rate |
| `poisson(mean) : int` | Knuth's product method below 10, Hormann's transformed rejection (PTRS) from 10 up |
| `shuffle(ref list)`, `choose(list) : T?` | Fisher-Yates in place; a copy of a random element, null when empty |
| `inCircle(r)`, `onCircle(r) : vec2` | uniform in the disc and on the circle of radius r (rejection, no trigonometry) |
| `inSphere(r)`, `onSphere(r) : vec3` | uniform in the ball and on the sphere (Marsaglia 1972) |
| `inDisc(center, normal, r) : vec3` | uniform on a flat disc facing normal |

`rand.Weighted.new(weights)` builds Vose's alias table in O(n) and returns
`Weighted ! WeightError` (`Empty`, `Invalid(index)` for a negative, NaN
or infinite weight, `ZeroTotal`); `w.sample(ref rng)` then picks index i
with probability `weights[i] / total` in O(1).

## noise

`import std.noise;`, then `let n = noise.Noise.new(seed);`. A `Noise`
holds its seed, Perlin's permutation and OpenSimplex2's gradient tables
(about 1.3 KB), built once; sampling allocates nothing, and methods take
it by `view`. Every function has `(x, y)`, `(x, y, z)`, `vec2` and `vec3`
forms, takes and returns `f32`, and uses no libm, so a seed gives the same
values on every platform.

| Method | What |
|---|---|
| `perlin` | Ken Perlin's improved gradient noise (2002), about [-1, 1]; repeats every 256 units |
| `simplex` | OpenSimplex2 (KdotJPG's patent-free simplex-style noise), about [-1, 1], no repeat; 3D uses the lattice's general orientation |
| `simplexXY(x, y, z)` | 3D OpenSimplex2 oriented for good XY slices: 2D maps that change along z (height or time) |
| `value` | random values at integer points, blended with Perlin's quintic, in [-1, 1] |
| `cellular(.., metric = .Euclidean, jitter = 1.0) : Cell` | Worley noise: `f1` and `f2`, the distances to the nearest and second nearest feature point, and `id`, a hash of the nearest point's cell (`value()` maps it to [0, 1)). `Metric` is `Euclidean`, `EuclideanSq`, `Manhattan` or `Chebyshev`; jitter (0 to 1) is how far points stray from their cell's center. F1 and F2 are exact: after the 3x3 (3x3x3) block, rings further out are searched while they could hold a nearer point |
| `fbm(.., Fractal)` | fractal Brownian motion, about [-1, 1] |
| `ridged(.., Fractal)` | ridged multifractal, in [0, 1] |
| `turbulence(.., Fractal)` | the sum of absolute octaves, in [0, 1] |

`Fractal { basis = .Simplex, octaves = 5, lacunarity = 2.0, gain = 0.5 }`
picks the basis (`Perlin`, `Simplex` or `Value`); each octave gets its own
seed (or offset, for Perlin), so octaves don't line up at the origin. On
an x86-64 desktop one sample takes about 11 ns for 2D Perlin, 16 ns for
2D OpenSimplex2, 25 ns for 3D OpenSimplex2 and 80 ns for 2D cellular.

## collision

`import std.collision;`. Shapes are plain structs on `vec2` and `vec3`,
passed by copy; overlap tests count touching as overlapping.

| Type | Methods |
|---|---|
| `Aabb2 { min, max }`, `Aabb3` | `new` `around(center, half)` `of(points)` `center` `half` `size` `area`/`perimeter` (2D), `volume`/`surfaceArea` (3D) `contains(point or box)` `overlaps(box, Circle or Sphere)` `union` `grown(m)` `closestPoint` |
| `Circle { center, radius }`, `Sphere` | `contains` `overlaps(Circle/Sphere, box, capsule)` `bounds` `closestPoint` |
| `Capsule2 { a, b, radius }`, `Capsule3` | `overlaps(capsule, Circle/Sphere)` `contains` `bounds` `segment` |
| `Segment2 { a, b }`, `Segment3` | `closestPoint(p)`; `closestPoints(other) : (p, q)` (Ericson 5.1.9); `Segment2.intersect(other) : vec2?` (collinear overlaps meet at the point nearest `a`) |
| `Triangle { a, b, c }` | `normal` `bounds` `closestPoint` (by Voronoi region) |
| `Plane { normal, d }` | `new(normal, point)` `through(a, b, c)` `distance` (signed) `closestPoint` `overlaps(Sphere or Aabb3)` |
| `Ray2 { origin, dir }`, `Ray3` | `at(t)`; `cast(shape, maxT) : Hit2? / Hit3?` against `Aabb2` (slab), `Circle`, `Segment2`; `Aabb3` (slab), `Sphere`, `Plane`, `Triangle` (Moller-Trumbore, with barycentric `u` `v`) |

`dir` need not be unit length: `t` is in units of it. Casts report hits
with `0 <= t <= maxT`, with a normal facing the ray; a ray starting inside
a solid shape hits at `t = 0` with a zero normal. Planes and triangles are
hit from either side.

Polygons are `List<vec2>` in either winding. `pointInPolygon(poly, p)`
uses the even-odd rule (any simple polygon). `sat(a, b) : Contact2?` tests
two convex polygons on every edge normal: null when they are apart,
otherwise the `normal` (unit, from a toward b) and `depth` of least
penetration, with containment handled; `contact.mtv()` is the translation
that moves `a` out. `closestPointOnPolygon(poly, p)` finds the nearest
point on the boundary.

Two broadphases, generic over `Aabb2` and `Aabb3`, hand out int ids,
reuse removed ids and their storage, and append to a caller's list in
`query`, so a steady frame allocates nothing:

- `Grid<B>.new(cellSize)`: `insert(box) : int` `remove(id)` `move(id, box)`
  (refiles only when the box's cells change) `query(box, ref out)` (each
  overlapping id once, exact box test) `box(id)` `len`. For many objects of
  similar size.
- `AabbTree<B>.new(margin = 0.1)`: `insert(box, data) : int` `remove(id)`
  `move(id, box) : bool` (false while the box stays inside its fat box)
  `query(box, ref out)` (ids whose fat boxes overlap) `data(id)` `fatBox(id)`
  `height` `len` `validate`. A Box2D-style dynamic tree: leaves hold boxes
  grown by the margin, insertion picks the sibling of least added cost
  (perimeter in 2D, surface area in 3D) and rotations keep it balanced.

## deflate, zlib and gzip

`std.io.compression.deflate` is the deflate format (RFC 1951) and its two
framings: zlib (RFC 1950: a 2-byte header and an Adler-32 trailer, as in
PNG) and gzip (RFC 1952: a member header and a CRC-32 and size trailer, as
in `.gz` files and HTTP). `std.io.compression.zlib` and
`std.io.compression.gzip` are the one-shot calls for each framing.

```bismuth
import std.io.compression.gzip;
import std.io.compression.deflate;

let gz = gzip.compress(data);              // level 6; 0 (stored) to 9
let back = gzip.decompress(gz)?;           // List<u8> ! DecodeError
let raw = deflate.compress(data, 1);       // bare deflate, fastest level
let crc = deflate.crc32(data);
```

- **Levels** follow zlib's: 0 stores, 1-3 match greedily, 4-9 match lazily
  with longer hash chains; outside 0..9 is clamped. Each block of up to
  16384 symbols is written stored, with the fixed codes or with its own
  codes, whichever is smallest. Output sizes are within a few bytes of
  zlib's at the same level.
- **Errors** are `DecodeError.TooShort` (the input ends inside the stream)
  and `BadData` (anything else: a bad code, a distance too far back, a
  wrong checksum or size, bytes after the end). gzip files may hold
  several members, decoded in turn; other bytes after the end are an
  error. zlib streams with a preset dictionary are refused.
- **Gzip output** has no name and time 0, and says OS "unknown", so the
  same input gives the same bytes on every OS.
- **Streams**: `Inflater.new(format)` takes input a chunk at a time
  (`write(chunk)` returns the bytes decoded so far), keeping the 32 KiB
  window and any partial input; `finish()` is `TooShort` unless the stream
  ended. `Deflater.new(format, level)` returns compressed bytes from
  `write` as blocks fill and the rest, with the trailer, from `finish()`.
  Its output is the one-shot output for the same input whatever the chunks.
- **Speed**: decoding uses table lookups (10 bits for literals and
  lengths, 8 for distances, with subtables for longer codes) and a fast
  loop that refills 64 bits at once and copies matches 8 bytes at a time;
  it runs at or above zlib's speed. Matching runs 1.1 to 1.6 times zlib's
  time at levels 6-9. CRC-32 is slicing-by-8; Adler-32 sums in 64 bits.

## PNG

`std.gfx.image` reads and writes PNG.

```bismuth
import std.gfx.image;

let img = image.Image.loadPng("sprite.png")?;    // Image ! PngError
let c = img[3, 4];                                // Color { r, g, b, a }
img.savePng("copy.png")?;                         // void ! fs.IoError
let bytes = img.encodePng(image.PngColor.Rgba, 9);
```

Decoding takes every colour type (grey, RGB, palette, grey with alpha,
RGBA), bit depths 1, 2, 4, 8 and 16, `tRNS` transparency, Adam7
interlacing and all five filters, and checks every chunk's CRC. Pixels
come out as 8-bit RGBA: low depths are scaled up, 16-bit samples keep their
high byte. Other ancillary chunks (gamma, colour profiles, text) are
skipped, so colours are not gamma-corrected; an unknown critical chunk is
an error. `PngError` is `NotPng`, `BadChunk(what)`, `BadCrc(chunk)`,
`BadHeader`, `BadData`, `Unsupported(chunk)`, `TooLarge` (over 2^28
pixels) or an `fs.IoError` from `loadPng`.

Encoding writes 8-bit RGB, or RGBA when a pixel is not opaque
(`PngColor.Auto`, the default; `Rgb` and `Rgba` force one), with one IDAT
chunk. Each row takes the filter whose output has the smallest sum of
absolute values, libpng's heuristic. `rgba()` and `Image.fromRgba(w, h,
bytes)` move pixels in and out as bytes.

## model

`std.gfx.model` reads 3D models into one scene structure and runs
post-processing steps over them, covering what Assimp does for FBX, OBJ
and STL, and writes OBJ and STL.

```bismuth
import std.gfx.model;

let scene = model.load("ship.fbx", model.Options {
    steps: model.Steps.realtimeQuality(),    // triangles, smooth normals, tangents, shared vertices, ...
})?;
for m in scene.meshes {
    // positions, normals, tangents, bitangents, uvs[k], colors[k]; indices, three per triangle
    let mat = scene.materials[m.material];
    print("{m.name}: {m.vertexCount()} vertices, {m.faceCount()} triangles, {mat.name}");
}
let world = scene.globalTransform(scene.findNode("turret") ?? 0);
let pose = scene.pose(0, 12.5);                 // animation 0 at tick 12.5: every node's matrix
model.save(scene, "ship.obj")?;                 // and ship.mtl
```

**Formats.** The format comes from `Options.format`, the file's bytes or
its extension:

- **FBX** 7.1 to 7.7 (FBX 2011 and later), binary (32- and 64-bit record
  headers, zlib-compressed arrays) and ASCII. Models become nodes with the
  full FBX transform (translation, rotation in any of the six orders,
  scaling, pre- and post-rotation, rotation and scaling pivots and
  offsets); geometric transforms are baked into the meshes. Meshes are
  split by material, with normals, tangents and binormals, every uv and
  colour layer, mapped by polygon vertex, control point, polygon or all
  the same, direct or indexed; line geometry becomes line meshes. Skins
  give bones (offset `TransformLink⁻¹ · Transform`) and weights; blend
  shapes give morph targets. Materials read Lambert and Phong properties
  and Maya and 3ds Max PBR ones, keep every property in `extra`, and get
  their textures (and layered textures) by the property they feed, with
  uv transforms, wrap modes and uv set names; video content becomes
  embedded textures (`path` is `"*N"`). Cameras, lights and every
  animation stack follow: animated nodes are sampled at each key time
  through the whole transform, so pivots and pre-rotations animate
  right, and blend shape channels become morph animations.
  `GlobalSettings` go to `scene.meta` (`UpAxis`, `UnitScaleFactor`,
  `FrameRate`, ...). Older files are `Unsupported`, as in Assimp.
- **OBJ** with its **MTL** libraries: `o` and `g` become nodes and each
  material used a mesh; polygons, polylines (`l`) and points (`p`),
  negative indices, `v x y z r g b` vertex colours, 3-component texture
  coordinates. MTL colours, `Ns` `Ni` `d` `Tr` `illum`, the PBR extension
  (`Pr` `Pm` `Ps` `Pc` `Pcr` `aniso` `anisor`) and every map with its
  options (`-o` `-s` `-clamp` `-bm` `-type sphere`, ...). Free-form
  curves and surfaces are skipped with a warning.
- **STL**, ASCII (every `solid` a mesh) and binary, with per-facet
  colours as VisCAM, SolidView and Materialise Magics write them.

**The scene** is Assimp's `aiScene` as Bismuth data: `nodes[0]` is the
root, and nodes, meshes, materials, embedded textures, animations,
cameras and lights refer to each other by index or name. A `Mesh` has
`positions` and, empty or one per vertex, `normals`, `tangents`,
`bitangents`, up to 8 `colors` and 8 `uvs` sets (`uvComponents`,
`uvNames`); faces are `indices` back to back, `faceSizes[i]` each, with
`primitives` the `PRIM_POINT`/`LINE`/`TRIANGLE`/`POLYGON` bits present;
`bones` (`offset`, `weights`, `node`, `armature`), `morphTargets` and
`bounds`. Loaders give one vertex per face corner; `joinIdenticalVertices`
shares them. A `Material` has the classic colours and factors, the PBR
ones (`baseColor`, `metallic`, `roughness`, sheen, clearcoat,
transmission, anisotropy), `shading`, `twoSided`, `textures`
(`TextureRef { kind, path, uvSet, mapping, op, wrapU, wrapV, transform,
strength }`, `kind` one of Assimp's texture types) and `extra`.
`Animation`s hold node channels (translation, rotation and scaling keys,
with `sample`) and morph channels, timed in ticks. `Scene.pose(anim, t)`
and `Scene.skin(mesh, node, pose)` give the matrices to draw a skinned,
animated mesh.

**Post-processing** runs the steps set in `Steps`, in Assimp's order, from
`load` or later with `process(ref scene, steps)`; each is also a function
of its own (`model.triangulate(ref scene)`):

| Step | Does |
|---|---|
| `triangulate` | polygons to triangles by ear clipping, so concave ones come out right |
| `genNormals`, `genSmoothNormals` (`smoothAngle`), `forceGenNormals`, `dropNormals` | flat or smooth normals where a mesh has none (or always) |
| `calcTangentSpace` (`uvSetForTangents`, `tangentSmoothAngle`) | tangents and bitangents |
| `joinIdenticalVertices` | one vertex per distinct set of attributes, weights and morph data |
| `makeLeftHanded`, `flipUvs`, `flipWindingOrder` | Direct3D conventions; together `Steps.convertToLeftHanded()` |
| `preTransformVertices` (`preTransformNormalize`) | every node's transform baked in, one node, meshes merged by material |
| `optimizeGraph` (`keepNodes`), `optimizeMeshes`, `findInstances` | fewer nodes and draw calls, shared duplicate meshes |
| `removeRedundantMaterials` (`keepMaterials`), `removeComponent` (`remove`) | drop duplicate and unused materials, or whole kinds of data |
| `sortByPrimitiveType` (`sortRemove`), `findDegenerates` (`degeneratesRemove`, `degeneratesCheckArea`), `findInvalidData` | one primitive kind per mesh; collapsed faces; NaN, constant or zero data and repeated keys |
| `splitLargeMeshes` (`splitVertexLimit`, `splitTriangleLimit`), `splitByBoneCount` (`maxBones`) | meshes that fit index and bone palette limits |
| `limitBoneWeights` (`maxWeights`), `debone` (`deboneThreshold`, `deboneAllOrNone`), `populateArmatureData` | four weights per vertex; rigid parts out of the skin; bone nodes and armatures |
| `improveCacheLocality` (`cacheSize`) | triangle order for the vertex cache (Tipsify), vertices in first-use order |
| `genUvCoords`, `transformUvCoords` | sphere, cylinder, box and plane mappings and uv transforms baked into uv sets |
| `fixInfacingNormals`, `globalScale` (`scale`), `embedTextures`, `genBoundingBoxes`, `validateDataStructure` | flipped normals turned out; scale; texture files read into the scene; bounds (always kept); a broken scene is `ModelError.Invalid` |

`Steps.realtimeFast()`, `realtimeQuality()` and `realtimeMaxQuality()`
are Assimp's `aiProcessPreset_TargetRealtime_*`. Importer settings are in
`Options.obj`, `Options.fbx` (Assimp's `AI_CONFIG_IMPORT_FBX_*`: which
layers, materials, textures, cameras, lights, animations, skins and blend
shapes to read, strict mode, conversion to metres) and `Options.stl`.
Problems a file survives are in `scene.warnings`; the rest are
`ModelError` (`UnknownFormat`, `Syntax(format, line, msg)`,
`BadData(format, msg)`, `Unsupported(format, what)`, `Invalid(msg)`, or an
`fs.IoError`), with `message()`.

**Writing.** `save(scene, path)` writes `.obj` (and the `.mtl` beside it)
or binary `.stl`; `encodeObj(scene, mtlName) : (str, str)`,
`encodeStl(scene) : List<u8>` and `encodeStlAscii(scene)` give the bytes.
Every mesh instance is written with its node's global transform, as
Assimp's exporters do.

## crypto

`import std.crypto;` gives hashes, MACs, key derivation, authenticated
encryption, key agreement, signatures, key encodings and secure random
numbers, all written in Bismuth like the rest of std: no OpenSSL or
other library is loaded. Code that handles secrets (ciphers, MACs,
private keys, nonces, shared secrets) runs in constant time: no branch
or memory index depends on a secret, AES included (it is bitsliced, with
no tables).

```bismuth
import std.crypto;

let digest = crypto.sha256("abc".bytes());             // List<u8>, 32 bytes
print("{digest:hex}");                                 // ba7816bf...
var h = crypto.Hasher.new(crypto.Hash.Sha512);         // incremental
ref h.update(part1);
ref h.updateStr("more");
let d = h.finish();                                    // h can go on
let tag = crypto.hmac(crypto.Hash.Sha256, key, message);
let ok = crypto.constantTimeEqual(tag, received);
let okm = crypto.hkdf(crypto.Hash.Sha256, secret, salt, info, 32)?;
let stored = crypto.pbkdf2(crypto.Hash.Sha256, password, salt, 600000, 32)?;
let salt = crypto.randomBytes(16)?;

let aead = crypto.ChaCha20Poly1305.new(key)?;          // or AesGcm.new(key)
let sealed = aead.seal(nonce, plaintext, aad)?;        // ciphertext and 16-byte tag
let plain = aead.open(nonce, sealed, aad)?;            // CryptoError.Auth if tampered

let me = crypto.X25519Key.generate()?;
let shared = me.sharedSecret(peerPublicKey)?;          // 32 bytes; feed it to HKDF

let signer = crypto.Ed25519Key.generate()?;
let sig = signer.sign(message);                        // 64 bytes
let valid = crypto.ed25519Verify(signer.publicKey(), message, sig);

let key = crypto.PrivateKey.parsePem(pemText)?;        // PKCS#8 or SEC1
let pub = crypto.PublicKey.parsePem(pubText)?;         // SubjectPublicKeyInfo or PKCS#1
```

| Item | What |
|---|---|
| `Hash` | `Sha1` `Sha224` `Sha256` `Sha384` `Sha512` `Sha512t256` (SHA-512/256); `size()` (digest bytes), `blockSize()`, `name()` |
| `Hasher` | `new(Hash)`, `update(List<u8>)`, `updateStr(str)`, `updateSlice(Slice<u8>)`, `finish() : List<u8>` (works on a copy, so hashing can go on), `reset()`, `algo()`; `updateRaw(p, n)` and `finishInto(p)` for pointers, in `unsafe` |
| One-shot | `hash(Hash, bytes)`, `sha1` `sha224` `sha256` `sha384` `sha512` `sha512t256` |
| BLAKE2b (RFC 7693) | `Blake2b.new(size = 64)`, `Blake2b.newKeyed(key, size = 64)` (a MAC; keys up to 64 bytes) with `update` `updateStr` `updateSlice` `updateRaw` `finish` `finishInto` `reset` `size`; `blake2b(data, size = 64)` (digests of 1 to 64 bytes; another size panics), `blake2bKeyed(key, data, size = 64)` |
| `Hmac` | `new(Hash, key)`, `update`, `updateStr`, `finish`, `algo`; `hmac(Hash, key, data)` (RFC 2104; keys longer than a block are hashed first) |
| HKDF (RFC 5869) | `hkdf(Hash, secret, salt, info, length)`, `hkdfExtract(Hash, secret, salt)`, `hkdfExpand(Hash, prk, info, length)`; `length` up to 255 hash lengths |
| PBKDF2 (RFC 8018) | `pbkdf2(Hash, password, salt, iterations, length)` |
| Compare | `constantTimeEqual(a, b)`: whether two byte lists are equal, in time that depends only on their length |
| Random | `randomBytes(n)`, `randomFill(ref buf)`, `randomU64()`, `randomRange(lo, hi)` (unbiased): the OS's generator, `getrandom` on Linux, `getentropy` on macOS, `ProcessPrng` (bcryptprimitives.dll) on Windows |

### Authenticated encryption

`ChaCha20Poly1305` (RFC 8439), `XChaCha20Poly1305` (24-byte nonces,
draft-irtf-cfrg-xchacha) and `AesGcm` (NIST SP 800-38D; 16, 24 or
32-byte keys) share one shape: `new(key)`, then `seal(nonce, plaintext,
aad) : List<u8> ! CryptoError` returns the ciphertext followed by a
16-byte tag, and `open(nonce, sealed, aad)` checks the tag in constant
time before decrypting, returning `CryptoError.Auth` on any mismatch.
`sealRaw` and `openRaw` do the same on pointers, in place if `dst` is
`src` (`openRaw` returns `bool`; `AesGcm`'s take the nonce's length
too). `nonceSize()` and `tagSize()` say 12 (24) and 16.

A nonce must never repeat under one key. 12-byte nonces suit a counter
(TLS 1.3 and QUIC derive them from the record number); for random nonces
use `XChaCha20Poly1305`. `AesGcm` takes nonces of any length, as the
standard allows, but 12 bytes is the normal and faster case.

| Item | What |
|---|---|
| `ChaCha20` | the stream cipher: `new(key, nonce, counter = 0)` (12-byte nonce, or 24 for XChaCha20), `xor(data) : List<u8>`, `xorInPlace(ref data)`, `xorRaw(src, dst, n)`; each call continues the keystream; running the 32-bit block counter out panics instead of repeating it |
| One-shot | `chacha20(key, nonce, counter, data)` (encrypts and decrypts), `hchacha20(key, nonce16)` |
| `Poly1305` | the one-time MAC: `new(key32)`, `update`, `updateRaw`, `finish`; `poly1305(key, data)` |
| `Aes` | `new(key)` (AES-128, -192, -256), `encryptBlock(block16)`, `encrypt4(src, dst)` (four blocks, in `unsafe`): the forward cipher only, as GCM, CTR and QUIC header protection use it |

AES is bitsliced four blocks at a time (BearSSL's `aes_ct64` design, the
S-box as Boyar and Peralta's circuit) and GHASH multiplies through
integer multiplications of bit-sparse words (`ghash_ctmul64`), so neither
has tables to leak through the cache. Without the CPU's AES instructions
this is several times slower than OpenSSL: about 130 MB/s for AES-CTR and
70 MB/s for AES-GCM on a recent x86-64; ChaCha20-Poly1305 runs at about
300 MB/s and is the better choice where both peers allow it.

### Key agreement and signatures

| Item | What |
|---|---|
| X25519 (RFC 7748) | `X25519Key.generate()`, `fromBytes(32)`, `bytes()`, `publicKey()` (32 bytes), `sharedSecret(peer)`; `x25519(scalar, point)`, `x25519Base(scalar)`. An all-zero result (a small-order peer point) is `CryptoError.Invalid` |
| Ed25519 (RFC 8032) | `Ed25519Key.generate()`, `fromSeed(32)`, `seed()`, `publicKey()`, `sign(message)` (64 bytes), `signWithContext(message, context)` (Ed25519ctx), `signPrehashed(message, context)` (Ed25519ph); `ed25519Verify(pub, message, sig)`, `ed25519VerifyWithContext`, `ed25519VerifyPrehashed`, `ed25519PublicKey(seed)` |
| P-256 (FIPS 186-5) | `P256Key.generate()`, `fromBytes(32)` (big-endian scalar in 1..n-1), `bytes()`, `publicKey()`, `sign(message)` and `signDigest(digest)` (ECDSA with SHA-256, nonces from RFC 6979, `r ‖ s` as 64 bytes), `signDer`, `sharedSecret(peer)` (ECDH, the 32-byte x-coordinate), `encodeSec1()`, `parseSec1(der)`; `P256PublicKey.decode(sec1)` (65-byte uncompressed or 33-byte compressed, checked to be on the curve), `encode()`, `encodeCompressed()`, `verify(message, sig)`, `verifyDigest`, `verifyDer`; `ecdsaSignatureToDer(raw)`, `ecdsaSignatureFromDer(der)` |
| P-384 (verification) | `P384PublicKey.decode(sec1)` (97 or 49 bytes), `encode()`, `verify(Hash, message, sig)` (`r ‖ s`, 96 bytes), `verifyDigest`, `verifyDer(Hash, message, der)`: for the CA certificates that sign with P-384 keys. Public data only, so not constant-time; about 3 ms per signature |
| RSA (RFC 8017) | `RsaPublicKey.new(modulus, exponent)`, `parsePkcs1(der)`, `encodePkcs1()`, `encodePem()`, `bits()`, `size()`, `modulus()`, `exponent()`; `verifyPkcs1v15(Hash, message, sig)`, `verifyPkcs1v15Digest`, `verifyPss(Hash, message, sig, saltLen = PSS_SALT_HASH)` (or a length, or `PSS_SALT_ANY`), `verifyPssDigest`; 1024 to 16384-bit keys. `RsaPrivateKey.parsePkcs1(der)`, `fromParts(parts)`, `encodePkcs1()`, `encodePem()`, `publicKey()`, `signPkcs1v15(Hash, message)`, `signPkcs1v15Digest`, `signPss(Hash, message)` (a random salt as long as the digest), `signPssDigest`. No key generation |

Ed25519 verification is strict: `S` must be below the group order, both
points must be canonical encodings, public keys of small order are
refused, and the equation is checked without the cofactor, as in Go and
libsodium. RSA signing uses the Chinese remainder theorem with
constant-time Montgomery multiplication and fixed 4-bit windows, and
checks each signature with the public key before returning it. It is the
slowest operation here (about 7 ms for a 2048-bit key; verifying takes
0.2 ms), so prefer ECDSA or Ed25519 keys where there is a choice.
minisign signs the BLAKE2b-512 digest of a file with plain
Ed25519, so its check is `ed25519Verify(pub, crypto.blake2b(file), sig)`.

P-256 uses Renes, Costello and Batina's complete formulas, so no input
(the identity, doubling, a point and its negation) needs a branch, and
fixed 4-bit windows with constant-time table lookups. The field and the
group order are 256-bit Montgomery arithmetic in 32-bit limbs; 25519's
field is ten 25.5-bit limbs (ref10's radix). There is no 128-bit
multiply in Bismuth, so every product is 32 by 32 bits. The base-point
tables of Ed25519 and P-256 are computed on first use. Rough costs on a
recent x86-64: X25519 150 µs, Ed25519 signing 70 µs and verification
300 µs, P-256 ECDH 550 µs, ECDSA signing 190 µs and verification 650 µs.

### Key encodings

| Item | What |
|---|---|
| `PrivateKey` | `Ed25519(Ed25519Key)`, `X25519(X25519Key)`, `P256(P256Key)`, `Rsa(RsaPrivateKey)`; `parsePkcs8(der)` (PKCS#8 and RFC 5958's v2), `parsePem(text)` ("PRIVATE KEY", "EC PRIVATE KEY" or "RSA PRIVATE KEY"), `encodePkcs8()`, `encodePem()`, `publicKey()` |
| `PublicKey` | `Ed25519(bytes)`, `X25519(bytes)`, `P256(P256PublicKey)`, `P384(P384PublicKey)`, `Rsa(RsaPublicKey)`; `parseSpki(der)` (SubjectPublicKeyInfo; RSA as rsaEncryption or RSASSA-PSS), `parsePem(text)` ("PUBLIC KEY" or "RSA PUBLIC KEY"), `encodeSpki()`, `encodePem()` |

Encodings follow RFC 5208, 5915, 5280, 8017 and 8410, and match what
OpenSSL writes byte for byte. Encrypted PEM keys are not supported.

Fallible calls return `CryptoError`: `Invalid(why)` for an argument out
of range (a key or nonce of the wrong size, an HKDF length over 255 hash
lengths, fewer than one PBKDF2 iteration), `Random(why)` if the OS gives
no random bytes, `Auth` when a sealed message does not authenticate, and
`Encoding(why)` for a key, point or DER/PEM structure that does not
decode. Signature checks return `bool`. `==` on two `List<u8>` compares
their storage, not their bytes; compare digests and MACs with
`constantTimeEqual`.

SHA-256 and SHA-512 run their 64 and 80 rounds unrolled, with the state in
registers and the round constants as immediates (`std/crypto/sha2.bi`,
generated by `tools/gensha2.py`); `bench/sha256` compares them with C and
Rust. BLAKE2b's rounds (`tools/genblake2b.py`), the 25519 field products
(`tools/gen25519.py`) and the 256-bit Montgomery multiplications
(`tools/genmont.py`) are generated the same way. SHA-1 is there for
protocols that still need it (the WebSocket handshake, TOTP); it is
broken for collision resistance, so don't use it for new signatures or
integrity checks. For games and simulations, `std.rand` is faster and
can be seeded.

`std.uuid` makes RFC 9562 UUIDs: `uuid.v4()` (122 random bits) and
`uuid.v7()` (Unix milliseconds, then a 12-bit counter, then 62 random
bits; each is greater than the last one the process made, even when the
clock steps back, so they sort by creation and keep database indexes
compact). `uuid.parse` reads the 36-character form, 32 bare hex digits,
`{braces}` or `urn:uuid:`, in either case. Both generators panic if the OS
has no random bytes, which no supported OS does.

### DER and PEM

`std.encoding.der` reads and writes ASN.1 DER (X.690), for keys,
certificates and TLS. Reading is strict: definite and minimal
lengths, minimal integers, tag numbers below 31. A `Reader` keeps one
copy of the bytes, shared by the readers of nested elements, so it may
outlive the list it was made from.

```bismuth
import std.encoding.der;

var r = der.Reader.new(bytes);
var spki = ref r.readSequence()?;
var alg = ref spki.readSequence()?;
let oid = ref alg.readOid()?;                  // "1.2.840.10045.2.1"
let key = ref spki.readBitString()?;
spki.finish()?;                                // nothing left over

var w = der.Writer.new();
ref w.begin(der.SEQUENCE);
ref w.writeInt(0);
ref w.writeOid("1.3.101.112");
ref w.end();                                   // fills in the length
let out = ref w.take();
```

| Item | What |
|---|---|
| `Reader` | `new(bytes)`; `read() : Element`, `expect(tag)`, `readSequence`, `readSet`, `readConstructed(tag)`, `readOptional(tag) : Element?`, `readExplicit(n) : Reader?`; `readInt` (fits in an `int`), `readUnsigned` (big-endian magnitude), `readBool`, `readNull`, `readOctetString`, `readBitString` (whole bytes), `readBits` (bytes and unused bits), `readOid` (dotted text), `readString` (UTF8, Printable, IA5, T61 or BMP); `peekTag`, `skip`, `isEmpty`, `remaining`, `offset`, `finish` |
| `Element` | `tag`, `offset`, `len()`, `bytes()` (the contents), `raw()` (the whole encoding, as a signature covers it), `reader()` |
| `Writer` | `new()`; `begin(tag)` / `end()` for SEQUENCE, SET and `explicit(n)`; `writeInt`, `writeUnsigned`, `writeBool`, `writeNull`, `writeOctetString`, `writeBitString`, `writeOid`, `writeUtf8`, `writePrintable`, `writeRaw(tag, body)`, `writeElement(encoded)`; `len`, `bytes`, `take` |
| Tags | `BOOLEAN` `INTEGER` `BIT_STRING` `OCTET_STRING` `NULL` `OID` `ENUMERATED` `UTF8_STRING` `PRINTABLE_STRING` `T61_STRING` `IA5_STRING` `UTC_TIME` `GENERALIZED_TIME` `BMP_STRING` `SEQUENCE` `SET`; `explicit(n)`, `implicit(n)`, `tagName(tag)`; `oidText`, `oidBytes` |

Errors are `DerError.Malformed(offset, why)`, with `message()`.

`std.encoding.pem` armors bytes as RFC 7468 text: `pem.encode(label,
bytes) : str` (64-character lines), `pem.decode(text) : Block !
ParseError` (the first block; text around it is skipped) and
`pem.decodeAll(text) : List<Block>` (a certificate chain); `Block` has
`label` and `bytes`. Blocks with RFC 1421 headers (OpenSSL's encrypted
keys) are refused.

### X.509 certificates

`std.crypto.x509` parses certificates (RFC 5280), verifies chains the way
webpki does, finds the operating system's trust anchors, and builds and
signs certificates and certificate requests (what rcgen does), so tests
and ACME clients need no `openssl` command.

```bismuth
import std.crypto;
import std.crypto.x509;

let chain = x509.parsePemAll(fs.readText("chain.pem")?)?;      // leaf first
let roots = x509.systemRoots()?;                                // or x509.Roots.fromPem(caText)?
let path = x509.verify(chain[0], chain, roots, { name: "example.com" })?;

let caKey = crypto.PrivateKey.P256(crypto.P256Key.generate()?);
let ca = x509.selfSigned({ subject: x509.Name.cn("Test CA"), isCa: true }, caKey)?;
let key = crypto.PrivateKey.Ed25519(crypto.Ed25519Key.generate()?);
let leaf = x509.issue({ subject: x509.Name.cn("localhost"), dnsNames: ["localhost"],
                        ipAddresses: ["127.0.0.1"] }, key.publicKey(), ca, caKey)?;
let request = x509.csr(x509.Name.cn("example.com"), ["example.com"], key)?;   // PKCS#10 DER
```

| Item | What |
|---|---|
| `Certificate` | `raw` (DER), `tbs`, `version`, `serial`, `sigAlg` (OID), `signature`, `issuer` and `subject` (`Name`), `notBefore` and `notAfter` (Unix seconds), `spki`, `dnsNames`, `ipAddresses` (4 or 16 bytes), `emails`, `uris`, `isCa`, `pathLen`, `keyUsage` (`KU_*` bits, -1 when absent), `extKeyUsage` (`EKU_*` OIDs), `subjectKeyId`, `authorityKeyId`, name constraints (`permitted`, `excluded`: `Subtree`s), `unhandledCritical`; `publicKey()` (decoded on demand), `spkiSha256()` (the usual pin), `fingerprint()`, `isSelfIssued()`, `validAt(t)`, `encodePem()` |
| `Name` | `raw`, `attrs` (`Attribute { oid, value }`); `cn(text)`, `of(attrs)`, `get(oid)`, `commonName()`, `str()` ("CN=..., O=..., C=...") |
| `verify` | `verify(leaf, intermediates, roots, VerifyOptions { name, time, purpose, maxIntermediates })` returns the path, leaf first and anchor last; `Purpose` `.ServerAuth` (default), `.ClientAuth`, `.Any` |
| Names | `verifyName(cert, name)`: DNS names against dNSName entries (lowercased, one trailing dot dropped, `*` only as a whole leftmost label matching one label), IPv4 and IPv6 addresses (also `[...]`) against iPAddress entries; the common name is not used |
| `Roots` | `new()`, `fromPem(text)`, `add(cert)`, `addPem(text)`, `addAll(roots)`, `len()`; `systemRoots()` |
| Building | `Template { subject, serial, notBefore, notAfter, dnsNames, ipAddresses, emails, uris, isCa, pathLen, keyUsage, extKeyUsage, permitted, excluded }`; `selfSigned(t, key)`, `issue(t, subjectKey, issuerCert, issuerKey)`: Ed25519, ECDSA P-256 with SHA-256, or RSA PKCS#1 v1.5 with SHA-256 signatures, with basicConstraints, keyUsage, subjectAltName, key identifiers and name constraints; `csr(subject, dnsNames, key)` and `parseCsr(der)` (checks the request's signature) |
| Signatures | `verifySignature(key, algOid, params, message, sig, strict)`: RSA PKCS#1 v1.5 and RSASSA-PSS (SHA-256/384/512), ECDSA with P-256 or P-384, Ed25519 |

Verification builds a path depth first from the leaf through the given
intermediates (in any order, the leaf among them or not) to a trust
anchor, trying each candidate issuer whose subject matches (and whose key
identifier agrees) until one path passes every check: signatures (SHA-1
and RSA keys under 2048 bits are refused), validity at `time` for every
certificate but the anchor, `basicConstraints` CA and `keyCertSign` for
issuers, `pathLenConstraint`, extended key usage on the leaf and on
issuers that carry one, DNS and IP name constraints from issuers and
anchors, and no critical extension that is not understood. A leaf that is
itself one of the roots is trusted as it is (a pinned self-signed
certificate). Errors are `X509Error` (`Expired`, `NotYetValid`,
`UnknownIssuer`, `BadSignature`, `NameMismatch`, `NotCa`, `PathTooLong`,
`UsageMismatch`, `UnhandledCritical`, `NameConstraints`,
`UnsupportedSignature`, `Malformed`, `Io`) with `message()`.

`systemRoots()` loads the trust store once per process: the files and
directories named by `SSL_CERT_FILE` and `SSL_CERT_DIR` when set (on every
OS), else the first CA bundle found among the usual Linux paths
(`/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt`,
...) or the certificate directories; on macOS the system anchors from
Security.framework (loaded at run time) plus certificates an
administrator or the user trusts as roots without conditions; on Windows
the ROOT certificate store (which Windows fills on demand, so a root never
used on the machine can be missing). Public keys are decoded when a
signature is checked, so loading a store of a hundred RSA roots takes
about 10 ms.

## json

`import std.encoding.json;` then `json.parse(text)`. Parsing is one pass
over the bytes: strings without escapes are copied in one go, nothing is
allocated per character, and numbers are read without going through text
again where the result is exact. It is strict RFC 8259: no comments,
trailing commas, leading zeros, `NaN` or single quotes; strings must be
valid UTF-8 with control characters escaped, and `\u` escapes must pair
their surrogates. Nesting stops at 512 levels. A `JsonError` is
`Syntax(line, col, message)` or, from `decode`, `Mismatch(line, col,
message)`; `e.message()` is `"line:col: message"`, the column counted in
characters.

A number without a fraction or an exponent that fits in an `int` is an
`Int`; every other number is a `Float` (a number too large for an f64 is an
error). Floats are written in the shortest form that reads back as the
same f64 (`0.1`, `1.0`, `1e+30`), so writing what was parsed gives the same
values back; NaN and the infinities, which JSON can't hold, are written as
`null`. Objects keep their members in order; a repeated key keeps both
members, and lookups find the last, as JavaScript does.

```bismuth
let doc = json.parse(text)?;
let mesh = doc["nodes"][0]["mesh"].int() ?? -1;   // a missing key or index gives Null
for node in doc["nodes"] { print(node["name"].str() ?? "unnamed"); }
var o = json.object();
ref o.set("hp", json.Value.Int(100));
print(json.pretty(o));
```

`v["key"]` and `v[i]` return a place, not a copy, so walking a large
document costs nothing; on a missing member they give a shared `Null`
(assign through `set`, not through a missing index). `v[i]` on an object is
its i-th member's value. `items()` and `members()` are slices of an
array's elements and an object's members.

**Typed encoding.** `json.encode(value)` and `json.decode<T>(text)` go
straight between JSON text and Bismuth values, through code the compiler
generates for each type (`core.serialize` and `core.deserialize`, which
call a `Writer`'s and a `Reader`'s methods). A struct is an object of its
non-`priv` fields by name; `List<T>`, tuples, fixed arrays, vectors and
matrices are arrays; `Map<str, V>` is an object; an enum without data is
its variant's name; `T?` is `null` or the `T`; a `char` is a one-character
string. Decoding, a missing field takes its default value (a `T?` field
without one is `null`), `priv` fields take their defaults, members the
struct has no field for are skipped, and a missing field without a
default, a duplicate key, a number outside the field's type or ranged type,
or an array of the wrong length is a `Mismatch` error at its position.
Enums with data, `Shared<T>`, pointers and maps with non-`str` keys have
no JSON form yet and are compile errors.

## audio

`import std.audio;` plays sounds through the OS's own audio API and mixes
them on a thread of its own.

```bismuth
let dev = audio.open()?;                       // the default output device
defer dev.close();
let hit = audio.load("hit.wav")?;
let v = dev.play(hit, { volume: 0.8, pan: -0.3, pitch: 1.2 });
let music = dev.play(audio.load("theme.wav")?, { looping: true });
music.setVolume(0.5);
```

**Backends.** On Linux, PulseAudio's simple API (`libpulse-simple.so.0`,
which PipeWire's pulse server also serves), then ALSA (`libasound.so.2`,
the `default` device, or `Options.device`, or `BISMUTH_ALSA_DEVICE`);
both are loaded at run time, as OpenSSL is for TLS, so a program starts
on any machine and `open` returns `AudioError.NoDevice` where there is no
sound server or card. On Windows, WASAPI in shared mode, event-driven,
through COM vtable calls (`std.interop.com`); the stream asks for 32-bit
float at the mixer's rate and lets Windows convert, else takes the
device's mix format. macOS has no device backend yet (`Unsupported`).
`BISMUTH_AUDIO=pulse|alsa|wasapi|offline` overrides `Auto`. ALSA's error
messages are silenced while it is in use.

**The mixer** runs at the device's rate (48 kHz by default) in 32-bit
float stereo and converts each pass to the device's format: `F32`, `I16`,
`I24`, `I32` or `U8`, little-endian, any channel count (mono is the
average of left and right; channels past the second are silent). Each
voice reads its source with a 32.32 fixed-point position, so pitch
changes and loops are exact, with linear (default) or Catmull-Rom cubic
interpolation (`interp: audio.Interp.Cubic`). Mono sources pan with
constant power (centre is -3 dB per side), stereo ones by balance.
Volume, pan and stop ramp over one pass (`periodFrames`, 10 ms by
default), so they don't click. Output is clipped to -1..1. The mixing
path calls no libm, so a mix is bit-identical on every OS.

**Voices and streams** are handles: a voice that has finished, been
stopped or whose device was closed ignores every call, and the device's
memory goes with its last handle. `queue(channels, rate)` returns a
`Stream` that plays what `push` gives it (silence while empty, ending
after `finish` once drained); `stream(channels, rate, feed)` calls `feed`
on the mixer thread to append up to `frames` frames, until it returns
false. A stream has its own rate and is resampled like a sound. The
mixer's mutex is held while a pass is mixed, so device calls wait at most
that long, and `feed` must not call into the device.

**Offline rendering.** `audio.offline(rate, channels, sample)` (or
`backend: Offline`) opens a device whose backend renders into memory:
`render(frames)` mixes that many frames, `output()` takes the bytes.
Tests use it to check mixes byte for byte without a sound card. Other
outputs extend `Backend` (`open`, `wait`, `lock`, `commit`, `close`,
`name`, `realtime`) and open with `openWith([new MyBackend { ... }])`.

**Decoding.** `decodeWav` reads RIFF WAVE: PCM at 8, 16, 24 and 32 bits,
32- and 64-bit float, and `WAVE_FORMAT_EXTENSIBLE`; more than two
channels fold to the first two. `decode` and `load` pick the format by
signature; Ogg Vorbis is recognised but not decoded yet
(`AudioError.Unsupported`).

## csv

`import std.encoding.csv;` reads and writes comma-separated values as RFC
4180 defines them: quoted fields, doubled quotes inside them, line breaks
inside quotes, and rows ending in CRLF or LF. `Options` sets the
`delimiter` and `quote` (ASCII `char`s), `header: true` (the first record
names the columns) and the `mode`; blank lines are skipped and a UTF-8
byte order mark is dropped.

```bismuth
var r = csv.parse(text, { header: true });
let names = ref r.header()?;                // Slice<str>
let age = r.column("age") ?? 1;
for row in r {
    total += row[age].parseInt().or(0);      // row[i] is a Field
    print(row.field("name")?.str() ?? "?");
}
if r.err() != null { /* a for loop stops at the first error */ }
```

A `Row` and its `Field`s are views into the reader's buffer: reading a
record allocates nothing per field, and a field is copied only when
`str()` (or `toList()`) asks for it. A field with doubled quotes is
unescaped into a scratch buffer the reader reuses. A row is valid until
the next read. `ref r.read()` returns `Row? ! CsvError`, null at the end;
`for row in r` stops at the first error and keeps it in `r.err()`. A
`Reader` is a handle, so the copy a `for` loop takes shares its position.
`fromFile(f)` reads an open `fs.File` in chunks, holding only the record
being read; a record that runs past a chunk is read again once the next
chunk is in.

`.strict` (the default) rejects a quote inside an unquoted field, text
after a closing quote, a quote that is never closed, and a record whose
field count differs from the first record's. `.lenient` takes stray
quotes as text, runs an unclosed quote to the end of the input and allows
ragged rows. Errors are `CsvError.Syntax(line, col, why)`, or an
`IoError` from the file; `message()` gives `line:col: why`, with the
column counted in characters.

`writer(opts)` builds text in memory. `field(s)` quotes a field when it
holds the delimiter, the quote or a line break; `value(v)` writes any
value as `"{v}"` would; `endRow()` ends the row with `\n` (`\r\n` with
`crlf: true`). A row of one empty field is written `""`, so it doesn't
read back as a blank line. `take()` hands over the text and `flush(ref f)`
writes it to a file.

## toml

`import std.encoding.toml;` reads TOML 1.0 into a tree and writes it back.

```bismuth
let cfg = toml.parse(text)?;                 // Table ! TomlError
let port = cfg.at("server.port")?.asInt() ?? 8080;
for k, v in cfg { print("{k} = {v.str()} ({v.typeName()})"); }
var server = cfg.getTable("server") ?? toml.Table.new();
ref server.set("port", toml.Value.Integer(9090));   // cfg shares server
print(toml.encode(cfg));
```

`Value` is an enum of `String`, `Integer` (`int`), `Float` (`f64`, with
`inf` and `nan`), `Boolean`, `DateTime`, `Array` and `Table`. A
`DateTime` keeps its `kind` (`OffsetDateTime`, `LocalDateTime`,
`LocalDate`, `LocalTime`) beside a `std.time` `Date` and `Time` and an
offset in seconds; `local()` gives a `time.DateTime` and `instant()` the
`time.Timestamp` of an offset date-time. A `Table` keeps keys in the
order they were added. Tables and arrays are handles: copying one shares
it, so walking a tree copies nothing and changes made through a copy show
in the document; `deepCopy()` copies. `equals` compares deeply.

The parser checks all of TOML 1.0: the four string kinds (a newline right
after the opening `"""` or `'''` is dropped, and CRLF in a multi-line
string becomes LF), integers with `_` and `0x`, `0o` or `0b` (range
checked), floats, dates and times (ranges, leap years), UTF-8, and the
rules on defining tables: no duplicate keys, no `[table]` twice, no
`[table]` for a table made by dotted keys, no dotted keys into a table
made by a header, nothing added to inline tables or to arrays not made by
`[[ ]]`. Errors are `TomlError.Syntax(line, col, why)`. It passes every
TOML 1.0 case of [toml-test](https://github.com/toml-lang/toml-test)
v1.6.0 (185 valid, 371 invalid); they are in `tests/run/toml-test`,
under its MIT licence (`tests/run/toml-test/LICENSE`).

`encode` writes a table's plain values first, then a `[header]` for each
table inside it and `[[header]]`s for each array of tables; a table
holding only tables gets no header of its own. Comments and the input's
layout are not kept. What it writes parses back to an equal tree.

## regex

`import std.text.regex;` then `let re = regex.compile(r"(\d+)-(\d+)")?;`.
Write patterns as raw strings: in a normal string `{` interpolates. The
guide is [wiki/Regular-Expressions.md](../wiki/Regular-Expressions.md).

| Item | What |
|---|---|
| `compile(str) : Regex ! RegexError` | parses and compiles a pattern; `RegexError.Syntax(pos, message)` with `pos` a byte offset in the pattern, or `TooBig(size)` past 50,000 instructions; `e.message()` is one line |
| `escape(str) : str` | backslashes the metacharacters, so the result matches the text itself |
| `Regex` | `isMatch(hay)`; `find(hay)` and `findAt(hay, from) : Match?` (the leftmost match at or after byte `from`); `findAll(hay)` (an iterator of `Match`); `captures(hay)`, `capturesAt(hay, from) : Captures?` and `capturesAll(hay)`; `replace(hay, template)`, `replaceAll`, `replaceN(hay, template, n)` (`n < 0`: all), `replaceAllWith(hay, fn(view Captures) : str)`; `split(hay)`, `splitN(hay, n)`; `pattern()`, `groupCount()` (without group 0), `groupNames()` (`""` for unnamed groups), `groupIndex(name) : int?`; `fresh()`. Interpolates as its pattern |
| `Match` | `start`, `end` (byte offsets, `end` exclusive), `text()`, `len()`, `isEmpty()`; interpolates as its text |
| `Captures` | `len()` (groups, group 0 included), `get(i) : Match?`, `name(n) : Match?`, `text(i)` (`""` when the group took no part), `start(i)`, `end(i)` (-1 then), `expand(template, ref StrBuf)` |

Syntax: literals and `\` escapes (`\t \n \r \f \v \a \e`, `\x41`,
`\x{1F600}`, `\u00e9`, any punctuation); `.` (any character but `\n`,
any with `(?s)`); sets `[a-z]`, `[^...]`, with `\d \w \s \D \W \S` and
POSIX classes `[[:alpha:]]`, `[[:^digit:]]` (`alnum alpha ascii blank cntrl
digit graph lower print punct space upper word xdigit`) inside; `^ $`
(text, or line with `(?m)`), `\A \z`, `\b \B`; groups `(x)`, `(?<name>x)`,
`(?P<name>x)`, `(?:x)`; `x|y`; `* + ? {n} {n,} {n,m}` (counts up to 1000),
each lazy with a trailing `?`; flags `(?imsx)`, `(?i:x)`, `(?-i)`. `\d \w
\s \b` and the POSIX classes are ASCII; `(?i)` folds case with Unicode's
simple folds (Latin, Greek, Cyrillic, Armenian, Georgian, Glagolitic,
Coptic, fullwidth and Deseret letters, and the Kelvin and Ångström signs).
Not supported, each refused by `compile` with its own message:
backreferences, look-around, atomic groups, possessive repetition, `\p`
Unicode classes.

Matching is leftmost-first, as in Perl, Python, Go and Rust. `findAll`,
`replaceAll` and `split` skip an empty match that starts where the
previous match ended. Offsets are bytes and always fall between
characters; bytes that are not valid UTF-8 match no set, not even `.`.

Every search is linear in the text. The pattern compiles to a Thompson
NFA (and a reversed copy); a search first looks for a literal prefix, or
a literal every match must contain, with `memchr`; then a lazy DFA, whose
states are built as needed and kept in the `Regex`, runs forward to the
end of the leftmost match and backward over the reversed program to its
start; groups come from a bounded backtracker for short matches and a
Pike VM otherwise. A DFA that would grow past 4096 states drops its cache
and leaves that search to the Pike VM. Copies of a `Regex` share its
caches, so a `Regex` is not for use by two threads at once: give each its
own `fresh()` copy.

## Compiler intrinsics

`mem.*` (unsafe memory: `alloc` `allocZeroed` `realloc` `free` `read` `write` `take` `drop` `copy` `move` `zero` `offset` `cast` `addr` `null` `isNull` `size` `align` `needsDrop` `forget`) and `core.*` (`fmt` `hash` `encode` `decode` `typeName` `fields` `checkIndex` atomics, `static`, `fnAddr`) are what the library is built from. `core.fields<T>()` describes a struct for code that fills one from outside data: a line `<size> <flags>` (`-`, or `v` with a vtable, `p` when packed), then `<offset> <name> <type>` per field, inherited ones first; it is `""` for other types. User code rarely needs them.

## Wire format (`core.encode` / `net`)

Packed structs are their exact bytes (with their declared byte order).
Otherwise: scalars little-endian at their natural width (`bool` 1 byte,
`char` 4), `str` as u32 length + bytes, `List<T>` as u32 count + elements,
structs/tuples/arrays field by field, enums as an i32 tag + payload, and
`T?` as one byte + value. TCP messages carry a 4-byte little-endian length
prefix; a UDP message is one datagram. With `reliable: true` a datagram
starts with a kind byte (1 a message, 2 an ack) and a u32 sequence number;
with `compress: .lz4` a message body is its u32 length and an LZ4 block.

## Networking

All sockets are non-blocking underneath. Every wait (`accept`, `read`,
`recvFrom`, a TLS handshake, an HTTP response) polls in slices of at most
50 ms, so a task blocked in one stops with `NetError.Cancelled` (or
`HttpError.Cancelled`) soon after it is cancelled, and with `Timeout` after
the timeout it was given (`0.s` means no limit). A `Stream`, `Listener` or
`UdpSocket` is a handle: copies share the socket, which closes on `close()`
or when the last copy goes away. Listening on an empty host (`":8080"`)
takes IPv6 and IPv4 on one socket where the system allows it; addresses of
IPv4 peers on such a socket read as plain IPv4.

**HTTP**: the client sends HTTP/1.1 with `Host`, `User-Agent` and
`Content-Length`, reads `Content-Length`, chunked and close-delimited
bodies, skips `1xx` responses, follows `301 302 303 307 308` up to
`maxRedirects` (303, and 301/302 after a POST, become GET; credentials are
dropped across hosts), and can go through an HTTP proxy (`proxy`, with
CONNECT for https). `Client` keeps connections alive and retries once on a
new one when a kept connection turns out closed. The server reads each
request's body (`Content-Length` or chunked, `Expect: 100-continue`, up to
`maxBodyBytes`), answers 400, 404, 405 (with `Allow`), 408 and 413 itself,
keeps connections alive (HTTP/1.1 unless `Connection: close`; HTTP/1.0 with
`keep-alive`), serves each connection on its own task (up to
`maxConnections`), and stops when its task is cancelled. Route patterns are
literal segments, `:name` segments and a trailing `*`. Not supported:
HTTP/2, cookies, streaming bodies (a body is read
into memory whole), and a handler cannot recover from a panic.

**gzip**: the client sends `Accept-Encoding: gzip` and decodes a gzip (or
`deflate`, which is zlib-wrapped) body, dropping `Content-Encoding` and
`Content-Length` from `fields`; a body that fails to decode is
`HttpError.BadResponse`. A request that sets `Accept-Encoding` itself gets
the body as sent. On the server, `resp.gzipFor(req)` gzips a body of 1 KiB
or more when the request accepts gzip, and adds `Vary: Accept-Encoding`.

**Reliable UDP** (`{ proto: .udp, reliable: true }`, both sides): each
message is numbered and acknowledged; the sender resends it every 25 ms
(growing to 250 ms) until it is acked or `timeoutMs` passes, and receivers
drop duplicates and stale messages, so messages arrive once and in order.
`send` and `broadcast` return once acknowledged; a `Conn` gives
`NetError.Timeout` if its peer never acks, a `Server` stops resending to a
silent client. Acks go out while the receiving side reads (`recv`,
`receive`, `messages`, `broadcast`), so keep reading as long as the peer
may still send. One message is in flight per peer at a time.

**lz4** (`{ compress: .lz4 }`, both sides): message bodies travel as their
length (u32) and an LZ4 block, over TCP and UDP.

### TLS

`std.net.tls` is TLS 1.3 (RFC 8446) and TLS 1.2 (RFC 5246), client and
server, written in Bismuth on `std.crypto` and `std.crypto.x509`, as
rustls is in Rust: no OpenSSL or other library is loaded, so a program is
one self-contained binary on Linux, macOS and Windows. A TLS stream is an
ordinary `net.Stream`; its reads and writes wait through net's waits like
any socket's, so they are cancellable and take timeouts.

```bismuth
import std.net;
import std.net.tls;

let s = await net.tls.connect("example.com:443")?;                   // system CAs, SNI, host name check
let s2 = await tls.connect("mesh-7:8443", { verifier: tls.Verifier.pinned([peerSpkiSha256]) })?;
let s3 = await tls.connect("10.0.0.5:443", { caFile: "ca.pem", alpn: ["h2", "http/1.1"] })?;
print("{tls.info(s3).version} {tls.info(s3).alpn}");

let cfg = tls.ServerConfig.new({
    certs: [tls.CertifiedKey.load("a.pem", "a.key")?, tls.CertifiedKey.load("b.pem", "b.key")?],
    alpn: ["http/1.1"],
})?;
let secure = await cfg.accept(await listener.accept()?)?;
cfg.setCertificate(tls.CertifiedKey.fromPem(renewedChain, renewedKey)?);   // later handshakes use it
```

| Item | What |
|---|---|
| Client | `connect(addr, opts)`, `client(stream, host, opts)`; `Options`: `verify` (false: accept anything, for tests), trust anchors from `caFile`, `caDir` and `roots` (an `x509.Roots`; any of them replaces the system's unless `systemRoots: true`), `verifier`, `serverName` (SNI and the name checked; default the host), `alpn`, a client certificate (`certFile` and `keyFile`, or `clientCert`), `minVersion` and `maxVersion` (`.Tls12`, `.Tls13`), `cipherSuites` and `groups` (to restrict them), `timeout` |
| `Verifier` | `standard()` (the default: the chain against the anchors with `x509.verify`, purpose server auth, and the name), `pinned(spkiSha256s)` (the leaf's `Certificate.spkiSha256()` must be one of them; for mesh peers with self-signed certificates), `custom(fn(view PeerInfo) : void ! str)` (an error text rejects the peer), `none()` |
| Server | `serverConfig(certFile, keyFile)`, `serverConfigPem(certPem, keyPem)`, `ServerConfig.new(ServerOptions)`; `ServerOptions`: `certs` (among those whose leaf is valid for the client's SNI name, or all when none is, the first whose key signs in a way the client accepts, so an ECDSA and an RSA certificate for one name serve every client), `resolve` (`fn(view Hello) : CertifiedKey?`, asked first: `Hello` has `serverName`, `sigSchemes`, `alpn`), `alpn` (the server's preference wins; a client offering none of them gets `no_application_protocol`), `clientAuth` (`.None`, `.Optional`, `.Required`) with `clientRoots`, versions, suites and groups; `accept(stream, timeout)`, `update(opts)` and `setCertificate(ck)` swap the settings for later handshakes (copies of the config share them), `options()` |
| `CertifiedKey` | a chain (leaf first) and the leaf's `crypto.PrivateKey` (Ed25519, P-256 or RSA): `new(chain, key)` (checks they match), `fromPem(chain, key)`, `load(certFile, keyFile)` |
| After the handshake | `info(stream) : Info { version, cipherSuite, alpn, serverName, peerCertificates }`; `stream.tlsVersion()`; `keyUpdate(stream, requestPeer)` (TLS 1.3) |
| Misc | `available()` (always true), `version()`; the protocol's numbers (`TLS_AES_128_GCM_SHA256`, `GROUP_X25519`, `SIG_ED25519`, ...) for `cipherSuites` and `groups` |

What is spoken: TLS 1.3 with X25519 and P-256 key shares (a
HelloRetryRequest either way when the peer prefers the other), the suites
TLS_CHACHA20_POLY1305_SHA256, TLS_AES_128_GCM_SHA256 and
TLS_AES_256_GCM_SHA384, the middlebox compatibility mode, KeyUpdate
(also sent by itself before AES-GCM's limits), close_notify and
record_size_limit (RFC 8449, honoured when a client asks); TLS 1.2 with
ECDHE-ECDSA and ECDHE-RSA and AES-GCM or ChaCha20-Poly1305 (RFC 5289 and
7905), the extended master secret (RFC 7627), renegotiation_info (RFC
5746) and the downgrade protection of RFC 8446 4.1.3. Signatures checked:
Ed25519, ECDSA with P-256 and P-384, RSA-PSS (rsae, SHA-256/384/512) and,
for TLS 1.2 and certificates, RSA PKCS#1 v1.5; made: Ed25519, ECDSA P-256
and RSA-PSS (and PKCS#1 v1.5 for TLS 1.2 peers that ask for it).
The same handshake runs over QUIC (RFC 9001) for `std.net.quic`:
`quicClientHandshake` and `quicServerHandshake` on a `Conn` made by
`quicConn` with `QuicHooks` move handshake messages through CRYPTO frames
and hand each traffic secret to the connection, with
quic_transport_parameters, required ALPN, and no middlebox compatibility
mode. Renegotiation is refused with a no_renegotiation warning. Not supported:
session tickets and resumption (a client ignores NewSessionTicket, a
server issues none and skips the 0-RTT data a client sends with another
server's ticket, as RFC 8446 4.2.10 says), 0-RTT, TLS 1.1 and older, RSA key exchange, DHE and
CBC suites, post-handshake client authentication. Failures are
`NetError.Tls(message)`; a failed check sends the alert RFC 8446 asks for
and names it ("certificate verify failed: certificate expired: CN=...",
"the peer sent the alert unknown_ca").

Records are encrypted and decrypted in place in the connection's
buffers, and each flight's handshake messages share records. Secrets (keys, traffic
secrets, ECDHE shares) only go through std.crypto's constant-time code.
ChaCha20-Poly1305 is offered and chosen first because without AES
instructions it is the fastest here. On a recent x86-64, a TLS 1.3
handshake over loopback costs both sides together about 1.9 ms with an
Ed25519 certificate, 2.4 ms with P-256 and 6.8 ms with RSA-2048 (RSA
signing dominates), the same over TLS 1.2; bulk data moves at about
240 MB/s through both ends in one process (encrypting and decrypting).
Tested against RFC 8448's traces (the key schedule, record protection,
CertificateVerify and Finished byte for byte, and the client run against
the traces' server records), against `openssl s_client` and
`openssl s_server`, and over loopback in every combination above.

### QUIC

`std.net.quic` is QUIC version 1 (RFC 9000, RFC 9001, RFC 9002) with
unreliable datagrams (RFC 9221), client and server, written in Bismuth
over net's UDP sockets with `std.net.tls` doing the TLS 1.3 handshake
in CRYPTO frames, as quinn does in Rust: no library is loaded. An
`Endpoint` is a UDP socket and the task that receives its datagrams,
routes them to connections by connection ID and runs their timers; a
client endpoint can make many connections and a server one accepts them.
Calls wait like a socket's: they are cancellable and take timeouts.

```bismuth
import std.net.quic;
import std.net.tls;

let c = await quic.connect("example.com:4433", { tls: { alpn: ["echo"] } })?;
let s = await c.openStream()?;
await s.writeAll("hello".bytes())?;
await s.finish()?;
let reply = await s.readAll()?;
c.sendDatagram(state.bytes())?;                        // unreliable, never sent twice

let ep = quic.listen(":4433", { tls: tls.ServerConfig.new({ certs: [ck], alpn: ["echo"] })?, retry: true })?;
loop {
    let conn = await ep.accept()?;
    spawn serveConnection(conn);                        // acceptStream, acceptUniStream, recvDatagram ...
}
```

| Item | What |
|---|---|
| Endpoints | `connect(addr, cfg)` (an endpoint of its own), `endpoint(":0")` then `Endpoint.connect` (many connections on one socket), `listen(addr, ServerConfig)`; `ClientConfig { tls, transport }` (`tls` is a `tls.Options`: verification, `alpn` (required), client certificates), `ServerConfig { tls, transport, retry, maxConnections }` (`tls` is a `tls.ServerConfig` whose `alpn` names the protocols) |
| `Connection` | `openStream` `openUniStream` (waiting while the peer's stream limit is reached), `acceptStream` `acceptUniStream`, `sendDatagram` `recvDatagram` `maxDatagramSize`, `close(code, reason)`, `closed()` (why it ended), `remoteAddr` `alpn` `info` (cipher suite, peer certificates) `stats` (`rtt`, `cwnd`, `mtu`, packets sent, received and lost, `keyUpdates`, `retried`), `keyUpdate()` |
| `Stream` | `read(buf, max)` (0 at the end), `readAll` `readExact` `readText`, `write` `writeAll` `writeText` (waiting while the stream's send buffer is full), `finish` (FIN), `flush` (wait until the peer acknowledged everything), `reset(code)` (RESET_STREAM), `stopSending(code)` (STOP_SENDING), `setReadTimeout` `setWriteTimeout`, `id`, `isUni` |
| `Options` | `idleTimeout` (30 s; the smaller of both sides' applies), `keepAlive` (PING after this long without sending), `handshakeTimeout`, `maxStreamsBidi` and `maxStreamsUni` (100 each: open at once, raised as streams close), `streamWindow` (1 MiB) and `connectionWindow` (8 MiB) of flow control, `sendBuffer` per stream, `maxDatagramSize` (0 turns DATAGRAM frames off), `datagramQueue`, `mtuDiscovery` |
| Errors | `QuicError`: `Timeout`, `Cancelled`, `Closed`, `IdleTimeout`, `Refused` (no common version), `ConnectionClosed(code, reason)` and `ApplicationClosed(code, reason)` (the peer's CONNECTION_CLOSE), `Transport(code, reason)` (a protocol error found here), `StreamReset(code)`, `StopSending(code)`, `StreamLimit`, `TooLarge`, `Unsupported`, `Tls(message)`, ...; `message()` names transport errors and TLS alerts |

What is spoken: Initial, Handshake and 1-RTT packets with header
protection, coalesced in datagrams and padded to 1200 bytes when they
carry Initial packets; AES-128-GCM, AES-256-GCM and ChaCha20-Poly1305
(with AES or ChaCha20 header protection); version negotiation (a server
answers versions it does not speak); Retry (`retry: true` makes clients
prove their address with an HMAC-protected token first); transport
parameters, checked both ways against the connection IDs seen; issued
and retired connection IDs with stateless reset tokens (a server
answers packets for connections it no longer has with a stateless
reset); streams of both kinds with stream and connection flow control,
credit given back as the application reads; ACKs (at once in the
handshake, for out-of-order packets and probes, else every second
packet or within a quarter of the RTT), RTT estimation, packet- and
time-threshold loss detection, the probe timeout and NewReno
congestion control with persistent congestion, and pacing; key updates (by
`keyUpdate()`, by the peer, and every 4 million packets); path MTU
probing from 1200 to 1452 bytes; anti-amplification limits; idle timeout
and keep-alives; CONNECTION_CLOSE with transport and application codes
(and TLS alerts as CRYPTO_ERROR). A server follows a client whose
address changes (NAT rebinding). Not supported: 0-RTT and session
resumption, client-initiated migration, ECN, CUBIC.

Each connection's state is a sans-I/O core (datagrams in, datagrams
out, timers) behind a lock; its handshake runs on a task of its own,
through TLS's QUIC hooks (`std.net.tls`'s `QuicHooks`). Waits sleep on
the connection's lock and condition (`core.Sync`) in slices of 20 ms,
checking for cancellation, as `Chan` does.
Tested against RFC 9001 Appendix A byte for byte (both Initial packets,
the Retry integrity tag, the ChaCha20-Poly1305 short header packet and
its key update), RFC 9000's integer and packet number examples, over
loopback (hundreds of streams through a limit of 100, 4 MB each way,
datagrams, resets, key updates, idle timeout, keep-alive, Retry, version
negotiation, failed handshakes, and a relay that drops every 11th
datagram and reorders others), and against aioquic both ways when
Python has it (tests/quic/interop.bi).

### HTTP/3 and WebTransport

`std.net.http3` is HTTP/3 (RFC 9114) on `std.net.quic`, with QPACK (RFC
9204) and WebTransport over HTTP/3 as browsers speak it, as the h3 and
wtransport crates are in Rust. Requests and responses are
`std.net.http`'s `Request`, `Response` and `Headers`, and an
`http.Server`'s routes can be served over HTTP/3 unchanged.

```bismuth
import std.net.http;
import std.net.http3;

let c = await http3.connect("example.com")?;                 // port 443; ALPN h3
let r = await c.get("/index.html")?;
var up = await c.open({ method: "PUT", url: "/files/a.bin" })?;   // stream a body
await up.write(chunk)?;
await up.finish()?;
let resp = (ref up.response())?;

var srv = http3.Server.new(handler);              // fn(ref http3.ServerRequest): read, respond, write, finish
var srv2 = http3.Server.routes(app);              // an http.Server
ref srv.webtransport("/live/:room", session => { ... });   // fn(http3.Session)
spawn srv.listen(":443", { tls: cfg });           // cfg = tls.ServerConfig with alpn ["h3"]
```

| Item | What |
|---|---|
| Client | `connect(addr, ClientConfig { tls, transport, http })`; `Client.send(Request)` (whole bodies), `get`, `post`, `open(Request)` → `Exchange` (`write` `writeText` `finish` for the request body, `response()` for status and fields, `read` `readAll` for the body as it arrives, `cancel`), `webtransport(path, headers)` → `Session`, `connection()`, `close()`; `Request.url` is absolute (`https://...`) or a path on this server |
| Server | `Server.new(fn(ref ServerRequest))` (streaming), `Server.routes(http.Server)` (bodies read whole, then `handle`), `webtransport(pattern, fn(Session))`, `maxRequests` per connection; `listen(addr, ServerConfig { tls, transport, http, retry, maxConnections })`, `serve(quic.Endpoint, Options)`; a cancelled server sends GOAWAY |
| `ServerRequest` | `head` (an `http.Request`: method, `url` as sent, `path`, `query`, `headers` with `host` from `:authority`, `remote`, `version` "HTTP/3"), `read(buf, max)` `readAll`, `respond(status, headers)`, `write` `writeText` (respond 200 first if nothing was sent), `finish`, `send(Response)` (whole), `stream()` |
| `Session` | `id` `request` (the CONNECT request with route parameters), `acceptStream` `acceptUniStream` `openStream` `openUniStream` (plain `quic.Stream`s), `sendDatagram` `recvDatagram` `maxDatagramSize`, `isClosed`, `close`; the session ends when its handler returns or its CONNECT stream does |
| `Options` | `qpackTableCapacity` (0: the peer may not use QPACK's dynamic table), `maxFieldSectionSize`, `webtransport` (offer it: needed by a client that opens sessions; servers turn it on when they have WebTransport routes), `maxBodyBytes` |
| QPACK | `encodeFields(fields, huffman)` (static table and Huffman only), `Decoder` (`decode(block, streamId)`, `encoderStream(bytes)`: the dynamic table, answering with the decoder stream's instructions), `huffmanEncode` `huffmanDecode`, `putInt` `getInt` |
| Errors | `H3Error`: `QuicError(e)`, `Protocol(code, reason)` (the connection broke HTTP/3), `Message(reason)` (a malformed message; the stream is reset with H3_MESSAGE_ERROR), `Rejected(code)`, `GoAway`, `NotFound` (no WebTransport endpoint), `BadUrl`, `Unsupported` |

HTTP/3: control streams with SETTINGS (unknown and reserved settings,
frame and stream types ignored as RFC 9114 asks), GOAWAY both ways,
QPACK encoder and decoder streams, field validation (lower-case names,
pseudo-header fields first and once, no connection-specific fields),
1xx responses skipped, trailers read and dropped, extended CONNECT (RFC
9220). WebTransport: SETTINGS_ENABLE_WEBTRANSPORT and the later
WEBTRANSPORT_MAX_SESSIONS, H3_DATAGRAM (RFC 9297 and the draft
codepoint), `sec-webtransport-http3-draft` headers, bidirectional
streams (0x41 and the session ID) and unidirectional ones (type 0x54)
both ways, datagrams prefixed with the quarter stream ID; streams that
arrive before their session's CONNECT wait for it briefly. Not
supported: server push (no MAX_PUSH_ID is ever sent), the dynamic table
when encoding, blocked streams, priorities (RFC 9218; the header passes
through), CONNECT tunnels other than WebTransport (501).
Tested against RFC 9204 Appendix B (B.1 encoded byte for byte; B.2 to
B.5 decoded, with the decoder stream's answers), RFC 7541's Huffman and
integer examples, over loopback, and against aioquic's HTTP/3 and
WebTransport both ways.

## Processes

`std.os.process` runs other programs. Arguments are a `List<str>` and
reach the program unchanged: there is no shell, so nothing in them is
expanded or split. A name without a path separator is looked up in `PATH`.

```bismuth
let r = process.run(["git", "status", "--short"])?;
if !r.status.success() { eprint(r.stderr); }

let c = process.start(["sort"], { stdin: .pipe, stdout: .pipe })?;
let out = c.output("b\na\n")?;        // feeds stdin, reads stdout, waits
```

Each of the child's stdin, stdout and stderr is `.inherit` (this
program's own, the default for `start`), `.pipe` or `.discard` (the null
device). `run` pipes stdout and stderr and returns them with the exit
status. `output(input)` writes `input` to a piped stdin while it reads
stdout and stderr together (poll on Linux and macOS, a thread per pipe on
Windows), so a child that writes a lot to both never waits on a full pipe.
`readStdout` and `readStderr` read what has arrived, for streaming;
reading one pipe to its end while the child fills the other can wait
forever, which is what `output` is for. `wait` closes stdin first.
Starting a child that inherits stdout or stderr flushes this program's
stdout, so their lines come out in order.

`Options.env` changes the child's environment in order: `setEnv(name,
value)`, `removeEnv(name)`, and `clearEnv: true` to start from nothing.
`cwd` sets its working directory. On Windows, names compare without case.

`ExitStatus` has the exit `code`, or on Linux and macOS the `signal` that
ended the process (`code` is then null); `kill()` sends SIGKILL there and
calls `TerminateProcess` with exit code 1 on Windows. A `Child` is a
handle: copies share the process, and when the last goes away its pipes
are closed. The process is not killed then; one never waited for is
reaped if it has already ended.

Errors are `ProcessError`: `NotFound(path)` (the program or the working
directory), `PermissionDenied(path)`, `InvalidInput(reason)` (an empty
argument list, a NUL byte, a bad variable name), `NotPiped(stream)` and
`Io(message)`.

Per OS: on Linux, glibc's `posix_spawnp` (a `clone(CLONE_VM |
CLONE_VFORK)` and `execve`, with exec errors returned to the caller), pipes
from `pipe2(O_CLOEXEC)`, and every descriptor above 2 closed in the child
(glibc 2.34; a working directory needs 2.29). On macOS, `posix_spawnp`
with `POSIX_SPAWN_CLOEXEC_DEFAULT`. The child starts with no signals
blocked and SIGPIPE at its default; this program ignores SIGPIPE once it
pipes a child's stdin, so writing to a child that has exited is an error
rather than the end of the program. On Windows, `CreateProcessW` with the
command line quoted as the C runtime parses it back (`CommandLineToArgvW`
rules: quotes around arguments with spaces, tabs or quotes, `\"` for a
quote, backslashes doubled only before a quote), UTF-16 throughout, and an
explicit handle list, so the child inherits its three handles and nothing
else. `.bat` and `.cmd` files are refused: cmd.exe parses its command line
by other rules, so run `cmd.exe /c` with your own quoting.

## time

`import std.time;`. Two clocks, which must not be mixed up:

- `time.now() : Instant` reads the **monotonic** clock. It never goes back
  and its zero is arbitrary; use it to measure elapsed time (`a - b`,
  `i.elapsed()`), for timeouts and frame loops.
- `Timestamp.now()` reads the **wall clock**: Unix time, seconds since
  1970-01-01T00:00:00Z. It names the same instant everywhere, so it is what
  to store, send and show, but the system can step it backwards or
  forwards (manual changes, NTP), so never time anything with it.
  `time.unixMillis()` is the same clock in milliseconds.

The calendar is the proleptic Gregorian one (dates before 1582 counted as
if the Gregorian rules already applied; year 0 is 1 BC) with no leap
seconds, as in ISO 8601 and Unix time. Dates convert to day counts with
Howard Hinnant's `days_from_civil` and `civil_from_days`, so every
conversion is a handful of integer operations with no tables or loops.
Years run from `MIN_YEAR` (-999999) to `MAX_YEAR` (999999). None of the
types below allocates, except a named `Zone`'s shared table and the
strings the text functions return.

| Type | What | Methods |
|---|---|---|
| `Date { year, month, day }` | a calendar date | `new(y, m, d) : Date ! TimeError` (checked), `fromUnixDays(n)`, `fromOrdinal(y, n)`, `fromIsoWeek(y, w, Weekday)`, `unixDays` `isValid` `weekday` `dayOfYear` `isoWeek` (`IsoWeek { year, week }`) `isLeapYear` `daysInMonth` `addDays` `addMonths` `addYears` (clamping the day: 01-31 + 1 month is 02-28 or 02-29) `daysUntil` `at(Time)` `atMidnight` `strftime`, `parse` (`YYYY-MM-DD`), `<` |
| `Time { hour, minute, second, nano }` | a time of day | `new(h, m, s = 0, nano = 0)` (checked), `fromSecondOfDay`, `secondOfDay` `isValid` `strftime`, `parse` (`HH:MM[:SS[.f]]`), `<` |
| `DateTime { date, time }` | both, with no zone | `new(y, mo, d, h = 0, mi = 0, s = 0, nano = 0)`, `fromUnix(secs, nano)` (read in UTC), `year` ... `nano` `weekday` `dayOfYear` `isoWeek` `unixSeconds` `asUtc` `withOffset(secs)` (to a `Timestamp`), `addDays` `addMonths` `addYears`, `+ Duration`, `minus(Duration)`, `a - b : Duration`, `strftime`, `parse`, `<` |
| `Timestamp { secs, nanos }` | a wall-clock instant: Unix seconds, and nanoseconds 0 to 999999999 | `now()`, `fromUnix(secs, nanos)`, `fromUnixMillis`, `fromUnixNanos`, `unixMillis` `unixNanos`, `utc() : DateTime`, `inZone(zone)` `local()` `: ZonedDateTime`, `+ Duration`, `minus(Duration)`, `a - b : Duration` (panics past 292 years), `rfc3339` `strftime`, `parse` (RFC 3339), `<` |
| `Zone` | a time zone; cheap to copy | `Zone.utc()`, `Zone.fixed(secs)`, `Zone.load(name, dir = "")`, `Zone.fromTzif(name, bytes)`, `Zone.posix(rule)`; `name` `isFixed` `offsetAt(ts)` `infoAt(ts) : ZoneOffset { seconds, dst, abbr }` `nextTransition(ts) : Timestamp?` `resolve(DateTime) : LocalResult` `at(DateTime) : ZonedDateTime` `now()` |
| `ZonedDateTime { local, offset, timestamp, zone }` | an instant and its wall-clock reading in a zone | `ZonedDateTime.of(ts, zone)`, `date` `time` `year` ... `nano` `weekday` `abbr` `isDst` `withZone`, `addDays` `addMonths` `addYears` (calendar: the same wall-clock time, resolved again), `+ Duration` `minus` (exact time), `a - b`, `<` (by instant), `rfc3339` `strftime` |
| `Weekday` | `Monday` to `Sunday` | `number` (ISO: 1 to 7), `fromNumber`, `name`, `shortName` |

Also `isLeapYear(y)`, `daysInMonth(y, m)`, `daysInYear(y)`,
`daysFromCivil(y, m, d)`, `civilFromDays(n)`, `monthName(m)`,
`monthShortName(m)`, and `hours(n)`, `days(n)`, `weeks(n)` for the
`Duration`s the prelude has no suffix for. Errors are `TimeError`:
`OutOfRange(what)`, `BadFormat(text, why)`, `UnknownZone(name)`,
`BadZoneData(name)`.

**Zones.** `Zone.load("Europe/Paris")` reads a TZif file (RFC 8536,
versions 1 to 4, including the TZ rule at the end of version 2+ files that
covers times after the table, which "slim" files rely on): from `dir` when
given, else from the directory in `ZONEINFO` when set, else from
`/usr/share/zoneinfo` (and `/usr/lib/zoneinfo`, `/usr/share/lib/zoneinfo`,
`/etc/zoneinfo`). Windows has no zone files, so there `load` needs `dir`
or `ZONEINFO`; `"UTC"` loads anywhere. `localZone()` is `TZ` when it is
set (empty for UTC, a zone name, a path to a TZif file, or a POSIX rule
such as `CET-1CEST,M3.5.0,M10.5.0/3`, with or without a leading `:`), else
`/etc/localtime` on Linux and macOS, and on Windows the system setting from
`GetDynamicTimeZoneInformation`, turned into a rule (its current rule is
applied to every year). Whatever can't be read gives UTC, as C's `tzset`
does. A zone's offsets are seconds east of UTC.

**Gaps and overlaps.** `zone.resolve(local)` maps a wall-clock reading to
instants: `Unique`; `Overlap` when the clocks went back and it happened
twice (`earlier` and `later`); or `Gap` when the clocks jumped over it
(`earlier` is the reading taken with the offset after the jump, `later`
with the one before). `zone.at(local)` takes the later one in a gap (so
02:30 in a 02:00 to 03:00 jump is 03:30) and the earlier one in an
overlap, as RFC 5545 and JavaScript's Temporal do by default. Both look a
day either side of the reading, which is enough for every real zone.

**Text.** `print` shows `Date`, `Time`, `DateTime` and `Timestamp` in
ISO 8601 and RFC 3339 form (`2024-02-29`, `09:05:07.12`,
`2024-02-29T09:05:07.12`, `2024-02-29T14:05:07.12Z`; fractions without
trailing zeros; years outside 0 to 9999 with a sign) and a
`ZonedDateTime` with its offset (`2024-02-29T09:05:07.12-05:00`, `Z` for
UTC, `+HH:MM:SS` for historical offsets that aren't whole minutes).
`parseRfc3339(s) : ZonedDateTime ! TimeError` reads RFC 3339 into a
fixed-offset zone; it also takes `t`, `z` and a space for `T`, `+HHMM` and
`+HH` offsets, a comma before the fraction, and more than nine fraction
digits (the rest are dropped). Leap seconds (`:60`) are refused.

`strftime(pattern)` on every type takes these directives; anything else is
copied as written. `%-d` (and so on) drops the padding. English names only.

| | | | |
|---|---|---|---|
| `%Y` year (4+ digits) | `%y` year % 100 | `%C` century | `%G` ISO week year |
| `%m` month 01-12 | `%d` day 01-31 | `%e` day, space-padded | `%j` day of year 001-366 |
| `%H` hour 00-23 | `%I` hour 01-12 | `%p` AM/PM | `%M` minute |
| `%S` second | `%L` milliseconds | `%f` microseconds | `%N` nanoseconds |
| `%a` `Mon` | `%A` `Monday` | `%b` `%h` `Jan` | `%B` `January` |
| `%u` weekday 1-7, Monday 1 | `%w` weekday 0-6, Sunday 0 | `%V` ISO week 01-53 | `%s` Unix seconds |
| `%F` `%Y-%m-%d` | `%T` `%H:%M:%S` | `%R` `%H:%M` | `%n` `%t` `%%` |
| `%z` `-0500` | `%:z` `-05:00` | `%Z` `EST` | |

`%z`, `%Z` and `%s` know the offset on a `ZonedDateTime` and a `Timestamp`
(UTC); on a `DateTime`, `%z` and `%Z` print nothing and `%s` reads it as
UTC.

## cli

`import std.cli;`. A `Command` declares flags, positional arguments and
subcommands; `parse(args)` reads a `List<str>` (the arguments without the
program's name) into `Matches`, or stops with a `CliError`. Tests pass
their own lists; `parseOs()` reads `os.args()` from index 1, and with
`parseOrExit(args)` prints the help and exits with 0 on `--help`, or
prints the error and usage to stderr and exits with 2.

| Declare (`ref cmd.…`) | Read (`m.…`) | |
|---|---|---|
| `boolFlag(name, short = null, help = "")` | `bool(name)` | false unless given; `--name=true/false` (also `yes/no`, `on/off`, `1/0`) |
| `intFlag(name, short, help, def = 0, required = false, valueName = "N")` | `int(name)` | read with `str.parseInt` |
| `floatFlag(..., f64 def = 0.0, ..., valueName = "X")` | `float(name)` | read with `str.parseFloat` |
| `strFlag(..., str def = "", ..., valueName = "VALUE")` | `str(name)` | |
| `listFlag(name, short, help, required, valueName)` | `list(name)` | repeatable; values in order |
| `arg(name, help = "", required = true)` | `str(name)` | the next positional argument, `""` when absent |
| `restArgs(name, help = "", required = false)` | `list(name)` | the remaining positional arguments |
| `command(sub)` | `command`, `sub() : Matches?` | a subcommand; its name is the first positional argument, and the words after it are its own |

`isSet(name)` reports whether a flag or argument was given. Reading an
undeclared name, or one of another kind, panics. Declaring a flag name
twice, a short form longer than one character, or positional arguments
beside subcommands panics too: those are mistakes in the program.

Accepted forms: `--name value`, `--name=value`, `-n value`, `-nvalue`,
`-n=value`; bundled short bools ending in at most one value flag
(`-vkw 640`); `--` to end the flags; `-` and negative numbers (`-3`, when
no short flag is a digit) as positionals. `--help` and `-h` (unless the
program declares them) stop parsing with a `Help` error whose message is
the generated help: the about text, a usage line, and aligned
`Arguments`, `Options` (with defaults, `(required)` and `(repeatable)`)
and `Commands` sections.

`CliError { kind, message, suggestion, usage, command }`: `kind` is an
`ErrorKind` (`Help`, `UnknownFlag`, `MissingValue`, `BadValue`,
`MissingFlag`, `MissingArg`, `UnexpectedArg`, `UnknownCommand`,
`MissingCommand`); `message` is one line, as `unknown flag --verbos (did
you mean --verbose?)`, and is what printing the error shows;
`suggestion` is the closest declared flag or command within about one edit
per three letters (optimal string alignment distance, so swapped
neighbours count as one edit), or `""`; `usage` and `command` are the
usage line and full name (`git remote add`) of the command that failed.

## sqlite

`import std.db.sqlite;` then `sqlite.open("game.db")?`. The module loads
the system's SQLite when a program first opens a database:
`libsqlite3.so.0` (or `libsqlite3.so`) on Linux, `/usr/lib/libsqlite3.dylib`
on macOS, `winsqlite3.dll` (System32, Windows 10 and 11) or a `sqlite3.dll`
on the search path on Windows; `BISMUTH_LIBSQLITE` names another file.
Without one, `open` returns `SqlError` with code `UNAVAILABLE` (-1) and
`available()` is false. There is no bundled C and nothing to build.

```bismuth
import std.db.sqlite;

struct Score { str name; int points; }

let db = sqlite.open("game.db")?;                  // also ":memory:", and Options
db.exec("create table if not exists scores (name text, points int)")?;
db.exec("insert into scores values (?, ?)", "ryan", 1200)?;
for s in db.query<Score>("select name, points from scores where points > ?", 1000)? {
    print("{s.name} {s.points}");
}
```

| Item | What |
|---|---|
| `open(path, Options)` | `Options { readOnly = false, create = true, uri = false, busyTimeout = 5.s, cacheSize = 32 }`; extended result codes are on |
| `Db` | a handle: copies share the connection, which closes when the last one goes away or at `close()` (for every copy). One thread at a time |
| `exec(sql, a, b, ...)` | runs a statement with up to eight parameters and returns the rows changed; without parameters `sql` may hold several statements |
| `query<T>(sql, ...)` | `List<T>`: each row into a struct, field by column name (exact, else ASCII case-insensitive); extra columns are ignored, a missing one is an error unless the field is `T?` |
| `rows(sql, ...)` | `List<Row>`, untyped |
| `prepare(sql)` | `Stmt`, outside the cache: `bind(i, v)` (from 1), `step() : bool`, `row()`, `get<T>()`, `exec()`, `query<T>()`, `rows()`, `reset()`, `sql()`; finalized when its last copy goes away |
| `begin()` | `Tx` with `commit()`, `rollback()`, `isDone()`; dropping its last copy without either rolls back, so `?` undoes the work. Inside a transaction `begin` makes a savepoint |
| `Row` | `int` `f64` `str` `blob` `bool` by index (from 0) or name, refusing NULL; `intOrNull` `f64OrNull` `strOrNull` `blobOrNull` `boolOrNull` give `T?`; `value` (a `Value`), `isNull`, `len`, `name`, `index`, `columns`; prints as `{name: 'ryan', points: 1200}` |
| `Value` | `Null`, `Int(int)`, `Real(f64)`, `Text(str)`, `Blob(List<u8>)`; `typeName`, `isNull`, `sql` (an SQL literal) |
| `SqlError` | `code` (SQLite's extended result code, or `UNAVAILABLE`), `message`, `primary()`; constants `OK` ... `NOTADB`, `CONSTRAINT_UNIQUE`, `CONSTRAINT_NOTNULL`, `CONSTRAINT_PRIMARYKEY`, `CONSTRAINT_FOREIGNKEY`, `CONSTRAINT_CHECK` |

**Parameters** bind by type: integers as INTEGER (`u64` as its bits),
`f64`/`f32` as REAL, `bool` as 0 or 1, `str` as TEXT, `List<u8>` as BLOB,
a null `T?` or `Value.Null` as NULL, and a `Value` as what it holds. The
count must match the statement's (`RANGE` otherwise). `exec`, `query` and
`rows` bind without copying (`SQLITE_STATIC`) and reset the statement
before returning; `Stmt.bind` copies.

**Columns into fields**: integer fields take INTEGER, checked to fit the
field's type; `f64` and `f32` take REAL or INTEGER; `bool` takes INTEGER
(nonzero is true); `str` takes TEXT; `List<u8>` takes BLOB or TEXT's bytes;
`T?` of these also takes NULL. A mismatch, or NULL in a field that is not
nullable, is a `SqlError` with code `MISMATCH`; the struct must not have
virtual methods or be packed. The library reads the struct's layout from
`core.fields<T>()` and matches it with the columns once per cached
statement, then fills each row in place with no per-row lookups.

**The statement cache** keeps up to `cacheSize` prepared statements per
connection, keyed by SQL text, and evicts the least recently used. Build
SQL with `?` parameters rather than interpolation so one text is reused
(and so values can't change the SQL).

Not supported yet: user-defined SQL functions, the backup and incremental
blob APIs, and `sqlite3_interrupt`.

