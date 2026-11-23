// sum starts from the first element, so a ranged type without 0 sums
type Lvl = u8 in 1..=10;
type Hp = int in 0..=100;

fn main() {
    let List<Lvl> ls = [1, 5, 3];
    let List<Hp> none = [];
    let List<f32> fs = [1.5, 2.0];
    let List<u8> bs = [200, 100];
    print("{ls.sum()} {none.sum()} {fs.sum()} {bs.sum()} {ls.asSlice().sub(1, 3).sum()}");
}
