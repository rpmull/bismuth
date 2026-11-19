package lsp

import (
	"bufio"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

const sample = `import math2;

// A player in the arena.
struct Player {
    str  name;
    int  hp = 100;
}

impl Player {
    // Takes damage.
    fn takeHit(ref self, int dmg) -> {
        self.hp = self.hp - dmg;
    }
}

fn heal(ref Player p, int amount) -> {
    p.hp = p.hp + amount;
}

fn main() -> {
    var p = Player { name: "ryan" };
    ref p.takeHit(30);
    heal(ref p, 5);
    let total = math2.double(p.hp);
    print("{p.name} has {total}");
}
`

const sampleMath = `// Small helpers.
fn double(int x) : int -> x * 2;
`

type client struct {
	t      *testing.T
	w      io.Writer
	r      *bufio.Reader
	mu     sync.Mutex
	nextID int
	resps  map[int]chan *message
	notes  chan *message
}

func startServer(t *testing.T) (*client, string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "main.bi"), []byte(sample), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "math2.bi"), []byte(sampleMath), 0o644); err != nil {
		t.Fatal(err)
	}
	cr, sw := io.Pipe()
	sr, cw := io.Pipe()
	srv := NewServer(sr, sw, Options{Delay: 10 * time.Millisecond, StdDir: filepath.Join(dir, ".cache")})
	go srv.Run()
	c := &client{t: t, w: cw, r: bufio.NewReader(cr), resps: map[int]chan *message{}, notes: make(chan *message, 64)}
	go c.loop()
	t.Cleanup(func() { cw.Close(); sw.Close() })
	c.call("initialize", map[string]any{
		"rootUri": pathToURI(dir),
		"capabilities": map[string]any{
			"textDocument": map[string]any{
				"documentSymbol": map[string]any{"hierarchicalDocumentSymbolSupport": true},
				"completion":     map[string]any{"completionItem": map[string]any{"snippetSupport": true}},
			},
		},
	}, nil)
	c.notify("initialized", map[string]any{})
	return c, dir
}

func (c *client) loop() {
	for {
		m, err := readMessage(c.r)
		if err != nil {
			return
		}
		if m.Method != "" {
			c.notes <- m
			continue
		}
		var id int
		json.Unmarshal(m.ID, &id)
		c.mu.Lock()
		ch := c.resps[id]
		c.mu.Unlock()
		if ch != nil {
			ch <- m
		}
	}
}

func (c *client) notify(method string, params any) {
	writeMessage(c.w, map[string]any{"jsonrpc": "2.0", "method": method, "params": params})
}

