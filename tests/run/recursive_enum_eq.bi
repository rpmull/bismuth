// == and != on an enum that holds itself through a List crashed bic: the
// check for whether the type has == recursed without end (#248).
enum E { A, L(List<E> xs) }

fn main() {
    let v = E.L([]);
    let w = E.L([E.A]);
    print("{v == E.A} {v != E.A} {E.A == E.A} {v == E.L([])} {w == v} {w == E.L([E.A])}");
}
