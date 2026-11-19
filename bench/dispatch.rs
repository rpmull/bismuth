// Virtual calls through trait objects (Vec<Box<dyn Component>>).
trait Component {
    fn update(&mut self, t: i64);
    fn state(&self) -> i64;
}

struct Adder { state: i64 }
struct Mixer { state: i64 }
struct Hasher { state: i64 }
struct Decay { state: i64, rate: i64 }

impl Component for Adder {
    fn update(&mut self, t: i64) { self.state += t; }
    fn state(&self) -> i64 { self.state }
}
impl Component for Mixer {
    fn update(&mut self, t: i64) { self.state ^= t * 3; }
    fn state(&self) -> i64 { self.state }
}
impl Component for Hasher {
    fn update(&mut self, t: i64) { self.state = (self.state * 31 + t) & 0xFFFFFFFF; }
    fn state(&self) -> i64 { self.state }
}
impl Component for Decay {
    fn update(&mut self, _t: i64) { self.state -= self.rate; }
    fn state(&self) -> i64 { self.state }
}

fn main() {
    let mut comps: Vec<Box<dyn Component>> = Vec::new();
    let mut seed: i64 = 12345;
    for i in 0..1000i64 {
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
        match (seed >> 16) % 4 {
            0 => comps.push(Box::new(Adder { state: i })),
            1 => comps.push(Box::new(Mixer { state: i })),
            2 => comps.push(Box::new(Hasher { state: i })),
            _ => comps.push(Box::new(Decay { state: i, rate: 7 })),
        }
    }
    for t in 0..20000i64 {
        for c in comps.iter_mut() {
            c.update(t);
        }
    }
    let sum: i64 = comps.iter().map(|c| c.state()).sum();
    println!("{}", sum);
}
