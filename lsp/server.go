// Package lsp is bils, the Bismuth language server. It speaks the Language
// Server Protocol over stdio and answers from the bic frontend: the same
// parser and checker as `bic check`, so editor diagnostics are exactly the
// compiler's.
package lsp

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"time"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/format"
	"git.philab.io/ryan/bismuth/std"
)

// Version is reported in serverInfo.
var Version = "0.1.0"

// Options configure a Server.
type Options struct {
	// Delay is how long diagnostics wait after the last edit (default 250ms).
	Delay time.Duration
	// Log receives server logs (default: discarded).
	Log io.Writer
	// StdDir is where std sources are written for go-to-definition into the
	// standard library (default: the user cache directory).
	StdDir string
}

type document struct {
	uri     string
	path    string
	text    string
	version int
}

type cached struct {
	version int
	text    string
	a       *compiler.Analysis
}

// Server is one language server session.
type Server struct {
	opt   Options
	in    *bufio.Reader
	out   io.Writer
	outMu sync.Mutex

	mu       sync.Mutex // docs, cache, timers, settings
	docs     map[string]*document
	cache    map[string]*cached
	forced   map[string]*cached
	timers   map[string]*time.Timer
	roots    []string
	utf8     bool
	noLint   bool
	target   string // OS whose std the program is checked against
	hierSyms bool
	snippets bool
	inited   bool
	shutdown bool

	analyzeMu sync.Mutex // the compiler's package state allows one analysis at a time

	stdOnce sync.Once
	stdDir  string
}

// NewServer returns a server reading requests from in and writing to out.
func NewServer(in io.Reader, out io.Writer, opt Options) *Server {
	if opt.Delay == 0 {
		opt.Delay = 250 * time.Millisecond
	}
	if opt.Log == nil {
		opt.Log = io.Discard
	}
	return &Server{opt: opt, in: bufio.NewReader(in), out: out,
		docs: map[string]*document{}, cache: map[string]*cached{}, forced: map[string]*cached{},
		timers: map[string]*time.Timer{}}
}

// Run serves until the client sends exit or closes the input. It returns
// nil after a clean shutdown.
func (s *Server) Run() error {
	for {
		m, err := readMessage(s.in)
		if err == io.EOF {
			if s.shutdown {
				return nil
			}
			return fmt.Errorf("client closed the connection without shutdown")
		}
		if err != nil {
			return err
		}
		if m.Error != nil && m.Method == "" && m.ID == nil {
			s.reply(nil, nil, m.Error)
			continue
		}
		if m.Method == "exit" {
			if s.shutdown {
				return nil
			}
			return fmt.Errorf("exit without shutdown")
		}
		s.dispatch(m)
	}
}

func (s *Server) logf(f string, a ...any) { fmt.Fprintf(s.opt.Log, "bils: "+f+"\n", a...) }

func (s *Server) send(v any) {
	s.outMu.Lock()
	defer s.outMu.Unlock()
	if err := writeMessage(s.out, v); err != nil {
		s.logf("write: %v", err)
	}
}

func (s *Server) reply(id json.RawMessage, result any, rerr *respError) {
	if id == nil {
		id = json.RawMessage("null")
	}
	resp := map[string]any{"jsonrpc": "2.0", "id": id}
	if rerr != nil {
		resp["error"] = rerr
	} else {
		resp["result"] = result
	}
	s.send(resp)
}

func (s *Server) notify(method string, params any) {
	s.send(map[string]any{"jsonrpc": "2.0", "method": method, "params": params})
}

func (s *Server) dispatch(m *message) {
	isReq := m.ID != nil
	defer func() {
		if r := recover(); r != nil {
			s.logf("panic in %s: %v\n%s", m.Method, r, debug.Stack())
			if isReq {
				s.reply(m.ID, nil, &respError{Code: codeInternalError, Message: fmt.Sprint(r)})
			}
		}
	}()
	if !s.inited && m.Method != "initialize" {
		if isReq {
			s.reply(m.ID, nil, &respError{Code: codeNotInitialized, Message: "not initialized"})
		}
		return
	}
	h, ok := handlers[m.Method]
	if !ok {
		if isReq {
			s.reply(m.ID, nil, &respError{Code: codeMethodNotFound, Message: "unsupported method " + m.Method})
		}
		return
	}
	res, err := h(s, m.Params)
	if !isReq {
		if err != nil {
			s.logf("%s: %v", m.Method, err)
		}
		return
	}
	if err != nil {
		re, ok := err.(*respError)
		if !ok {
			re = &respError{Code: codeRequestFailed, Message: err.Error()}
		}
		s.reply(m.ID, nil, re)
		return
	}
	s.reply(m.ID, res, nil)
}

type handler func(s *Server, params json.RawMessage) (any, error)

var handlers map[string]handler

