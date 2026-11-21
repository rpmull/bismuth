// bic ts: a program with no @ts type is an error.

struct Plain { int a; }

fn main() {} // error: no struct, enum or type in ts_unmarked.bi or the modules it imports is marked @ts
