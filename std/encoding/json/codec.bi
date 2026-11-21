// Typed encoding: the compiler generates the code that walks a type
// (core.serialize and core.deserialize), and Writer and Reader do the JSON.
//
// A struct is an object of its non-private fields, by name. List<T>,
// tuples and fixed arrays are arrays, Map<str, V> is an object, an enum
// without data is its variant's name, a T? is null or the T, numbers and
// bool and str are themselves, and a char is a one-character string.
//
// Reading, a missing field takes the field's default value, a T? field is
// null when its key is missing, and other missing fields are errors, as
// are duplicate keys, numbers out of the field's range and arrays of the
// wrong length for a tuple. Members the struct has no field for are skipped.
//
// @serde(...) attributes change this as serde's do in Rust: on a struct
// renameAll: "snake_case" (or camelCase, kebab-case, ...),
// denyUnknownFields and default; on a field rename: "id", alias: "ID",
// skip, skipIfNull, skipIfEmpty, default and flatten (a struct's or a
// Map<str, V>'s members inline); on an enum with data tag: "type"
// (internally tagged), tag: and content: (adjacently tagged), untagged,
// and renameAll; on a variant rename:, alias: and other. An enum with
// data is externally tagged by default: {"Variant": data}, and "Variant"
// for a variant without any. Variant data is the value itself for one
// unnamed value, an object for named values, an array for several unnamed.
//
// A type with its own `fn serialize<W>(view self, ref W w)` and static
// `fn deserialize<R>(ref R r, ref T out) : bool` is written and read by
// them instead (Value and RawValue are). Enums with data need these
// Reader methods besides the basic ones: peekKind, findTag, mark, reset
// and mismatched; denyUnknownFields needs unknownField.

// encode writes value as compact JSON.
fn encode<T>(view T value) : str {
    var w = Writer.new();
    core.serialize(value, ref w);
    ref w.take()
}

// encodePretty writes value with each element on its own line.
fn encodePretty<T>(view T value, int indent = 2) : str {
    var w = Writer.pretty(indent);
    core.serialize(value, ref w);
    ref w.take()
}

// decode reads a T from a JSON document, straight from the text.
fn decode<T>(view str text) : T ! JsonError unsafe {
    var r = Reader.raw(core.strData(text), core.strLen(text));
    readDocument<T>(ref r)
}

// decodeBytes reads a T from a document held in bytes.
fn decodeBytes<T>(view List<u8> data) : T ! JsonError unsafe {
    var r = Reader.raw(mem.cast<u8>(data.asSlice().data()), data.len);
    readDocument<T>(ref r)
}

fn readDocument<T>(ref Reader r) : T ! JsonError unsafe {
    var res = core.deserialize<T>(ref r);
    if r.ok() { ref r.finish(); }
    let p = okAt(res);
    if !r.ok() || mem.isNull(p) { return r.error(); }
    // move the value out of the result rather than copy it
    let v = mem.read(p, 0);
    mem.forget(mem.take(res));
    v
}

unsafe fn okAt<T, E>(view (T ! E) res) : *T {
    match res {
        Ok(v) => mem.addr(v),
        Err(e) => mem.null<T>(),
    }
}