func init() {
	handlers = map[string]handler{
		"initialize":                          (*Server).initialize,
		"initialized":                         func(*Server, json.RawMessage) (any, error) { return nil, nil },
		"shutdown":                            (*Server).shutdownReq,
		"$/cancelRequest":                     func(*Server, json.RawMessage) (any, error) { return nil, nil },
		"$/setTrace":                          func(*Server, json.RawMessage) (any, error) { return nil, nil },
		"workspace/didChangeConfiguration":    (*Server).didChangeConfiguration,
		"workspace/didChangeWatchedFiles":     (*Server).didChangeWatchedFiles,
		"workspace/didChangeWorkspaceFolders": (*Server).didChangeWorkspaceFolders,
		"workspace/symbol":                    (*Server).workspaceSymbol,
		"textDocument/didOpen":                (*Server).didOpen,
		"textDocument/didChange":              (*Server).didChange,
		"textDocument/didSave":                (*Server).didSave,
		"textDocument/didClose":               (*Server).didClose,
		"textDocument/hover":                  (*Server).hover,
		"textDocument/definition":             (*Server).definition,
		"textDocument/typeDefinition":         (*Server).typeDefinition,
		"textDocument/references":             (*Server).references,
		"textDocument/documentHighlight":      (*Server).documentHighlight,
		"textDocument/documentSymbol":         (*Server).documentSymbol,
		"textDocument/completion":             (*Server).completion,
		"textDocument/signatureHelp":          (*Server).signatureHelp,
		"textDocument/formatting":             (*Server).formatting,
		"textDocument/prepareRename":          (*Server).prepareRename,
		"textDocument/rename":                 (*Server).rename,
		"textDocument/inlayHint":              (*Server).inlayHint,
		"textDocument/semanticTokens/full":    (*Server).semanticTokens,
	}
}

// ---------------- lifecycle ----------------

func (s *Server) initialize(raw json.RawMessage) (any, error) {
	var p struct {
		RootURI          string `json:"rootUri"`
		RootPath         string `json:"rootPath"`
		WorkspaceFolders []struct {
			URI string `json:"uri"`
		} `json:"workspaceFolders"`
		InitializationOptions json.RawMessage `json:"initializationOptions"`
		Capabilities          struct {
			General struct {
				PositionEncodings []string `json:"positionEncodings"`
			} `json:"general"`
			TextDocument struct {
				DocumentSymbol struct {
					Hierarchical bool `json:"hierarchicalDocumentSymbolSupport"`
				} `json:"documentSymbol"`
				Completion struct {
					CompletionItem struct {
						Snippet bool `json:"snippetSupport"`
					} `json:"completionItem"`
				} `json:"completion"`
			} `json:"textDocument"`
		} `json:"capabilities"`
	}
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, &respError{Code: codeInvalidParams, Message: err.Error()}
	}
	s.mu.Lock()
	for _, f := range p.WorkspaceFolders {
		if path := uriToPath(f.URI); path != "" {
			s.roots = append(s.roots, path)
		}
	}
	if len(s.roots) == 0 {
		if path := uriToPath(p.RootURI); path != "" {
			s.roots = append(s.roots, path)
		} else if p.RootPath != "" {
			s.roots = append(s.roots, p.RootPath)
		}
	}
	for _, e := range p.Capabilities.General.PositionEncodings {
		if e == "utf-8" {
			s.utf8 = true
		}
	}
	s.hierSyms = p.Capabilities.TextDocument.DocumentSymbol.Hierarchical
	s.snippets = p.Capabilities.TextDocument.Completion.CompletionItem.Snippet
	s.applySettings(p.InitializationOptions)
	s.inited = true
	enc := "utf-16"
	if s.utf8 {
		enc = "utf-8"
	}
	s.mu.Unlock()
	return map[string]any{
		"capabilities": map[string]any{
			"positionEncoding": enc,
			"textDocumentSync": map[string]any{
				"openClose": true,
				"change":    2,
				"save":      map[string]any{"includeText": false},
			},
			"hoverProvider":             true,
			"definitionProvider":        true,
			"typeDefinitionProvider":    true,
			"referencesProvider":        true,
			"documentHighlightProvider": true,
			"documentSymbolProvider":    true,
			"workspaceSymbolProvider":   true,
			"completionProvider": map[string]any{
				"triggerCharacters": []string{"."},
				"resolveProvider":   false,
			},
			"signatureHelpProvider": map[string]any{
				"triggerCharacters":   []string{"(", ","},
				"retriggerCharacters": []string{","},
			},
			"documentFormattingProvider": true,
			"renameProvider":             map[string]any{"prepareProvider": true},
			"inlayHintProvider":          true,
			"semanticTokensProvider": map[string]any{
				"legend": map[string]any{"tokenTypes": semTypes, "tokenModifiers": semMods},
				"full":   true,
			},
			"workspace": map[string]any{
				"workspaceFolders": map[string]any{"supported": true, "changeNotifications": true},
			},
		},
		"serverInfo": map[string]any{"name": "bils", "version": Version},
	}, nil
}

// applySettings reads {"lint": bool} from the bismuth settings section (or
// the object itself). Callers hold s.mu.
func (s *Server) applySettings(raw json.RawMessage) {
	if len(raw) == 0 {
		return
	}
	type settings struct {
		Lint   *bool   `json:"lint"`
		Target *string `json:"target"`
	}
	var v struct {
		settings
		Bismuth *settings `json:"bismuth"`
	}
	if json.Unmarshal(raw, &v) != nil {
		return
	}
	set := v.settings
	if v.Bismuth != nil {
		set = *v.Bismuth
	}
	if set.Lint != nil {
		s.noLint = !*set.Lint
	}
	if set.Target != nil {
		if t, ok := targetOS(*set.Target); ok {
			s.target = t
		} else {
			s.logf("unknown target %q (linux, windows or macos); keeping %s", *set.Target, s.targetOS())
		}
	}
}

// targetOS names a target as std.Source does ("" is this machine's).
func targetOS(name string) (string, bool) {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "":
		return "", true
	case "linux":
		return "linux", true
	case "windows":
		return "windows", true
	case "macos", "darwin":
		return "darwin", true
	}
	return "", false
}

