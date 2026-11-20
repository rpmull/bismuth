// Broadphases: a uniform grid and a dynamic AABB tree, each generic over
// the box type (Aabb2 or Aabb3). Both hand out int ids, reuse the ids and
// storage of removed entries, and fill a caller's List in query, so a
// steady-state frame allocates nothing.

// ---------------------------------------------------------------- Grid

// Grid hashes each box into every cell of side cellSize it touches. It
// suits many objects of similar size; a box much larger than a cell
// costs one entry per cell it covers.
struct Grid<B> {
    priv f32 inv;
    priv Map<i64, List<int>> cells;
    priv List<B> boxes;
    priv List<ivec3> lo;       // the cell span each id is filed under
    priv List<ivec3> hi;
    priv List<bool> live;
    priv List<int> free;
    priv List<u32> mark;       // the last query that reported each id
    priv u32 stamp;
    priv int count;
}

priv fn cellKey(int x, int y, int z) : i64 { (x & 0x1fffff) | ((y & 0x1fffff) << 21) | ((z & 0x1fffff) << 42) }

impl<B> Grid<B> {
    fn new(f32 cellSize) : Grid<B> {
        if cellSize <= 0.0 { panic("Grid.new: cellSize {cellSize} is not > 0"); }
        Grid<B> {
            inv: 1.0 / cellSize, cells: Map<i64, List<int>>(), boxes: List<B>(), lo: List<ivec3>(),
            hi: List<ivec3>(), live: List<bool>(), free: List<int>(), mark: List<u32>(), stamp: 0, count: 0,
        }
    }

    // len is the number of boxes in the grid.
    fn len(view self) : int { self.count }

    // box is the box filed under id.
    fn box(view self, int id) : B { self.boxes[id] }

    // insert files a box and returns its id.
    fn insert(ref self, B box) : int {
        let (l, h) = box.cellSpan(self.inv);
        var id = 0;
        if self.free.len > 0 {
            id = ref self.free.pop() ?? 0;
            self.boxes[id] = box;
            self.lo[id] = l;
            self.hi[id] = h;
            self.live[id] = true;
        } else {
            id = self.boxes.len;
            ref self.boxes.push(box);
            ref self.lo.push(l);
            ref self.hi.push(h);
            ref self.live.push(true);
            ref self.mark.push(0);
        }
        ref self.link(id, l, h);
        self.count += 1;
        id
    }

    // remove takes id out; it may be handed out again by insert.
    fn remove(ref self, int id) {
        if id < 0 || id >= self.live.len || !self.live[id] { panic("Grid.remove: no box {id}"); }
        ref self.unlink(id, self.lo[id], self.hi[id]);
        self.live[id] = false;
        ref self.free.push(id);
        self.count -= 1;
    }

    // move gives id a new box, refiling it only if its cells changed.
    fn move(ref self, int id, B box) {
        if id < 0 || id >= self.live.len || !self.live[id] { panic("Grid.move: no box {id}"); }
        self.boxes[id] = box;
        let (l, h) = box.cellSpan(self.inv);
        if l == self.lo[id] && h == self.hi[id] { return; }
        ref self.unlink(id, self.lo[id], self.hi[id]);
        ref self.link(id, l, h);
        self.lo[id] = l;
        self.hi[id] = h;
    }

    // query appends to out the id of every box overlapping box, once each.
    fn query(ref self, B box, ref List<int> out) unsafe {
        self.stamp += 1;
        if self.stamp == 0 {
            for i in 0..self.mark.len { self.mark[i] = 0; }
            self.stamp = 1;
        }
        let (l, h) = box.cellSpan(self.inv);
        for z in int(l.z)..=int(h.z) {
            for y in int(l.y)..=int(h.y) {
                for x in int(l.x)..=int(h.x) {
                    let p = self.cells.slotOf(cellKey(x, y, z));
                    if mem.isNull(p) { continue; }
                    let ids = p[0].asSlice();
                    for k in 0..ids.len {
                        let id = ids[k];
                        if self.mark[id] == self.stamp { continue; }
                        self.mark[id] = self.stamp;
                        if self.boxes[id].overlaps(box) { ref out.push(id); }
                    }
                }
            }
        }
    }

    priv fn link(ref self, int id, ivec3 l, ivec3 h) unsafe {
        for z in int(l.z)..=int(h.z) {
            for y in int(l.y)..=int(h.y) {
                for x in int(l.x)..=int(h.x) {
                    let key = cellKey(x, y, z);
                    let p = self.cells.slotOf(key);
                    if mem.isNull(p) {
                        var List<int> one = [id];
                        ref self.cells.set(key, one);
                    } else {
                        ref p[0].push(id);
                    }
                }
            }
        }
    }

    priv fn unlink(ref self, int id, ivec3 l, ivec3 h) unsafe {
        for z in int(l.z)..=int(h.z) {
            for y in int(l.y)..=int(h.y) {
                for x in int(l.x)..=int(h.x) {
                    let key = cellKey(x, y, z);
                    let p = self.cells.slotOf(key);
                    if mem.isNull(p) { continue; }
                    let at = p[0].asSlice().indexOf(id);
                    if at != null { ref p[0].swapRemove(at); }
                    if p[0].len == 0 { ref self.cells.remove(key); }
                }
            }
        }
    }
}

