// Running programs with std.os.process: the program starts copies of
// itself as workers, gives each a range of numbers on its command line and
// a word on stdin, and reads back what they print and how they exit.
//
//   bic run processes.bi

import std.os;
import std.os.process;

fn countPrimes(int lo, int hi) : int {
    var count = 0;
    for n in lo..hi {
        var prime = n >= 2;
        var d = 2;
        while d * d <= n && prime {
            if n % d == 0 { prime = false; }
            d += 1;
        }
        if prime { count += 1; }
    }
    count
}

// worker counts the primes in [lo, hi), greets whoever is on stdin and
// exits with its index, so the parent can tell the workers apart.
fn worker(List<str> args) unsafe {
    let index = args[2].parseInt().or(0);
    let lo = args[3].parseInt().or(0);
    let hi = args[4].parseInt().or(0);
    var [64]u8 buf;
    let n = core.read(0, mem.cast<u8>(mem.addr(buf)), 64);
    let name = n > 0 ? core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n) : "nobody";
    print("hello {name.trim()}: {countPrimes(lo, hi)} primes in [{lo}, {hi})");
    os.exit(index);
}

fn main() : void ! process.ProcessError {
    let args = os.args();
    if args.len > 1 && args[1] == "--worker" {
        unsafe { worker(args); }
    }

    // start every worker before reading any: they run at the same time
    var List<process.Child> workers = [];
    for i in 0..4 {
        let lo = i * 25000;
        let List<str> argv = [args[0], "--worker", "{i}", "{lo}", "{lo + 25000}"];
        ref workers.push(process.start(argv, { stdin: .pipe, stdout: .pipe })?);
    }

    var total = 0;
    for i in 0..workers.len {
        // output feeds stdin, reads stdout and stderr, and waits
        let out = workers[i].output("worker {i}")?;
        print("{out.stdout.trimEnd()} ({out.status})");
        let words = out.stdout.split(" ");
        total += words[3].parseInt().or(0);
    }
    print("{total} primes below 100000");

    // run is start + output: here it captures a failing worker's exit code
    let r = process.run([args[0], "--worker", "7", "0", "10"], { stdin: .discard })?;
    print("ran a worker: {r.stdout.trimEnd()}, success {r.status.success()}");
}