// targetOS is the OS programs are checked for: the target setting, else this
// machine's, as bic builds by default. Callers hold s.mu.
func (s *Server) targetOS() string {
	if s.target != "" {
		return s.target
	}
	switch runtime.GOOS {
	case "windows", "darwin":
		return runtime.GOOS
	}
	return "linux"
}

func (s *Server) shutdownReq(json.RawMessage) (any, error) {
	s.mu.Lock()
	s.shutdown = true
	for _, t := range s.timers {
		t.Stop()
	}
	s.mu.Unlock()
	return nil, nil
}

func (s *Server) didChangeConfiguration(raw json.RawMessage) (any, error) {
	var p struct {
		Settings json.RawMessage `json:"settings"`
	}
	json.Unmarshal(raw, &p)
	s.mu.Lock()
	s.applySettings(p.Settings)
	s.invalidate()
	s.mu.Unlock()
	s.scheduleAll(0)
	return nil, nil
}

func (s *Server) didChangeWatchedFiles(json.RawMessage) (any, error) {
	s.mu.Lock()
	s.invalidate()
	s.mu.Unlock()
	s.scheduleAll(s.opt.Delay)
	return nil, nil
}

func (s *Server) didChangeWorkspaceFolders(raw json.RawMessage) (any, error) {
	var p struct {
		Event struct {
			Added   []struct{ URI string } `json:"added"`
			Removed []struct{ URI string } `json:"removed"`
		} `json:"event"`
	}
	json.Unmarshal(raw, &p)
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, r := range p.Event.Removed {
		path := uriToPath(r.URI)
		for i, x := range s.roots {
			if x == path {
				s.roots = append(s.roots[:i], s.roots[i+1:]...)
				break
			}
		}
	}
	for _, a := range p.Event.Added {
		if path := uriToPath(a.URI); path != "" {
			s.roots = append(s.roots, path)
		}
	}
	return nil, nil
}

// ---------------- documents ----------------

func (s *Server) didOpen(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument struct {
			URI     string `json:"uri"`
			Text    string `json:"text"`
			Version int    `json:"version"`
		} `json:"textDocument"`
	}
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	d := &document{uri: p.TextDocument.URI, path: uriToPath(p.TextDocument.URI), text: p.TextDocument.Text, version: p.TextDocument.Version}
	if d.path == "" {
		return nil, nil
	}
	if abs, err := filepath.Abs(d.path); err == nil {
		d.path = abs
	}
	s.mu.Lock()
	s.docs[d.uri] = d
	s.invalidate()
	s.mu.Unlock()
	s.scheduleAll(0)
	return nil, nil
}

func (s *Server) didChange(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument struct {
			URI     string `json:"uri"`
			Version int    `json:"version"`
		} `json:"textDocument"`
		ContentChanges []struct {
			Range *Range `json:"range"`
			Text  string `json:"text"`
		} `json:"contentChanges"`
	}
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, err
	}
	s.mu.Lock()
	d := s.docs[p.TextDocument.URI]
	if d == nil {
		s.mu.Unlock()
		return nil, nil
	}
	for _, c := range p.ContentChanges {
		d.text = applyChange(d.text, c.Range, c.Text, s.utf8)
	}
	d.version = p.TextDocument.Version
	s.invalidate()
	s.mu.Unlock()
	s.scheduleAll(s.opt.Delay)
	return nil, nil
}

func (s *Server) didSave(json.RawMessage) (any, error) {
	s.mu.Lock()
	s.invalidate()
	s.mu.Unlock()
	s.scheduleAll(0)
	return nil, nil
}

func (s *Server) didClose(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument TextDocumentIdentifier `json:"textDocument"`
	}
	json.Unmarshal(raw, &p)
	uri := p.TextDocument.URI
	s.mu.Lock()
	delete(s.docs, uri)
	s.invalidate()
	if t := s.timers[uri]; t != nil {
		t.Stop()
		delete(s.timers, uri)
	}
	s.mu.Unlock()
	s.notify("textDocument/publishDiagnostics", map[string]any{"uri": uri, "diagnostics": []Diagnostic{}})
	s.scheduleAll(s.opt.Delay)
	return nil, nil
}

// invalidate drops every cached analysis: a change to one file can change
// the analysis of any file that imports it. Callers hold s.mu.
func (s *Server) invalidate() {
	s.cache = map[string]*cached{}
	s.forced = map[string]*cached{}
}

// scheduleAll (re)starts the diagnostics timer of every open document; an
// edit to one file can change what files importing it report.
func (s *Server) scheduleAll(delay time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.shutdown {
		return
	}
	for uri := range s.docs {
		uri := uri
		if t := s.timers[uri]; t != nil {
			t.Stop()
		}
		s.timers[uri] = time.AfterFunc(delay, func() { s.publish(uri) })
	}
}

func (s *Server) doc(uri string) *document {
	s.mu.Lock()
	defer s.mu.Unlock()
	d := s.docs[uri]
	if d == nil {
		return nil
	}
	cp := *d
	return &cp
}

// overlay returns open editor text by path, for imported modules.
func (s *Server) overlay(path string) (string, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, d := range s.docs {
		if d.path == path {
			return d.text, true
		}
	}
	return "", false
}