// ---------------------------------------------------------------- AabbTree

// TreeNode is one node of an AabbTree: a leaf holds an entry, an inner
// node the union of its two children.
struct TreeNode<B> {
    B box;
    int parent;
    int left;      // -1 for a leaf
    int right;
    int height;    // 0 for a leaf, -1 for a free node
    int data;
}

// AabbTree is a dynamic bounding volume tree in the style of Box2D's: a
// leaf per entry, holding the entry's box grown by a margin so that small
// moves don't touch the tree; inserting picks the sibling of least added
// cost (perimeter in 2D, surface area in 3D), and AVL rotations keep it
// balanced. Ids are node indices.
struct AabbTree<B> {
    priv List<TreeNode<B>> nodes;
    priv int root;
    priv int freeList;
    priv f32 margin;
    priv int count;
    priv List<int> stack;
}

impl<B> AabbTree<B> {
    // new makes an empty tree whose leaves are grown by margin.
    fn new(f32 margin = 0.1) : AabbTree<B> {
        AabbTree<B> { nodes: List<TreeNode<B>>(), root: -1, freeList: -1, margin: margin, count: 0, stack: List<int>() }
    }

    fn len(view self) : int { self.count }

    // height is the number of levels below the root (0 for one leaf, -1 empty).
    fn height(view self) : int { self.root < 0 ? -1 : self.nodes[self.root].height }

    // data is the value given to insert for id.
    fn data(view self, int id) : int { self.nodes[id].data }

    // fatBox is id's box as stored: grown by the margin.
    fn fatBox(view self, int id) : B { self.nodes[id].box }

    // insert adds box with a value of the caller's (an entity index, say)
    // and returns its id.
    fn insert(ref self, B box, int data) : int {
        let id = ref self.allocNode(box.grown(self.margin));
        self.nodes[id].data = data;
        ref self.insertLeaf(id);
        self.count += 1;
        id
    }

    fn remove(ref self, int id) {
        if id < 0 || id >= self.nodes.len || self.nodes[id].height != 0 { panic("AabbTree.remove: no entry {id}"); }
        ref self.removeLeaf(id);
        ref self.freeNode(id);
        self.count -= 1;
    }

    // move gives id a new box. While the box stays inside the stored fat
    // box nothing changes and move returns false; otherwise the leaf is
    // reinserted with a fresh fat box, and move returns true.
    fn move(ref self, int id, B box) : bool {
        if id < 0 || id >= self.nodes.len || self.nodes[id].height != 0 { panic("AabbTree.move: no entry {id}"); }
        if self.nodes[id].box.contains(box) { return false; }
        ref self.removeLeaf(id);
        self.nodes[id].box = box.grown(self.margin);
        ref self.insertLeaf(id);
        true
    }

    // query appends to out the id of every entry whose fat box overlaps box.
    fn query(ref self, B box, ref List<int> out) {
        if self.root < 0 { return; }
        ref self.stack.clear();
        ref self.stack.push(self.root);
        while self.stack.len > 0 {
            let i = ref self.stack.pop() ?? 0;
            if !self.nodes[i].box.overlaps(box) { continue; }
            if self.nodes[i].left < 0 {
                ref out.push(i);
            } else {
                ref self.stack.push(self.nodes[i].left);
                ref self.stack.push(self.nodes[i].right);
            }
        }
    }

    // validate checks parent links, heights and boxes, and panics on a
    // broken tree. For tests.
    fn validate(view self) {
        if self.root < 0 { return; }
        if self.nodes[self.root].parent != -1 { panic("AabbTree: root has a parent"); }
        let leaves = self.check(self.root);
        if leaves != self.count { panic("AabbTree: {leaves} leaves, {self.count} entries"); }
    }

    priv fn check(view self, int i) : int {
        let n = self.nodes[i];
        if n.left < 0 { return 1; }
        let l = self.nodes[n.left];
        let r = self.nodes[n.right];
        if l.parent != i || r.parent != i { panic("AabbTree: bad parent link at {i}"); }
        if n.height != 1 + max(l.height, r.height) { panic("AabbTree: bad height at {i}"); }
        if !n.box.contains(l.box) || !n.box.contains(r.box) { panic("AabbTree: box at {i} misses a child"); }
        self.check(n.left) + self.check(n.right)
    }

    priv fn allocNode(ref self, B box) : int {
        let node = TreeNode<B> { box: box, parent: -1, left: -1, right: -1, height: 0, data: 0 };
        if self.freeList >= 0 {
            let i = self.freeList;
            self.freeList = self.nodes[i].parent;
            self.nodes[i] = node;
            return i;
        }
        ref self.nodes.push(node);
        self.nodes.len - 1
    }

