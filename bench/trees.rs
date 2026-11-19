struct Node { left: Option<Box<Node>>, right: Option<Box<Node>> }
fn make(d: i32) -> Box<Node> { if d == 0 { Box::new(Node{left:None,right:None}) } else { Box::new(Node{left:Some(make(d-1)),right:Some(make(d-1))}) } }
fn check(n: &Node) -> i64 { let mut c = 1; if let Some(l) = &n.left { c += check(l); } if let Some(r) = &n.right { c += check(r); } c }
fn main(){ let mut total=0; for _ in 0..40 { let t = make(16); total += check(&t); } println!("{}", total); }