// analysis returns an up-to-date analysis of the document (forced: checked
// even with syntax errors, for completion and signature help).
func (s *Server) analysis(d *document, force bool) *compiler.Analysis {
	s.mu.Lock()
	tab := s.cache
	if force {
		tab = s.forced
	}
	if c := tab[d.uri]; c != nil && c.version == d.version && c.text == d.text {
		s.mu.Unlock()
		return c.a
	}
	noLint := s.noLint
	s.mu.Unlock()
	a := s.analyzeText(d.path, d.text, noLint, force)
	s.mu.Lock()
	if force {
		s.forced[d.uri] = &cached{d.version, d.text, a}
	} else {
		s.cache[d.uri] = &cached{d.version, d.text, a}
	}
	s.mu.Unlock()
	return a
}

func (s *Server) analyzeText(path, text string, noLint, force bool) *compiler.Analysis {
	s.mu.Lock()
	target := s.targetOS()
	s.mu.Unlock()
	s.analyzeMu.Lock()
	defer s.analyzeMu.Unlock()
	start := time.Now()
	a := compiler.Analyze(path, text, compiler.AnalyzeOptions{Std: std.Source{OS: target}, NoLint: noLint, Overlay: s.overlay, Force: force})
	s.logf("analyzed %s for %s in %v (force=%v)", path, target, time.Since(start).Round(time.Millisecond), force)
	return a
}

// isStdPath reports whether path is one of the std files written out for
// go-to-definition (without writing them).
func (s *Server) isStdPath(path string) bool {
	p := filepath.ToSlash(path)
	if s.opt.StdDir != "" && strings.HasPrefix(p, filepath.ToSlash(s.opt.StdDir)+"/") {
		return true
	}
	return strings.Contains(p, "/bismuth/std-")
}

// publish analyzes one document and sends its diagnostics.
func (s *Server) publish(uri string) {
	d := s.doc(uri)
	if d == nil || !strings.HasSuffix(d.path, ".bi") || s.isStdPath(d.path) {
		return
	}
	a := s.analysis(d, false)
	diags := s.diagnostics(d, a)
	if cur := s.doc(uri); cur == nil || cur.version != d.version {
		return // a newer edit will publish
	}
	s.notify("textDocument/publishDiagnostics", map[string]any{"uri": uri, "version": d.version, "diagnostics": diags})
}

func (s *Server) diagnostics(d *document, a *compiler.Analysis) []Diagnostic {
	out := []Diagnostic{}
	ls := lineStarts(d.text)
	seen := map[string]bool{}
	for _, x := range a.Diags {
		sev := 1
		if x.Warning {
			sev = 2
		}
		var rng Range
		msg := x.Msg
		switch {
		case x.Pos.File == d.path || x.Pos.File == "":
			rng = s.diagRange(d.text, ls, x.Pos.Line, x.Pos.Col)
		default:
			// a problem in a module this file imports: report it at the import
			imp := a.Imports[x.Pos.File]
			if imp == nil || x.Warning {
				continue
			}
			rng = s.diagRange(d.text, ls, imp.Pos.Line, imp.Pos.Col)
			rng.End = Position{rng.Start.Line, byteToUnits(lineAt(d.text, ls, rng.Start.Line), len(lineAt(d.text, ls, rng.Start.Line)), s.utf8)}
			rel := x.Pos.File
			if r, err := filepath.Rel(filepath.Dir(d.path), x.Pos.File); err == nil {
				rel = r
			}
			msg = fmt.Sprintf("%s:%d:%d: %s", rel, x.Pos.Line, x.Pos.Col, x.Msg)
		}
		key := fmt.Sprintf("%v|%d|%s", rng, sev, msg)
		if seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, Diagnostic{Range: rng, Severity: sev, Source: "bic", Message: msg})
	}
	return out
}

// diagRange covers the token at a 1-based line and byte column.
func (s *Server) diagRange(text string, ls []int, line, col int) Range {
	if line < 1 {
		line, col = 1, 1
	}
	l := line - 1
	if l >= len(ls) {
		l = len(ls) - 1
	}
	lt := lineAt(text, ls, l)
	b := col - 1
	if b > len(lt) {
		b = len(lt)
	}
	if b < 0 {
		b = 0
	}
	e := b
	switch {
	case e < len(lt) && isIdentByte(lt[e]):
		for e < len(lt) && isIdentByte(lt[e]) {
			e++
		}
	case e < len(lt) && lt[e] == '"':
		e++
		for e < len(lt) && lt[e] != '"' {
			if lt[e] == '\\' {
				e++
			}
			e++
		}
		if e < len(lt) {
			e++
		}
	case e < len(lt):
		e++
	}
	if e > len(lt) {
		e = len(lt)
	}
	return Range{Position{l, byteToUnits(lt, b, s.utf8)}, Position{l, byteToUnits(lt, e, s.utf8)}}
}

// ---------------- positions ----------------

type posParams struct {
	TextDocument TextDocumentIdentifier `json:"textDocument"`
	Position     Position               `json:"position"`
}

// at decodes a position request into the document and a compiler location.
func (s *Server) at(raw json.RawMessage) (*document, compiler.Loc, error) {
	var p posParams
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, compiler.Loc{}, &respError{Code: codeInvalidParams, Message: err.Error()}
	}
	d := s.doc(p.TextDocument.URI)
	if d == nil {
		return nil, compiler.Loc{}, nil
	}
	ls := lineStarts(d.text)
	lt := lineAt(d.text, ls, p.Position.Line)
	return d, compiler.Loc{File: d.path, Line: p.Position.Line + 1, Col: unitsToByte(lt, p.Position.Character, s.utf8) + 1}, nil
}