func (c *client) call(method string, params any, out any) *respError {
	c.t.Helper()
	c.mu.Lock()
	c.nextID++
	id := c.nextID
	ch := make(chan *message, 1)
	c.resps[id] = ch
	c.mu.Unlock()
	writeMessage(c.w, map[string]any{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
	select {
	case m := <-ch:
		if m.Error != nil {
			return m.Error
		}
		if out != nil {
			if err := json.Unmarshal(m.Result, out); err != nil {
				c.t.Fatalf("%s: decoding %s: %v", method, m.Result, err)
			}
		}
		return nil
	case <-time.After(20 * time.Second):
		c.t.Fatalf("%s: no response", method)
	}
	return nil
}

func (c *client) diagnostics(uri string) []Diagnostic {
	c.t.Helper()
	deadline := time.After(20 * time.Second)
	for {
		select {
		case m := <-c.notes:
			if m.Method != "textDocument/publishDiagnostics" {
				continue
			}
			var p struct {
				URI         string       `json:"uri"`
				Diagnostics []Diagnostic `json:"diagnostics"`
			}
			json.Unmarshal(m.Params, &p)
			if p.URI == uri {
				return p.Diagnostics
			}
		case <-deadline:
			c.t.Fatalf("no diagnostics for %s", uri)
		}
	}
}

func (c *client) open(path, text string) string {
	uri := pathToURI(path)
	c.notify("textDocument/didOpen", map[string]any{"textDocument": map[string]any{
		"uri": uri, "languageId": "bismuth", "version": 1, "text": text}})
	return uri
}

// pos finds the n-th (0-based) occurrence of needle in text and returns its
// LSP position plus off bytes.
func pos(text, needle string, n, off int) Position {
	i := -1
	for k := 0; k <= n; k++ {
		j := strings.Index(text[i+1:], needle)
		if j < 0 {
			panic("needle not found: " + needle)
		}
		i += 1 + j
	}
	i += off
	line := strings.Count(text[:i], "\n")
	col := i - (strings.LastIndex(text[:i], "\n") + 1)
	return Position{line, col}
}

func at(uri string, p Position) map[string]any {
	return map[string]any{"textDocument": map[string]any{"uri": uri}, "position": p}
}

func TestDiagnosticsAndEdits(t *testing.T) {
	c, dir := startServer(t)
	uri := c.open(filepath.Join(dir, "main.bi"), sample)
	if ds := c.diagnostics(uri); len(ds) != 0 {
		t.Fatalf("expected no diagnostics, got %+v", ds)
	}
	// introduce a type error with an incremental edit
	p := pos(sample, "heal(ref p, 5)", 0, 12)
	c.notify("textDocument/didChange", map[string]any{
		"textDocument":   map[string]any{"uri": uri, "version": 2},
		"contentChanges": []any{map[string]any{"range": Range{p, Position{p.Line, p.Character + 1}}, "text": `"five"`}},
	})
	ds := c.diagnostics(uri)
	if len(ds) == 0 || ds[0].Severity != 1 || ds[0].Range.Start.Line != p.Line {
		t.Fatalf("expected an error on line %d, got %+v", p.Line, ds)
	}
	// an error in an imported module shows at the import
	c.open(filepath.Join(dir, "math2.bi"), "fn double(int x) : int -> x * \"2\";\n")
	for {
		ds = c.diagnostics(uri)
		if len(ds) >= 2 {
			break
		}
	}
	found := false
	for _, d := range ds {
		if d.Range.Start.Line == 0 && strings.Contains(d.Message, "math2.bi:1:") {
			found = true
		}
	}
	if !found {
		t.Errorf("expected the imported module's error at the import, got %+v", ds)
	}
}

func TestHoverDefinitionReferences(t *testing.T) {
	c, dir := startServer(t)
	uri := c.open(filepath.Join(dir, "main.bi"), sample)
	c.diagnostics(uri)

	var h Hover
	c.call("textDocument/hover", at(uri, pos(sample, "takeHit(30)", 0, 2)), &h)
	if !strings.Contains(h.Contents.Value, "fn takeHit(ref self, int dmg)") || !strings.Contains(h.Contents.Value, "Takes damage.") {
		t.Errorf("method hover: %q", h.Contents.Value)
	}
	c.call("textDocument/hover", at(uri, pos(sample, "total", 0, 1)), &h)
	if !strings.Contains(h.Contents.Value, "let i64 total") {
		t.Errorf("variable hover: %q", h.Contents.Value)
	}
	c.call("textDocument/hover", at(uri, pos(sample, "Player {", 1, 0)), &h)
	if !strings.Contains(h.Contents.Value, "struct Player {") || !strings.Contains(h.Contents.Value, "A player in the arena.") {
		t.Errorf("type hover: %q", h.Contents.Value)
	}

	var locs []Location
	c.call("textDocument/definition", at(uri, pos(sample, "heal(ref p", 0, 1)), &locs)
	if len(locs) != 1 || locs[0].Range.Start != pos(sample, "heal", 0, 0) {
		t.Errorf("definition of heal: %+v", locs)
	}
	c.call("textDocument/definition", at(uri, pos(sample, "math2.double", 0, 7)), &locs)
	if len(locs) != 1 || !strings.HasSuffix(locs[0].URI, "/math2.bi") || locs[0].Range.Start.Line != 1 {
		t.Errorf("definition in another module: %+v", locs)
	}
	c.call("textDocument/definition", at(uri, pos(sample, "print(", 0, 1)), &locs)
	if len(locs) != 1 || !strings.Contains(locs[0].URI, "/.cache/") || !strings.HasSuffix(locs[0].URI, "core/core.bi") {
		t.Errorf("definition in std: %+v", locs)
	}

	var refs []Location
	c.call("textDocument/references", map[string]any{"textDocument": map[string]any{"uri": uri},
		"position": pos(sample, "hp = 100", 0, 0), "context": map[string]any{"includeDeclaration": true}}, &refs)
	// declaration, self.hp twice, p.hp twice, p.hp in main
	if len(refs) != 6 {
		t.Errorf("references to hp: %d %+v", len(refs), refs)
	}
}

func TestCompletionAndSignatures(t *testing.T) {
	c, dir := startServer(t)
	text := strings.Replace(sample, `    print("{p.name} has {total}");`, "    p.\n", 1)
	uri := c.open(filepath.Join(dir, "main.bi"), text)
	c.diagnostics(uri)

	var list CompletionList
	c.call("textDocument/completion", at(uri, pos(text, "    p.\n", 0, 6)), &list)
	labels := map[string]bool{}
	for _, it := range list.Items {
		labels[it.Label] = true
	}
	for _, want := range []string{"name", "hp", "takeHit"} {
		if !labels[want] {
			t.Errorf("member completion lacks %s: %v", want, labels)
		}
	}
	c.call("textDocument/completion", at(uri, pos(text, "math2.double", 0, 6)), &list)
	labels = map[string]bool{}
	for _, it := range list.Items {
		labels[it.Label] = true
	}
	if !labels["double"] {
		t.Errorf("module completion lacks double: %v", labels)
	}
	c.call("textDocument/completion", at(uri, pos(text, "let total", 0, 4)), &list)
	labels = map[string]bool{}
	for _, it := range list.Items {
		labels[it.Label] = true
	}
	for _, want := range []string{"p", "heal", "Player", "print", "List", "while"} {
		if !labels[want] {
			t.Errorf("scope completion lacks %s", want)
		}
	}

	text2 := strings.Replace(sample, `    print("{p.name} has {total}");`, "    heal(ref p, ", 1)
	uri = c.open(filepath.Join(dir, "other.bi"), text2)
	var sh SignatureHelp
	c.call("textDocument/signatureHelp", at(uri, pos(text2, "heal(ref p, \n", 0, 12)), &sh)
	if len(sh.Signatures) != 1 || sh.ActiveParameter != 1 || len(sh.Signatures[0].Parameters) != 2 {
		t.Errorf("signature help: %+v", sh)
	}
	c.call("textDocument/signatureHelp", at(uri, pos(text2, "takeHit(30)", 0, 8)), &sh)
	if len(sh.Signatures) != 1 || len(sh.Signatures[0].Parameters) != 1 || sh.Signatures[0].Parameters[0].Label != "int dmg" {
		t.Errorf("method signature help: %+v", sh)
	}
}

func TestSymbolsFormattingRename(t *testing.T) {
	c, dir := startServer(t)
	messy := strings.Replace(sample, "        self.hp = self.hp - dmg;", "  self.hp = self.hp - dmg;   ", 1)
	uri := c.open(filepath.Join(dir, "main.bi"), messy)
	c.diagnostics(uri)

	var syms []DocumentSymbol
	c.call("textDocument/documentSymbol", map[string]any{"textDocument": map[string]any{"uri": uri}}, &syms)
	names := []string{}
	for _, s := range syms {
		names = append(names, s.Name)
	}
	if strings.Join(names, ",") != "Player,impl Player,heal,main" {
		t.Errorf("document symbols: %v", names)
	}

	var edits []TextEdit
	c.call("textDocument/formatting", map[string]any{"textDocument": map[string]any{"uri": uri},
		"options": map[string]any{"tabSize": 4, "insertSpaces": true}}, &edits)
	if len(edits) != 1 || edits[0].NewText != "        self.hp = self.hp - dmg;\n" {
		t.Errorf("formatting: %+v", edits)
	}

	var we WorkspaceEdit
	if err := c.call("textDocument/rename", map[string]any{"textDocument": map[string]any{"uri": uri},
		"position": pos(messy, "amount", 0, 0), "newName": "healing"}, &we); err != nil {
		t.Fatal(err)
	}
	if n := len(we.Changes[uri]); n != 2 {
		t.Errorf("rename amount: %d edits %+v", n, we)
	}
	if err := c.call("textDocument/prepareRename", at(uri, pos(messy, "print(", 0, 0)), nil); err == nil {
		t.Errorf("renaming a std function should be refused")
	}

	var ws []SymbolInformation
	c.call("workspace/symbol", map[string]any{"query": "dbl"}, &ws)
	if len(ws) != 1 || ws[0].Name != "double" {
		t.Errorf("workspace symbols: %+v", ws)
	}

	var hints []InlayHint
	c.call("textDocument/inlayHint", map[string]any{"textDocument": map[string]any{"uri": uri},
		"range": Range{Position{0, 0}, Position{100, 0}}}, &hints)
	if len(hints) != 2 || hints[0].Label != "Player" || hints[1].Label != "i64" {
		t.Errorf("inlay hints: %+v", hints)
	}

	var toks struct {
		Data []int `json:"data"`
	}
	c.call("textDocument/semanticTokens/full", map[string]any{"textDocument": map[string]any{"uri": uri}}, &toks)
	if len(toks.Data) == 0 || len(toks.Data)%5 != 0 {
		t.Errorf("semantic tokens: %v", toks.Data)
	}
}

func TestPositionsUTF16(t *testing.T) {
	line := `let s = "é😀"; x`
	b := strings.Index(line, "x")
	u := byteToUnits(line, b, false)
	if u != 15 {
		t.Fatalf("utf-16 units: %d", u)
	}
	if unitsToByte(line, u, false) != b {
		t.Fatalf("round trip")
	}
}
