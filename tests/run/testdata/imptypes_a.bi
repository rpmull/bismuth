// Module for import_unqualified.bi: types named there without the
// module prefix.
enum Team { Red, Blue }

struct Entity {
    str name;
    Team team = .Red;

    fn new(str name) : Entity { Entity { name: name } }
}

struct Player : Entity {
    int score = 0;
}

struct Box<T> {
    T value;
}

// also in imptypes_b: named only with a prefix
struct Tag { str text; }

// the module's own Point and the prelude's Angle win over these
struct Point { int x = 0; }
struct Angle { int deg = 0; }
