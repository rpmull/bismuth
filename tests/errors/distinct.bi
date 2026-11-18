// error: type mismatch: expected u16, got EntityId
distinct type EntityId = u16;
fn main() -> {
    let EntityId id = 7;
    let u16 n = id;
}
