// error: ? passes the error up, but this function returns void
enum E { Bad }
fn f() : int ! E -> 1;
fn main() -> {
    let x = f()?;
}
