package lsp

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
)

var keywords = []string{"let", "var", "const", "fn", "struct", "enum", "impl", "type", "match", "if", "else",
	"for", "while", "in", "return", "break", "continue", "defer", "unsafe", "async", "await", "spawn",
	"import", "new", "null", "true", "false", "self", "comptime", "loop", "ref", "view",
	// contextual words
	"priv", "virtual", "super", "packed", "distinct", "parallel", "reduce", "extern", "export", "from", "as", "is", "link"}

func keyword(s string) bool {
	for _, k := range keywords[:32] {
		if k == s {
			return true
		}
	}
	return false
}

// snippets offered at the start of a statement or declaration
var snippets = []struct{ label, body, detail string }{
	{"fn", "fn ${1:name}(${2}) {\n\t$0\n}", "function"},
	{"fnr", "fn ${1:name}(${2}) : ${3:int} {\n\t$0\n}", "function with a return type"},
	{"struct", "struct ${1:Name} {\n\t${2:int} ${3:field};\n}", "struct"},
	{"enum", "enum ${1:Name} { ${2:A}, ${3:B} }", "enum"},
	{"impl", "impl ${1:Type} {\n\t$0\n}", "impl block"},
	{"match", "match ${1:value} {\n\t${2:_} => ${3:expr},\n}", "match expression"},
	{"for", "for ${1:x} in ${2:items} {\n\t$0\n}", "for loop"},
	{"pfor", "parallel for ${1:x} in ref ${2:items} {\n\t$0\n}", "parallel for"},
	{"while", "while ${1:cond} {\n\t$0\n}", "while loop"},
	{"if", "if ${1:cond} {\n\t$0\n}", "if"},
	{"main", "fn main() {\n\t$0\n}", "program entry point"},
}

func completionKind(c compiler.Completion) int {
	switch c.Kind {
	case compiler.EVar, compiler.EParam:
		return ciVariable
	case compiler.EField:
		return ciField
	case compiler.EFunc:
		return ciFunction
	case compiler.EMethod:
		return ciMethod
	case compiler.EType:
		switch {
		case strings.HasPrefix(c.Detail, "struct"):
			return ciStruct
		case strings.HasPrefix(c.Detail, "enum"):
			return ciEnum
		}
		return ciClass
	case compiler.ETypeParam:
		return ciTypeParameter
	case compiler.EConst:
		return ciConstant
	case compiler.EModule:
		return ciModule
	case compiler.EVariant:
		return ciEnumMember
	case compiler.ECSym:
		if strings.Contains(c.Detail, "function") || strings.HasPrefix(c.Detail, "extern c fn") {
			return ciFunction
		}
		return ciVariable
	case compiler.EBuiltin:
		return ciProperty
	}
	return ciVariable
}

func toItem(c compiler.Completion, sort string) CompletionItem {
	it := CompletionItem{Label: c.Label, Kind: completionKind(c), Detail: c.Detail, SortText: sort + c.Label}
	if c.Doc != "" {
		it.Documentation = &MarkupContent{Kind: "markdown", Value: c.Doc}
	}
	return it
}

func (s *Server) completion(raw json.RawMessage) (any, error) {
	d, l, err := s.at(raw)
	if d == nil || err != nil {
		return nil, err
	}
	ls := lineStarts(d.text)
	lt := lineAt(d.text, ls, l.Line-1)
	b := l.Col - 1
	if b > len(lt) {
		b = len(lt)
	}
	before := lt[:b]
	// the identifier being typed
	ps := b
	for ps > 0 && isIdentByte(before[ps-1]) {
		ps--
	}
	prefix := before[ps:]
	head := strings.TrimRight(before[:ps], " \t")
	if inStringOrComment(before) {
		return CompletionList{Items: []CompletionItem{}}, nil
	}
	// import <module>
	if fields := strings.Fields(before); len(fields) >= 1 && fields[0] == "import" && !strings.Contains(before, "\"") &&
		(len(fields) == 1 || (len(fields) == 2 && prefix != "")) {
		return CompletionList{Items: s.importItems(d)}, nil
	}
	// member access: recv.<prefix> or recv?.<prefix>
	if strings.HasSuffix(head, ".") && !strings.HasSuffix(head, "..") {
		dotCol := len(head) - 1
		if strings.HasSuffix(head, "?.") {
			dotCol--
		}
		items, ok := s.memberItems(d, l, ps, prefix, dotCol)
		if ok {
			return CompletionList{Items: items}, nil
		}
		return CompletionList{Items: []CompletionItem{}}, nil
	}
	if len(prefix) > 0 && prefix[0] >= '0' && prefix[0] <= '9' {
		return CompletionList{Items: []CompletionItem{}}, nil
	}
	// names in scope
	a := s.analysis(d, true)
	var items []CompletionItem
	for _, c := range a.ScopeCompletions(l) {
		rank := "2"
		switch c.Kind {
		case compiler.EVar, compiler.EParam:
			rank = "0"
		case compiler.EFunc, compiler.EConst, compiler.EType, compiler.EModule:
			rank = "1"
		}
		items = append(items, toItem(c, rank))
	}
	for _, k := range keywords {
		items = append(items, CompletionItem{Label: k, Kind: ciKeyword, SortText: "3" + k})
	}
	s.mu.Lock()
	snip := s.snippets
	s.mu.Unlock()
	if snip && strings.TrimSpace(head) == "" || snip && strings.HasSuffix(head, "{") || snip && strings.HasSuffix(head, ";") || snip && strings.HasSuffix(head, "}") {
		for _, sn := range snippets {
			items = append(items, CompletionItem{Label: sn.label, Kind: ciSnippet, Detail: sn.detail, InsertText: sn.body,
				InsertTextFormat: 2, SortText: "4" + sn.label, FilterText: sn.label})
		}
	}
	return CompletionList{Items: items}, nil
}

