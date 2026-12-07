// tool_transpile_go: tests for mgo, the Go to Bismuth transpiler (`bic
// go2bi`). The end-to-end tests embed a Go program and the output `go run`
// gave for it: each one transpiles the program, checks the Bismuth with the
// in-process checker, compiles and runs it, and compares the output.

import tests.t;
import tests.toolutil;
import drvlib;
import app;
import minstall.osys;
import std.io.fs;
import std.os.process;
import mgo.goast;
import mgo.gotypes;
import mgo.lexer;
import mgo.parser;
import mgo.runtime;
import mgo.transpile;

fn register(ref t.Suite s) {
    ref s.add("TestGoSmoke");
    ref s.add("TestGoLexer");
    ref s.add("TestGoParser");
    ref s.add("TestGoTypeStrings");
    ref s.add("TestGoNames");
    ref s.add("TestGoRuntimeHelpers");
    ref s.add("TestGoSingleFile");
    ref s.add("TestGoEndToEndAlgorithms");
    ref s.add("TestGoEndToEndInterfaces");
    ref s.add("TestGoEndToEndTypes");
    ref s.add("TestGoEndToEndGoroutines");
    ref s.add("TestGoEndToEndMisc");
    ref s.add("TestGoEndToEndSelect");
    ref s.add("TestGoEndToEndModule");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestGoSmoke" { TestGoSmoke(ref tt); return true; }
    if name == "TestGoLexer" { TestGoLexer(ref tt); return true; }
    if name == "TestGoParser" { TestGoParser(ref tt); return true; }
    if name == "TestGoTypeStrings" { TestGoTypeStrings(ref tt); return true; }
    if name == "TestGoNames" { TestGoNames(ref tt); return true; }
    if name == "TestGoRuntimeHelpers" { TestGoRuntimeHelpers(ref tt); return true; }
    if name == "TestGoSingleFile" { TestGoSingleFile(ref tt); return true; }
    if name == "TestGoEndToEndAlgorithms" { TestGoEndToEndAlgorithms(ref tt); return true; }
    if name == "TestGoEndToEndInterfaces" { TestGoEndToEndInterfaces(ref tt); return true; }
    if name == "TestGoEndToEndTypes" { TestGoEndToEndTypes(ref tt); return true; }
    if name == "TestGoEndToEndGoroutines" { TestGoEndToEndGoroutines(ref tt); return true; }
    if name == "TestGoEndToEndMisc" { TestGoEndToEndMisc(ref tt); return true; }
    if name == "TestGoEndToEndSelect" { TestGoEndToEndSelect(ref tt); return true; }
    if name == "TestGoEndToEndModule" { TestGoEndToEndModule(ref tt); return true; }
    false
}

fn TestGoSmoke(ref t.T tt) {
    let List<str> args = ["--help"];
    if transpile.goMain(args) != 0 { ref tt.errorf("--help failed"); }
}

fn tokText(view lexer.LexResult lx) : str {
    var parts = List<str>();
    for tk in lx.tokens {
        if tk.kind == lexer.TK_EOF { break; }
        ref parts.push(tk.kind == lexer.TK_SEMI ? ";" : tk.text);
    }
    parts.join(" ")
}

// The lexer inserts Go's automatic semicolons and normalizes numbers and
// string escapes.
fn TestGoLexer(ref t.T tt) {
    let lx = lexer.lexGo("x := 1_000 + 0x1F\nreturn\ns := \"a\\tb\" // note\nf := .5\n");
    let got = tokText(lx);
    let want = "x := 1000 + 0x1F ; return ; s := a\tb ; f := 0.5 ;";
    if got != want { ref tt.errorf("tokens: got {got:?}, want {want:?}"); }
    if lx.comments.len() != 1 || lx.comments[0].text.trim() != "note" { ref tt.errorf("comments: {lx.comments.len()}"); }
    let raw = lexer.lexGo("r := `a\\nb`\n");
    if raw.tokens.len() < 3 || raw.tokens[2].text != "a\\nb" { ref tt.errorf("raw string: {tokText(raw)}"); }
    let errs = lexer.lexGo("s := \"open\n");
    if errs.errors.len() == 0 { ref tt.errorf("unterminated string: no error"); }
}

