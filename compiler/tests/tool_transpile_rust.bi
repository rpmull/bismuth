// tool_transpile_rust: tests for mrust, the Rust to Bismuth transpiler
// (`bic rs2bi`, `bic transpile --lang rust`). The end-to-end tests embed a
// Rust program and the output rustc's build of it gave: each one
// transpiles the program, compiles the Bismuth in process, runs it and
// compares the output.

import tests.t;
import tests.toolutil;
import drvlib;
import app;
import minstall.osys;
import std.io.fs;
import std.os.process;
import mrust.rslexer as lexer;
import mrust.rsast as ast;
import mrust.rsparser as parser;
import mrust.transpile;

fn register(ref t.Suite s) {
    ref s.add("TestRustSmoke");
    ref s.add("TestRustLexer");
    ref s.add("TestRustParser");
    ref s.add("TestRustSingleFile");
    ref s.add("TestRustEndToEndAlgorithms");
    ref s.add("TestRustEndToEndShapes");
    ref s.add("TestRustEndToEndEnums");
    ref s.add("TestRustEndToEndErrors");
    ref s.add("TestRustEndToEndCollections");
    ref s.add("TestRustEndToEndThreads");
    ref s.add("TestRustEndToEndTraits");
    ref s.add("TestRustEndToEndGenerics");
    ref s.add("TestRustEndToEndErrorConversion");
    ref s.add("TestRustEndToEndCrate");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestRustSmoke" { TestRustSmoke(ref tt); return true; }
    if name == "TestRustLexer" { TestRustLexer(ref tt); return true; }
    if name == "TestRustParser" { TestRustParser(ref tt); return true; }
    if name == "TestRustSingleFile" { TestRustSingleFile(ref tt); return true; }
    if name == "TestRustEndToEndAlgorithms" { TestRustEndToEndAlgorithms(ref tt); return true; }
    if name == "TestRustEndToEndShapes" { TestRustEndToEndShapes(ref tt); return true; }
    if name == "TestRustEndToEndEnums" { TestRustEndToEndEnums(ref tt); return true; }
    if name == "TestRustEndToEndErrors" { TestRustEndToEndErrors(ref tt); return true; }
    if name == "TestRustEndToEndCollections" { TestRustEndToEndCollections(ref tt); return true; }
    if name == "TestRustEndToEndThreads" { TestRustEndToEndThreads(ref tt); return true; }
    if name == "TestRustEndToEndTraits" { TestRustEndToEndTraits(ref tt); return true; }
    if name == "TestRustEndToEndGenerics" { TestRustEndToEndGenerics(ref tt); return true; }
    if name == "TestRustEndToEndErrorConversion" { TestRustEndToEndErrorConversion(ref tt); return true; }
    if name == "TestRustEndToEndCrate" { TestRustEndToEndCrate(ref tt); return true; }
    false
}

fn TestRustSmoke(ref t.T tt) {
    let List<str> args = ["--help"];
    if transpile.rustMain(args) != 0 { ref tt.errorf("--help failed"); }
}