// fileText returns the text of any file the server can show positions in.
func (s *Server) fileText(path string, a *compiler.Analysis) string {
	if t, ok := s.overlay(path); ok {
		return t
	}
	if a != nil {
		if f := a.File(path); f != nil {
			return f.Src
		}
	}
	b, _ := os.ReadFile(path)
	return string(b)
}

// location converts a compiler location of a name of n bytes to an LSP
// location, writing std files out first.
func (s *Server) location(l compiler.Loc, n int, a *compiler.Analysis) (Location, bool) {
	if l.File == "" {
		return Location{}, false
	}
	path := l.File
	var text string
	if strings.HasPrefix(path, "std/") {
		dir := s.stdRoot()
		if dir == "" {
			return Location{}, false
		}
		src, ok := std.Source{}.File(path)
		if !ok {
			return Location{}, false
		}
		text = src
		path = filepath.Join(dir, filepath.FromSlash(strings.TrimPrefix(path, "std/")))
	} else {
		text = s.fileText(path, a)
	}
	ls := lineStarts(text)
	lt := lineAt(text, ls, l.Line-1)
	b := l.Col - 1
	return Location{URI: pathToURI(path), Range: Range{
		Start: Position{l.Line - 1, byteToUnits(lt, b, s.utf8)},
		End:   Position{l.Line - 1, byteToUnits(lt, b+n, s.utf8)},
	}}, true
}

func (s *Server) rangeOf(text string, ls []int, from, to compiler.Loc) Range {
	conv := func(l compiler.Loc) Position {
		lt := lineAt(text, ls, l.Line-1)
		return Position{l.Line - 1, byteToUnits(lt, l.Col-1, s.utf8)}
	}
	return Range{conv(from), conv(to)}
}

// stdRoot writes the embedded std sources to a cache directory once, so
// definitions inside the standard library open as real files.
func (s *Server) stdRoot() string {
	s.stdOnce.Do(func() {
		files := std.Source{}.Files()
		h := sha256.New()
		for _, f := range files {
			src, _ := std.Source{}.File(f)
			h.Write([]byte(f + "\x00" + src + "\x00"))
		}
		base := s.opt.StdDir
		if base == "" {
			cd, err := os.UserCacheDir()
			if err != nil {
				cd = os.TempDir()
			}
			base = filepath.Join(cd, "bismuth")
		}
		dir := filepath.Join(base, "std-"+hex.EncodeToString(h.Sum(nil))[:12])
		if _, err := os.Stat(filepath.Join(dir, ".complete")); err == nil {
			s.stdDir = dir
			return
		}
		for _, f := range files {
			src, _ := std.Source{}.File(f)
			p := filepath.Join(dir, filepath.FromSlash(strings.TrimPrefix(f, "std/")))
			if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
				s.logf("std: %v", err)
				return
			}
			if err := os.WriteFile(p, []byte(src), 0o444); err != nil && !os.IsPermission(err) {
				s.logf("std: %v", err)
				return
			}
		}
		os.WriteFile(filepath.Join(dir, ".complete"), nil, 0o644)
		s.stdDir = dir
	})
	return s.stdDir
}

// ---------------- hover ----------------

func (s *Server) hover(raw json.RawMessage) (any, error) {
	d, l, err := s.at(raw)
	if d == nil || err != nil {
		return nil, err
	}
	a := s.analysis(d, false)
	o := a.OccAt(l)
	if o == nil && !a.Checked {
		a = s.analysis(d, true)
		o = a.OccAt(l)
	}
	if o == nil {
		return nil, nil
	}
	ls := lineStarts(d.text)
	rng := s.rangeOf(d.text, ls, o.Loc, compiler.Loc{File: o.File, Line: o.Line, Col: o.Col + o.Len})
	return Hover{Contents: MarkupContent{Kind: "markdown", Value: hoverText(o)}, Range: &rng}, nil
}

func hoverText(o *compiler.Occurrence) string {
	e := o.Ent
	var b strings.Builder
	sig := e.Sig
	if sig == "" {
		sig = e.Name
	}
	b.WriteString("```bismuth\n" + sig + "\n```\n")
	var notes []string
	switch e.Kind {
	case compiler.EField:
		if e.Parent != "" {
			notes = append(notes, "field of `"+e.Parent+"`")
		}
	case compiler.EMethod:
		if e.Parent != "" {
			notes = append(notes, "method of `"+e.Parent+"`")
		}
	case compiler.EVariant:
		if e.Parent != "" {
			notes = append(notes, "variant of `"+e.Parent+"`")
		}
	case compiler.EParam:
		if e.Mutable {
			notes = append(notes, "parameter, passed by `ref`")
		} else {
			notes = append(notes, "parameter")
		}
	case compiler.EVar:
		if e.Mutable {
			notes = append(notes, "local variable (`var`)")
		} else {
			notes = append(notes, "local binding (`let`)")
		}
	case compiler.ECSym:
		if e.Parent != "" {
			notes = append(notes, "from C module `"+e.Parent+"`")
		}
	}
	if o.Type != "" && o.Type != e.Type && (e.Kind == compiler.EVar || e.Kind == compiler.EParam || e.Kind == compiler.EField) {
		notes = append(notes, "type here: `"+o.Type+"`")
	}
	if e.Std && e.Def.File != "" {
		notes = append(notes, "defined in `"+e.Def.File+"`")
	}
	if len(notes) > 0 {
		b.WriteString("\n" + strings.Join(notes, " · ") + "\n")
	}
	if e.Doc != "" {
		b.WriteString("\n---\n\n" + e.Doc + "\n")
	}
	return b.String()
}