// The parser builds declarations, keeps doc comments and expands iota groups.
fn TestGoParser(ref t.T tt) {
    let src = "package geom

import (
	\"fmt\"
	m \"math\"
)

// Kind of shape.
type Kind int

const (
	A Kind = iota
	B
)

// Vec is a 2-D vector.
type Vec struct\{ X, Y float64 \}

// Len is the length.
func (v Vec) Len() float64 \{ return m.Sqrt(v.X*v.X + v.Y*v.Y) \}

func main() \{
	for i, v := range []Vec\{\{1, 2\}\} \{
		fmt.Println(i, v.Len())
	\}
\}
";
    var tree = goast.Tree {};
    let f = parser.parseFile(src, "geom.go", ref tree);
    if f.errors.len() > 0 { ref tt.errorf("errors: {f.errors.join("; ")}"); }
    if f.pkg != "geom" { ref tt.errorf("package: {f.pkg}"); }
    if f.imports.len() != 2 || tree.nodes[f.imports[1]].aux != "m" { ref tt.errorf("imports: {f.imports.len()}"); }
    var kinds = List<int>();
    for d in f.decls { ref kinds.push(tree.nodes[d].kind); }
    if kinds.len() != 5 || kinds[0] != goast.S_TYPE || kinds[1] != goast.S_CONST || kinds[3] != goast.D_FUNC { ref tt.errorf("decl kinds: {kinds.len()}"); }
    let c = tree.nodes[f.decls[1]];
    if c.kids.len() != 2 || tree.nodes[c.kids[1]].aux != "1" { ref tt.errorf("iota group not expanded"); }
    let method = tree.nodes[f.decls[3]];
    if !method.doc.contains("Len is the length.") { ref tt.errorf("doc comment: {method.doc:?}"); }
    let bad = parser.parseFile("package x\nfunc f( \{\n", "bad.go", ref tree);
    if bad.errors.len() == 0 { ref tt.errorf("syntax error not reported"); }
}

fn TestGoTypeStrings(ref t.T tt) {
    if gotypes.elem("[]main.Point") != "main.Point" { ref tt.errorf("elem slice"); }
    if gotypes.elem("[4]int") != "int" || gotypes.arrayLen("[4]int") != "4" { ref tt.errorf("array"); }
    if gotypes.mapKey("map[string][]int") != "string" || gotypes.mapVal("map[string][]int") != "[]int" { ref tt.errorf("map parts"); }
    let fp = gotypes.funcParams("func(int, map[string]int) (bool, error)");
    let fr = gotypes.funcResults("func(int, map[string]int) (bool, error)");
    if fp.len() != 2 || fp[1] != "map[string]int" || fr.len() != 2 || fr[1] != "error" { ref tt.errorf("func parts"); }
    let ta = gotypes.typeArgs("main.Pair[int, []string]");
    if ta.len() != 2 || ta[1] != "[]string" || gotypes.stripTypeArgs("main.Pair[int, []string]") != "main.Pair" { ref tt.errorf("type args"); }
    if gotypes.qualifier("geom.Vec") != "geom" || gotypes.baseName("geom.Vec") != "Vec" { ref tt.errorf("qualified names"); }
}

fn TestGoNames(ref t.T tt) {
    let List<str> ins = ["Name", "HTTPServer", "ID", "maxSize", "URLPath"];
    let List<str> lower = ["name", "httpServer", "id", "maxSize", "urlPath"];
    for i, s in ins {
        if gotypes.lowerFirst(s) != lower[i] { ref tt.errorf("lowerFirst({s}) = {gotypes.lowerFirst(s)}"); }
    }
    if gotypes.screaming("maxSize") != "MAX_SIZE" || gotypes.screaming("HTTPPort") != "HTTP_PORT" { ref tt.errorf("screaming"); }
    if gotypes.safeName("match") != "matchV" || gotypes.safeName("total") != "total" { ref tt.errorf("safeName"); }
}

// The runtime helpers a program uses come with what they need, once.
fn TestGoRuntimeHelpers(ref t.T tt) {
    let List<str> used = ["goFmtFloat", "goTrim"];
    let code = runtime.codeFor(used);
    for name in ["fn goFmtFloat(", "fn goFmtShortest(", "fn goTrim(", "fn goTrimLeft(", "fn goTrimRight("] {
        if toolutil.count(code, name) != 1 { ref tt.errorf("{name} appears {toolutil.count(code, name)} times"); }
    }
    if code.contains("fn goAtoi(") { ref tt.errorf("an unused helper was included"); }
}

