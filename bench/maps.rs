use std::collections::HashMap;
fn main(){let mut m:HashMap<i64,i64>=HashMap::new();let n=2000000i64;for i in 0..n{m.insert(i*7919%4000037,i);}let mut s=0i64;for i in 0..n*2{s+=*m.get(&i).unwrap_or(&1);}println!("{} {}",m.len(),s);}
