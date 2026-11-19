package format

import (
	"strings"
)

var puncts = []string{
	"...", "..=", "<<=",
	"=>", "->", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "..", "::",
	"+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<",
	"+", "-", "*", "/", "%", "=", "<", ">", "!", "?", ".", ",", ";", ":",
	"(", ")", "{", "}", "[", "]", "&", "|", "^", "~", "@",
}

func isIdent(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 0x80
}

func isDigit(c byte) bool { return c >= '0' && c <= '9' }

// scan splits src into lines and records, per line, the code tokens and
// brackets outside strings and comments, following the bic lexer's rules
// (nestable block comments, interpolated and raw strings).
func scan(src string) ([]lineInfo, error) {
	raw := strings.Split(src, "\n")
	lines := make([]lineInfo, len(raw))
	for i, t := range raw {
		lines[i].text = t
		lines[i].blank = strings.TrimSpace(t) == ""
	}
	ln := 0
	code := false    // a code token was seen on the current line
	comment := false // a comment was seen on the current line
	leading := true  // only closing brackets so far on the current line
	finish := func() {
		lines[ln].commentOnly = comment && !code
	}
	newline := func(inside bool) {
		finish()
		ln++
		code, comment, leading = false, false, true
		if ln < len(lines) {
			lines[ln].verbatim = inside
		}
	}
	tok := func(s string) {
		l := &lines[ln]
		if !isCloseRun(s) {
			leading = false
		}
		if !code {
			l.first = s
		}
		l.last = s
		code = true
	}
	bracket := func(c byte) {
		l := &lines[ln]
		open := c == '(' || c == '[' || c == '{'
		if !open && leading {
			l.leadClose++
		}
		l.events = append(l.events, event{open: open, ch: c})
		tok(string(c))
	}
	n := len(src)
	i := 0
	for i < n {
		c := src[i]
		switch {
		case c == '\n':
			newline(false)
			i++
		case c == ' ' || c == '\t' || c == '\r':
			i++
		case c == '/' && i+1 < n && src[i+1] == '/':
			comment = true
			for i < n && src[i] != '\n' {
				i++
			}
		case c == '/' && i+1 < n && src[i+1] == '*':
			comment = true
			start := ln
			depth := 0
			for {
				if i >= n {
					return nil, &Error{Line: start + 1, Msg: "unterminated block comment"}
				}
				if src[i] == '/' && i+1 < n && src[i+1] == '*' {
					depth++
					i += 2
				} else if src[i] == '*' && i+1 < n && src[i+1] == '/' {
					depth--
					i += 2
					if depth == 0 {
						break
					}
				} else if src[i] == '\n' {
					newline(true)
					comment = true
					i++
				} else {
					i++
				}
			}
		case c == 'r' && i+1 < n && src[i+1] == '"' && (i == 0 || !isIdent(src[i-1])):
			tok(`"`)
			start := ln
			i += 2
			for {
				if i >= n {
					return nil, &Error{Line: start + 1, Msg: "unterminated raw string"}
				}
				if src[i] == '"' {
					i++
					break
				}
				if src[i] == '\n' {
					newline(true)
					code = true
				}
				i++
			}
		case c == '"':
			tok(`"`)
			start := ln
			var err error
			i, err = skipString(src, i, func() { newline(true); code = true })
			if err != nil {
				return nil, &Error{Line: start + 1, Msg: err.Error()}
			}
		case c == '\'':
			tok("'")
			i++
			if i < n && src[i] == '\\' {
				i += 2
				for i < n && src[i] != '\'' && src[i] != '\n' {
					i++
				}
			} else {
				for i < n && src[i] != '\'' && src[i] != '\n' {
					i++
				}
			}
			if i >= n || src[i] != '\'' {
				return nil, &Error{Line: ln + 1, Msg: "unterminated char literal"}
			}
			i++
		case isDigit(c):
			start := i
			i++
			for i < n {
				if isIdent(src[i]) {
					if (src[i] == 'e' || src[i] == 'E') && i+1 < n && (src[i+1] == '-' || src[i+1] == '+') && !strings.HasPrefix(src[start:], "0x") {
						i += 2
						continue
					}
					i++
				} else if src[i] == '.' && i+1 < n && isDigit(src[i+1]) {
					i++
				} else {
					break
				}
			}
			tok(src[start:i])
		case isIdent(c):
			start := i
			for i < n && isIdent(src[i]) {
				i++
			}
			tok(src[start:i])
		case c == '(' || c == ')' || c == '[' || c == ']' || c == '{' || c == '}':
			bracket(c)
			i++
		default:
			matched := false
			for _, p := range puncts {
				if strings.HasPrefix(src[i:], p) {
					tok(p)
					i += len(p)
					matched = true
					break
				}
			}
			if !matched {
				tok(string(c))
				i++
			}
		}
	}
	finish()
	return lines, nil
}

func isCloseRun(s string) bool { return s == ")" || s == "]" || s == "}" }

type strErr string

func (e strErr) Error() string { return string(e) }

// skipString skips the string literal starting at src[i] == '"', with its
// interpolations, and returns the index after the closing quote. nl is
// called at each newline inside the literal.
func skipString(src string, i int, nl func()) (int, error) {
	n := len(src)
	i++
	for {
		if i >= n {
			return i, strErr("unterminated string literal")
		}
		c := src[i]
		switch {
		case c == '"':
			return i + 1, nil
		case c == '\\':
			i += 2
			if i-1 < n && src[i-1] == '\n' {
				nl()
			}
		case c == '{' && i+1 < n && src[i+1] == '{':
			i += 2
		case c == '{':
			// interpolation: up to the matching '}' on the same line
			i++
			depth := 0
			for i < n && src[i] != '\n' {
				ch := src[i]
				if ch == '"' {
					var err error
					i, err = skipString(src, i, nl)
					if err != nil {
						return i, err
					}
					continue
				}
				if ch == '{' {
					depth++
				} else if ch == '}' {
					if depth == 0 {
						break
					}
					depth--
				}
				i++
			}
			if i < n && src[i] == '}' {
				i++
			}
		case c == '\n':
			nl()
			i++
		default:
			i++
		}
	}
}
