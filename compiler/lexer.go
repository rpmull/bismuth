// Package compiler implements bic, the Bismuth compiler. It lexes, parses
// and type-checks Bismuth source and lowers it to C, which a system C
// compiler turns into a native executable.
package compiler

import (
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"
)

type Pos struct {
	File string
	Line int
	Col  int
}

func (p Pos) String() string { return fmt.Sprintf("%s:%d:%d", p.File, p.Line, p.Col) }

type TokKind int

const (
	TEOF TokKind = iota
	TIdent
	TInt
	TFloat
	TStr
	TChar
	TPunct // operators and punctuation; text in Tok.S
	TKeyword
)

var keywords = map[string]bool{
	"let": true, "var": true, "const": true, "fn": true, "struct": true, "enum": true,
	"impl": true, "type": true, "match": true, "if": true, "else": true, "for": true,
	"while": true, "in": true, "return": true, "break": true, "continue": true,
	"defer": true, "unsafe": true, "async": true, "await": true, "spawn": true,
	"import": true, "new": true, "null": true, "true": true, "false": true,
	"self": true, "comptime": true, "loop": true, "ref": true, "view": true,
}

// StrPart is one piece of a string literal: either literal text or an
// interpolated expression with an optional format spec.
type StrPart struct {
	Lit    string
	IsExpr bool
	Expr   string
	Spec   string
	Pos    Pos
}

type Token struct {
	Kind  TokKind
	S     string // identifier/keyword/punct text, or number text
	Parts []StrPart
	Raw   bool
	Pos   Pos
	// NLBefore reports whether a newline precedes the token (used only for
	// diagnostics; newlines never change meaning).
	NLBefore bool
	// WS reports whether any whitespace or comment precedes the token. Used to
	// join adjacent '>' '>' into a shift operator.
	WS bool
}

func (t Token) String() string {
	switch t.Kind {
	case TEOF:
		return "end of file"
	case TStr:
		return "string literal"
	case TChar:
		return "char literal"
	}
	return "'" + t.S + "'"
}

type Lexer struct {
	src  string
	file string
	i    int
	line int
	col  int
	errs *Diags
}

var puncts = []string{
	"...", "..=", "<<=",
	"=>", "->", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "..", "::",
	"+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<",
	"+", "-", "*", "/", "%", "=", "<", ">", "!", "?", ".", ",", ";", ":",
	"(", ")", "{", "}", "[", "]", "&", "|", "^", "~", "@",
}

func Lex(file, src string, d *Diags) []Token {
	lx := &Lexer{src: src, file: file, line: 1, col: 1, errs: d}
	return lx.all()
}

func (lx *Lexer) pos() Pos { return Pos{lx.file, lx.line, lx.col} }

func (lx *Lexer) peekc(off int) byte {
	if lx.i+off < len(lx.src) {
		return lx.src[lx.i+off]
	}
	return 0
}

func (lx *Lexer) adv(n int) {
	for k := 0; k < n && lx.i < len(lx.src); k++ {
		if lx.src[lx.i] == '\n' {
			lx.line++
			lx.col = 1
		} else {
			lx.col++
		}
		lx.i++
	}
}

func (lx *Lexer) all() []Token {
	var toks []Token
	nl := false
	for {
		startI := lx.i
		// skip whitespace and comments
		for lx.i < len(lx.src) {
			c := lx.src[lx.i]
			if c == '\n' {
				nl = true
				lx.adv(1)
			} else if c == ' ' || c == '\t' || c == '\r' {
				lx.adv(1)
			} else if c == '/' && lx.peekc(1) == '/' {
				for lx.i < len(lx.src) && lx.src[lx.i] != '\n' {
					lx.adv(1)
				}
			} else if c == '/' && lx.peekc(1) == '*' {
				start := lx.pos()
				depth := 0
				for {
					if lx.i >= len(lx.src) {
						lx.errs.Errorf(start, "unterminated block comment")
						break
					}
					if lx.src[lx.i] == '/' && lx.peekc(1) == '*' {
						depth++
						lx.adv(2)
					} else if lx.src[lx.i] == '*' && lx.peekc(1) == '/' {
						depth--
						lx.adv(2)
						if depth == 0 {
							break
						}
					} else {
						lx.adv(1)
					}
				}
			} else {
				break
			}
		}
		if lx.i >= len(lx.src) {
			toks = append(toks, Token{Kind: TEOF, Pos: lx.pos(), NLBefore: nl})
			return toks
		}
		ws := lx.i != startI
		t := lx.next()
		t.NLBefore = nl
		t.WS = ws
		nl = false
		toks = append(toks, t)
	}
}

