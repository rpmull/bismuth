// Package format is the Bismuth source formatter behind `bic fmt` and the
// language server's document formatting.
//
// It normalizes layout and never changes tokens:
//
//   - each line is indented by its bracket nesting, one level per line that
//     opened brackets, with closing brackets at the start of a line dedented
//     to match their opener;
//   - a line that continues an expression (it starts with `.`, `?.` or a
//     binary operator, or the previous line ended with one, `=`, `->` or
//     `=>`) gets one extra level;
//   - trailing whitespace goes, runs of blank lines collapse to one, the file
//     starts with code and ends with exactly one newline.
//
// Spacing inside a line is left as written, so aligned columns in struct
// fields and match arms stay aligned. The inside of multi-line strings and
// block comments is never touched.
package format

import (
	"fmt"
	"strings"
)

// Options controls indentation.
type Options struct {
	// TabSize is the number of spaces per level (default 4).
	TabSize int
	// UseTabs indents with one tab per level instead of spaces.
	UseTabs bool
}

// Error is a formatting refusal at a 1-based line.
type Error struct {
	Line int
	Msg  string
}

func (e *Error) Error() string { return fmt.Sprintf("line %d: %s", e.Line, e.Msg) }

// Source formats src with default options.
func Source(src string) (string, error) { return Format(src, Options{}) }

type lineInfo struct {
	text string
	// verbatim: the line starts inside a block comment or string, so it is
	// copied unchanged.
	verbatim bool
	blank    bool
	// commentOnly: nothing but a comment on the line
	commentOnly bool
	// leading closing brackets before any other code
	leadClose int
	// first and last code tokens (outside comments)
	first, last string
	events      []event
}

type event struct {
	open bool
	ch   byte
}

// Format formats src.
func Format(src string, o Options) (string, error) {
	if o.TabSize <= 0 {
		o.TabSize = 4
	}
	crlf := strings.Count(src, "\r\n") > 0 && strings.Count(src, "\r\n") == strings.Count(src, "\n")
	src = strings.ReplaceAll(src, "\r\n", "\n")
	lines, err := scan(src)
	if err != nil {
		return "", err
	}
	unit := strings.Repeat(" ", o.TabSize)
	if o.UseTabs {
		unit = "\t"
	}

	var stack []frame
	var out []string
	prevCode := -1 // index of the previous line with code
	blankRun := 0
	for i, ln := range lines {
		// the level this line's own brackets open at
		var level int
		if ln.verbatim {
			out = append(out, ln.text)
			blankRun = 0
			if len(stack) > 0 {
				level = stack[len(stack)-1].level + 1
			}
		} else {
			trimmed := strings.TrimSpace(ln.text)
			if trimmed == "" {
				blankRun++
				continue
			}
			// blank lines: at most one in a row, none at the start
			if blankRun > 0 && len(out) > 0 {
				out = append(out, "")
			}
			blankRun = 0
			switch {
			case ln.leadClose > 0 && ln.leadClose <= len(stack):
				// a closing bracket lines up with the line that opened it
				level = stack[len(stack)-ln.leadClose].level
			case len(stack) > 0:
				level = stack[len(stack)-1].level + 1
			}
			if !ln.commentOnly && ln.leadClose == 0 && ln.first != "{" && prevCode >= 0 && continues(lines[prevCode], ln) {
				level++
			}
			out = append(out, strings.Repeat(unit, level)+trimmed)
		}
		for _, ev := range ln.events {
			if ev.open {
				stack = append(stack, frame{ev.ch, i, level})
				continue
			}
			if len(stack) == 0 {
				return "", &Error{Line: i + 1, Msg: fmt.Sprintf("unmatched '%c'", ev.ch)}
			}
			top := stack[len(stack)-1]
			if closer(top.ch) != ev.ch {
				return "", &Error{Line: i + 1, Msg: fmt.Sprintf("'%c' closes '%c' opened on line %d", ev.ch, top.ch, top.line+1)}
			}
			stack = stack[:len(stack)-1]
		}
		if !ln.commentOnly && !ln.blank {
			prevCode = i
		}
	}
	if len(stack) > 0 {
		top := stack[len(stack)-1]
		return "", &Error{Line: top.line + 1, Msg: fmt.Sprintf("'%c' is never closed", top.ch)}
	}
	res := strings.Join(out, "\n")
	res = strings.TrimRight(res, "\n") + "\n"
	if strings.TrimSpace(res) == "" {
		res = ""
	}
	if crlf {
		res = strings.ReplaceAll(res, "\n", "\r\n")
	}
	return res, nil
}

// frame is an open bracket: its character, the line that opened it and that
// line's indentation level.
type frame struct {
	ch    byte
	line  int
	level int
}

func closer(c byte) byte {
	switch c {
	case '(':
		return ')'
	case '[':
		return ']'
	}
	return '}'
}

var contStart = []string{"?.", ".", "&&", "||", "??", "=>", "->", "..=", "..", "==", "!=", "<=", ">=",
	"+", "/", "%", "?", ":", "|", "^"}
var contEnd = []string{"&&", "||", "??", "=>", "->", "==", "!=", "<=", ">=", "+=", "-=", "*=", "/=",
	"%=", "&=", "|=", "^=", "<<=", "=", "+", "-", "*", "/", "%", "|", "^", "&", ":", ".", "?", "<<"}

// continues reports whether ln continues the expression of prev.
func continues(prev, ln lineInfo) bool {
	for _, s := range contStart {
		if ln.first == s {
			return true
		}
	}
	for _, s := range contEnd {
		if prev.last == s {
			// `x?` at the end of a statement-less line is a try, not a ternary;
			// it only continues when the next line looks like an expression
			if s == "?" && ln.first != "." && ln.first != "?." {
				return false
			}
			return true
		}
	}
	return false
}