// memberItems completes after a dot at byte column dotCol (0-based) of the
// cursor's line. The text is patched with a placeholder name when nothing
// follows the dot yet, so the receiver parses and gets a type.
func (s *Server) memberItems(d *document, l compiler.Loc, prefixStart int, prefix string, dotCol int) ([]CompletionItem, bool) {
	dot := compiler.Loc{File: d.path, Line: l.Line, Col: dotCol + 1}
	try := func(text string) ([]compiler.Completion, bool) {
		return s.analyzeText(d.path, text, true, true).MemberCompletions(dot)
	}
	var cs []compiler.Completion
	var ok bool
	if prefix != "" {
		// the forced analysis of the real text has the member already
		a := s.analysis(d, true)
		cs, ok = a.MemberCompletions(dot)
	}
	if !ok {
		ls := lineStarts(d.text)
		off := ls[l.Line-1] + prefixStart
		end := off + len(prefix)
		const ph = "bilsCompletionMarker"
		cs, ok = try(d.text[:off] + ph + d.text[end:])
		if !ok {
			cs, ok = try(d.text[:off] + ph + ";" + d.text[end:])
		}
	}
	if !ok {
		return nil, false
	}
	var items []CompletionItem
	for i, c := range cs {
		items = append(items, toItem(c, fmt.Sprintf("%04d", i)))
	}
	return items, true
}

func (s *Server) importItems(d *document) []CompletionItem {
	a := s.analysis(d, false)
	var items []CompletionItem
	for _, m := range a.StdModules() {
		if m == "std.core" {
			continue
		}
		items = append(items, CompletionItem{Label: m, Kind: ciModule, Detail: "std module", SortText: "1" + m})
	}
	ents, _ := os.ReadDir(filepath.Dir(d.path))
	for _, e := range ents {
		n := e.Name()
		if e.IsDir() || !strings.HasSuffix(n, ".bi") || filepath.Join(filepath.Dir(d.path), n) == d.path {
			continue
		}
		m := strings.TrimSuffix(n, ".bi")
		items = append(items, CompletionItem{Label: m, Kind: ciModule, Detail: "module " + n, SortText: "0" + m})
	}
	sort.Slice(items, func(i, j int) bool { return items[i].SortText < items[j].SortText })
	return items
}

// inStringOrComment reports whether the end of the line prefix is inside a
// string literal or a // comment (block comments spanning lines are not
// tracked).
func inStringOrComment(s string) bool {
	inStr, raw, interp := false, false, 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if inStr {
			switch {
			case interp > 0:
				if c == '{' {
					interp++
				} else if c == '}' {
					interp--
				}
			case c == '\\' && !raw:
				i++
			case c == '"':
				inStr = false
			case c == '{' && !raw:
				if i+1 < len(s) && s[i+1] == '{' {
					i++
				} else {
					interp = 1
				}
			}
			continue
		}
		switch {
		case c == '/' && i+1 < len(s) && s[i+1] == '/':
			return true
		case c == '"':
			inStr, interp = true, 0
			raw = i > 0 && s[i-1] == 'r' && (i < 2 || !isIdentByte(s[i-2]))
		}
	}
	// inside an interpolation counts as code
	return inStr && interp == 0
}

// ---------------- signature help ----------------

