// Parser turns tokens into events, one at a time (a pull parser, as
// libyaml's): stream, document, sequence and mapping starts and ends,
// scalars with their style, and aliases. Its states follow PyYAML's
// parser, with YAML 1.2's additions (empty keys, bare documents after
// "...").

const PS_STREAM_START = 0;
const PS_IMPLICIT_DOC_START = 1;
const PS_DOC_START = 2;
const PS_DOC_START_IMPLICIT_OK = 3;
const PS_DOC_CONTENT = 4;
const PS_DOC_END = 5;
const PS_BLOCK_NODE = 6;
const PS_BLOCK_SEQ_FIRST = 7;
const PS_BLOCK_SEQ_ENTRY = 8;
const PS_INDENTLESS_ENTRY = 9;
const PS_BLOCK_MAP_FIRST = 10;
const PS_BLOCK_MAP_KEY = 11;
const PS_BLOCK_MAP_VALUE = 12;
const PS_FLOW_SEQ_FIRST = 13;
const PS_FLOW_SEQ_ENTRY = 14;
const PS_FLOW_SEQ_PAIR_KEY = 15;
const PS_FLOW_SEQ_PAIR_VALUE = 16;
const PS_FLOW_SEQ_PAIR_END = 17;
const PS_FLOW_MAP_FIRST = 18;
const PS_FLOW_MAP_KEY = 19;
const PS_FLOW_MAP_VALUE = 20;
const PS_FLOW_MAP_EMPTY_VALUE = 21;
const PS_END = 22;
const PS_FLOW_SEQ_PAIR_EMPTY_KEY = 23;

struct Parser {
    priv Scanner sc;
    priv int state;
    priv List<int> states;
    priv List<TagDirective> handles;
    priv bool failed;
    priv YamlError err;
    priv int depth;
}

impl Parser {
    fn new(view str text) : Parser {
        Parser {
            sc: Scanner.new(text), state: PS_STREAM_START, states: List<int>(), handles: List<TagDirective>(),
            failed: false, err: YamlError.Syntax(1, 1, ""), depth: 0,
        }
    }

    // next is the next event; after StreamEnd it gives StreamEnd again.
    fn next(ref self) : Event ! YamlError {
        if self.failed { return self.err; }
        if self.state == PS_END { return Event { kind: EventKind.StreamEnd }; }
        let e = ref self.step();
        if self.failed { return self.err; }
        e
    }

    priv fn fail(ref self, int line, int col, str msg) : Event {
        if !self.failed {
            self.failed = true;
            self.err = YamlError.Syntax(line, col + 1, msg);
        }
        Event { kind: EventKind.StreamEnd }
    }

    // tok is the next token; on a scanner error it records the error.
    priv fn tok(ref self) : Tok unsafe {
        let p = ref self.sc.peekToken();
        if mem.isNull(p) {
            if !self.failed {
                self.failed = true;
                self.err = self.sc.error();
            }
            return Tok { kind: T_STREAM_END };
        }
        p[0]
    }

    priv fn kind(ref self) : int unsafe {
        let p = ref self.sc.peekToken();
        if mem.isNull(p) {
            ref self.tok();
            return T_STREAM_END;
        }
        p[0].kind
    }

    priv fn take(ref self) : Tok {
        let t = ref self.tok();
        ref self.sc.takeToken();
        t
    }

    priv fn pop(ref self) {
        self.state = self.states[self.states.len - 1];
        ref self.states.pop();
    }

    priv fn empty(ref self, int line, int col) : Event {
        Event { kind: EventKind.Scalar, value: "", style: ScalarStyle.Plain, implicit: true, line: line, col: col + 1 }
    }

    priv fn unexpected(ref self, view str while_, view str expected) : Event {
        let t = ref self.tok();
        ref self.fail(t.line, t.col, "{while_}: expected {expected}, but found {tokenName(t.kind)}")
    }

