// Many short-lived values: lists, structs and nested lists created,
// replaced and dropped in loops. With freeing this runs in little memory.

struct Node {
    int id;
    List<int> edges;
    List<str> tags;
}

fn makeNode(int id) : Node {
    var edges = List<int>();
    var k = 0;
    while k < 8 {
        ref edges.push(id * 8 + k);
        k += 1;
    }
    Node { id: id, edges: edges, tags: ["n{id}"] }
}

fn checksum(view List<Node> ns) : int {
    var t = 0;
    for n in ns {
        for e in n.edges { t = (t * 31 + e) % 1000000007; }
    }
    t
}

fn rebuild(int round) : List<Node> {
    var ns = List<Node>();
    var i = 0;
    while i < 50 {
        ref ns.push(makeNode(round + i));
        i += 1;
    }
    ns
}

fn main() {
    var keep = List<Node>();
    var sum = 0;
    var round = 0;
    while round < 4000 {
        var ns = rebuild(round);
        sum = (sum + checksum(ns)) % 1000000007;
        if round % 1000 == 0 { ref keep.push(ns[0]); }
        ns[3] = makeNode(-1);
        var tmp = ns;
        ref tmp.truncate(10);
        ns = tmp;
        sum = (sum + ns.len()) % 1000000007;
        round += 1;
    }
    print("sum {sum} kept {keep.len()} first edges {keep[0].edges.len()} last id {keep[keep.len() - 1].id}");
}