// ---------------- navigation ----------------

func (s *Server) occAt(raw json.RawMessage) (*document, *compiler.Analysis, *compiler.Occurrence, error) {
	d, l, err := s.at(raw)
	if d == nil || err != nil {
		return nil, nil, nil, err
	}
	a := s.analysis(d, false)
	o := a.OccAt(l)
	if o == nil && !a.Checked {
		a = s.analysis(d, true)
		o = a.OccAt(l)
	}
	return d, a, o, nil
}

func (s *Server) definition(raw json.RawMessage) (any, error) {
	_, a, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	n := len(o.Ent.Name)
	if o.Ent.Kind == compiler.EModule {
		n = 0
	}
	loc, ok := s.location(o.Ent.Def, n, a)
	if !ok {
		return nil, nil
	}
	return []Location{loc}, nil
}

func (s *Server) typeDefinition(raw json.RawMessage) (any, error) {
	_, a, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	t := o.Type
	if t == "" {
		t = o.Ent.Type
	}
	// strip nullable, result and generic arguments down to the head type
	t = strings.TrimSuffix(t, "?")
	if i := strings.Index(t, " ! "); i >= 0 {
		t = t[:i]
	}
	if i := strings.Index(t, "<"); i >= 0 {
		t = t[:i]
	}
	if i := strings.LastIndex(t, "."); i >= 0 {
		t = t[i+1:]
	}
	for _, e := range a.Ents {
		if e.Kind == compiler.EType && e.Name == t && e.Def.File != "" {
			if loc, ok := s.location(e.Def, len(e.Name), a); ok {
				return []Location{loc}, nil
			}
		}
	}
	return nil, nil
}

func (s *Server) references(raw json.RawMessage) (any, error) {
	var p struct {
		Context struct {
			IncludeDeclaration bool `json:"includeDeclaration"`
		} `json:"context"`
	}
	json.Unmarshal(raw, &p)
	_, a, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	out := []Location{}
	for _, r := range a.References(o.Ent) {
		if r.Def && !p.Context.IncludeDeclaration {
			continue
		}
		if loc, ok := s.location(r.Loc, r.Len, a); ok {
			out = append(out, loc)
		}
	}
	if p.Context.IncludeDeclaration && o.Ent.Def.File != "" && strings.HasPrefix(o.Ent.Def.File, "std/") {
		if loc, ok := s.location(o.Ent.Def, len(o.Ent.Name), a); ok {
			out = append([]Location{loc}, out...)
		}
	}
	return out, nil
}

func (s *Server) documentHighlight(raw json.RawMessage) (any, error) {
	d, a, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	ls := lineStarts(d.text)
	out := []DocumentHighlight{}
	for _, r := range a.References(o.Ent) {
		if r.File != d.path {
			continue
		}
		kind := 2 // read
		if r.Def {
			kind = 3 // write
		}
		out = append(out, DocumentHighlight{Range: s.rangeOf(d.text, ls, r.Loc, compiler.Loc{File: r.File, Line: r.Line, Col: r.Col + r.Len}), Kind: kind})
	}
	return out, nil
}

// ---------------- symbols ----------------

func symbolKind(it compiler.OutlineItem) int {
	switch it.Kind {
	case compiler.EType:
		switch it.TypeKind {
		case "struct":
			return skStruct
		case "enum":
			return skEnum
		case "impl":
			return skNamespace
		}
		return skClass
	case compiler.EField:
		return skField
	case compiler.EVariant:
		return skEnumMember
	case compiler.EConst:
		return skConstant
	case compiler.EMethod:
		return skMethod
	case compiler.EFunc:
		return skFunction
	}
	return skVariable
}

func (s *Server) documentSymbol(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument TextDocumentIdentifier `json:"textDocument"`
	}
	json.Unmarshal(raw, &p)
	d := s.doc(p.TextDocument.URI)
	if d == nil {
		return nil, nil
	}
	items := compiler.ParseOutline(d.path, d.text)
	ls := lineStarts(d.text)
	s.mu.Lock()
	hier := s.hierSyms
	s.mu.Unlock()
	if !hier {
		var out []SymbolInformation
		var flat func(its []compiler.OutlineItem, parent string)
		flat = func(its []compiler.OutlineItem, parent string) {
			for _, it := range its {
				out = append(out, SymbolInformation{Name: it.Name, Kind: symbolKind(it), ContainerName: parent,
					Location: Location{URI: d.uri, Range: s.rangeOf(d.text, ls, it.Start, it.End)}})
				flat(it.Children, it.Name)
			}
		}
		flat(items, "")
		return out, nil
	}
	var conv func(its []compiler.OutlineItem) []DocumentSymbol
	conv = func(its []compiler.OutlineItem) []DocumentSymbol {
		out := []DocumentSymbol{}
		for _, it := range its {
			sel := s.rangeOf(d.text, ls, it.Sel, compiler.Loc{File: it.Sel.File, Line: it.Sel.Line, Col: it.Sel.Col + len(it.Name)})
			if it.TypeKind == "impl" {
				sel = s.rangeOf(d.text, ls, it.Start, compiler.Loc{File: it.Start.File, Line: it.Start.Line, Col: it.Start.Col + 4})
			}
			full := s.rangeOf(d.text, ls, it.Start, it.End)
			ds := DocumentSymbol{Name: it.Name, Detail: it.Detail, Kind: symbolKind(it), Range: full, SelectionRange: sel}
			if len(it.Children) > 0 {
				ds.Children = conv(it.Children)
			}
			out = append(out, ds)
		}
		return out
	}
	return conv(items), nil
}