    priv fn freeNode(ref self, int i) {
        self.nodes[i].parent = self.freeList;
        self.nodes[i].height = -1;
        self.freeList = i;
    }

    priv fn insertLeaf(ref self, int leaf) {
        if self.root < 0 {
            self.root = leaf;
            self.nodes[leaf].parent = -1;
            return;
        }
        // find the best sibling: Box2D's descent by added cost
        let box = self.nodes[leaf].box;
        var i = self.root;
        while self.nodes[i].left >= 0 {
            let l = self.nodes[i].left;
            let r = self.nodes[i].right;
            let area = self.nodes[i].box.cost();
            let combined = self.nodes[i].box.union(box).cost();
            let cost = 2.0 * combined;
            let inherit = 2.0 * (combined - area);
            let lb = self.nodes[l].box;
            let rb = self.nodes[r].box;
            let costL = (self.nodes[l].left < 0 ? lb.union(box).cost() : lb.union(box).cost() - lb.cost()) + inherit;
            let costR = (self.nodes[r].left < 0 ? rb.union(box).cost() : rb.union(box).cost() - rb.cost()) + inherit;
            if cost < costL && cost < costR { break; }
            i = costL < costR ? l : r;
        }
        let sibling = i;
        let oldParent = self.nodes[sibling].parent;
        let np = ref self.allocNode(box.union(self.nodes[sibling].box));
        self.nodes[np].parent = oldParent;
        self.nodes[np].height = self.nodes[sibling].height + 1;
        self.nodes[np].left = sibling;
        self.nodes[np].right = leaf;
        self.nodes[sibling].parent = np;
        self.nodes[leaf].parent = np;
        if oldParent < 0 {
            self.root = np;
        } else if self.nodes[oldParent].left == sibling {
            self.nodes[oldParent].left = np;
        } else {
            self.nodes[oldParent].right = np;
        }
        ref self.refit(self.nodes[leaf].parent);
    }

    priv fn removeLeaf(ref self, int leaf) {
        if leaf == self.root {
            self.root = -1;
            return;
        }
        let parent = self.nodes[leaf].parent;
        let grand = self.nodes[parent].parent;
        let sibling = self.nodes[parent].left == leaf ? self.nodes[parent].right : self.nodes[parent].left;
        if grand < 0 {
            self.root = sibling;
            self.nodes[sibling].parent = -1;
            ref self.freeNode(parent);
            return;
        }
        if self.nodes[grand].left == parent {
            self.nodes[grand].left = sibling;
        } else {
            self.nodes[grand].right = sibling;
        }
        self.nodes[sibling].parent = grand;
        ref self.freeNode(parent);
        ref self.refit(grand);
    }

    // refit walks from i to the root, rebalancing and fixing boxes and heights.
    priv fn refit(ref self, int start) {
        var i = start;
        while i >= 0 {
            i = ref self.balance(i);
            let l = self.nodes[i].left;
            let r = self.nodes[i].right;
            self.nodes[i].height = 1 + max(self.nodes[l].height, self.nodes[r].height);
            self.nodes[i].box = self.nodes[l].box.union(self.nodes[r].box);
            i = self.nodes[i].parent;
        }
    }

    // balance rotates a child up when node a's subtrees differ in height
    // by more than one, and returns the index now in a's place.
    priv fn balance(ref self, int a) : int {
        if self.nodes[a].left < 0 || self.nodes[a].height < 2 { return a; }
        let b = self.nodes[a].left;
        let c = self.nodes[a].right;
        let bal = self.nodes[c].height - self.nodes[b].height;
        if bal > 1 { return ref self.rotateUp(a, c, b, false); }
        if bal < -1 { return ref self.rotateUp(a, b, c, true); }
        a
    }

    // rotateUp lifts child c of a into a's place; o is a's other child,
    // and cIsLeft says which side of a c was on.
    priv fn rotateUp(ref self, int a, int c, int o, bool cIsLeft) : int {
        let f = self.nodes[c].left;
        let g = self.nodes[c].right;
        let ap = self.nodes[a].parent;
        self.nodes[c].left = a;
        self.nodes[c].parent = ap;
        self.nodes[a].parent = c;
        if ap < 0 {
            self.root = c;
        } else if self.nodes[ap].left == a {
            self.nodes[ap].left = c;
        } else {
            self.nodes[ap].right = c;
        }
        // c keeps its taller child; the shorter one replaces c under a
        let tall = self.nodes[f].height > self.nodes[g].height ? f : g;
        let short = tall == f ? g : f;
        self.nodes[c].right = tall;
        if cIsLeft { self.nodes[a].left = short; } else { self.nodes[a].right = short; }
        self.nodes[short].parent = a;
        self.nodes[a].box = self.nodes[o].box.union(self.nodes[short].box);
        self.nodes[c].box = self.nodes[a].box.union(self.nodes[tall].box);
        self.nodes[a].height = 1 + max(self.nodes[o].height, self.nodes[short].height);
        self.nodes[c].height = 1 + max(self.nodes[a].height, self.nodes[tall].height);
        c
    }
}