fn TestRustLexer(ref t.T tt) {
    let src = "/// doc
fn main() \{ let x: u8 = 0xFF_u8; let s = r#\"raw \"q\"\"#; 'a: loop \{ break 'a; \} let c = '\\n'; let f = 1.5e3; \}";
    let lx = lexer.lexRust(src);
    var kinds = List<int>();
    for tk in lx.tokens { ref kinds.push(tk.kind); }
    if lx.tokens.len() < 10 {
        ref tt.errorf("only {lx.tokens.len()} tokens");
        return;
    }
    if lx.tokens[0].text != "fn" || lx.tokens[0].doc == "" { ref tt.errorf("doc comment not kept: {lx.tokens[0].text:?} {lx.tokens[0].doc:?}"); }
    var sawInt = false;
    var sawRaw = false;
    var sawLife = false;
    var sawChar = false;
    var sawFloat = false;
    for tk in lx.tokens {
        if tk.kind == lexer.TK_INT && tk.suffix == "u8" { sawInt = true; }
        if tk.kind == lexer.TK_STR && tk.text == "raw \"q\"" { sawRaw = true; }
        if tk.kind == lexer.TK_LIFETIME { sawLife = true; }
        if tk.kind == lexer.TK_CHAR && tk.text == "\n" { sawChar = true; }
        if tk.kind == lexer.TK_FLOAT { sawFloat = true; }
    }
    if !sawInt { ref tt.errorf("0xFF_u8 not an int with suffix u8"); }
    if !sawRaw { ref tt.errorf("raw string not read"); }
    if !sawLife { ref tt.errorf("label not a lifetime token"); }
    if !sawChar { ref tt.errorf("char escape not read"); }
    if !sawFloat { ref tt.errorf("1.5e3 not a float"); }
    if lx.tokens[lx.tokens.len() - 1].kind != lexer.TK_EOF { ref tt.errorf("no EOF token"); }
}

fn TestRustParser(ref t.T tt) {
    let src = "use std::collections::HashMap;
#[derive(Debug, Clone)]
pub struct P<T> \{ pub x: T, y: i32 \}
enum E \{ A, B(i32), C \{ n: u8 \} \}
trait Tr \{ fn f(&self) -> i32; fn g(&self) -> i32 \{ 1 \} \}
impl<T: Clone> P<T> where T: Copy \{ fn new(x: T) -> Self \{ P \{ x, y: 0 \} \} \}
mod inner \{ pub fn h() \{\} \}
const N: usize = 3;
fn main() \{ let v = vec![1, 2]; match v.len() \{ 0 => \{\}, n if n > 1 => println!(\"\{n\}\"), _ => \{\} \} \}
";
    let pr = parser.parseRust(src, "t.rs");
    var kinds = List<int>();
    for ix in pr.items { ref kinds.push(pr.tree.items[ix].kind); }
    let List<int> want = [ast.IK_USE, ast.IK_STRUCT, ast.IK_ENUM, ast.IK_TRAIT, ast.IK_IMPL, ast.IK_MOD, ast.IK_CONST, ast.IK_FN];
    if kinds != want { ref tt.errorf("item kinds {kinds}, want {want}"); }
    let st = pr.tree.items[pr.items[1]];
    if st.name != "P" || st.fieldNames.len() != 2 || st.generics.len() != 1 || !st.derives.contains("Debug") { ref tt.errorf("struct P parsed wrong: {st.name} {st.fieldNames} {st.derives}"); }
    let en = pr.tree.items[pr.items[2]];
    if en.variants.len() != 3 { ref tt.errorf("enum E has {en.variants.len()} variants"); }
    let tr = pr.tree.items[pr.items[3]];
    if tr.items.len() != 2 { ref tt.errorf("trait Tr has {tr.items.len()} items"); }
    for n in pr.notes { ref tt.errorf("note: {n}"); }
}

// --file translates one Rust file to idiomatic Bismuth.
fn TestRustSingleFile(ref t.T tt) {
    let src = "use std::collections::HashMap;

fn count(words: &[&str]) -> HashMap<String, usize> \{
    let mut m = HashMap::new();
    for w in words \{
        *m.entry(w.to_string()).or_insert(0) += 1;
    \}
    m
\}

fn bump(v: &mut Vec<i32>) \{
    v.push(1);
\}

fn half(n: i32) -> Option<i32> \{
    if n % 2 == 0 \{ Some(n / 2) \} else \{ None \}
\}

fn main() \{
    let m = count(&[\"a\", \"b\", \"a\"]);
    let mut v = Vec::new();
    bump(&mut v);
    println!(\"\{\} \{:?\} \{:>4\}\", m[\"a\"], half(3), v.len());
\}
";
    let sr = transpile.transpileSource(src, "main.rs", transpile.Options {});
    let code = sr.source;
    for want in ["fn count(view List<str> words) : Map<str, int>", "fn bump(ref List<int> v)", "ref v.push(1);", "fn half(int n) : int?", "bump(ref v);", "null"] {
        if !code.contains(want) { ref tt.errorf("missing {want:?} in:\n{code}"); }
    }
}

// runRust transpiles a Rust file and checks that the Bismuth it becomes
// prints want.
fn runRust(ref t.T tt, view str src, view str want) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let sr = transpile.transpileSource(src, "main.rs", transpile.Options {});
    toolutil.write("{dir}/main.bi", sr.source);
    ref runBi(ref tt, "{dir}/main.bi", "{dir}/prog", want);
}

fn runBi(ref t.T tt, view str file, view str exe, view str want) {
    var diags = "";
    var m = toolutil.compileFile(file, toolutil.hostOS(), ref diags);
    if diags != "" {
        var err = "";
        ref tt.errorf("compile:\n{diags}\n{toolutil.read(file, ref err)}");
        return;
    }
    let e = drvlib.writeExe(ref m, exe, drvlib.profileNamed("default"), toolutil.hostOS(), osys.hostArch(), false, app.noAppFlags());
    if e != "" {
        ref tt.errorf("link: {e}");
        return;
    }
    let List<str> argv = [exe];
    match process.run(argv, { stdin: .discard }) {
        Ok(r) => {
            if r.stdout != want { ref tt.errorf("output:\n{r.stdout}\nwant:\n{want}\nstderr:\n{r.stderr}\nstatus: {r.status}"); }
        },
        Err(err) => { ref tt.errorf("run: {err}"); },
    }
}

// TestRustEndToEndAlgorithms: loops, ranges, recursion, slices, binary search, f64 formatting.
fn TestRustEndToEndAlgorithms(ref t.T tt) {
    let src = "// Algorithms: sorting, primes, fibonacci, gcd, binary search.
fn gcd(a: u64, b: u64) -> u64 \{
    if b == 0 \{ a \} else \{ gcd(b, a % b) \}
\}

fn is_prime(n: u32) -> bool \{
    if n < 2 \{
        return false;
    \}
    let mut i = 2;
    while i * i <= n \{
        if n % i == 0 \{
            return false;
        \}
        i += 1;
    \}
    true
\}

fn fib(n: usize) -> Vec<u64> \{
    let mut v = vec![0u64, 1];
    for i in 2..n \{
        let next = v[i - 1] + v[i - 2];
        v.push(next);
    \}
    v.truncate(n);
    v
\}

fn bubble_sort(xs: &mut Vec<i32>) \{
    let n = xs.len();
    for i in 0..n \{
        for j in 0..n - 1 - i \{
            if xs[j] > xs[j + 1] \{
                xs.swap(j, j + 1);
            \}
        \}
    \}
\}

fn binary_search(xs: &[i32], target: i32) -> Option<usize> \{
    let mut lo = 0;
    let mut hi = xs.len();
    while lo < hi \{
        let mid = (lo + hi) / 2;
        if xs[mid] == target \{
            return Some(mid);
        \} else if xs[mid] < target \{
            lo = mid + 1;
        \} else \{
            hi = mid;
        \}
    \}
    None
\}

fn mean(xs: &[f64]) -> f64 \{
    let total: f64 = xs.iter().sum();
    total / xs.len() as f64
\}

fn main() \{
    println!(\"gcd(48, 18) = \{\}\", gcd(48, 18));
    let primes: Vec<u32> = (1..30).filter(|&n| is_prime(n)).collect();
    println!(\"primes: \{:?\}\", primes);
    println!(\"fib: \{:?\}\", fib(10));
    let mut data = vec![5, 3, 9, 1, 7];
    bubble_sort(&mut data);
    println!(\"sorted: \{:?\}\", data);
    match binary_search(&data, 7) \{
        Some(i) => println!(\"found 7 at \{\}\", i),
        None => println!(\"7 not found\"),
    \}
    if let Some(i) = binary_search(&data, 4) \{
        println!(\"found 4 at \{\}\", i);
    \} else \{
        println!(\"4 not found\");
    \}
    let m = mean(&[1.0, 2.5, 4.0]);
    println!(\"mean = \{:.3\}\", m);
    let squares: Vec<i32> = data.iter().map(|x| x * x).collect();
    let total: i32 = squares.iter().sum();
    println!(\"squares \{:?\} total \{\}\", squares, total);
    let evens = data.iter().filter(|x| *x % 2 == 0).count();
    println!(\"evens: \{\}\", evens);
    let mut count = 0;
    for (i, x) in data.iter().enumerate() \{
        if i % 2 == 0 \{
            count += x;
        \}
    \}
    println!(\"even-index sum: \{\}\", count);
    let words = vec![\"apple\", \"banana\", \"cherry\"];
    let joined = words.join(\"-\");
    println!(\"\{\} (\{\} chars)\", joined, joined.len());
    let mut s = String::new();
    for w in &words \{
        s.push_str(&w.to_uppercase());
        s.push(' ');
    \}
    println!(\"[\{\}]\", s.trim());
\}
";
    let want = "gcd(48, 18) = 6
primes: [2, 3, 5, 7, 11, 13, 17, 19, 23, 29]
fib: [0, 1, 1, 2, 3, 5, 8, 13, 21, 34]
sorted: [1, 3, 5, 7, 9]
found 7 at 3
4 not found
mean = 2.500
squares [1, 9, 25, 49, 81] total 165
evens: 0
even-index sum: 15
apple-banana-cherry (19 chars)
[APPLE BANANA CHERRY]
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndShapes: structs, impl blocks, dyn traits in Box, Display.
fn TestRustEndToEndShapes(ref t.T tt) {
    let src = "use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq)]
struct Point \{
    x: f64,
    y: f64,
\}

impl Point \{
    fn new(x: f64, y: f64) -> Self \{
        Point \{ x, y \}
    \}

    fn dist(&self, other: &Point) -> f64 \{
        let dx = self.x - other.x;
        let dy = self.y - other.y;
        (dx * dx + dy * dy).sqrt()
    \}

    fn translate(&mut self, dx: f64, dy: f64) \{
        self.x += dx;
        self.y += dy;
    \}
\}

impl fmt::Display for Point \{
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result \{
        write!(f, \"(\{:.1\}, \{:.1\})\", self.x, self.y)
    \}
\}

trait Shape \{
    fn area(&self) -> f64;
    fn name(&self) -> String;
    fn describe(&self) -> String \{
        format!(\"\{\} with area \{:.2\}\", self.name(), self.area())
    \}
\}

struct Circle \{
    center: Point,
    radius: f64,
\}

struct Rect \{
    w: f64,
    h: f64,
\}

impl Shape for Circle \{
    fn area(&self) -> f64 \{
        std::f64::consts::PI * self.radius * self.radius
    \}
    fn name(&self) -> String \{
        String::from(\"circle\")
    \}
\}

impl Shape for Rect \{
    fn area(&self) -> f64 \{
        self.w * self.h
    \}
    fn name(&self) -> String \{
        \"rect\".to_string()
    \}
    fn describe(&self) -> String \{
        format!(\"\{\}x\{\} rect\", self.w, self.h)
    \}
\}

fn total_area(shapes: &[Box<dyn Shape>]) -> f64 \{
    shapes.iter().map(|s| s.area()).sum()
\}

struct Counter \{
    count: u32,
\}

impl Counter \{
    fn tick(&mut self) -> u32 \{
        self.count += 1;
        self.count
    \}
\}

fn main() \{
    let mut p = Point::new(1.0, 2.0);
    let q = Point \{ x: 4.0, y: 6.0 \};
    println!(\"p = \{\}, q = \{\}\", p, q);
    println!(\"dist = \{\}\", p.dist(&q));
    p.translate(0.5, -1.0);
    println!(\"moved p = \{\} \{:?\}\", p, p);
    println!(\"p == q: \{\}\", p == q);
    let shapes: Vec<Box<dyn Shape>> = vec![
        Box::new(Circle \{ center: Point::new(0.0, 0.0), radius: 1.5 \}),
        Box::new(Rect \{ w: 2.0, h: 3.0 \}),
    ];
    for s in shapes.iter() \{
        println!(\"\{\}\", s.describe());
    \}
    println!(\"total area \{:.3\}\", total_area(&shapes));
    let mut c = Counter \{ count: 0 \};
    c.tick();
    c.tick();
    println!(\"ticks = \{\}\", c.tick());
\}
";
    let want = "p = (1.0, 2.0), q = (4.0, 6.0)
dist = 5
moved p = (1.5, 1.0) Point \{ x: 1.5, y: 1.0 \}
p == q: false
circle with area 7.07
2x3 rect
total area 13.069
ticks = 3
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndEnums: enums with data, Box recursion, match, a tokenizer and parser.
fn TestRustEndToEndEnums(ref t.T tt) {
    let src = "#[derive(Debug, Clone, PartialEq)]
enum Token \{
    Num(f64),
    Op(char),
    LParen,
    RParen,
\}

#[derive(Debug)]
enum Expr \{
    Lit(f64),
    Bin \{ op: char, lhs: Box<Expr>, rhs: Box<Expr> \},
\}

fn tokenize(src: &str) -> Vec<Token> \{
    let mut out = Vec::new();
    let chars: Vec<char> = src.chars().collect();
    let mut i = 0;
    while i < chars.len() \{
        let c = chars[i];
        if c.is_ascii_digit() || c == '.' \{
            let start = i;
            while i < chars.len() && (chars[i].is_ascii_digit() || chars[i] == '.') \{
                i += 1;
            \}
            let text: String = chars[start..i].iter().collect();
            out.push(Token::Num(text.parse().unwrap()));
            continue;
        \}
        match c \{
            '+' | '-' | '*' | '/' => out.push(Token::Op(c)),
            '(' => out.push(Token::LParen),
            ')' => out.push(Token::RParen),
            _ => \{\}
        \}
        i += 1;
    \}
    out
\}

fn prec(op: char) -> u8 \{
    match op \{
        '+' | '-' => 1,
        '*' | '/' => 2,
        _ => 0,
    \}
\}

struct Parser \{
    toks: Vec<Token>,
    pos: usize,
\}

impl Parser \{
    fn peek(&self) -> Option<Token> \{
        self.toks.get(self.pos).cloned()
    \}

    fn primary(&mut self) -> Expr \{
        let t = self.peek();
        self.pos += 1;
        match t \{
            Some(Token::Num(v)) => Expr::Lit(v),
            Some(Token::LParen) => \{
                let e = self.expr(0);
                self.pos += 1;
                e
            \}
            _ => Expr::Lit(0.0),
        \}
    \}

    fn expr(&mut self, min: u8) -> Expr \{
        let mut lhs = self.primary();
        loop \{
            let op = match self.peek() \{
                Some(Token::Op(o)) if prec(o) >= min.max(1) => o,
                _ => break,
            \};
            self.pos += 1;
            let rhs = self.expr(prec(op) + 1);
            lhs = Expr::Bin \{ op, lhs: Box::new(lhs), rhs: Box::new(rhs) \};
        \}
        lhs
    \}
\}

fn eval(e: &Expr) -> f64 \{
    match e \{
        Expr::Lit(v) => *v,
        Expr::Bin \{ op, lhs, rhs \} => \{
            let a = eval(lhs);
            let b = eval(rhs);
            match op \{
                '+' => a + b,
                '-' => a - b,
                '*' => a * b,
                '/' => a / b,
                _ => 0.0,
            \}
        \}
    \}
\}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Dir \{
    North,
    East,
    South,
    West,
\}

impl Dir \{
    fn turn_right(self) -> Dir \{
        match self \{
            Dir::North => Dir::East,
            Dir::East => Dir::South,
            Dir::South => Dir::West,
            Dir::West => Dir::North,
        \}
    \}
\}

fn classify(n: i32) -> &'static str \{
    match n \{
        i32::MIN..=-1 => \"negative\",
        0 => \"zero\",
        1..=9 => \"digit\",
        x if x % 2 == 0 => \"big even\",
        _ => \"big odd\",
    \}
\}

fn main() \{
    let toks = tokenize(\"2 * (3 + 4) - 10 / 4\");
    println!(\"\{\} tokens, first \{:?\}\", toks.len(), toks[0]);
    let mut p = Parser \{ toks, pos: 0 \};
    let e = p.expr(0);
    println!(\"value = \{\}\", eval(&e));
    let mut d = Dir::North;
    for _ in 0..5 \{
        d = d.turn_right();
    \}
    println!(\"dir \{:?\} is east: \{\}\", d, d == Dir::East);
    for n in [-5, 0, 7, 12, 15] \{
        println!(\"\{\} -> \{\}\", n, classify(n));
    \}
    let pair = (3, \"three\");
    let (num, name) = pair;
    println!(\"\{\} = \{\}\", name, num);
    let t = Token::Op('+');
    if let Token::Op(c) = t \{
        println!(\"op \{\}\", c);
    \}
    let is_num = matches!(Token::Num(1.0), Token::Num(_));
    println!(\"is_num \{\}\", is_num);
\}
";
    let want = "11 tokens, first Num(2.0)
value = 11.5
dir East is east: true
-5 -> negative
0 -> zero
7 -> digit
12 -> big even
15 -> big odd
three = 3
op +
is_num true
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndErrors: Result, Option, ?, custom error enums, let-else, iterators over split.
fn TestRustEndToEndErrors(ref t.T tt) {
    let src = "use std::collections::HashMap;
use std::fmt;

#[derive(Debug)]
enum BankError \{
    NoAccount(String),
    Insufficient \{ need: u64, have: u64 \},
    Frozen,
\}

impl fmt::Display for BankError \{
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result \{
        match self \{
            BankError::NoAccount(n) => write!(f, \"no account \{\}\", n),
            BankError::Insufficient \{ need, have \} => write!(f, \"need \{\} have \{\}\", need, have),
            BankError::Frozen => write!(f, \"frozen\"),
        \}
    \}
\}

struct Bank \{
    accounts: HashMap<String, u64>,
    frozen: Vec<String>,
\}

impl Bank \{
    fn new() -> Bank \{
        Bank \{ accounts: HashMap::new(), frozen: Vec::new() \}
    \}

    fn open(&mut self, name: &str, amount: u64) \{
        self.accounts.insert(name.to_string(), amount);
    \}

    fn balance(&self, name: &str) -> Result<u64, BankError> \{
        match self.accounts.get(name) \{
            Some(b) => Ok(*b),
            None => Err(BankError::NoAccount(name.to_string())),
        \}
    \}

    fn withdraw(&mut self, name: &str, amount: u64) -> Result<u64, BankError> \{
        if self.frozen.contains(&name.to_string()) \{
            return Err(BankError::Frozen);
        \}
        let have = self.balance(name)?;
        if have < amount \{
            return Err(BankError::Insufficient \{ need: amount, have \});
        \}
        let left = have - amount;
        self.accounts.insert(name.to_string(), left);
        Ok(left)
    \}

    fn transfer(&mut self, from: &str, to: &str, amount: u64) -> Result<(), BankError> \{
        self.balance(to)?;
        self.withdraw(from, amount)?;
        let cur = self.balance(to)?;
        self.accounts.insert(to.to_string(), cur + amount);
        Ok(())
    \}
\}

fn parse_kv(line: &str) -> Option<(String, i64)> \{
    let mut parts = line.split('=');
    let k = parts.next()?;
    let v = parts.next()?.trim().parse::<i64>().ok()?;
    Some((k.trim().to_string(), v))
\}

fn sum_numbers(text: &str) -> Result<i64, String> \{
    let mut total = 0;
    for w in text.split_whitespace() \{
        let n: i64 = w.parse().map_err(|_| format!(\"bad number: \{\}\", w))?;
        total += n;
    \}
    Ok(total)
\}

fn main() \{
    let mut bank = Bank::new();
    bank.open(\"ann\", 100);
    bank.open(\"bob\", 20);
    match bank.withdraw(\"ann\", 30) \{
        Ok(left) => println!(\"ann has \{\} left\", left),
        Err(e) => println!(\"error: \{\}\", e),
    \}
    match bank.withdraw(\"bob\", 50) \{
        Ok(left) => println!(\"bob has \{\} left\", left),
        Err(e) => println!(\"error: \{\}\", e),
    \}
    if let Err(e) = bank.transfer(\"ann\", \"cat\", 5) \{
        println!(\"transfer failed: \{\}\", e);
    \}
    bank.transfer(\"ann\", \"bob\", 25).unwrap();
    println!(\"bob now \{\}\", bank.balance(\"bob\").unwrap());
    bank.frozen.push(\"bob\".to_string());
    println!(\"frozen: \{\}\", bank.withdraw(\"bob\", 1).is_err());
    for line in [\"a = 5\", \"b=x\", \"c = -12\", \"bad\"] \{
        match parse_kv(line) \{
            Some((k, v)) => println!(\"\{\} -> \{\}\", k, v),
            None => println!(\"skip \{:?\}\", line),
        \}
    \}
    println!(\"\{:?\}\", sum_numbers(\"1 2 3 4\"));
    println!(\"\{:?\}\", sum_numbers(\"1 two 3\"));
    let total = sum_numbers(\"10 20\").unwrap_or(0) + sum_numbers(\"x\").unwrap_or(-1);
    println!(\"total \{\}\", total);
\}
";
    let want = "ann has 70 left
error: need 50 have 20
transfer failed: no account cat
bob now 45
frozen: true
a -> 5
skip \"b=x\"
c -> -12
skip \"bad\"
Ok(10)
Err(\"bad number: two\")
total 29
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndCollections: HashMap, BTreeMap, HashSet, VecDeque, sort_by, iterator adapters.
fn TestRustEndToEndCollections(ref t.T tt) {
    let src = "use std::collections::\{BTreeMap, HashMap, HashSet, VecDeque\};

#[derive(Debug, Clone)]
struct Student \{
    name: String,
    grade: u32,
    scores: Vec<f64>,
\}

impl Student \{
    fn average(&self) -> f64 \{
        if self.scores.is_empty() \{
            return 0.0;
        \}
        self.scores.iter().sum::<f64>() / self.scores.len() as f64
    \}
\}

fn word_freq(text: &str) -> BTreeMap<String, usize> \{
    let mut freq = BTreeMap::new();
    for w in text.split_whitespace() \{
        let w = w.to_lowercase();
        *freq.entry(w).or_insert(0) += 1;
    \}
    freq
\}

fn bfs(adj: &HashMap<u32, Vec<u32>>, start: u32) -> Vec<u32> \{
    let mut seen = HashSet::new();
    let mut order = Vec::new();
    let mut q = VecDeque::new();
    q.push_back(start);
    seen.insert(start);
    while let Some(n) = q.pop_front() \{
        order.push(n);
        if let Some(ns) = adj.get(&n) \{
            for &m in ns \{
                if seen.insert(m) \{
                    q.push_back(m);
                \}
            \}
        \}
    \}
    order
\}

fn main() \{
    let students = vec![
        Student \{ name: \"Ann\".to_string(), grade: 3, scores: vec![90.0, 85.5, 77.0] \},
        Student \{ name: \"Bob\".to_string(), grade: 2, scores: vec![60.0, 70.0] \},
        Student \{ name: \"Cy\".to_string(), grade: 3, scores: vec![] \},
    ];
    for s in &students \{
        println!(\"\{:<5\} grade \{\} avg \{:.2\}\", s.name, s.grade, s.average());
    \}
    let best = students.iter().max_by(|a, b| a.average().partial_cmp(&b.average()).unwrap()).unwrap();
    println!(\"best: \{\}\", best.name);
    let third: Vec<&Student> = students.iter().filter(|s| s.grade == 3).collect();
    println!(\"grade 3 count: \{\}\", third.len());
    let names: Vec<String> = students.iter().map(|s| s.name.clone()).collect();
    println!(\"names: \{\}\", names.join(\", \"));
    let any_failing = students.iter().any(|s| s.average() < 65.0);
    let all_named = students.iter().all(|s| !s.name.is_empty());
    println!(\"failing \{\} named \{\}\", any_failing, all_named);

    let freq = word_freq(\"the cat and The dog and THE bird\");
    for (w, n) in &freq \{
        println!(\"\{\}: \{\}\", w, n);
    \}

    let mut adj: HashMap<u32, Vec<u32>> = HashMap::new();
    adj.insert(1, vec![2, 3]);
    adj.insert(2, vec![4]);
    adj.insert(3, vec![4, 5]);
    adj.insert(4, vec![6]);
    println!(\"bfs: \{:?\}\", bfs(&adj, 1));

    let mut sorted = vec![(3, \"c\"), (1, \"a\"), (2, \"b\")];
    sorted.sort_by(|a, b| a.0.cmp(&b.0));
    println!(\"\{:?\}\", sorted);
    let mut nums = vec![5, 2, 8, 1, 9, 3];
    nums.sort();
    nums.reverse();
    let top: Vec<i32> = nums.iter().take(3).cloned().collect();
    println!(\"top3 \{:?\}\", top);
    let total: i32 = nums.iter().fold(0, |acc, x| acc + x);
    let maxv = nums.iter().max().unwrap();
    let minv = *nums.iter().min().unwrap();
    println!(\"total \{\} max \{\} min \{\}\", total, maxv, minv);
    let pos = nums.iter().position(|&x| x == 8);
    println!(\"pos of 8: \{:?\}\", pos);
    nums.retain(|&x| x % 2 == 1);
    println!(\"odd \{:?\} contains 9: \{\}\", nums, nums.contains(&9));
    let mut stack = vec![1, 2, 3];
    while let Some(top) = stack.pop() \{
        print!(\"\{\} \", top);
    \}
    println!();
    let mut uniq = HashSet::new();
    for c in \"mississippi\".chars() \{
        uniq.insert(c);
    \}
    println!(\"unique letters: \{\}\", uniq.len());
\}
";
    let want = "Ann   grade 3 avg 84.17
Bob   grade 2 avg 65.00
Cy    grade 3 avg 0.00
best: Ann
grade 3 count: 2
names: Ann, Bob, Cy
failing true named true
and: 2
bird: 1
cat: 1
dog: 1
the: 3
bfs: [1, 2, 3, 4, 5, 6]
[(1, \"a\"), (2, \"b\"), (3, \"c\")]
top3 [9, 8, 5]
total 28 max 9 min 1
pos of 8: Some(1)
odd [9, 5, 3, 1] contains 9: true
3 2 1 
unique letters: 4
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndThreads: thread::spawn, Arc<Mutex>, atomics, mpsc channels, join.
fn TestRustEndToEndThreads(ref t.T tt) {
    let src = "use std::sync::mpsc;
use std::sync::\{Arc, Mutex\};
use std::thread;

fn work(id: u64) -> u64 \{
    (1..=id * 1000).sum()
\}

fn main() \{
    let counter = Arc::new(Mutex::new(0));
    let mut handles = vec![];
    for i in 0..4 \{
        let c = Arc::clone(&counter);
        handles.push(thread::spawn(move || \{
            let mut n = c.lock().unwrap();
            *n += i * 10;
        \}));
    \}
    for h in handles \{
        h.join().unwrap();
    \}
    println!(\"counter = \{\}\", *counter.lock().unwrap());

    let (tx, rx) = mpsc::channel();
    for id in 1..=3 \{
        let tx = tx.clone();
        thread::spawn(move || \{
            tx.send(work(id)).unwrap();
        \});
    \}
    drop(tx);
    let mut results: Vec<u64> = rx.iter().collect();
    results.sort();
    println!(\"results = \{:?\}\", results);

    let h = thread::spawn(|| work(2));
    println!(\"joined = \{\}\", h.join().unwrap());
\}
";
    let want = "counter = 60
results = [500500, 2001000, 4501500]
joined = 2001000
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndTraits: operator traits, default trait methods, Iterator impls, labeled loops, while let.
fn TestRustEndToEndTraits(ref t.T tt) {
    let src = "use std::collections::HashMap;
use std::fmt;
use std::ops::\{Add, Mul\};

#[derive(Debug, Clone, Copy, PartialEq)]
struct V2 \{
    x: f64,
    y: f64,
\}

impl Add for V2 \{
    type Output = V2;
    fn add(self, o: V2) -> V2 \{
        V2 \{ x: self.x + o.x, y: self.y + o.y \}
    \}
\}

impl Mul<f64> for V2 \{
    type Output = V2;
    fn mul(self, k: f64) -> V2 \{
        V2 \{ x: self.x * k, y: self.y * k \}
    \}
\}

impl fmt::Display for V2 \{
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result \{
        write!(f, \"(\{:.1\}, \{:.1\})\", self.x, self.y)
    \}
\}

trait Animal \{
    fn name(&self) -> String;
    fn sound(&self) -> String;
    fn speak(&self) -> String \{
        format!(\"\{\} says \{\}\", self.name(), self.sound())
    \}
\}

struct Dog;
struct Cat \{
    lives: u8,
\}

impl Animal for Dog \{
    fn name(&self) -> String \{
        \"Dog\".to_string()
    \}
    fn sound(&self) -> String \{
        \"woof\".into()
    \}
\}

impl Animal for Cat \{
    fn name(&self) -> String \{
        format!(\"Cat(\{\})\", self.lives)
    \}
    fn sound(&self) -> String \{
        String::from(\"meow\")
    \}
    fn speak(&self) -> String \{
        format!(\"\{\} purrs\", self.name())
    \}
\}

fn loudest<T: Animal>(a: &T) -> String \{
    a.speak().to_uppercase()
\}

fn total_len(words: &[&str]) -> usize \{
    words.iter().map(|w| w.len()).sum()
\}

struct Counter \{
    n: u32,
\}

impl Iterator for Counter \{
    type Item = u32;
    fn next(&mut self) -> Option<u32> \{
        if self.n < 5 \{
            self.n += 1;
            Some(self.n)
        \} else \{
            None
        \}
    \}
\}

fn word_freq(text: &str) -> Vec<(String, usize)> \{
    let mut m: HashMap<String, usize> = HashMap::new();
    for w in text.split_whitespace() \{
        let w = w.trim_matches(|c: char| !c.is_alphanumeric()).to_lowercase();
        if w.is_empty() \{
            continue;
        \}
        *m.entry(w).or_insert(0) += 1;
    \}
    let mut v: Vec<(String, usize)> = m.into_iter().collect();
    v.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    v
\}

fn main() \{
    let a = V2 \{ x: 1.0, y: 2.0 \};
    let b = V2 \{ x: 0.5, y: -1.0 \};
    println!(\"\{\} \{\} \{:?\}\", a + b, a * 3.0, a == b);
    let zoo: Vec<Box<dyn Animal>> = vec![Box::new(Dog), Box::new(Cat \{ lives: 9 \})];
    for z in &zoo \{
        println!(\"\{\}\", z.speak());
    \}
    println!(\"\{\}\", loudest(&Dog));
    println!(\"\{\}\", total_len(&[\"ab\", \"cde\", \"f\"]));
    let c = Counter \{ n: 0 \};
    let mut sum = 0;
    for v in c \{
        sum += v;
    \}
    println!(\"sum \{\}\", sum);
    for (w, n) in word_freq(\"the cat and the hat. The end!\").iter().take(3) \{
        println!(\"\{w\}: \{n\}\");
    \}
    let mut grid = vec![vec![0i32; 4]; 3];
    for r in 0..3 \{
        for c in 0..4 \{
            grid[r][c] = (r * 4 + c) as i32;
        \}
    \}
    let diag: Vec<i32> = (0..3).map(|i| grid[i][i]).collect();
    println!(\"\{:?\} \{\}\", diag, grid[2][3]);
    let mut count = 0;
    'outer: for i in 0..10 \{
        for j in 0..10 \{
            if i * j > 20 \{
                break 'outer;
            \}
            if j > i \{
                continue 'outer;
            \}
            count += 1;
        \}
    \}
    println!(\"count \{\}\", count);
    let mut stack = vec![1, 2, 3];
    while let Some(top) = stack.pop() \{
        print!(\"\{\} \", top);
    \}
    println!();
    let x = 7;
    let kind = match x \{
        n if n < 0 => \"neg\",
        0 => \"zero\",
        1..=5 => \"small\",
        _ => \"big\",
    \};
    println!(\"\{kind\} \{\}\", matches!(x, 6 | 7 | 8));
    let s = \"Hello, World\";
    let rev: String = s.chars().rev().collect();
    println!(\"\{\} \{\} \{\}\", rev, s.to_lowercase(), &s[0..5]);
    let opt: Option<i32> = Some(4);
    println!(\"\{:?\} \{:?\} \{\}\", opt.map(|v| v * 2), opt.and_then(|v| if v > 5 \{ Some(v) \} else \{ None \}), opt.unwrap_or(0));
\}
";
    let want = "(1.5, 1.0) (3.0, 6.0) false
Dog says woof
Cat(9) purrs
DOG SAYS WOOF
6
sum 15
the: 3
and: 1
cat: 1
[0, 5, 10] 11
count 20
3 2 1 
big true
dlroW ,olleH hello, world Hello
Some(8) None 4
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndGenerics: generic structs, Fn bounds, Box trees, closures, sets, checked arithmetic, format specs.
fn TestRustEndToEndGenerics(ref t.T tt) {
    let src = "use std::collections::\{HashSet, VecDeque, BTreeMap\};

const LIMIT: usize = 3;
static GREETING: &str = \"hi\";

#[derive(Debug, Clone, Default)]
struct Config \{
    name: String,
    level: u8,
    verbose: bool,
\}

#[derive(Debug)]
struct Stack<T> \{
    items: Vec<T>,
\}

impl<T: Clone + std::fmt::Debug> Stack<T> \{
    fn new() -> Self \{
        Stack \{ items: Vec::new() \}
    \}
    fn push(&mut self, x: T) \{
        self.items.push(x);
    \}
    fn pop(&mut self) -> Option<T> \{
        self.items.pop()
    \}
    fn peek(&self) -> Option<&T> \{
        self.items.last()
    \}
    fn len(&self) -> usize \{
        self.items.len()
    \}
    fn is_empty(&self) -> bool \{
        self.items.is_empty()
    \}
\}

fn largest<T: PartialOrd + Copy>(xs: &[T]) -> T \{
    let mut m = xs[0];
    for &x in xs \{
        if x > m \{
            m = x;
        \}
    \}
    m
\}

#[derive(Debug)]
enum Tree \{
    Leaf,
    Node(Box<Tree>, i32, Box<Tree>),
\}

impl Tree \{
    fn insert(self, v: i32) -> Tree \{
        match self \{
            Tree::Leaf => Tree::Node(Box::new(Tree::Leaf), v, Box::new(Tree::Leaf)),
            Tree::Node(l, x, r) => \{
                if v < x \{
                    Tree::Node(Box::new(l.insert(v)), x, r)
                \} else \{
                    Tree::Node(l, x, Box::new(r.insert(v)))
                \}
            \}
        \}
    \}
    fn inorder(&self, out: &mut Vec<i32>) \{
        if let Tree::Node(l, x, r) = self \{
            l.inorder(out);
            out.push(*x);
            r.inorder(out);
        \}
    \}
    fn depth(&self) -> usize \{
        match self \{
            Tree::Leaf => 0,
            Tree::Node(l, _, r) => 1 + l.depth().max(r.depth()),
        \}
    \}
\}

fn apply_twice<F: Fn(i32) -> i32>(f: F, x: i32) -> i32 \{
    f(f(x))
\}

fn bfs(start: usize, edges: &[(usize, usize)], n: usize) -> Vec<usize> \{
    let mut seen = vec![false; n];
    let mut q = VecDeque::new();
    let mut order = Vec::new();
    q.push_back(start);
    seen[start] = true;
    while let Some(u) = q.pop_front() \{
        order.push(u);
        for &(a, b) in edges \{
            if a == u && !seen[b] \{
                seen[b] = true;
                q.push_back(b);
            \}
        \}
    \}
    order
\}

fn main() \{
    let c = Config \{ name: \"x\".to_string(), ..Default::default() \};
    println!(\"\{:?\} \{\} \{\}\", c, LIMIT, GREETING);
    let mut s: Stack<i32> = Stack::new();
    for i in 0..5 \{
        s.push(i * i);
    \}
    println!(\"\{:?\} \{:?\} \{\} \{\}\", s.pop(), s.peek(), s.len(), s.is_empty());
    println!(\"\{\} \{\} \{\}\", largest(&[3, 8, 1]), largest(&[1.5, 0.2]), largest(&['x', 'b']));
    let mut t = Tree::Leaf;
    for v in [5, 2, 8, 1, 9, 3] \{
        t = t.insert(v);
    \}
    let mut out = Vec::new();
    t.inorder(&mut out);
    println!(\"\{:?\} depth \{\}\", out, t.depth());
    let add5 = |x: i32| x + 5;
    println!(\"\{\} \{\}\", add5(1), apply_twice(|x| x * 3, 2));
    let mut counter = 0;
    let mut bump = || counter += 2;
    bump();
    bump();
    println!(\"counter \{\}\", counter);
    println!(\"\{:?\}\", bfs(0, &[(0, 1), (0, 2), (1, 3), (2, 3), (3, 4)], 5));
    let a: HashSet<i32> = [1, 2, 3, 4].into_iter().collect();
    let b: HashSet<i32> = [3, 4, 5].into_iter().collect();
    let mut inter: Vec<i32> = a.intersection(&b).cloned().collect();
    inter.sort();
    println!(\"\{:?\} \{\}\", inter, a.contains(&2));
    let mut bt = BTreeMap::new();
    for w in [\"pear\", \"apple\", \"fig\", \"apple\"] \{
        *bt.entry(w).or_insert(0) += 1;
    \}
    for (k, v) in &bt \{
        print!(\"\{\}=\{\} \", k, v);
    \}
    println!();
    let mut v = vec![5, 1, 4, 1, 5, 9, 2, 6];
    v.sort_unstable();
    v.dedup();
    v.retain(|&x| x != 4);
    println!(\"\{:?\} \{:?\} \{:?\}\", v, v.binary_search(&5).is_ok(), v.iter().rev().take(2).collect::<Vec<_>>());
    let w: Vec<i32> = v.windows(2).map(|p| p[1] - p[0]).collect();
    println!(\"\{:?\} \{:?\}\", w, v.chunks(2).map(|c| c.iter().sum::<i32>()).collect::<Vec<_>>());
    println!(\"[\{:>6\}] [\{:<6\}] [\{:^6\}] [\{:06.2\}] [\{:+\}] [\{:x\}] [\{:#b\}]\", \"ab\", \"cd\", \"ef\", 3.14159, 5, 255, 5);
    let ch = b'a' + 2;
    println!(\"\{\} \{\} \{\}\", ch as char, ('a' as u8 + 1) as char, 'Z'.to_ascii_lowercase());
    let big: i64 = i64::MAX;
    println!(\"\{:?\} \{\} \{\} \{\}\", 200u8.checked_add(100), 250u8.wrapping_add(10), 2i32.pow(10), (-7i32).abs());
    println!(\"\{\} \{\}\", big, i32::MIN);
    let x = 5;
    let x = x * 2;
    let x = format!(\"\{\}!\", x);
    println!(\"\{\}\", x);
\}
";
    let want = "Config \{ name: \"x\", level: 0, verbose: false \} 3 hi
Some(16) Some(9) 4 false
8 1.5 x
[1, 2, 3, 5, 8, 9] depth 3
6 18
counter 4
[0, 1, 2, 3, 4]
[3, 4] true
apple=2 fig=1 pear=1 
[1, 2, 5, 6, 9] true [9, 6]
[1, 3, 1, 3] [3, 11, 9]
[    ab] [cd    ] [  ef  ] [003.14] [+5] [ff] [0b101]
c b z
None 4 1024 7
9223372036854775807 -2147483648
10!
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndErrorConversion: From conversions with ?, FromStr, derive(Ord), tuple patterns, adapters, $ widths.
fn TestRustEndToEndErrorConversion(ref t.T tt) {
    // (Version's fields are u64: sorting a List of an 8-byte struct of two
    // u32 crashes when compiled through toolutil.compileFile; with bic it does not.)
    let src = "use std::collections::HashMap;
use std::fmt;
use std::num::ParseIntError;
use std::str::FromStr;

#[derive(Debug)]
enum AppError \{
    Parse(ParseIntError),
    Negative(i64),
    Missing(String),
\}

impl fmt::Display for AppError \{
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result \{
        match self \{
            AppError::Parse(e) => write!(f, \"parse error: \{\}\", e),
            AppError::Negative(n) => write!(f, \"negative: \{\}\", n),
            AppError::Missing(k) => write!(f, \"missing key \{\}\", k),
        \}
    \}
\}

impl From<ParseIntError> for AppError \{
    fn from(e: ParseIntError) -> Self \{
        AppError::Parse(e)
    \}
\}

fn parse_pos(s: &str) -> Result<i64, AppError> \{
    let n: i64 = s.trim().parse()?;
    if n < 0 \{
        return Err(AppError::Negative(n));
    \}
    Ok(n)
\}

fn lookup(m: &HashMap<String, String>, k: &str) -> Result<i64, AppError> \{
    let v = m.get(k).ok_or_else(|| AppError::Missing(k.to_string()))?;
    parse_pos(v)
\}

#[derive(Debug, PartialEq, Eq, PartialOrd, Ord, Clone)]
struct Version \{
    major: u64,
    minor: u64,
\}

impl FromStr for Version \{
    type Err = String;
    fn from_str(s: &str) -> Result<Self, Self::Err> \{
        let (a, b) = s.split_once('.').ok_or(\"no dot\")?;
        let major = a.parse::<u64>().map_err(|e| e.to_string())?;
        let minor = b.parse::<u64>().map_err(|e| e.to_string())?;
        Ok(Version \{ major, minor \})
    \}
\}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
enum Suit \{
    Clubs,
    Hearts,
\}

fn classify(p: (i32, i32)) -> &'static str \{
    match p \{
        (0, 0) => \"origin\",
        (0, _) | (_, 0) => \"axis\",
        (x, y) if x == y => \"diagonal\",
        _ => \"plane\",
    \}
\}

fn main() \{
    let mut m = HashMap::new();
    m.insert(\"a\".to_string(), \"42\".to_string());
    m.insert(\"b\".to_string(), \"-3\".to_string());
    m.insert(\"c\".to_string(), \"x1\".to_string());
    for k in [\"a\", \"b\", \"c\", \"d\"] \{
        match lookup(&m, k) \{
            Ok(v) => println!(\"\{k\} -> \{v\}\"),
            Err(e) => println!(\"\{k\} !! \{e\}\"),
        \}
    \}
    let mut vs: Vec<Version> = [\"1.2\", \"0.9\", \"1.10\", \"bad\"].iter().filter_map(|s| s.parse().ok()).collect();
    vs.sort();
    println!(\"\{:?\} \{\}\", vs, vs[0] < vs[1]);
    println!(\"\{:?\}\", \"3\".parse::<Version>());
    let mut suits = vec![Suit::Hearts, Suit::Clubs];
    suits.sort();
    println!(\"\{:?\} \{\}\", suits, Suit::Clubs < Suit::Hearts);
    for p in [(0, 0), (0, 5), (3, 3), (1, 2)] \{
        print!(\"\{\} \", classify(p));
    \}
    println!();
    let words = vec![\"apple\", \"bob\", \"kayak\", \"zed\"];
    let pals: Vec<&str> = words.iter().filter(|w| w.chars().rev().collect::<String>() == **w).cloned().collect();
    println!(\"\{:?\}\", pals);
    let pairs: Vec<(usize, char)> = \"héllo\".char_indices().filter(|(_, c)| *c != 'l').collect();
    println!(\"\{:?\}\", pairs);
    let z: Vec<(i32, &str)> = vec![1, 2, 3].into_iter().zip([\"a\", \"b\", \"c\"]).collect();
    println!(\"\{:?\}\", z);
    let fm: Vec<i32> = vec![vec![1, 2], vec![3], vec![]].into_iter().flatten().collect();
    let evens: Vec<i32> = (1..20).step_by(3).skip(1).take_while(|&x| x < 15).collect();
    println!(\"\{:?\} \{:?\}\", fm, evens);
    let chained: Vec<i32> = (1..3).chain(7..9).map(|x| x * x).collect();
    println!(\"\{:?\}\", chained);
    let mut people = vec![(\"zoe\", 31), (\"al\", 25), (\"bo\", 31)];
    people.sort_by_key(|&(_, age)| std::cmp::Reverse(age));
    println!(\"\{:?\}\", people);
    let width = 8;
    println!(\"[\{:>width$\}] [\{:<w2$\}] [\{:>1$\}]\", \"r\", 4, \"l\", w2 = 3);
    println!(\"\{\} \{\} \{\} \{\} \{\}\", -7 / 2, -7 % 2, 7 >> 1, 5 & 3, 5 ^ 3);
    println!(\"\{\} \{\} \{\}\", 3.99_f64 as i32, -1i32 as u8, (2.5f64).round());
    let nested: Vec<Vec<i32>> = vec![vec![1], vec![2, 3]];
    let name: Option<String> = Some(\"x\".to_string());
    println!(\"\{:?\} \{:?\} \{:?\}\", nested, name, (1, \"two\", 3.0));
    if let Some(v) = m.get(\"a\") \{
        println!(\"got \{\}\", v);
    \}
    println!(\"\{\} \{:?\}\", m.contains_key(\"b\"), m.remove(\"zz\"));
    if let Some(rest) = \"key=value\".strip_prefix(\"key=\") \{
        println!(\"\{\}\", rest);
    \}
\}
";
    let want = "a -> 42
b !! negative: -3
c !! parse error: invalid digit found in string
d !! missing key d
[Version \{ major: 0, minor: 9 \}, Version \{ major: 1, minor: 2 \}, Version \{ major: 1, minor: 10 \}] true
Err(\"no dot\")
[Clubs, Hearts] true
origin axis diagonal plane 
[\"bob\", \"kayak\"]
[(0, 'h'), (1, 'é'), (5, 'o')]
[(1, \"a\"), (2, \"b\"), (3, \"c\")]
[1, 2, 3] [4, 7, 10, 13]
[1, 4, 49, 64]
[(\"zoe\", 31), (\"bo\", 31), (\"al\", 25)]
[       r] [4  ] [   l]
-3 -1 3 1 6
3 255 3
[[1], [2, 3]] Some(\"x\") (1, \"two\", 3.0)
got 42
true None
value
";
    ref runRust(ref tt, src, want);
}

// TestRustEndToEndCrate: a Cargo crate with a library (nested modules,
// `mod x;` files, `pub use`) and a binary using it; checks the project
// layout, BiMakeLists.txt and MIGRATION_REPORT.md too.
fn TestRustEndToEndCrate(ref t.T tt) {
    let dir = toolutil.tempDir();
    defer toolutil.removeAll(dir);
    let inDir = "{dir}/geo";
    let outDir = "{dir}/out";
    let List<str> paths = ["Cargo.toml", "src/geometry/mod.rs", "src/geometry/shapes.rs", "src/lib.rs", "src/main.rs", "src/stats.rs"];
    let List<str> srcs = [
        "[package]
name = \"geo\"
version = \"0.1.0\"
edition = \"2021\"

[dependencies]
",
        "pub mod shapes;

pub fn square(x: f64) -> f64 \{
    x * x
\}
",
        "use super::square;

#[derive(Debug, Clone, PartialEq)]
pub struct Rect \{
    pub w: f64,
    pub h: f64,
\}

impl Rect \{
    pub fn new(w: f64, h: f64) -> Rect \{
        Rect \{ w, h \}
    \}

    pub fn area(&self) -> f64 \{
        self.w * self.h
    \}

    pub fn diagonal(&self) -> f64 \{
        (square(self.w) + square(self.h)).sqrt()
    \}
\}
",
        "pub mod geometry;
pub mod stats;

pub const VERSION: &str = \"0.1\";

pub fn banner() -> String \{
    format!(\"geo v\{\}\", VERSION)
\}
",
        "use geo::geometry::shapes::Rect;
use geo::\{banner, stats\};

fn main() \{
    println!(\"\{\}\", banner());
    let r = Rect::new(3.0, 4.0);
    println!(\"area \{\} diag \{\}\", r.area(), r.diagonal());
    let areas: Vec<f64> = vec![r.area(), Rect::new(1.0, 2.0).area()];
    match stats::mean(&areas) \{
        Some(m) => println!(\"mean \{:.2\}\", m),
        None => println!(\"empty\"),
    \}
    println!(\"max \{\}\", stats::max(&areas));
    println!(\"square \{\}\", geo::geometry::square(1.5));
\}
",
        "pub fn mean(xs: &[f64]) -> Option<f64> \{
    if xs.is_empty() \{
        None
    \} else \{
        Some(xs.iter().sum::<f64>() / xs.len() as f64)
    \}
\}

pub fn max(xs: &[f64]) -> f64 \{
    let mut m = f64::MIN;
    for &x in xs \{
        if x > m \{
            m = x;
        \}
    \}
    m
\}
"
    ];
    for i, p in paths {
        let full = "{inDir}/{p}";
        let slash = full.rfind("/") ?? 0;
        fs.makeDirAll(full.sub(0, slash)).or({});
        toolutil.write(full, srcs[i]);
    }
    let rep = transpile.transpileProject(transpile.Options { inputDir: inDir, outDir: outDir });
    if rep.err != "" {
        ref tt.errorf("transpile: {rep.err}");
        return;
    }
    for d in rep.remaining {
        if !d.warn { ref tt.errorf("{d.file}:{d.line}:{d.col}: {d.msg}"); }
    }
    for f in ["BiMakeLists.txt", "MIGRATION_REPORT.md", "geo.bi", "geo/geometry.bi", "geo/geometry/shapes.bi", "geo/stats.bi", "main.bi", "rsrt.bi"] {
        if !toolutil.isFile("{outDir}/{f}") { ref tt.errorf("no {f}"); }
    }
    var err = "";
    let bm = toolutil.read("{outDir}/BiMakeLists.txt", ref err);
    for w in ["project(geo VERSION 0.1.0)", "add_library(geo STATIC geo.bi)", "add_executable(geo_main main.bi)", "target_link_libraries(geo_main PRIVATE geo)"] {
        if !bm.contains(w) { ref tt.errorf("BiMakeLists.txt lacks {w:?}:\n{bm}"); }
    }
    ref runBi(ref tt, "{outDir}/main.bi", "{dir}/prog", "geo v0.1
area 12 diag 5
mean 7.00
max 12
square 2.25
");
}