// --file translates one Go file to idiomatic Bismuth.
fn TestGoSingleFile(ref t.T tt) {
    let src = "package main

import (
	\"fmt\"
	\"strconv\"
)

func parse(s string) (int, error) \{
	n, err := strconv.Atoi(s)
	if err != nil \{
		return 0, err
	\}
	return n * 2, nil
\}

func main() \{
	total := 0
	for i := 0; i < 3; i++ \{
		total += i
	\}
	v, _ := parse(\"21\")
	fmt.Printf(\"%5d|%-4s|%v\\n\", total, \"ab\", v)
\}
";
    let res = transpile.transpileSource(src, "main.go", transpile.Options {});
    if res.errors.len() > 0 { ref tt.errorf("errors: {res.errors.join("; ")}"); }
    let code = res.modules[0].source;
    for want in ["fn parse(view str s) : int ! str", "let n = goAtoi(s)?;", "for i in 0..3", "total += i;", "print(\"\{total:>5\}|\{\"ab\":<4\}|\{v\}\");"] {
        if !code.contains(want) { ref tt.errorf("missing {want:?} in:\n{code}"); }
    }
}

// runGoProgram transpiles a Go program (main.go and any packages, with
// go.mod) and checks that the Bismuth it becomes prints want.
fn runGoProgram(ref t.T tt, view List<str> paths, view List<str> srcs, view str want) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let inDir = "{dir}/src";
    let outDir = "{dir}/out";
    for i, p in paths {
        let full = "{inDir}/{p}";
        let slash = full.rfind("/") ?? 0;
        fs.makeDirAll(full.sub(0, slash)).or({});
        toolutil.write(full, srcs[i]);
    }
    var o = transpile.Options { inputDir: inDir, outDir: outDir };
    let rep = transpile.transpileProject(o);
    if rep.err != "" {
        ref tt.errorf("transpile: {rep.err}");
        return;
    }
    for d in rep.remaining {
        if !d.warn { ref tt.errorf("{d.file}:{d.line}:{d.col}: {d.msg}"); }
    }
    if !toolutil.isFile("{outDir}/BiMakeLists.txt") { ref tt.errorf("no BiMakeLists.txt"); }
    if !toolutil.isFile("{outDir}/MIGRATION_REPORT.md") { ref tt.errorf("no MIGRATION_REPORT.md"); }
    var diags = "";
    var m = toolutil.compileFile("{outDir}/main.bi", toolutil.hostOS(), ref diags);
    if diags != "" {
        ref tt.errorf("compile:\n{diags}");
        return;
    }
    let exe = "{dir}/prog";
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), toolutil.hostOS(), osys.hostArch(), false, app.noAppFlags());
    if e != "" {
        ref tt.errorf("link: {e}");
        return;
    }
    let List<str> argv = [exe];
    match process.run(argv, { stdin: .discard }) {
        Ok(r) => {
            if r.stdout != want { ref tt.errorf("output:\n{r.stdout}\nwant:\n{want}\nstderr:\n{r.stderr}"); }
        },
        Err(err) => { ref tt.errorf("run: {err}"); },
    }
}

// TestGoEndToEndAlgorithms: loops, strings, runes, maps, slices, sorting and fmt verbs.
fn TestGoEndToEndAlgorithms(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"fmt\"
	\"sort\"
	\"strings\"
)

// fib returns the n-th Fibonacci number.
func fib(n int) int \{
	if n < 2 \{
		return n
	\}
	a, b := 0, 1
	for i := 0; i < n; i++ \{
		a, b = b, a+b
	\}
	return a
\}

func isPrime(n int) bool \{
	if n < 2 \{
		return false
	\}
	for i := 2; i*i <= n; i++ \{
		if n%i == 0 \{
			return false
		\}
	\}
	return true
\}

func reverse(s string) string \{
	runes := []rune(s)
	for i, j := 0, len(runes)-1; i < j; i, j = i+1, j-1 \{
		runes[i], runes[j] = runes[j], runes[i]
	\}
	return string(runes)
\}

func wordFreq(text string) map[string]int \{
	counts := make(map[string]int)
	for _, w := range strings.Fields(strings.ToLower(text)) \{
		counts[w]++
	\}
	return counts
\}

func bubbleSort(xs []int) \{
	n := len(xs)
	for i := 0; i < n; i++ \{
		for j := 0; j < n-1-i; j++ \{
			if xs[j] > xs[j+1] \{
				xs[j], xs[j+1] = xs[j+1], xs[j]
			\}
		\}
	\}
\}

func sum(nums ...int) int \{
	total := 0
	for _, n := range nums \{
		total += n
	\}
	return total
\}

