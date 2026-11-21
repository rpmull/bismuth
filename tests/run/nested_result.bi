// a Result inside a Result or a nullable keeps its value (#128)
enum PE { Empty, Bad(int n) }
enum AE { Big }
fn p() : int ! PE { PE.Bad(7) }
fn q() : int ! PE { 5 }
fn c() : str ! AE { "hi" }
fn r2() : (int ! PE) ! AE { p() }
fn n1() : (int ! PE)? { p() }
fn d() : (str ! AE)? { c() }
fn viaLet() : (int ! PE)? {
    let x = q();
    x
}
fn main() {
    print("{r2()} {n1()} {d()} {viaLet()}");
    match r2() {
        Ok(inner) => match inner {
            Ok(v) => print("ok {v}"),
            Err(e) => match e { PE.Bad(n) => print("bad {n}"), PE.Empty => print("empty") },
        },
        Err(_) => print("outer err"),
    }
}
