// Structs with default fields, methods, ranged types, and copy vs `ref`.
//
//   bic run structs.bi

type Hp = int in 0..=100;
distinct type PlayerId = u16;

struct Player {
    PlayerId id;
    str      name;
    Hp       hp    = 100;
    int      score = 0;
}

impl Player {
    fn isAlive(view self) : bool -> self.hp > 0;

    fn takeHit(ref self, int dmg) -> {
        self.hp = Hp.clamp(self.hp - dmg);   // clamps into 0..=100
    }

    fn addScore(ref self, int points) -> {
        self.score += points;
    }
}

// A copy: the caller's player is untouched.
fn healed(Player p, int amount) : Player -> {
    p.hp = Hp.clamp(p.hp + amount);
    p
}

// A reference: the call site must say `ref`, so the mutation is visible there.
fn heal(ref Player p, int amount) -> {
    p.hp = Hp.clamp(p.hp + amount);
}

fn main() -> {
    var p = Player { id: 1, name: "ryan" };
    print("{p}");

    ref p.takeHit(30);
    ref p.addScore(250);
    print("after a hit: hp {p.hp}, score {p.score}, alive {p.isAlive()}");

    let preview = healed(p, 50);
    print("healed copy: {preview.hp}, original still {p.hp}");

    heal(ref p, 10);
    print("healed by ref: {p.hp}");

    ref p.takeHit(500);
    print("after a big hit: hp {p.hp}, alive {p.isAlive()}");
}