func (s *Server) workspaceSymbol(raw json.RawMessage) (any, error) {
	var p struct {
		Query string `json:"query"`
	}
	json.Unmarshal(raw, &p)
	q := strings.ToLower(p.Query)
	s.mu.Lock()
	roots := append([]string(nil), s.roots...)
	open := map[string]string{}
	for _, d := range s.docs {
		open[d.path] = d.text
	}
	s.mu.Unlock()
	files := map[string]bool{}
	for path := range open {
		files[path] = true
	}
	const maxFiles = 5000
	for _, root := range roots {
		filepath.WalkDir(root, func(p string, de os.DirEntry, err error) error {
			if err != nil || len(files) >= maxFiles {
				return filepath.SkipDir
			}
			name := de.Name()
			if de.IsDir() {
				if p != root && (strings.HasPrefix(name, ".") || name == "node_modules" || name == "target" || name == "vendor") {
					return filepath.SkipDir
				}
				return nil
			}
			if strings.HasSuffix(name, ".bi") {
				files[p] = true
			}
			return nil
		})
	}
	var paths []string
	for p := range files {
		paths = append(paths, p)
	}
	sort.Strings(paths)
	out := []SymbolInformation{}
	for _, path := range paths {
		text, ok := open[path]
		if !ok {
			b, err := os.ReadFile(path)
			if err != nil {
				continue
			}
			text = string(b)
		}
		ls := lineStarts(text)
		var walk func(its []compiler.OutlineItem, parent string)
		walk = func(its []compiler.OutlineItem, parent string) {
			for _, it := range its {
				if it.TypeKind != "impl" && fuzzy(strings.ToLower(it.Name), q) {
					out = append(out, SymbolInformation{Name: it.Name, Kind: symbolKind(it), ContainerName: parent,
						Location: Location{URI: pathToURI(path), Range: s.rangeOf(text, ls, it.Sel,
							compiler.Loc{File: path, Line: it.Sel.Line, Col: it.Sel.Col + len(it.Name)})}})
				}
				parentName := it.Name
				if it.TypeKind == "impl" {
					parentName = strings.TrimPrefix(it.Name, "impl ")
				}
				walk(it.Children, parentName)
			}
		}
		walk(compiler.ParseOutline(path, text), "")
		if len(out) > 1000 {
			break
		}
	}
	return out, nil
}

// fuzzy reports whether every rune of q appears in s in order.
func fuzzy(s, q string) bool {
	for _, r := range q {
		i := strings.IndexRune(s, r)
		if i < 0 {
			return false
		}
		s = s[i+len(string(r)):]
	}
	return true
}

// ---------------- formatting ----------------

func (s *Server) formatting(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument TextDocumentIdentifier `json:"textDocument"`
		Options      struct {
			TabSize      int  `json:"tabSize"`
			InsertSpaces bool `json:"insertSpaces"`
		} `json:"options"`
	}
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, &respError{Code: codeInvalidParams, Message: err.Error()}
	}
	d := s.doc(p.TextDocument.URI)
	if d == nil {
		return nil, nil
	}
	out, err := format.Format(d.text, format.Options{TabSize: p.Options.TabSize, UseTabs: !p.Options.InsertSpaces && p.Options.TabSize > 0})
	if err != nil {
		return nil, &respError{Code: codeRequestFailed, Message: "bic fmt: " + err.Error()}
	}
	if out == d.text {
		return []TextEdit{}, nil
	}
	return []TextEdit{minimalEdit(d.text, out, s.utf8)}, nil
}

// minimalEdit replaces only the lines that differ between old and new.
func minimalEdit(old, new string, utf8Enc bool) TextEdit {
	ol, nl := strings.SplitAfter(old, "\n"), strings.SplitAfter(new, "\n")
	pre := 0
	for pre < len(ol) && pre < len(nl) && ol[pre] == nl[pre] {
		pre++
	}
	suf := 0
	for suf < len(ol)-pre && suf < len(nl)-pre && ol[len(ol)-1-suf] == nl[len(nl)-1-suf] {
		suf++
	}
	ls := lineStarts(old)
	start := Position{pre, 0}
	endLine := len(ol) - suf
	var end Position
	if endLine >= len(ls) {
		last := len(ls) - 1
		end = Position{last, byteToUnits(lineAt(old, ls, last), len(old)-ls[last], utf8Enc)}
	} else {
		end = Position{endLine, 0}
	}
	return TextEdit{Range: Range{start, end}, NewText: strings.Join(nl[pre:len(nl)-suf], "")}
}

// ---------------- rename ----------------

func renamable(e *compiler.Entity) bool {
	if e.Def.File == "" || strings.HasPrefix(e.Def.File, "std/") || e.Std {
		return false
	}
	switch e.Kind {
	case compiler.EModule, compiler.ECSym, compiler.EBuiltin:
		return false
	}
	return true
}

