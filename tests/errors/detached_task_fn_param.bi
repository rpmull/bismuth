// A function that keeps a fn parameter in a detached task (run, and
// std.stream.buffered) lets a caller's lambda outlive the caller: lambdas
// capture by reference, and the task called it after start's frame was
// gone (#533). Passing it on through another parameter (run2) keeps it
// too; a lambda that captures nothing, or a named function, is fine.
// error: detached_task_fn_param.bi:22:23: error: this lambda captures k by reference and run keeps it in a detached task, which runs on after k is gone
// error: detached_task_fn_param.bi:24:25: error: this lambda captures k by reference and run2 keeps it in a detached task
// error: detached_task_fn_param.bi:30:62: error: this lambda captures k by reference and buffered keeps it in a detached task
import std.stream;

async fn each(fn() : int f) {
    sleep(5.ms);
    print("{f()}");
}

fn run(fn() : int f) { (spawn each(f)).detach(); }

fn run2(fn() : int g) { run(g); }

fn seven() : int { 7 }

fn start(int k) { run(() => k * 2); }

fn start2(int k) { run2(() => k * 3); }

fn fine() { run(() => 7); run2(seven); }

fn squares(int k) : List<int> {
    let input = Chan<int>.new(4);
    let out = stream.buffered<Chan<int>, int, int>(input, 2, v => v * k);
    input.send(1);
    input.close();
    var got = List<int>();
    for v in out { ref got.push(v); }
    got
}

fn main() {
    start(21);
    start2(1);
    fine();
    print("{squares(3)}");
    sleep(50.ms);
}