func (s *Server) signatureHelp(raw json.RawMessage) (any, error) {
	d, l, err := s.at(raw)
	if d == nil || err != nil {
		return nil, err
	}
	ls := lineStarts(d.text)
	cur := ls[l.Line-1] + l.Col - 1
	if cur > len(d.text) {
		cur = len(d.text)
	}
	// find the unclosed '(' before the cursor (same statement), counting
	// top-level commas
	depth, commas, open := 0, 0, -1
	for i := cur - 1; i >= 0 && cur-i < 4000; i-- {
		c := d.text[i]
		switch c {
		case ')', ']', '}':
			depth++
		case '[', '{':
			if depth == 0 {
				i = -1 // a call cannot span an unclosed block
				continue
			}
			depth--
		case '(':
			if depth == 0 {
				open = i
				i = -1
				continue
			}
			depth--
		case ',':
			if depth == 0 {
				commas++
			}
		case ';':
			if depth == 0 {
				i = -1
			}
		case '"':
			// skip back over a string literal
			for i--; i >= 0 && !(d.text[i] == '"' && (i == 0 || d.text[i-1] != '\\')); i-- {
			}
		}
	}
	if open < 0 {
		return nil, nil
	}
	// the callee name right before '(' (skipping generic arguments)
	e := open
	for e > 0 && (d.text[e-1] == ' ' || d.text[e-1] == '\t') {
		e--
	}
	if e > 0 && d.text[e-1] == '>' {
		gd := 0
		for e > 0 {
			e--
			if d.text[e] == '>' {
				gd++
			} else if d.text[e] == '<' {
				gd--
				if gd == 0 {
					break
				}
			}
		}
	}
	st := e
	for st > 0 && isIdentByte(d.text[st-1]) {
		st--
	}
	if st == e {
		return nil, nil
	}
	isMethod := st > 0 && d.text[st-1] == '.'
	nameLoc := s.locOfOffset(d, st)
	o := s.analysis(d, true).OccAt(nameLoc)
	// an unfinished call may not parse: close it and look again
	for _, closing := range []string{")", ");"} {
		if o != nil {
			break
		}
		o = s.analyzeText(d.path, d.text[:cur]+closing+d.text[cur:], true, true).OccAt(nameLoc)
	}
	if o == nil {
		return nil, nil
	}
	label, params := sigParams(o.Ent.Sig)
	if label == "" {
		return nil, nil
	}
	if isMethod && len(params) > 0 && strings.HasSuffix(params[0], "self") {
		params = params[1:]
		label = strings.Replace(label, firstParamText(label), "", 1)
	}
	info := SignatureInformation{Label: label, Parameters: []ParameterInformation{}}
	for _, p := range params {
		info.Parameters = append(info.Parameters, ParameterInformation{Label: p})
	}
	if o.Ent.Doc != "" {
		info.Documentation = &MarkupContent{Kind: "markdown", Value: o.Ent.Doc}
	}
	active := commas
	if active >= len(params) && len(params) > 0 {
		active = len(params) - 1
	}
	info.ActiveParameter = active
	return SignatureHelp{Signatures: []SignatureInformation{info}, ActiveParameter: active}, nil
}

func (s *Server) locOfOffset(d *document, off int) compiler.Loc {
	ls := lineStarts(d.text)
	i := sort.Search(len(ls), func(i int) bool { return ls[i] > off }) - 1
	return compiler.Loc{File: d.path, Line: i + 1, Col: off - ls[i] + 1}
}

// sigParams splits a signature's parameter list ("fn f(int a, str b) : T").
func sigParams(sig string) (string, []string) {
	sig = strings.SplitN(sig, "\n", 2)[0]
	i := strings.Index(sig, "(")
	if i < 0 {
		return "", nil
	}
	depth := 0
	start := i + 1
	var params []string
	for j := i; j < len(sig); j++ {
		switch sig[j] {
		case '(', '<', '[', '{':
			depth++
		case ')', '>', ']', '}':
			depth--
			if depth == 0 && sig[j] == ')' {
				if p := strings.TrimSpace(sig[start:j]); p != "" {
					params = append(params, p)
				}
				return sig, params
			}
		case ',':
			if depth == 1 {
				params = append(params, strings.TrimSpace(sig[start:j]))
				start = j + 1
			}
		}
	}
	return sig, params
}

// firstParamText returns "ref self, " style text of the first parameter.
func firstParamText(label string) string {
	i := strings.Index(label, "(")
	if i < 0 {
		return ""
	}
	rest := label[i+1:]
	if j := strings.Index(rest, ","); j >= 0 && strings.Contains(rest[:j], "self") {
		k := j + 1
		for k < len(rest) && rest[k] == ' ' {
			k++
		}
		return rest[:k]
	}
	if j := strings.Index(rest, ")"); j >= 0 && strings.Contains(rest[:j], "self") {
		return rest[:j]
	}
	return ""
}
