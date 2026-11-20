// `?` on a call that returns a value, inside a loop, in a function whose
// result is `void ! E`: the -O2 pipeline used to panic with "index out of
// range [0] with length 0".
enum E { Bad }

fn find(int i) : int ! E {
    if i < 0 { return E.Bad; }
    i
}

// the loop's step depends on the unwrapped value
fn stepByValue() : void ! E {
    var n = 0;
    while n < 3 { let x = find(n)?; n += x + 1; }
}

// the same, with the unwrapped call inside the step
fn stepInline() : void ! E {
    var n = 0;
    while n < 3 { n += find(n)? + 1; }
    return;
}

// the loop's only test is on the unwrapped value
fn exitOnValue() : void ! E {
    var n = 0;
    loop {
        let x = find(n)?;
        if x >= 3 { break; }
        n += 1;
    }
    print("exitOnValue n={n}");
}

// the error edge is taken on the first iteration
fn failsFirst(int start) : void ! E {
    var n = start;
    while n < 3 { let x = find(n)?; n += x + 1; }
}

// the error edge is taken part way through
fn failsLater() : void ! E {
    var n = 2;
    while n < 100 { let x = find(n)?; n = x - 1; }
}

// the loop is the only way out (no normal exit)
fn countUntilBad() : int ! E {
    var n = 0;
    loop {
        let x = find(3 - n)?;
        n += x - x + 1;
    }
}

fn main() {
    print("stepByValue {stepByValue().isOk()}");
    print("stepInline {stepInline().isOk()}");
    print("exitOnValue {exitOnValue().isOk()}");
    print("failsFirst {failsFirst(-1).isOk()}");
    print("failsFirst ok {failsFirst(0).isOk()}");
    print("failsLater {failsLater().isOk()}");
    match countUntilBad() {
        Ok(n) => print("countUntilBad Ok({n})"),
        Err(_) => print("countUntilBad Err"),
    }
    stepByValue().expect("stepByValue");
    print("done");
}