func isIdentStart(r rune) bool { return r == '_' || unicode.IsLetter(r) }
func isIdentChar(r rune) bool  { return r == '_' || unicode.IsLetter(r) || unicode.IsDigit(r) }

func (lx *Lexer) next() Token {
	p := lx.pos()
	c := lx.src[lx.i]
	r, sz := utf8.DecodeRuneInString(lx.src[lx.i:])
	// raw string
	if c == 'r' && lx.peekc(1) == '"' {
		lx.adv(2)
		var sb strings.Builder
		for {
			if lx.i >= len(lx.src) {
				lx.errs.Errorf(p, "unterminated raw string")
				break
			}
			if lx.src[lx.i] == '"' {
				lx.adv(1)
				break
			}
			sb.WriteByte(lx.src[lx.i])
			lx.adv(1)
		}
		return Token{Kind: TStr, Raw: true, Parts: []StrPart{{Lit: sb.String(), Pos: p}}, Pos: p}
	}
	if isIdentStart(r) {
		start := lx.i
		for lx.i < len(lx.src) {
			r2, sz2 := utf8.DecodeRuneInString(lx.src[lx.i:])
			if !isIdentChar(r2) {
				break
			}
			lx.adv(sz2)
		}
		s := lx.src[start:lx.i]
		if keywords[s] {
			return Token{Kind: TKeyword, S: s, Pos: p}
		}
		return Token{Kind: TIdent, S: s, Pos: p}
	}
	_ = sz
	if c >= '0' && c <= '9' {
		return lx.number(p)
	}
	if c == '"' {
		return lx.str(p)
	}
	if c == '\'' {
		return lx.char(p)
	}
	for _, pu := range puncts {
		if strings.HasPrefix(lx.src[lx.i:], pu) {
			lx.adv(len(pu))
			return Token{Kind: TPunct, S: pu, Pos: p}
		}
	}
	lx.errs.Errorf(p, "unexpected character %q", r)
	lx.adv(sz)
	return lx.next2()
}

func (lx *Lexer) next2() Token {
	for lx.i < len(lx.src) && (lx.src[lx.i] == ' ' || lx.src[lx.i] == '\n' || lx.src[lx.i] == '\t' || lx.src[lx.i] == '\r') {
		lx.adv(1)
	}
	if lx.i >= len(lx.src) {
		return Token{Kind: TEOF, Pos: lx.pos()}
	}
	return lx.next()
}

