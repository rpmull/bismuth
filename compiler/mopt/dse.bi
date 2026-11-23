// dse: dead store elimination (a port of compiler/opt/dse.go): stores
// overwritten before being read, stores into non-escaping allocas never
// read afterwards, stores writing back a value just loaded from the same
// place, and allocas that are only written.

import util;
import mir.ir;
import mir.analysis;
import mopt.opt;
import mopt.cfg;
import mopt.alias;

fn dsePass(view opt.Ctx c, ref ir.Func f) : bool {
    cfg.removeUnreachable(ref f);
    opt.copyElim(ref f);
    var ai = alias.newInfo(c, f);
    var changed = deadAllocas(ref f, ai);
    if changed { ai = alias.newInfo(c, f); }
    let bs = f.blocks;
    for b in bs {
        var i = 0;
        while i < f.bValues[b].len() {
            let s = f.bValues[b][i];
            if f.vBlock[s] != b {
                i += 1;
                continue;
            }
            var l = alias.noLoc();
            let op = f.vOp[s];
            if op == ir.OP_STORE {
                l = alias.typedLoc(f, f.vArgs[s][0], f.vType[f.vArgs[s][1]]);
                // store of a value just loaded from the same place
                let ld = f.vArgs[s][1];
                if f.vOp[ld] == ir.OP_LOAD && f.vBlock[ld] == b && alias.mustEqual(f, alias.loc(f, f.vArgs[ld][0], ir.size(f.vType[ld])), l) {
                    var clean = true;
                    var k = f.index(ld) + 1;
                    while k < i {
                        let w = f.bValues[b][k];
                        if f.vBlock[w] == b && alias.writes(ai, c, f, w, l) {
                            clean = false;
                            break;
                        }
                        k += 1;
                    }
                    if clean {
                        opt.killValue(ref f, s);
                        changed = true;
                        i += 1;
                        continue;
                    }
                }
            } else if op == ir.OP_MEMSET || op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
                l = alias.writeLoc(f, s);
                if l.size < 0 {
                    i += 1;
                    continue;
                }
                if l.size == 0 {
                    opt.killValue(ref f, s);
                    changed = true;
                    i += 1;
                    continue;
                }
            } else {
                i += 1;
                continue;
            }
            if storeIsDead(c, f, ai, s, l) {
                opt.killValue(ref f, s);
                changed = true;
            }
            i += 1;
        }
    }
    if changed {
        opt.compact(ref f);
        opt.dce(ref f);
    }
    changed
}

// the largest store whose bytes storeIsDead tracks one by one, to find
// it overwritten by several smaller stores (a zeroed temporary whose
// fields are all set next)
const DSE_PIECEWISE_MAX = 256;

// storeIsDead scans forward from s along the unique path for an
// overwriting store before any possible read, or for stores that between
// them overwrite every byte of it.
fn storeIsDead(view opt.Ctx c, view ir.Func f, view alias.Info ai, int s, view alias.Loc l) : bool {
    var b = f.vBlock[s];
    var i = f.index(s) + 1;
    var visited = util.bools(f.numBlocks(), false);
    var steps = 0;
    let piecewise = l.known && l.size > 1 && l.size <= DSE_PIECEWISE_MAX;
    var covered = util.bools(piecewise ? l.size : 0, false);
    var left = l.size;
    while steps < 1000 {
        while i < f.bValues[b].len() {
            steps += 1;
            let w = f.bValues[b][i];
            i += 1;
            if f.vBlock[w] != b { continue; }
            if alias.reads(ai, c, f, w, l) { return false; }
            let wl = alias.writeLoc(f, w);
            let op = f.vOp[w];
            if wl.base < 0 || op == ir.OP_ATOMICADD || op == ir.OP_ATOMICCAS || op == ir.OP_ATOMICXCHG { continue; }
            if alias.mustCover(f, wl, l) { return true; }
            if piecewise && wl.known && wl.size > 0 && alias.sameBase(f, wl.base, l.base) {
                let lo = max(wl.off, l.off) - l.off;
                let hi = min(wl.off + wl.size, l.off + l.size) - l.off;
                var j = lo;
                while j < hi {
                    if !covered[j] {
                        covered[j] = true;
                        left -= 1;
                    }
                    j += 1;
                }
                if left == 0 { return true; }
            }
        }
        let k = f.bKind[b];
        if k == ir.BLOCK_RET || k == ir.BLOCK_UNREACHABLE { return f.vOp[l.base] == ir.OP_ALLOCA; }
        if k != ir.BLOCK_PLAIN { return false; }
        let n = f.bSuccs[b][0];
        if f.bPreds[n].len() != 1 || visited[n] { return false; }
        visited[n] = true;
        b = n;
        i = 0;
    }
    false
}

struct DA {
    List<int> writes;
    bool ok;
}

// deadAllocas removes non-escaping allocas that are never read.
fn deadAllocas(ref ir.Func f, view alias.Info ai) : bool {
    let u = analysis.users(f);
    var changed = false;
    let evs = f.bValues[f.entry()];
    for a in evs {
        if f.vOp[a] != ir.OP_ALLOCA || !alias.nonEscapingAlloca(ai, f, a) { continue; }
        var d = DA { writes: List<int>(), ok: true };
        daWalk(f, u, ref d, a);
        if !d.ok { continue; }
        for w in d.writes {
            if f.vBlock[w] >= 0 {
                opt.killValue(ref f, w);
                changed = true;
            }
        }
    }
    if changed { opt.compact(ref f); }
    changed
}

fn daWalk(view ir.Func f, view analysis.UseInfo u, ref DA d, int p) {
    for w in u.valueUsers(p) {
        if !d.ok { return; }
        if f.vBlock[w] < 0 { continue; }
        let op = f.vOp[w];
        if op == ir.OP_PTRADD || op == ir.OP_COPY {
            daWalk(f, u, ref d, w);
        } else if op == ir.OP_STORE || op == ir.OP_MEMSET {
            if f.vArgs[w][0] == p { ref d.writes.push(w); } else { d.ok = false; }
        } else if op == ir.OP_MEMCPY || op == ir.OP_MEMMOVE {
            if f.vArgs[w][0] == p && f.vArgs[w][1] != p { ref d.writes.push(w); } else { d.ok = false; }
        } else {
            d.ok = false;
        }
    }
}