func main() \{
	for i := 0; i < 10; i++ \{
		fmt.Print(fib(i), \" \")
	\}
	fmt.Println()
	var primes []int
	for n := 0; n < 30; n++ \{
		if isPrime(n) \{
			primes = append(primes, n)
		\}
	\}
	fmt.Println(\"primes:\", primes, len(primes))
	fmt.Println(reverse(\"hello, world\"))
	freq := wordFreq(\"the cat and the hat and the bat\")
	keys := make([]string, 0, len(freq))
	for k := range freq \{
		keys = append(keys, k)
	\}
	sort.Strings(keys)
	for _, k := range keys \{
		fmt.Printf(\"%-4s %d\\n\", k, freq[k])
	\}
	xs := []int\{5, 2, 9, 1, 7\}
	bubbleSort(xs)
	fmt.Println(xs)
	fmt.Println(sum(1, 2, 3), sum(xs...))
	avg := float64(sum(xs...)) / float64(len(xs))
	fmt.Printf(\"avg=%.2f max=%d\\n\", avg, xs[len(xs)-1])
	fmt.Println(strings.Repeat(\"=\", 10), strings.ToUpper(\"done\"), 3.5, 2.0, true)
	s := fmt.Sprintf(\"%5d|%x|%q|%v\", 42, 255, \"q\", []string\{\"a\", \"b\"\})
	fmt.Println(s)
\}
");
    let want = "0 1 1 2 3 5 8 13 21 34 
primes: [2 3 5 7 11 13 17 19 23 29] 10
dlrow ,olleh
and  2
bat  1
cat  1
hat  1
the  3
[1 2 5 7 9]
6 24
avg=4.80 max=9
========== DONE 3.5 2 true
   42|ff|\"q\"|[a b]
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndInterfaces: interfaces as enums, type switches, Stringer, pointer receivers, the err idiom and strconv errors.
fn TestGoEndToEndInterfaces(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"errors\"
	\"fmt\"
	\"math\"
	\"strconv\"
)

type Shape interface \{
	Area() float64
	Name() string
\}

type Circle struct \{
	R float64
\}

type Rect struct \{
	W, H float64
\}

func (c Circle) Area() float64 \{ return math.Pi * c.R * c.R \}
func (c Circle) Name() string  \{ return \"circle\" \}
func (r Rect) Area() float64   \{ return r.W * r.H \}
func (r Rect) Name() string    \{ return \"rect\" \}

type Color int

const (
	Red Color = iota
	Green
	Blue
)

func (c Color) String() string \{
	switch c \{
	case Red:
		return \"red\"
	case Green:
		return \"green\"
	default:
		return \"blue\"
	\}
\}

type Account struct \{
	Owner   string
	Balance int
	History []int
\}

func NewAccount(owner string) *Account \{
	return &Account\{Owner: owner\}
\}

func (a *Account) Deposit(n int) \{
	a.Balance += n
	a.History = append(a.History, n)
\}

var ErrInsufficient = errors.New(\"insufficient funds\")

func (a *Account) Withdraw(n int) error \{
	if n > a.Balance \{
		return ErrInsufficient
	\}
	a.Balance -= n
	a.History = append(a.History, -n)
	return nil
\}

func parsePositive(s string) (int, error) \{
	n, err := strconv.Atoi(s)
	if err != nil \{
		return 0, err
	\}
	if n < 0 \{
		return 0, fmt.Errorf(\"negative value %d\", n)
	\}
	return n, nil
\}

func doubled(s string) (int, error) \{
	n, err := parsePositive(s)
	if err != nil \{
		return 0, err
	\}
	return n * 2, nil
\}

func minMax(xs []int) (int, int) \{
	lo, hi := xs[0], xs[0]
	for _, x := range xs[1:] \{
		if x < lo \{
			lo = x
		\}
		if x > hi \{
			hi = x
		\}
	\}
	return lo, hi
\}

func describe(s Shape) string \{
	switch v := s.(type) \{
	case Circle:
		return fmt.Sprintf(\"circle r=%.1f\", v.R)
	case Rect:
		return fmt.Sprintf(\"rect %.0fx%.0f\", v.W, v.H)
	\}
	return \"unknown\"
\}

func main() \{
	shapes := []Shape\{Circle\{R: 1\}, Rect\{W: 2, H: 3\}, Circle\{R: 2.5\}\}
	total := 0.0
	for _, s := range shapes \{
		fmt.Printf(\"%s: %.3f (%s)\\n\", s.Name(), s.Area(), describe(s))
		total += s.Area()
	\}
	fmt.Printf(\"total %.2f\\n\", total)
	fmt.Println(Green, Blue)
	acct := NewAccount(\"ann\")
	acct.Deposit(100)
	if err := acct.Withdraw(30); err != nil \{
		fmt.Println(\"error:\", err)
	\}
	if err := acct.Withdraw(500); err != nil \{
		fmt.Println(\"error:\", err)
	\}
	fmt.Println(acct.Owner, acct.Balance, acct.History)
	for _, in := range []string\{\"21\", \"-4\", \"x\"\} \{
		v, err := doubled(in)
		if err != nil \{
			fmt.Println(\"bad input:\", err)
			continue
		\}
		fmt.Println(\"doubled:\", v)
	\}
	lo, hi := minMax([]int\{4, 8, -2, 7\})
	fmt.Println(lo, hi)
\}
");
    let want = "circle: 3.142 (circle r=1.0)
rect: 6.000 (rect 2x3)
circle: 19.635 (circle r=2.5)
total 28.78
green blue
error: insufficient funds
ann 70 [100 -30]
doubled: 42
bad input: negative value -4
bad input: strconv.Atoi: parsing \"x\": invalid syntax
-2 8
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndTypes: iota, embedding, generics, nil pointers, closures, variadics, %w errors, %v/%+v structs, labeled loops and defer.
fn TestGoEndToEndTypes(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"errors\"
	\"fmt\"
	\"sort\"
	\"strings\"
)

// Weekday is a day of the week.
type Weekday int

const (
	Sunday Weekday = iota
	Monday
	Tuesday
	_
	Thursday
)

const maxItems = 3

func (d Weekday) String() string \{
	names := []string\{\"Sun\", \"Mon\", \"Tue\", \"Wed\", \"Thu\"\}
	return names[d]
\}

type Animal struct \{
	Name string
	Legs int
\}

func (a Animal) Describe() string \{
	return fmt.Sprintf(\"%s has %d legs\", a.Name, a.Legs)
\}

type Dog struct \{
	Animal
	Breed string
\}

func (d *Dog) Rename(n string) \{
	d.Name = n
\}

type Stack[T any] struct \{
	items []T
\}

func (s *Stack[T]) Push(v T) \{
	s.items = append(s.items, v)
\}

func (s *Stack[T]) Pop() (T, bool) \{
	var zero T
	if len(s.items) == 0 \{
		return zero, false
	\}
	v := s.items[len(s.items)-1]
	s.items = s.items[:len(s.items)-1]
	return v, true
\}

func (s *Stack[T]) Len() int \{ return len(s.items) \}

func Map[T, U any](xs []T, f func(T) U) []U \{
	out := make([]U, 0, len(xs))
	for _, x := range xs \{
		out = append(out, f(x))
	\}
	return out
\}

func Max[T int | float64](a, b T) T \{
	if a > b \{
		return a
	\}
	return b
\}

type Node struct \{
	Val  int
	Next *Node
\}

func push(head *Node, v int) *Node \{
	return &Node\{Val: v, Next: head\}
\}

func listString(head *Node) string \{
	var sb strings.Builder
	for n := head; n != nil; n = n.Next \{
		if sb.Len() > 0 \{
			sb.WriteString(\"->\")
		\}
		sb.WriteString(fmt.Sprint(n.Val))
	\}
	return sb.String()
\}

func sumAll(prefix string, nums ...int) string \{
	total := 0
	for _, n := range nums \{
		total += n
	\}
	return fmt.Sprintf(\"%s%d\", prefix, total)
\}

var ErrNotFound = errors.New(\"not found\")

func find(m map[string]int, k string) (int, error) \{
	v, ok := m[k]
	if !ok \{
		return 0, fmt.Errorf(\"find %q: %w\", k, ErrNotFound)
	\}
	return v, nil
\}

type Point struct \{
	X, Y int
\}

func classify(n int) string \{
	switch \{
	case n < 0:
		return \"negative\"
	case n == 0:
		return \"zero\"
	case n%2 == 0:
		return \"even\"
	default:
		return \"odd\"
	\}
\}

func safeDiv(a, b int) (q int, err error) \{
	if b == 0 \{
		err = errors.New(\"division by zero\")
		return
	\}
	q = a / b
	return
\}

func main() \{
	fmt.Println(Monday, Thursday, maxItems)
	fmt.Printf(\"%v %d\\n\", Tuesday, Tuesday)

	d := Dog\{Animal: Animal\{Name: \"Rex\", Legs: 4\}, Breed: \"lab\"\}
	fmt.Println(d.Describe())
	d.Rename(\"Max\")
	fmt.Println(d.Name, d.Breed)

	s := &Stack[int]\{\}
	for i := 0; i < 4; i++ \{
		s.Push(i * i)
	\}
	v, ok := s.Pop()
	fmt.Println(v, ok, s.Len())

	words := []string\{\"go\", \"bismuth\", \"c\"\}
	lens := Map(words, func(w string) int \{ return len(w) \})
	fmt.Println(lens)
	fmt.Println(Max(3, 7), Max(2.5, 1.5))

	var head *Node
	for i := 1; i <= 3; i++ \{
		head = push(head, i)
	\}
	fmt.Println(listString(head))

	c := 0
	next := func() int \{
		c++
		return c
	\}
	next()
	next()
	fmt.Println(\"counter:\", next(), c)

	fmt.Println(sumAll(\"sum=\", 1, 2, 3), sumAll(\"none=\"))
	nums := []int\{4, 5\}
	fmt.Println(sumAll(\"spread=\", nums...))

	m := map[string]int\{\"a\": 1, \"b\": 2\}
	if _, err := find(m, \"z\"); err != nil \{
		fmt.Println(\"error:\", err, errors.Is(err, ErrNotFound))
	\}
	if x, err := find(m, \"b\"); err == nil \{
		fmt.Println(\"found\", x)
	\}

	p := Point\{1, 2\}
	pp := &Point\{X: 3, Y: 4\}
	fmt.Printf(\"%v %+v %v\\n\", p, p, *pp)

	people := []Point\{\{3, 1\}, \{1, 2\}, \{2, 0\}\}
	sort.Slice(people, func(i, j int) bool \{ return people[i].X < people[j].X \})
	fmt.Println(people)

	for _, n := range []int\{-1, 0, 4, 7\} \{
		fmt.Print(classify(n), \" \")
	\}
	fmt.Println()

	if q, err := safeDiv(7, 2); err == nil \{
		fmt.Println(\"q =\", q)
	\}
	_, err := safeDiv(1, 0)
	fmt.Println(\"err =\", err)

outer:
	for i := 0; i < 3; i++ \{
		for j := 0; j < 3; j++ \{
			if j == 2 \{
				continue outer
			\}
			if i == 2 \{
				break outer
			\}
			fmt.Print(i, j, \";\")
		\}
	\}
	fmt.Println()

	defer fmt.Println(\"deferred 1\")
	defer func() \{
		fmt.Println(\"deferred 2\")
	\}()
	keys := make([]string, 0, len(m))
	for k := range m \{
		keys = append(keys, k)
	\}
	sort.Strings(keys)
	fmt.Println(strings.Join(keys, \",\"), len(keys))
\}
");
    let want = "Mon Thu 3
Tue 2
Rex has 4 legs
Max lab
9 true 3
[2 7 1]
7 2.5
3->2->1
counter: 3 3
sum=6 none=0
spread=9
error: find \"z\": not found true
found 2
\{1 2\} \{X:1 Y:2\} \{3 4\}
[\{1 2\} \{2 0\} \{3 1\}]
negative zero even odd 
q = 3
err = division by zero
0 0;0 1;1 0;1 1;
a,b 2
deferred 2
deferred 1
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndGoroutines: goroutines, channels, range over channels and sync.WaitGroup.
fn TestGoEndToEndGoroutines(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"fmt\"
	\"sync\"
)

func worker(id int, jobs <-chan int, results chan<- int, wg *sync.WaitGroup) \{
	defer wg.Done()
	for j := range jobs \{
		results <- j * j
	\}
\}

func producer(n int, out chan<- int) \{
	for i := 1; i <= n; i++ \{
		out <- i
	\}
	close(out)
\}

func main() \{
	jobs := make(chan int, 100)
	results := make(chan int, 100)
	var wg sync.WaitGroup
	for w := 1; w <= 3; w++ \{
		wg.Add(1)
		go worker(w, jobs, results, &wg)
	\}
	for i := 1; i <= 9; i++ \{
		jobs <- i
	\}
	close(jobs)
	wg.Wait()
	close(results)
	sum := 0
	for r := range results \{
		sum += r
	\}
	fmt.Println(\"sum of squares:\", sum)

	ch := make(chan int)
	go producer(5, ch)
	total := 0
	for v := range ch \{
		total += v
	\}
	fmt.Println(\"total:\", total)
\}
");
    let want = "sum of squares: 285
total: 15
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndMisc: method values, recover through core.panicTrap, a function-local type, select with default, fmt widths and precision.
fn TestGoEndToEndMisc(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"errors\"
	\"fmt\"
	\"strings\"
	\"unicode\"
)

type Op int

const (
	Add Op = iota + 1
	Sub
	Mul
)

func (o Op) Apply(a, b int) int \{
	switch o \{
	case Add:
		return a + b
	case Sub:
		return a - b
	default:
		return a * b
	\}
\}

type Logger interface \{
	Log(msg string) string
\}

type Prefix struct\{ P string \}

func (p Prefix) Log(msg string) string \{ return p.P + msg \}

type Service struct \{
	Name string
	Log  Logger
\}

func mustPositive(n int) int \{
	if n < 0 \{
		panic(fmt.Sprintf(\"negative: %d\", n))
	\}
	return n
\}

func safe(n int) (res int, err error) \{
	defer func() \{
		if r := recover(); r != nil \{
			err = fmt.Errorf(\"recovered: %v\", r)
		\}
	\}()
	res = mustPositive(n) * 10
	return
\}

func grid(n int) [][]int \{
	g := make([][]int, n)
	for i := range g \{
		g[i] = make([]int, n)
		for j := range g[i] \{
			g[i][j] = i * j
		\}
	\}
	return g
\}

func main() \{
	for _, o := range []Op\{Add, Sub, Mul\} \{
		fmt.Print(o.Apply(6, 3), \" \")
	\}
	fmt.Println()

	s := Service\{Name: \"api\", Log: Prefix\{P: \"[api] \"\}\}
	fmt.Println(s.Log.Log(\"started\"))

	if v, err := safe(4); err == nil \{
		fmt.Println(\"safe:\", v)
	\}
	_, err := safe(-2)
	fmt.Println(err)

	fmt.Printf(\"%T %T %T %q %x %X %c %U\\n\", 1, \"s\", 2.5, \"hi\", 255, 255, 'A', 'A')
	fmt.Printf(\"%08.3f|%+d|%-6d|%6.2f%%\\n\", 3.14159, 5, 42, 99.5)

	text := \"Hello, Wörld\"
	upper := 0
	for _, r := range text \{
		if unicode.IsUpper(r) \{
			upper++
		\}
	\}
	fmt.Println(len(text), upper, strings.Count(text, \"l\"), strings.Index(text, \"W\"))
	fmt.Println(strings.Fields(\" a  b c \"), strings.Split(\"x,y,z\", \",\"), strings.TrimSpace(\"  t  \"))
	fmt.Println(strings.HasPrefix(text, \"He\"), strings.Contains(text, \"ö\"), strings.Replace(\"aaa\", \"a\", \"b\", 2))

	for i := range 3 \{
		fmt.Print(i)
	\}
	fmt.Println(\" \", min(3, 1, 2), max(2.5, 1.0))

	var arr [4]int
	arr[2] = 7
	fmt.Println(arr, len(arr))

	g := grid(3)
	fmt.Println(g[2], g)

	src := []int\{1, 2, 3\}
	dst := make([]int, 2)
	n := copy(dst, src)
	all := append(dst, src...)
	fmt.Println(n, dst, all)

	groups := map[string][]string\{\}
	for _, w := range []string\{\"apple\", \"avocado\", \"banana\"\} \{
		k := string(w[0])
		groups[k] = append(groups[k], w)
	\}
	fmt.Println(len(groups[\"a\"]), groups[\"b\"])

	type pair struct\{ a, b int \}
	p1, p2 := Point\{1, 2\}, Point\{1, 2\}
	fmt.Println(p1 == p2, p1 != Point\{2, 1\})
	_ = pair\{\}

	apply := Add.Apply
	fmt.Println(apply(2, 2))

	ch := make(chan int, 1)
	select \{
	case v := <-ch:
		fmt.Println(\"got\", v)
	default:
		fmt.Println(\"empty\")
	\}
	ch <- 5
	select \{
	case v := <-ch:
		fmt.Println(\"got\", v)
	default:
		fmt.Println(\"empty\")
	\}
	fmt.Println(errors.New(\"plain\"))
\}

type Point struct\{ X, Y int \}
");
    let want = "9 3 18 
[api] started
safe: 40
recovered: negative: -2
int string float64 \"hi\" ff FF A U+0041
0003.142|+5|42    | 99.50%
13 2 3 7
[a b c] [x y z] t
true true bba
012  1 2.5
[0 0 7 0] 4
[0 2 4] [[0 0 0] [0 1 2] [0 2 4]]
2 [1 2] [1 2 1 2 3]
2 [banana]
true true
4
empty
got 5
plain
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndSelect: select over channels in a loop, continue and labeled break out of a select, struct{} channels.
fn TestGoEndToEndSelect(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("main.go");
    ref srcs.push("package main

import \"fmt\"

func producer(n int, out chan<- int, done chan<- bool) \{
	for i := 0; i < n; i++ \{
		out <- i
	\}
	done <- true
\}

func main() \{
	nums := make(chan int)
	done := make(chan bool)
	go producer(5, nums, done)
	sum, count := 0, 0
	for running := true; running; \{
		select \{
		case v := <-nums:
			if v == 2 \{
				continue
			\}
			sum += v
			count++
		case <-done:
			running = false
		\}
	\}
	fmt.Println(sum, count)

	results := make(chan string)
	quit := make(chan struct\{\})
	go func() \{
		for _, w := range []string\{\"a\", \"b\", \"c\"\} \{
			results <- w
		\}
		close(quit)
	\}()
	var got []string
loop:
	for \{
		select \{
		case r := <-results:
			got = append(got, r)
		case <-quit:
			break loop
		\}
	\}
	fmt.Println(len(got), got)
\}
");
    let want = "8 4
3 [a b c]
";
    runGoProgram(ref tt, paths, srcs, want);
}

// TestGoEndToEndModule: a go.mod module with three packages, BiMakeLists.txt and the migration report.
fn TestGoEndToEndModule(ref t.T tt) {
    var List<str> paths = List<str>();
    var List<str> srcs = List<str>();
    ref paths.push("go.mod");
    ref srcs.push("module example.com/inventory

go 1.22
");
    ref paths.push("main.go");
    ref srcs.push("package main

import (
	\"errors\"
	\"fmt\"
	\"sync\"

	\"example.com/inventory/report\"
	\"example.com/inventory/store\"
)

type result struct \{
	id    int
	value int
\}

func square(id int, out chan<- result, wg *sync.WaitGroup) \{
	defer wg.Done()
	out <- result\{id: id, value: id * id\}
\}

func main() \{
	s := store.New()
	s.Add(\"bolt\", 10, 0.25)
	s.Add(\"nut\", 5, 0.1)
	s.Add(\"bolt\", 5, 0.25)
	if err := s.Take(\"nut\", 2); err != nil \{
		fmt.Println(\"unexpected:\", err)
	\}
	err := s.Take(\"gear\", 1)
	fmt.Println(err, errors.Is(err, store.ErrMissing))
	if err := s.Take(\"nut\", 9); err != nil \{
		fmt.Println(err)
	\}

	var lines []string
	var values []float64
	for _, it := range s.Items() \{
		lines = append(lines, fmt.Sprintf(\"%-5s %3d %6.2f\", it.Name, it.Qty, it.Value()))
		values = append(values, it.Value())
	\}
	formatters := []report.Formatter\{report.Plain\{\}, report.Boxed\{Width: 16\}\}
	for _, f := range formatters \{
		fmt.Println(f.Format(\"stock\", lines))
	\}
	fmt.Printf(\"total %.2f, %d log entries\\n\", report.Sum(values), len(s.Log()))
	fmt.Println(report.Sum([]int\{1, 2, 3, 4\}))

	results := make(chan result, 8)
	var wg sync.WaitGroup
	for i := 1; i <= 4; i++ \{
		wg.Add(1)
		go square(i, results, &wg)
	\}
	wg.Wait()
	close(results)
	sums := make([]int, 5)
	for r := range results \{
		sums[r.id] = r.value
	\}
	fmt.Println(sums)

	done := make(chan string, 3)
	for _, name := range []string\{\"a\", \"b\", \"c\"\} \{
		go func(n string) \{
			done <- n + \"!\"
		\}(name)
	\}
	got := map[string]bool\{\}
	for i := 0; i < 3; i++ \{
		got[<-done] = true
	\}
	fmt.Println(len(got), got[\"b!\"])
\}
");
    ref paths.push("store/store.go");
    ref srcs.push("// Package store keeps items in memory.
package store

import (
	\"errors\"
	\"fmt\"
	\"sort\"
)

// ErrMissing is returned for unknown item names.
var ErrMissing = errors.New(\"missing item\")

// Item is one stock line.
type Item struct \{
	Name  string
	Qty   int
	Price float64
\}

// Value is what the line is worth.
func (it Item) Value() float64 \{
	return float64(it.Qty) * it.Price
\}

// Store holds items by name.
type Store struct \{
	items map[string]Item
	log   []string
\}

// New makes an empty store.
func New() *Store \{
	return &Store\{items: make(map[string]Item)\}
\}

// Add puts qty more of an item in the store.
func (s *Store) Add(name string, qty int, price float64) \{
	it, ok := s.items[name]
	if !ok \{
		it = Item\{Name: name, Price: price\}
	\}
	it.Qty += qty
	s.items[name] = it
	s.log = append(s.log, fmt.Sprintf(\"add %s %d\", name, qty))
\}

// Take removes qty of an item.
func (s *Store) Take(name string, qty int) error \{
	it, ok := s.items[name]
	if !ok \{
		return fmt.Errorf(\"take %s: %w\", name, ErrMissing)
	\}
	if it.Qty < qty \{
		return fmt.Errorf(\"take %s: only %d left\", name, it.Qty)
	\}
	it.Qty -= qty
	s.items[name] = it
	s.log = append(s.log, fmt.Sprintf(\"take %s %d\", name, qty))
	return nil
\}

// Items lists the items sorted by name.
func (s *Store) Items() []Item \{
	out := make([]Item, 0, len(s.items))
	for _, it := range s.items \{
		out = append(out, it)
	\}
	sort.Slice(out, func(i, j int) bool \{ return out[i].Name < out[j].Name \})
	return out
\}

// Log is what happened, in order.
func (s *Store) Log() []string \{ return s.log \}
");
    ref paths.push("report/report.go");
    ref srcs.push("// Package report formats store contents.
package report

import (
	\"fmt\"
	\"strings\"
)

// Number is what Sum adds.
type Number interface \{
	~int | ~float64
\}

// Sum adds up xs.
func Sum[T Number](xs []T) T \{
	var total T
	for _, x := range xs \{
		total += x
	\}
	return total
\}

// Formatter renders a titled list.
type Formatter interface \{
	Format(title string, lines []string) string
\}

// Plain is one line per entry.
type Plain struct\{\}

func (Plain) Format(title string, lines []string) string \{
	return title + \"\\n\" + strings.Join(lines, \"\\n\")
\}

// Boxed draws a frame.
type Boxed struct \{
	Width int
\}

func (b Boxed) Format(title string, lines []string) string \{
	var sb strings.Builder
	bar := \"+\" + strings.Repeat(\"-\", b.Width) + \"+\"
	sb.WriteString(bar + \"\\n\")
	sb.WriteString(fmt.Sprintf(\"|%-*s|\\n\", b.Width, title))
	for _, l := range lines \{
		sb.WriteString(\"|\" + l + strings.Repeat(\" \", b.Width-len(l)) + \"|\\n\")
	\}
	sb.WriteString(bar)
	return sb.String()
\}
");
    let want = "take gear: missing item true
take nut: only 3 left
stock
bolt   15   3.75
nut     3   0.30
+----------------+
|stock           |
|bolt   15   3.75|
|nut     3   0.30|
+----------------+
total 4.05, 4 log entries
10
[0 1 4 9 16]
3 true
";
    runGoProgram(ref tt, paths, srcs, want);
}
