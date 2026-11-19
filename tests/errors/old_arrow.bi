// The old function form, with -> before the body, is an error.
fn main() -> { // error: functions no longer use ->
    print("hi");
}