func (s *Server) prepareRename(raw json.RawMessage) (any, error) {
	d, _, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	if !renamable(o.Ent) {
		return nil, &respError{Code: codeRequestFailed, Message: o.Ent.Name + " cannot be renamed here (it is not declared in this workspace)"}
	}
	ls := lineStarts(d.text)
	rng := s.rangeOf(d.text, ls, o.Loc, compiler.Loc{File: o.File, Line: o.Line, Col: o.Col + o.Len})
	return map[string]any{"range": rng, "placeholder": o.Ent.Name}, nil
}

func (s *Server) rename(raw json.RawMessage) (any, error) {
	var p struct {
		NewName string `json:"newName"`
	}
	json.Unmarshal(raw, &p)
	_, a, o, err := s.occAt(raw)
	if o == nil || err != nil {
		return nil, err
	}
	if !renamable(o.Ent) {
		return nil, &respError{Code: codeRequestFailed, Message: o.Ent.Name + " cannot be renamed"}
	}
	nn := p.NewName
	if nn == "" || !isIdentStartByte(nn[0]) || strings.IndexFunc(nn, func(r rune) bool {
		return !(r == '_' || r >= 0x80 || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9')
	}) >= 0 {
		return nil, &respError{Code: codeInvalidParams, Message: fmt.Sprintf("%q is not an identifier", nn)}
	}
	if keyword(nn) {
		return nil, &respError{Code: codeInvalidParams, Message: nn + " is a keyword"}
	}
	edit := WorkspaceEdit{Changes: map[string][]TextEdit{}}
	for _, r := range a.References(o.Ent) {
		text := s.fileText(r.File, a)
		ls := lineStarts(text)
		rng := s.rangeOf(text, ls, r.Loc, compiler.Loc{File: r.File, Line: r.Line, Col: r.Col + r.Len})
		uri := pathToURI(r.File)
		s.mu.Lock()
		for _, d := range s.docs {
			if d.path == r.File {
				uri = d.uri
			}
		}
		s.mu.Unlock()
		edit.Changes[uri] = append(edit.Changes[uri], TextEdit{Range: rng, NewText: nn})
	}
	return edit, nil
}

// ---------------- inlay hints & semantic tokens ----------------

func (s *Server) inlayHint(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument TextDocumentIdentifier `json:"textDocument"`
		Range        Range                  `json:"range"`
	}
	json.Unmarshal(raw, &p)
	d := s.doc(p.TextDocument.URI)
	if d == nil {
		return nil, nil
	}
	a := s.analysis(d, false)
	ls := lineStarts(d.text)
	out := []InlayHint{}
	for _, h := range a.Hints {
		if h.At.File != d.path || h.At.Line-1 < p.Range.Start.Line || h.At.Line-1 > p.Range.End.Line {
			continue
		}
		lt := lineAt(d.text, ls, h.At.Line-1)
		out = append(out, InlayHint{Position: Position{h.At.Line - 1, byteToUnits(lt, h.At.Col-1, s.utf8)},
			Label: strings.TrimSpace(h.Label), Kind: 1, PaddingRight: true})
	}
	return out, nil
}

var semTypes = []string{"namespace", "type", "struct", "enum", "typeParameter", "parameter", "variable",
	"property", "enumMember", "function", "method"}
var semMods = []string{"declaration", "readonly", "defaultLibrary"}

func semType(e *compiler.Entity) (int, bool) {
	switch e.Kind {
	case compiler.EModule:
		return 0, true
	case compiler.EType:
		switch e.TypeKind {
		case "struct":
			return 2, true
		case "enum":
			return 3, true
		}
		return 1, true
	case compiler.ETypeParam:
		return 4, true
	case compiler.EParam:
		return 5, true
	case compiler.EVar, compiler.EConst:
		return 6, true
	case compiler.EField, compiler.EBuiltin:
		return 7, true
	case compiler.EVariant:
		return 8, true
	case compiler.EFunc:
		return 9, true
	case compiler.EMethod:
		return 10, true
	case compiler.ECSym:
		if e.TypeKind == "func" || strings.HasPrefix(e.Sig, "extern c fn") {
			return 9, true
		}
		if e.TypeKind == "type" {
			return 1, true
		}
		return 6, true
	}
	return 0, false
}

func (s *Server) semanticTokens(raw json.RawMessage) (any, error) {
	var p struct {
		TextDocument TextDocumentIdentifier `json:"textDocument"`
	}
	json.Unmarshal(raw, &p)
	d := s.doc(p.TextDocument.URI)
	if d == nil {
		return nil, nil
	}
	a := s.analysis(d, false)
	ls := lineStarts(d.text)
	data := []int{}
	prevLine, prevChar := 0, 0
	for _, o := range a.OccsIn(d.path) {
		t, ok := semType(o.Ent)
		if !ok {
			continue
		}
		mods := 0
		if o.Def {
			mods |= 1
		}
		if (o.Ent.Kind == compiler.EVar && !o.Ent.Mutable) || o.Ent.Kind == compiler.EConst {
			mods |= 2
		}
		if o.Ent.Std || o.Ent.TypeKind == "prim" {
			mods |= 4
		}
		line := o.Line - 1
		lt := lineAt(d.text, ls, line)
		ch := byteToUnits(lt, o.Col-1, s.utf8)
		n := byteToUnits(lt, o.Col-1+o.Len, s.utf8) - ch
		dl := line - prevLine
		dc := ch
		if dl == 0 {
			dc = ch - prevChar
		}
		data = append(data, dl, dc, n, t, mods)
		prevLine, prevChar = line, ch
	}
	return map[string]any{"data": data}, nil
}