func (lx *Lexer) number(p Pos) Token {
	start := lx.i
	isFloat := false
	if lx.src[lx.i] == '0' && (lx.peekc(1) == 'x' || lx.peekc(1) == 'X' || lx.peekc(1) == 'b' || lx.peekc(1) == 'B' || lx.peekc(1) == 'o') {
		lx.adv(2)
		for lx.i < len(lx.src) && (isHex(lx.src[lx.i]) || lx.src[lx.i] == '_') {
			lx.adv(1)
		}
	} else {
		for lx.i < len(lx.src) && (isDigit(lx.src[lx.i]) || lx.src[lx.i] == '_') {
			lx.adv(1)
		}
		// fraction: only when '.' is followed by a digit (so 4.mb and 0..10 work)
		if lx.i < len(lx.src) && lx.src[lx.i] == '.' && isDigit(lx.peekc(1)) {
			isFloat = true
			lx.adv(1)
			for lx.i < len(lx.src) && (isDigit(lx.src[lx.i]) || lx.src[lx.i] == '_') {
				lx.adv(1)
			}
		}
		if lx.i < len(lx.src) && (lx.src[lx.i] == 'e' || lx.src[lx.i] == 'E') {
			j := 1
			if lx.peekc(1) == '-' || lx.peekc(1) == '+' {
				j = 2
			}
			if isDigit(lx.peekc(j)) {
				isFloat = true
				lx.adv(j)
				for lx.i < len(lx.src) && isDigit(lx.src[lx.i]) {
					lx.adv(1)
				}
			}
		}
	}
	// type suffix like f32, u8, i64
	if lx.i < len(lx.src) && (lx.src[lx.i] == 'f' || lx.src[lx.i] == 'i' || lx.src[lx.i] == 'u') && isDigit(lx.peekc(1)) {
		lx.adv(1)
		for lx.i < len(lx.src) && isDigit(lx.src[lx.i]) {
			lx.adv(1)
		}
	}
	s := lx.src[start:lx.i]
	num := s
	if k := strings.IndexAny(s, "iuf"); k > 0 && !strings.HasPrefix(s, "0x") && !strings.HasPrefix(s, "0X") {
		if s[k] == 'f' {
			isFloat = true
		}
		num = s[:k]
	} else if strings.HasPrefix(s, "0x") || strings.HasPrefix(s, "0X") {
		// hex: suffix must start with i or u (f is a hex digit)
		if k := strings.IndexAny(s[2:], "iu"); k >= 0 {
			num = s[:k+2]
		}
	}
	_ = num
	if isFloat {
		return Token{Kind: TFloat, S: s, Pos: p}
	}
	return Token{Kind: TInt, S: s, Pos: p}
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }
func isHex(c byte) bool {
	return isDigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

func (lx *Lexer) escape(p Pos, sb *strings.Builder) {
	// at backslash
	lx.adv(1)
	if lx.i >= len(lx.src) {
		return
	}
	c := lx.src[lx.i]
	switch c {
	case 'n':
		sb.WriteByte('\n')
	case 't':
		sb.WriteByte('\t')
	case 'r':
		sb.WriteByte('\r')
	case '0':
		sb.WriteByte(0)
	case '\\', '"', '\'', '{', '}':
		sb.WriteByte(c)
	case 'x':
		if lx.i+2 < len(lx.src) && isHex(lx.src[lx.i+1]) && isHex(lx.src[lx.i+2]) {
			var v int
			fmt.Sscanf(lx.src[lx.i+1:lx.i+3], "%x", &v)
			sb.WriteByte(byte(v))
			lx.adv(3)
			return
		}
		lx.errs.Errorf(p, "bad \\x escape")
	case 'u':
		if lx.peekc(1) == '{' {
			end := strings.IndexByte(lx.src[lx.i:], '}')
			if end > 0 {
				var v int
				fmt.Sscanf(lx.src[lx.i+2:lx.i+end], "%x", &v)
				sb.WriteRune(rune(v))
				lx.adv(end + 1)
				return
			}
		}
		lx.errs.Errorf(p, "bad \\u escape, use \\u{XXXX}")
	default:
		lx.errs.Errorf(lx.pos(), "unknown escape \\%c", c)
	}
	lx.adv(1)
}

func (lx *Lexer) char(p Pos) Token {
	lx.adv(1)
	var sb strings.Builder
	if lx.peekc(0) == '\\' {
		lx.escape(p, &sb)
	} else {
		_, sz := utf8.DecodeRuneInString(lx.src[lx.i:])
		sb.WriteString(lx.src[lx.i : lx.i+sz])
		lx.adv(sz)
	}
	if lx.peekc(0) != '\'' {
		lx.errs.Errorf(p, "unterminated char literal")
	} else {
		lx.adv(1)
	}
	return Token{Kind: TChar, S: sb.String(), Pos: p}
}

var specChars = "<>^+-#0123456789.xXbBoeEfFgG%sdhcp?"

// splitSpec splits "expr:spec" at the last top-level colon when the part
// after it looks like a format spec.
func splitSpec(s string) (string, string) {
	depth := 0
	inStr := false
	last := -1
	for i := 0; i < len(s); i++ {
		c := s[i]
		if inStr {
			if c == '\\' {
				i++
			} else if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '(', '[', '{':
			depth++
		case ')', ']', '}':
			depth--
		case ':':
			if depth == 0 {
				last = i
			}
		}
	}
	if last < 0 {
		return s, ""
	}
	spec := s[last+1:]
	if spec == "" {
		return s, ""
	}
	ok := true
	if spec == "hex" || spec == "HEX" || spec == "bin" || spec == "%" || spec == "?" {
		return strings.TrimSpace(s[:last]), spec
	}
	// [[fill]align]...: the fill may be any printable ASCII byte (fmt.bi
	// reads it with byteAt), so it is only checked by its position before
	// an alignment character; the rest must be spec characters.
	rest := spec
	if len(spec) >= 2 && strings.IndexByte("<>^", spec[1]) >= 0 && spec[0] >= ' ' && spec[0] <= '~' {
		rest = spec[1:]
	}
	for _, ch := range rest {
		if !strings.ContainsRune(specChars, ch) {
			ok = false
			break
		}
	}
	if !ok {
		return s, ""
	}
	return strings.TrimSpace(s[:last]), spec
}

func (lx *Lexer) str(p Pos) Token {
	lx.adv(1)
	var parts []StrPart
	var sb strings.Builder
	litPos := lx.pos()
	for {
		if lx.i >= len(lx.src) {
			lx.errs.Errorf(p, "unterminated string literal")
			break
		}
		c := lx.src[lx.i]
		if c == '"' {
			lx.adv(1)
			break
		}
		if c == '\\' {
			lx.escape(p, &sb)
			continue
		}
		if c == '{' {
			if lx.peekc(1) == '{' {
				sb.WriteByte('{')
				lx.adv(2)
				continue
			}
			if sb.Len() > 0 {
				parts = append(parts, StrPart{Lit: sb.String(), Pos: litPos})
				sb.Reset()
			}
			lx.adv(1)
			ep := lx.pos()
			depth := 0
			start := lx.i
			inStr := false
			for lx.i < len(lx.src) {
				ch := lx.src[lx.i]
				if inStr {
					if ch == '\\' {
						lx.adv(1)
					} else if ch == '"' {
						inStr = false
					}
					lx.adv(1)
					continue
				}
				if ch == '"' {
					inStr = true
				} else if ch == '{' {
					depth++
				} else if ch == '}' {
					if depth == 0 {
						break
					}
					depth--
				} else if ch == '\n' {
					break
				}
				lx.adv(1)
			}
			inner := lx.src[start:lx.i]
			if lx.peekc(0) != '}' {
				lx.errs.Errorf(ep, "unterminated interpolation in string")
			} else {
				lx.adv(1)
			}
			e, spec := splitSpec(inner)
			if strings.TrimSpace(e) == "" {
				lx.errs.Errorf(ep, "empty interpolation {}; write {{}} for literal braces")
			}
			parts = append(parts, StrPart{IsExpr: true, Expr: e, Spec: spec, Pos: ep})
			litPos = lx.pos()
			continue
		}
		if c == '}' {
			if lx.peekc(1) == '}' {
				sb.WriteByte('}')
				lx.adv(2)
				continue
			}
			sb.WriteByte('}')
			lx.adv(1)
			continue
		}
		sb.WriteByte(c)
		lx.adv(1)
	}
	if sb.Len() > 0 || len(parts) == 0 {
		parts = append(parts, StrPart{Lit: sb.String(), Pos: litPos})
	}
	return Token{Kind: TStr, Parts: parts, Pos: p}
}

// Diags collects diagnostics.
type Diag struct {
	Pos     Pos
	Msg     string
	Warning bool
}

type Diags struct {
	List   []Diag
	errors int
}

func (d *Diags) Errorf(p Pos, f string, a ...any) {
	d.List = append(d.List, Diag{Pos: p, Msg: fmt.Sprintf(f, a...)})
	d.errors++
}

func (d *Diags) Warnf(p Pos, f string, a ...any) {
	d.List = append(d.List, Diag{Pos: p, Msg: fmt.Sprintf(f, a...), Warning: true})
}

func (d *Diags) HasErrors() bool { return d.errors > 0 }
func (d *Diags) ErrorCount() int { return d.errors }
