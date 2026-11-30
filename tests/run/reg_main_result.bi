enum Err { Fail }

fn makeZero() : i32 ! Err { i32(0) }

fn main() : i32 ! Err {
    let x = makeZero()?;
    print("main result ok {x}");
    x
}