    priv fn step(ref self) : Event {
        let st = self.state;
        if st == PS_STREAM_START {
            let t = ref self.take();
            if self.failed { return Event { kind: EventKind.StreamEnd }; }
            self.state = PS_IMPLICIT_DOC_START;
            return Event { kind: EventKind.StreamStart, line: t.line, col: t.col + 1 };
        }
        if st == PS_IMPLICIT_DOC_START || st == PS_DOC_START_IMPLICIT_OK {
            // "..." before a document is passed over
            while ref self.kind() == T_DOC_END { ref self.take(); }
            let k = ref self.kind();
            if k != T_VERSION && k != T_TAG_DIRECTIVE && k != T_DOC_START && k != T_STREAM_END {
                // a bare document
                ref self.defaultHandles();
                let t = ref self.tok();
                ref self.states.push(PS_DOC_END);
                self.state = PS_BLOCK_NODE;
                return Event { kind: EventKind.DocumentStart, implicit: true, line: t.line, col: t.col + 1 };
            }
            return ref self.documentStart();
        }
        if st == PS_DOC_START { return ref self.documentStart(); }
        if st == PS_DOC_END {
            let t = ref self.tok();
            var implicit = true;
            if t.kind == T_DOC_END {
                ref self.take();
                implicit = false;
                self.state = PS_DOC_START_IMPLICIT_OK;
            } else {
                self.state = PS_DOC_START;
                // after a document, only --- or the end of the stream may come
                // (directives need a "..." first)
                if t.kind == T_VERSION || t.kind == T_TAG_DIRECTIVE {
                    return ref self.fail(t.line, t.col, "expected '...' before the directives of the next document");
                }
                if t.kind != T_DOC_START && t.kind != T_STREAM_END {
                    return ref self.fail(t.line, t.col, "expected '---' or the end of the stream after a document, but found {tokenName(t.kind)}");
                }
            }
            return Event { kind: EventKind.DocumentEnd, implicit: implicit, line: t.line, col: t.col + 1 };
        }
        if st == PS_DOC_CONTENT {
            let k = ref self.kind();
            if k == T_VERSION || k == T_TAG_DIRECTIVE || k == T_DOC_START || k == T_DOC_END || k == T_STREAM_END {
                let t = ref self.tok();
                ref self.pop();
                return ref self.empty(t.line, t.col);
            }
            return ref self.node(true, false);
        }
        if st == PS_BLOCK_NODE { return ref self.node(true, false); }
        if st == PS_BLOCK_SEQ_FIRST {
            ref self.take();
            self.state = PS_BLOCK_SEQ_ENTRY;
            return ref self.step();
        }
        if st == PS_BLOCK_SEQ_ENTRY {
            let k = ref self.kind();
            if k == T_BLOCK_ENTRY {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_BLOCK_ENTRY && k2 != T_BLOCK_END {
                    ref self.states.push(PS_BLOCK_SEQ_ENTRY);
                    return ref self.node(true, false);
                }
                self.state = PS_BLOCK_SEQ_ENTRY;
                return ref self.empty(t.line, t.col + 1);
            }
            if k != T_BLOCK_END { return ref self.unexpected("while parsing a block sequence", "'-' or the end of the sequence"); }
            let t = ref self.take();
            ref self.pop();
            self.depth -= 1;
            return Event { kind: EventKind.SequenceEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_INDENTLESS_ENTRY {
            let k = ref self.kind();
            if k == T_BLOCK_ENTRY {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_BLOCK_ENTRY && k2 != T_KEY && k2 != T_VALUE && k2 != T_BLOCK_END {
                    ref self.states.push(PS_INDENTLESS_ENTRY);
                    return ref self.node(true, false);
                }
                self.state = PS_INDENTLESS_ENTRY;
                return ref self.empty(t.line, t.col + 1);
            }
            let t = ref self.tok();
            ref self.pop();
            self.depth -= 1;
            return Event { kind: EventKind.SequenceEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_BLOCK_MAP_FIRST {
            ref self.take();
            self.state = PS_BLOCK_MAP_KEY;
            return ref self.step();
        }
        if st == PS_BLOCK_MAP_KEY {
            let k = ref self.kind();
            if k == T_KEY {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_KEY && k2 != T_VALUE && k2 != T_BLOCK_END {
                    ref self.states.push(PS_BLOCK_MAP_VALUE);
                    return ref self.node(true, true);
                }
                self.state = PS_BLOCK_MAP_VALUE;
                return ref self.empty(t.line, t.col + 1);
            }
            if k == T_VALUE {
                // an empty key
                let t = ref self.tok();
                self.state = PS_BLOCK_MAP_VALUE;
                return ref self.empty(t.line, t.col);
            }
            if k != T_BLOCK_END { return ref self.unexpected("while parsing a block mapping", "a key or the end of the mapping"); }
            let t = ref self.take();
            ref self.pop();
            self.depth -= 1;
            return Event { kind: EventKind.MappingEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_BLOCK_MAP_VALUE {
            let k = ref self.kind();
            if k == T_VALUE {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_KEY && k2 != T_VALUE && k2 != T_BLOCK_END {
                    ref self.states.push(PS_BLOCK_MAP_KEY);
                    return ref self.node(true, true);
                }
                self.state = PS_BLOCK_MAP_KEY;
                return ref self.empty(t.line, t.col + 1);
            }
            let t = ref self.tok();
            self.state = PS_BLOCK_MAP_KEY;
            return ref self.empty(t.line, t.col);
        }
        if st == PS_FLOW_SEQ_FIRST || st == PS_FLOW_SEQ_ENTRY {
            if st == PS_FLOW_SEQ_FIRST { ref self.take(); }
            var k = ref self.kind();
            if k != T_FLOW_SEQ_END {
                if st == PS_FLOW_SEQ_ENTRY {
                    if k != T_FLOW_ENTRY { return ref self.unexpected("while parsing a flow sequence", "',' or ']'"); }
                    ref self.take();
                    k = ref self.kind();
                }
                if k == T_KEY || k == T_VALUE {
                    // a single pair: [a: b], [? a : b] or [: b]
                    let t = ref self.tok();
                    self.state = k == T_KEY ? PS_FLOW_SEQ_PAIR_KEY : PS_FLOW_SEQ_PAIR_EMPTY_KEY;
                    return Event { kind: EventKind.MappingStart, flow: true, line: t.line, col: t.col + 1 };
                }
                if k != T_FLOW_SEQ_END {
                    ref self.states.push(PS_FLOW_SEQ_ENTRY);
                    return ref self.node(false, false);
                }
            }
            let t = ref self.take();
            ref self.pop();
            self.depth -= 1;
            return Event { kind: EventKind.SequenceEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_FLOW_SEQ_PAIR_KEY {
            let t = ref self.take();
            let k = ref self.kind();
            if k != T_VALUE && k != T_FLOW_ENTRY && k != T_FLOW_SEQ_END {
                ref self.states.push(PS_FLOW_SEQ_PAIR_VALUE);
                return ref self.node(false, false);
            }
            self.state = PS_FLOW_SEQ_PAIR_VALUE;
            return ref self.empty(t.line, t.col + 1);
        }
        if st == PS_FLOW_SEQ_PAIR_EMPTY_KEY {
            let t = ref self.tok();
            self.state = PS_FLOW_SEQ_PAIR_VALUE;
            return ref self.empty(t.line, t.col);
        }
        if st == PS_FLOW_SEQ_PAIR_VALUE {
            let k = ref self.kind();
            if k == T_VALUE {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_FLOW_ENTRY && k2 != T_FLOW_SEQ_END {
                    ref self.states.push(PS_FLOW_SEQ_PAIR_END);
                    return ref self.node(false, false);
                }
                self.state = PS_FLOW_SEQ_PAIR_END;
                return ref self.empty(t.line, t.col + 1);
            }
            let t = ref self.tok();
            self.state = PS_FLOW_SEQ_PAIR_END;
            return ref self.empty(t.line, t.col);
        }
        if st == PS_FLOW_SEQ_PAIR_END {
            let t = ref self.tok();
            self.state = PS_FLOW_SEQ_ENTRY;
            return Event { kind: EventKind.MappingEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_FLOW_MAP_FIRST || st == PS_FLOW_MAP_KEY {
            if st == PS_FLOW_MAP_FIRST { ref self.take(); }
            var k = ref self.kind();
            if k != T_FLOW_MAP_END {
                if st == PS_FLOW_MAP_KEY {
                    if k != T_FLOW_ENTRY { return ref self.unexpected("while parsing a flow mapping", "',' or '\}'"); }
                    ref self.take();
                    k = ref self.kind();
                }
                if k == T_KEY {
                    let t = ref self.take();
                    let k2 = ref self.kind();
                    if k2 != T_VALUE && k2 != T_FLOW_ENTRY && k2 != T_FLOW_MAP_END {
                        ref self.states.push(PS_FLOW_MAP_VALUE);
                        return ref self.node(false, false);
                    }
                    self.state = PS_FLOW_MAP_VALUE;
                    return ref self.empty(t.line, t.col + 1);
                }
                if k == T_VALUE {
                    let t = ref self.tok();
                    self.state = PS_FLOW_MAP_VALUE;
                    return ref self.empty(t.line, t.col);
                }
                if k != T_FLOW_MAP_END {
                    ref self.states.push(PS_FLOW_MAP_EMPTY_VALUE);
                    return ref self.node(false, false);
                }
            }
            let t = ref self.take();
            ref self.pop();
            self.depth -= 1;
            return Event { kind: EventKind.MappingEnd, line: t.line, col: t.col + 1 };
        }
        if st == PS_FLOW_MAP_VALUE {
            let k = ref self.kind();
            if k == T_VALUE {
                let t = ref self.take();
                let k2 = ref self.kind();
                if k2 != T_FLOW_ENTRY && k2 != T_FLOW_MAP_END {
                    ref self.states.push(PS_FLOW_MAP_KEY);
                    return ref self.node(false, false);
                }
                self.state = PS_FLOW_MAP_KEY;
                return ref self.empty(t.line, t.col + 1);
            }
            let t = ref self.tok();
            self.state = PS_FLOW_MAP_KEY;
            return ref self.empty(t.line, t.col);
        }
        if st == PS_FLOW_MAP_EMPTY_VALUE {
            let t = ref self.tok();
            self.state = PS_FLOW_MAP_KEY;
            return ref self.empty(t.line, t.col);
        }
        Event { kind: EventKind.StreamEnd }
    }

    priv fn defaultHandles(ref self) {
        ref self.handles.clear();
        ref self.handles.push(TagDirective { handle: "!", prefix: "!" });
        ref self.handles.push(TagDirective { handle: "!!", prefix: "tag:yaml.org,2002:" });
    }

    priv fn documentStart(ref self) : Event {
        // stray "..." before a document
        while ref self.kind() == T_DOC_END { ref self.take(); }
        let t0 = ref self.tok();
        if t0.kind == T_STREAM_END {
            ref self.take();
            self.state = PS_END;
            return Event { kind: EventKind.StreamEnd, line: t0.line, col: t0.col + 1 };
        }
        ref self.defaultHandles();
        var version = "";
        var tags = List<TagDirective>();
        loop {
            let t = ref self.tok();
            if t.kind == T_VERSION {
                if !version.isEmpty() { return ref self.fail(t.line, t.col, "found a second %YAML directive"); }
                if !t.value.startsWith("1.") { return ref self.fail(t.line, t.col, "found an incompatible YAML version {t.value}"); }
                version = t.value;
                ref self.take();
            } else if t.kind == T_TAG_DIRECTIVE {
                for d in tags.asSlice() {
                    if d.handle == t.value { return ref self.fail(t.line, t.col, "found a second %TAG directive for {t.value}"); }
                }
                let td = TagDirective { handle: t.value, prefix: t.suffix };
                ref tags.push(td);
                var replaced = false;
                var k = 0;
                while k < self.handles.len {
                    if self.handles[k].handle == t.value {
                        self.handles[k] = td;
                        replaced = true;
                    }
                    k += 1;
                }
                if !replaced { ref self.handles.push(td); }
                ref self.take();
            } else {
                break;
            }
        }
        let t = ref self.tok();
        if t.kind != T_DOC_START { return ref self.fail(t.line, t.col, "expected '---' to start a document, but found {tokenName(t.kind)}"); }
        ref self.take();
        ref self.states.push(PS_DOC_END);
        self.state = PS_DOC_CONTENT;
        Event { kind: EventKind.DocumentStart, implicit: false, version: version, tags: tags, line: t.line, col: t.col + 1 }
    }

    // node parses a node's properties and content.
    priv fn node(ref self, bool block, bool indentlessSeq) : Event {
        var t = ref self.tok();
        if t.kind == T_ALIAS {
            ref self.take();
            ref self.pop();
            return Event { kind: EventKind.Alias, anchor: t.value, line: t.line, col: t.col + 1 };
        }
        var anchor = "";
        var tag = "";
        var hasTag = false;
        let line = t.line;
        let col = t.col;
        var k = 0;
        while k < 2 {
            t = ref self.tok();
            if t.kind == T_ANCHOR && anchor.isEmpty() {
                anchor = t.value;
                ref self.take();
            } else if t.kind == T_TAG && !hasTag {
                hasTag = true;
                if t.value.isEmpty() {
                    tag = t.suffix;
                } else if t.value == "!" && t.suffix.isEmpty() {
                    tag = "!";
                } else {
                    var found = false;
                    for h in self.handles.asSlice() {
                        if h.handle == t.value {
                            tag = "{h.prefix}{t.suffix}";
                            found = true;
                        }
                    }
                    if !found { return ref self.fail(t.line, t.col, "found undefined tag handle {t.value}"); }
                }
                ref self.take();
            }
            k += 1;
        }
        t = ref self.tok();
        if self.failed { return Event { kind: EventKind.StreamEnd }; }
        if indentlessSeq && t.kind == T_BLOCK_ENTRY {
            self.state = PS_INDENTLESS_ENTRY;
            return ref self.collection(EventKind.SequenceStart, anchor, tag, false, line, col);
        }
        if t.kind == T_SCALAR {
            ref self.take();
            ref self.pop();
            let plain = t.style == ScalarStyle.Plain;
            return Event {
                kind: EventKind.Scalar, anchor: anchor, tag: tag, value: t.value, style: t.style,
                implicit: plain && !hasTag, quotedImplicit: !plain && !hasTag, line: line, col: col + 1,
            };
        }
        if t.kind == T_FLOW_SEQ_START {
            self.state = PS_FLOW_SEQ_FIRST;
            return ref self.collection(EventKind.SequenceStart, anchor, tag, true, line, col);
        }
        if t.kind == T_FLOW_MAP_START {
            self.state = PS_FLOW_MAP_FIRST;
            return ref self.collection(EventKind.MappingStart, anchor, tag, true, line, col);
        }
        if block && t.kind == T_BLOCK_SEQ_START {
            self.state = PS_BLOCK_SEQ_FIRST;
            return ref self.collection(EventKind.SequenceStart, anchor, tag, false, line, col);
        }
        if block && t.kind == T_BLOCK_MAP_START {
            self.state = PS_BLOCK_MAP_FIRST;
            return ref self.collection(EventKind.MappingStart, anchor, tag, false, line, col);
        }
        if !anchor.isEmpty() || hasTag {
            // properties with no content: an empty scalar
            ref self.pop();
            return Event { kind: EventKind.Scalar, anchor: anchor, tag: tag, value: "", style: ScalarStyle.Plain, implicit: !hasTag, line: line, col: col + 1 };
        }
        ref self.fail(t.line, t.col, "while parsing a {block ? "block" : "flow"} node: expected the node's content, but found {tokenName(t.kind)}")
    }

    priv fn collection(ref self, EventKind kind, str anchor, str tag, bool flow, int line, int col) : Event {
        self.depth += 1;
        if self.depth > 10000 { return ref self.fail(line, col, "collections nested too deeply"); }
        Event { kind: kind, anchor: anchor, tag: tag, flow: flow, implicit: tag.isEmpty(), line: line, col: col + 1 }
    }
}
