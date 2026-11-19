package lsp

import (
	"net/url"
	"path/filepath"
	"runtime"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

// uriToPath converts a file:// URI to a local path ("" if not a file URI).
func uriToPath(uri string) string {
	u, err := url.Parse(uri)
	if err != nil || u.Scheme != "file" {
		return ""
	}
	p := u.Path
	if runtime.GOOS == "windows" {
		// file:///C:/x → C:/x; file://host/share → //host/share
		if u.Host != "" {
			p = "//" + u.Host + p
		} else if len(p) >= 3 && p[0] == '/' && p[2] == ':' {
			p = p[1:]
		}
		return filepath.FromSlash(p)
	}
	return filepath.Clean(p)
}

// pathToURI converts an absolute path to a file:// URI.
func pathToURI(p string) string {
	p = filepath.ToSlash(p)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p // Windows drive path
	}
	u := url.URL{Scheme: "file", Path: p}
	return u.String()
}

// lineStarts returns the byte offset of each line in text.
func lineStarts(text string) []int {
	ls := []int{0}
	for i := 0; i < len(text); i++ {
		if text[i] == '\n' {
			ls = append(ls, i+1)
		}
	}
	return ls
}

// lineAt returns line n (0-based) of text, without the newline.
func lineAt(text string, ls []int, n int) string {
	if n < 0 || n >= len(ls) {
		return ""
	}
	end := len(text)
	if n+1 < len(ls) {
		end = ls[n+1] - 1
	}
	s := text[ls[n]:end]
	return strings.TrimSuffix(s, "\r")
}

// unitsToByte converts a column in the client's units (UTF-16 code units, or
// bytes with utf8) to a byte column of line.
func unitsToByte(line string, units int, utf8Enc bool) int {
	if utf8Enc {
		if units > len(line) {
			return len(line)
		}
		return units
	}
	n := 0
	for i, r := range line {
		if n >= units {
			return i
		}
		if r >= 0x10000 {
			n += 2
		} else {
			n++
		}
	}
	return len(line)
}

// byteToUnits converts a byte column of line to the client's units.
func byteToUnits(line string, b int, utf8Enc bool) int {
	if b > len(line) {
		b = len(line)
	}
	if b < 0 {
		b = 0
	}
	if utf8Enc {
		return b
	}
	n := 0
	s := line[:b]
	for len(s) > 0 {
		r, sz := utf8.DecodeRuneInString(s)
		n += len(utf16.Encode([]rune{r}))
		s = s[sz:]
	}
	return n
}

// applyChange applies one contentChange (range or whole text) to text.
func applyChange(text string, rng *Range, newText string, utf8Enc bool) string {
	if rng == nil {
		return newText
	}
	ls := lineStarts(text)
	off := func(p Position) int {
		if p.Line >= len(ls) {
			return len(text)
		}
		if p.Line < 0 {
			return 0
		}
		return ls[p.Line] + unitsToByte(lineAt(text, ls, p.Line), p.Character, utf8Enc)
	}
	a, b := off(rng.Start), off(rng.End)
	if b < a {
		a, b = b, a
	}
	return text[:a] + newText + text[b:]
}

func isIdentByte(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 0x80
}

func isIdentStartByte(c byte) bool {
	return c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= 0x80
}
