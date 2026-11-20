// Tasks (spawn, parallel for) may not write to an object behind a Shared handle they
// share with other threads, directly or in any function they call.
// error: 40:13: error: spawn bumpMany: the task writes to the Score behind a Shared handle that other threads also hold (in bumpMany, task_shared_handle.bi:14)
// error: 41:13: error: spawn viaHelper: the task writes to the Score behind a Shared handle that other threads also hold (in bump, task_shared_handle.bi:15)
// error: 42:13: error: spawn run: the task writes to the Score behind a Shared handle that other threads also hold (in run, task_shared_handle.bi:27)
// error: 43:13: error: spawn addMany: the task writes to the Score behind a Shared handle that other threads also hold (in addMany, task_shared_handle.bi:22)
// error: 44:13: error: spawn bumpAll: the task writes to the Score behind a Shared handle that other threads also hold (in bumpAll, task_shared_handle.bi:30)
// error: 45:13: error: spawn apply: the task calls a function value (in apply, task_shared_handle.bi:32), which could write to the Score behind a Shared handle that other threads also hold
// error: 46:13: error: spawn bumpLater: the task writes to the Score behind a Shared handle that other threads also hold (in bumpLater, task_shared_handle.bi:34)
// error: 47:14: error: parallel for: the body writes to the Score behind a Shared handle that other threads also hold (in the loop body, task_shared_handle.bi:49)
// error: 51:14: error: parallel for: the body writes to the Score behind a Shared handle that other threads also hold (in bump, task_shared_handle.bi:15)
struct Score { int points; }

fn bumpMany(Shared<Score> s, int n) { for i in 0..n { s.points += 1; } }
fn bump(Shared<Score> s) { s.points += 1; }
fn viaHelper(Shared<Score> s) { bump(s); }

impl Score {
    fn add(ref self, int n) { self.points += n; }
}

fn addMany(Shared<Score> s) { ref s.add(2); }

struct Game { Shared<Score> score; }

impl Game {
    fn run(self) { self.score.points = 0; }
}

fn bumpAll(List<Shared<Score>> xs) { for i in 0..xs.len { xs[i].points += 1; } }

fn apply(Shared<Score> s, fn(Shared<Score>) f) { f(s); }

async fn bumpLater(Shared<Score> s) { s.points += 1; }

fn main() {
    var score = new Score { points: 0 };
    let g = Game { score: score };
    var List<Shared<Score>> all = [score];
    let a = spawn bumpMany(score, 10);
    let b = spawn viaHelper(score);
    let c = spawn g.run();
    let d = spawn addMany(score);
    let e = spawn bumpAll(all);
    let f = spawn apply(score, x => { x.points = 1; });
    let h = spawn bumpLater(score);
    parallel for i in 0..4 {
        var mine = score;
        mine.points += 1;
    }
    parallel for i in 0..4 {
        bump(score);
    }
    await a; await b; await c; await d; await e; await f; await h;
}

